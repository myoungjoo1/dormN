from uuid import UUID

from fastapi import APIRouter, BackgroundTasks, Depends, status
from psycopg.rows import dict_row

from app.api import ApiException, ApiResponse
from app.auth import get_current_verified_user_id
from app.database import get_connection
from app.schemas.participations import (
    ParticipationCreateRequest,
    MyParticipationResponse,
    ParticipationQuoteResponse,
    ParticipationResponse,
    ParticipantRemovalResponse,
)
from app.services.chat import create_group_system_message
from app.services.recruitment import (
    calculate_settlement_amount,
    finalize_recruitment,
)


router = APIRouter(prefix="/posts", tags=["participations"])


def _validate_post_for_participation(post, current_user_id: UUID):
    if post is None:
        raise ApiException(404, "POST_NOT_FOUND", "Post not found")

    if post["author_id"] == current_user_id:
        raise ApiException(
            409,
            "POST_AUTHOR_CANNOT_JOIN",
            "Post author cannot join own post",
        )

    if post["status"] != "RECRUITING":
        raise ApiException(
            409,
            "POST_NOT_RECRUITING",
            "Post is not recruiting",
        )

    if post["deadline_expired"]:
        raise ApiException(
            409,
            "RECRUITMENT_DEADLINE_PASSED",
            "Post recruitment deadline has passed",
        )


@router.get(
    "/{post_id}/participation/me",
    response_model=ApiResponse[MyParticipationResponse],
)
def get_my_participation(
    post_id: int,
    current_user_id: UUID = Depends(get_current_verified_user_id),
):
    with get_connection() as conn:
        with conn.cursor(row_factory=dict_row) as cursor:
            cursor.execute(
                """
                SELECT
                    (p.id IS NOT NULL AND p.removed_at IS NULL) AS is_joined,
                    p.id AS participation_id,
                    p.quantity,
                    p.removed_at IS NOT NULL AS was_removed
                FROM public.posts AS post
                LEFT JOIN public.participations AS p
                    ON p.post_id = post.id
                   AND p.user_id = %s
                WHERE post.id = %s
                """,
                (current_user_id, post_id),
            )
            row = cursor.fetchone()

    if row is None:
        raise ApiException(404, "POST_NOT_FOUND", "Post not found")

    return {"data": MyParticipationResponse.model_validate(row)}

@router.post(
    "/{post_id}/quote",
    response_model=ApiResponse[ParticipationQuoteResponse],
)
def quote_participation(
    post_id: int,
    participation: ParticipationCreateRequest,
    current_user_id: UUID = Depends(get_current_verified_user_id),
):
    with get_connection() as conn:
        with conn.cursor(row_factory=dict_row) as cursor:
            cursor.execute(
                """
                SELECT
                    p.id,
                    p.author_id,
                    p.status,
                    p.total_price,
                    p.total_quantity,
                    p.host_quantity,
                    p.deadline <= clock_timestamp() AS deadline_expired,
                    EXISTS (
                        SELECT 1
                        FROM public.participations AS own_participation
                        WHERE own_participation.post_id = p.id
                          AND own_participation.user_id = %s
                          AND own_participation.removed_at IS NULL
                    ) AS already_joined,
                    EXISTS (
                        SELECT 1
                        FROM public.participations AS removed_participation
                        WHERE removed_participation.post_id = p.id
                          AND removed_participation.user_id = %s
                          AND removed_participation.removed_at IS NOT NULL
                    ) AS was_removed,
                    COALESCE((
                        SELECT SUM(all_participations.quantity)
                        FROM public.participations AS all_participations
                        WHERE all_participations.post_id = p.id
                          AND all_participations.removed_at IS NULL
                    ), 0) AS joined_quantity
                FROM public.posts AS p
                WHERE p.id = %s
                """,
                (current_user_id, current_user_id, post_id),
            )
            post = cursor.fetchone()

    _validate_post_for_participation(post, current_user_id)

    if post["already_joined"]:
        raise ApiException(
            409,
            "PARTICIPATION_ALREADY_EXISTS",
            "User has already joined this post",
        )

    if post["was_removed"]:
        raise ApiException(
            409,
            "PARTICIPATION_PREVIOUSLY_REMOVED",
            "This participant was removed and cannot rejoin this post",
        )

    remaining_quantity = (
        post["total_quantity"] - post["host_quantity"] - post["joined_quantity"]
    )
    if participation.quantity > remaining_quantity:
        raise ApiException(
            409,
            "INSUFFICIENT_QUANTITY",
            "Not enough quantity remaining",
        )

    return {
        "data": ParticipationQuoteResponse(
            post_id=post_id,
            quantity=participation.quantity,
            estimated_amount=calculate_settlement_amount(
                post["total_price"],
                participation.quantity,
                post["total_quantity"],
            ),
            remaining_quantity_after_join=(
                remaining_quantity - participation.quantity
            ),
        )
    }


