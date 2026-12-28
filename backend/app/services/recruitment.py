import logging

from psycopg.rows import dict_row

from app.database import get_connection
from app.services.chat import create_group_system_message


logger = logging.getLogger(__name__)


def calculate_settlement_amount(
    total_price: int,
    participation_quantity: int,
    total_quantity: int,
) -> int:
    return total_price * participation_quantity // total_quantity


def create_settlements(conn, post_id: int, total_price: int, total_quantity: int):
    with conn.cursor(row_factory=dict_row) as cursor:
        cursor.execute(
            """
            SELECT id, quantity
            FROM participations
            WHERE post_id = %s
              AND removed_at IS NULL
            """,
            (post_id,),
        )
        participations = cursor.fetchall()

        for participation in participations:
            cursor.execute(
                """
                INSERT INTO settlements (participation_id, amount)
                VALUES (%s, %s)
                ON CONFLICT (participation_id) DO NOTHING
                """,
                (
                    participation["id"],
                    calculate_settlement_amount(
                        total_price,
                        participation["quantity"],
                        total_quantity,
                    ),
                ),
            )


def finalize_recruitment(
    conn,
    post_id: int,
    *,
    event_sink: list[dict] | None = None,
):
    with conn.cursor(row_factory=dict_row) as cursor:
        cursor.execute(
            """
            SELECT
                id,
                status,
                total_price,
                total_quantity,
                host_quantity,
                shortfall_policy
            FROM posts
            WHERE id = %s
            FOR UPDATE
            """,
            (post_id,),
        )
        post = cursor.fetchone()

        if post is None or post["status"] != "RECRUITING":
            return None

        # Check the wall clock after the row lock is acquired. NOW() is fixed
        # at transaction start and can be stale after waiting on another writer.
        cursor.execute(
            """
            SELECT deadline <= clock_timestamp() AS deadline_reached
            FROM posts
            WHERE id = %s
            """,
            (post_id,),
        )
        deadline_reached = cursor.fetchone()["deadline_reached"]

        cursor.execute(
            """
            SELECT COALESCE(SUM(quantity), 0) AS participant_quantity
            FROM participations
            WHERE post_id = %s
              AND removed_at IS NULL
            """,
            (post_id,),
        )
        participant_quantity = cursor.fetchone()["participant_quantity"]
        is_full = (
            post["host_quantity"] + participant_quantity
            == post["total_quantity"]
        )

        if not deadline_reached and not is_full:
            return None

        if post["shortfall_policy"] == "KEEP_BY_HOST":
            final_host_quantity = post["total_quantity"] - participant_quantity
            final_status = "CLOSED"
        elif (
            post["host_quantity"] + participant_quantity
            < post["total_quantity"]
        ):
            final_host_quantity = post["host_quantity"]
            final_status = "CANCELLED"
        else:
            final_host_quantity = post["host_quantity"]
            final_status = "CLOSED"

        cursor.execute(
            """
            UPDATE posts
            SET host_quantity = %s, status = %s
            WHERE id = %s
            RETURNING
                id,
                author_id,
                product_name,
                product_url,
                image_url,
                total_price,
                total_quantity,
                host_quantity,
                deadline,
                pickup_location,
                shortfall_policy,
                status,
                created_at
            """,
            (final_host_quantity, final_status, post_id),
        )
        finalized_post = cursor.fetchone()

    chat_event = create_group_system_message(conn, post_id, final_status)
    if chat_event is not None and event_sink is not None:
        event_sink.append(chat_event)

    if final_status == "CLOSED":
        create_settlements(
            conn,
            post_id,
            post["total_price"],
            post["total_quantity"],
        )

    return finalized_post


def process_expired_recruitment_once():
    chat_events = []
    with get_connection() as conn:
        with conn.cursor() as cursor:
            cursor.execute(
                """
                SELECT id
                FROM posts
                WHERE status = 'RECRUITING'
                  AND deadline <= clock_timestamp()
                ORDER BY deadline, id
                """
            )
            post_ids = [row[0] for row in cursor.fetchall()]

        for post_id in post_ids:
            post_events = []
            try:
                # A savepoint isolates a bad post so it cannot roll back the
                # other expired posts selected in this scheduler pass.
                with conn.transaction():
                    finalize_recruitment(
                        conn,
                        post_id,
                        event_sink=post_events,
                    )
                chat_events.extend(post_events)
            except Exception:
                logger.exception(
                    "Recruitment finalization failed for post_id=%s",
                    post_id,
                )

    return chat_events