@router.post(
    "/{post_id}/join",
    response_model=ApiResponse[ParticipationResponse],
    status_code=status.HTTP_201_CREATED,
)
def join_post(
    post_id: int,
    participation: ParticipationCreateRequest,
    current_user_id: UUID = Depends(get_current_verified_user_id),
    *,
    background_tasks: BackgroundTasks = None,
):
    chat_events = []
    with get_connection() as conn:
        with conn.cursor(row_factory=dict_row) as cursor:
            cursor.execute(
                """
                SELECT
                    id,
                    author_id,
                    status,
                    deadline,
                    total_quantity,
                    host_quantity,
                    deadline <= clock_timestamp() AS deadline_expired
                FROM posts
                WHERE id = %s
                FOR UPDATE
                """,
                (post_id,),
            )
            post = cursor.fetchone()

            # Re-evaluate after FOR UPDATE returns: the first statement can
            # wait on a concurrent join/finalization lock across the deadline.
            if post is not None and post["status"] == "RECRUITING":
                cursor.execute(
                    """
                    SELECT deadline <= clock_timestamp() AS deadline_expired
                    FROM posts
                    WHERE id = %s
                    """,
                    (post_id,),
                )
                post["deadline_expired"] = cursor.fetchone()["deadline_expired"]

            _validate_post_for_participation(post, current_user_id)

            cursor.execute(
                "SELECT 1 FROM users WHERE id = %s",
                (current_user_id,),
            )
            if cursor.fetchone() is None:
                raise ApiException(404, "USER_NOT_FOUND", "User not found")

            cursor.execute(
                """
                SELECT removed_at
                FROM participations
                WHERE post_id = %s AND user_id = %s
                FOR UPDATE
                """,
                (post_id, current_user_id),
            )
            existing_participation = cursor.fetchone()
            if existing_participation is not None:
                if existing_participation["removed_at"] is not None:
                    raise ApiException(
                        409,
                        "PARTICIPATION_PREVIOUSLY_REMOVED",
                        "This participant was removed and cannot rejoin this post",
                    )
                raise ApiException(
                    409,
                    "PARTICIPATION_ALREADY_EXISTS",
                    "User has already joined this post",
                )

            cursor.execute(
                """
                SELECT COALESCE(SUM(quantity), 0) AS joined_quantity
                FROM participations
                WHERE post_id = %s
                  AND removed_at IS NULL
                """,
                (post_id,),
            )
            joined_quantity = cursor.fetchone()["joined_quantity"]
            remaining_quantity = (
                post["total_quantity"] - post["host_quantity"] - joined_quantity
            )

            if participation.quantity > remaining_quantity:
                raise ApiException(
                    409,
                    "INSUFFICIENT_QUANTITY",
                    "Not enough quantity remaining",
                )

            cursor.execute(
                """
                INSERT INTO participations (post_id, user_id, quantity)
                SELECT p.id, %s, %s
                FROM posts AS p
                WHERE p.id = %s
                  AND p.status = 'RECRUITING'
                  AND p.deadline > clock_timestamp()
                RETURNING id, post_id, user_id, quantity, created_at
                """,
                (current_user_id, participation.quantity, post_id),
            )
            row = cursor.fetchone()
            if row is None:
                raise ApiException(
                    409,
                    "RECRUITMENT_DEADLINE_PASSED",
                    "Post recruitment deadline has passed",
                )

        finalize_recruitment(conn, post_id, event_sink=chat_events)

    if background_tasks is not None:
        for chat_event in chat_events:
            background_tasks.add_task(
                connection_manager.broadcast,
                chat_event["room_id"],
                {"data": chat_event["message"]},
            )

    return {"data": ParticipationResponse.model_validate(row)}


@router.delete(
    "/{post_id}/participants/{user_id}",
    response_model=ApiResponse[ParticipantRemovalResponse],
)
def remove_participant(
    post_id: int,
    user_id: UUID,
    current_user_id: UUID = Depends(get_current_verified_user_id),
    *,
    background_tasks: BackgroundTasks = None,
):
    chat_event = None
    with get_connection() as conn:
        with conn.cursor(row_factory=dict_row) as cursor:
            cursor.execute(
                """
                SELECT id, author_id, status, deadline, total_quantity, host_quantity
                FROM public.posts
                WHERE id = %s
                FOR UPDATE
                """,
                (post_id,),
            )
            post = cursor.fetchone()
            if post is None:
                raise ApiException(404, "POST_NOT_FOUND", "Post not found")
            if post["author_id"] != current_user_id:
                raise ApiException(
                    403,
                    "POST_AUTHOR_REQUIRED",
                    "Only the post author can remove a participant",
                )
            if post["status"] != "RECRUITING":
                raise ApiException(
                    409,
                    "POST_NOT_RECRUITING",
                    "Participants can only be removed while recruiting",
                )

            cursor.execute(
                """
                SELECT deadline <= clock_timestamp() AS deadline_expired
                FROM public.posts
                WHERE id = %s
                """,
                (post_id,),
            )
            if cursor.fetchone()["deadline_expired"]:
                raise ApiException(
                    409,
                    "RECRUITMENT_DEADLINE_PASSED",
                    "Post recruitment deadline has passed",
                )

            cursor.execute(
                """
                SELECT participation.id, participation.quantity,
                       participation.removed_at, participant.room_number
                FROM public.participations AS participation
                JOIN public.users AS participant ON participant.id = participation.user_id
                WHERE participation.post_id = %s
                  AND participation.user_id = %s
                FOR UPDATE OF participation
                """,
                (post_id, user_id),
            )
            participation = cursor.fetchone()
            if participation is None:
                raise ApiException(
                    404,
                    "PARTICIPATION_NOT_FOUND",
                    "Active participant was not found",
                )
            if participation["removed_at"] is not None:
                raise ApiException(
                    409,
                    "PARTICIPATION_ALREADY_REMOVED",
                    "Participant was already removed",
                )

            chat_event = create_group_system_message(
                conn,
                post_id,
                "PARTICIPANT_REMOVED",
                body_override=(
                    f"{participation['room_number']}님이 모집자와의 합의로 "
                    "공동구매 참여에서 제외되었습니다."
                ),
            )
            if chat_event is None:
                raise ApiException(
                    503,
                    "CHAT_MESSAGE_UNAVAILABLE",
                    "Participant removal message could not be saved",
                )

            cursor.execute(
                """
                UPDATE public.participations AS participation
                SET removed_at = clock_timestamp(),
                    removed_by = %s,
                    removed_chat_message_id = %s
                WHERE participation.id = %s
                  AND participation.removed_at IS NULL
                  AND EXISTS (
                      SELECT 1
                      FROM public.posts AS post
                      WHERE post.id = participation.post_id
                        AND post.status = 'RECRUITING'
                        AND post.deadline > clock_timestamp()
                  )
                RETURNING removed_at
                """,
                (current_user_id, chat_event["message"]["id"], participation["id"]),
            )
            removed = cursor.fetchone()
            if removed is None:
                raise ApiException(
                    409,
                    "RECRUITMENT_DEADLINE_PASSED",
                    "Post is no longer open for participant removal",
                )

            cursor.execute(
                """
                SELECT COALESCE(SUM(quantity), 0) AS joined_quantity
                FROM public.participations
                WHERE post_id = %s
                  AND removed_at IS NULL
                """,
                (post_id,),
            )
            joined_quantity = cursor.fetchone()["joined_quantity"]

    if background_tasks is not None:
        from app.routers.chat import connection_manager

        background_tasks.add_task(
            connection_manager.broadcast,
            chat_event["room_id"],
            {"data": chat_event["message"]},
        )

    return {
        "data": ParticipantRemovalResponse(
            post_id=post_id,
            participation_id=participation["id"],
            user_id=user_id,
            quantity_returned=participation["quantity"],
            remaining_quantity=(
                post["total_quantity"] - post["host_quantity"] - joined_quantity
            ),
            removed_at=removed["removed_at"],
        )
    }
