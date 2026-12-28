import unittest
from datetime import datetime, timezone
from unittest.mock import patch
from uuid import UUID

from fastapi import BackgroundTasks, HTTPException, WebSocketDisconnect
from pydantic import ValidationError

from app.routers.chat import (
    ConnectionManager,
    create_direct_chat,
    delete_chat_message,
    get_chat_rooms,
    get_post_chat,
    get_room_messages,
    mark_chat_room_read,
    send_chat_message,
    websocket_chat,
)
from app.schemas.chat import (
    ChatMessageCreateRequest,
    ChatMessageResponse,
    ChatRoomReadRequest,
)


CURRENT_USER_ID = UUID("11111111-1111-1111-1111-111111111111")
TARGET_USER_ID = UUID("22222222-2222-2222-2222-222222222222")
ROOM_CREATED_AT = datetime(2026, 11, 17, tzinfo=timezone.utc)


class FakeCursor:
    def __init__(self, fetchone_rows=None, fetchall_rows=None):
        self.fetchone_rows = list(fetchone_rows or [])
        self.fetchall_rows = list(fetchall_rows or [])
        self.calls = []

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc_value, traceback):
        return False

    def execute(self, query, params=None):
        self.calls.append((query, params))

    def fetchone(self):
        return self.fetchone_rows.pop(0) if self.fetchone_rows else None

    def fetchall(self):
        return self.fetchall_rows


class FakeConnection:
    def __init__(self, fetchone_rows=None, fetchall_rows=None):
        self.cursor_instance = FakeCursor(fetchone_rows, fetchall_rows)

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc_value, traceback):
        return False

    def cursor(self, row_factory=None):
        return self.cursor_instance


class FakeWebSocket:
    def __init__(self, headers=None, receive_messages=None):
        self.headers = headers or {}
        self.accepted = False
        self.closed_code = None
        self.sent = []
        self.receive_messages = list(receive_messages or [])
        self.receive_calls = 0

    async def accept(self):
        self.accepted = True

    async def close(self, code=None):
        self.closed_code = code

    async def receive(self):
        self.receive_calls += 1
        if self.receive_messages:
            return self.receive_messages.pop(0)
        raise WebSocketDisconnect()

    async def send_json(self, message):
        self.sent.append(message)


def verified_user():
    return {"room_number": "717-1", "dorm_verified": True}


def room_row(
    room_type="GROUP",
    post_id=10,
    product_name="햇반 24개",
    unread_count=0,
    is_removed=False,
):
    return {
        "id": 100,
        "room_type": room_type,
        "post_id": post_id,
        "product_name": product_name,
        "dm_user_a": CURRENT_USER_ID,
        "dm_user_b": TARGET_USER_ID,
        "dm_room_a": "717-1",
        "dm_room_b": "717-2",
        "created_at": ROOM_CREATED_AT,
        "unread_count": unread_count,
        "is_removed": is_removed,
    }


def accessible_room(
    post_status="RECRUITING",
    group_access=True,
    dm_access=False,
    room_type="GROUP",
    member_removed_at=None,
    member_removed_message_id=None,
):
    return {
        "id": 100,
        "room_type": room_type,
        "post_id": 10,
        "post_status": post_status,
        "group_access": group_access,
        "dm_access": dm_access,
        "member_removed_at": member_removed_at,
        "member_removed_message_id": member_removed_message_id,
    }


def message_row(
    message_id=99,
    body="안녕하세요",
    *,
    sender_id=CURRENT_USER_ID,
    message_type="USER",
    created_at=ROOM_CREATED_AT,
    deleted_at=None,
):
    return {
        "id": message_id,
        "sender_id": sender_id,
        "sender_room_number": "717-1",
        "message_type": message_type,
        "body": body,
        "created_at": created_at,
        "deleted_at": deleted_at,
    }


class ChatRoomTest(unittest.TestCase):
    def test_message_id_and_cursor_types_match_bigint_database_id(self):
        self.assertIs(ChatMessageResponse.model_fields["id"].annotation, int)
        self.assertIs(get_room_messages.__annotations__["room_id"], int)
        self.assertEqual(
            get_room_messages.__annotations__["before_id"],
            int | None,
        )

    def test_message_is_saved_for_authorized_user(self):
        connection = FakeConnection(
            fetchone_rows=[
                verified_user(),
                accessible_room(),
                message_row(),
            ]
        )

        with patch("app.routers.chat.get_connection", return_value=connection):
            result = send_chat_message(
                100,
                ChatMessageCreateRequest(body="  안녕하세요  "),
                BackgroundTasks(),
                CURRENT_USER_ID,
            )

        self.assertEqual(result["data"].body, "안녕하세요")
        self.assertEqual(result["data"].sender_id, CURRENT_USER_ID)
        self.assertEqual(result["data"].sender_room_number, "717-1")
        query, params = connection.cursor_instance.calls[-1]
        self.assertIn("message_type", query)
        self.assertIn("'USER'", query)
        self.assertEqual(params, (100, CURRENT_USER_ID, "안녕하세요"))

    def test_non_participant_cannot_send_message(self):
        connection = FakeConnection(
            fetchone_rows=[verified_user(), accessible_room(group_access=False)]
        )

        with patch("app.routers.chat.get_connection", return_value=connection):
            with self.assertRaises(HTTPException) as context:
                send_chat_message(
                    100,
                    ChatMessageCreateRequest(body="메시지"),
                    BackgroundTasks(),
                    CURRENT_USER_ID,
                )

        self.assertEqual(context.exception.status_code, 403)
        self.assertEqual(context.exception.code, "CHAT_ACCESS_FORBIDDEN")

    def test_blank_and_oversized_message_are_rejected(self):
        with self.assertRaises(ValidationError):
            ChatMessageCreateRequest(body="   ")
        with self.assertRaises(ValidationError):
            ChatMessageCreateRequest(body="x" * 2001)

    def test_completed_group_chat_is_read_only(self):
        connection = FakeConnection(
            fetchone_rows=[verified_user(), accessible_room("COMPLETED")]
        )

        with patch("app.routers.chat.get_connection", return_value=connection):
            with self.assertRaises(HTTPException) as context:
                send_chat_message(
                    100,
                    ChatMessageCreateRequest(body="메시지"),
                    BackgroundTasks(),
                    CURRENT_USER_ID,
                )

        self.assertEqual(context.exception.status_code, 409)
        self.assertEqual(context.exception.code, "CHAT_ROOM_READ_ONLY")

    def test_messages_use_before_id_pagination_and_latest_first(self):
        connection = FakeConnection(
            fetchone_rows=[verified_user(), accessible_room()],
            fetchall_rows=[message_row(99, "두 번째"), message_row(98, "첫 번째")],
        )

        with patch("app.routers.chat.get_connection", return_value=connection):
            result = get_room_messages(
                100,
                before_id=100,
                limit=50,
                current_user_id=CURRENT_USER_ID,
            )

        self.assertEqual([message.id for message in result["data"]], [99, 98])
        query, params = connection.cursor_instance.calls[-1]
        self.assertIn("m.id < %s", query)
        self.assertIn("%s::BIGINT IS NULL", query)
        self.assertIn("WHEN m.deleted_at IS NULL THEN m.body", query)
        self.assertEqual(
            params,
            ("삭제된 메시지입니다.", 100, None, None, 100, 100, 50),
        )

    def test_initial_message_page_accepts_missing_before_id(self):
        connection = FakeConnection(
            fetchone_rows=[verified_user(), accessible_room()],
            fetchall_rows=[message_row(102), message_row(101)],
        )

        with patch("app.routers.chat.get_connection", return_value=connection):
            result = get_room_messages(
                100,
                before_id=None,
                limit=50,
                current_user_id=CURRENT_USER_ID,
            )

        self.assertEqual([message.id for message in result["data"]], [102, 101])
        query, params = connection.cursor_instance.calls[-1]
        self.assertIn("%s::BIGINT IS NULL", query)
        self.assertIn("ORDER BY m.id DESC", query)
        self.assertEqual(
            params,
            ("삭제된 메시지입니다.", 100, None, None, None, None, 50),
        )

    def test_removed_participant_can_only_query_history_through_removal_message(self):
        removed_at = datetime.now(timezone.utc)
        connection = FakeConnection(
            fetchone_rows=[
                verified_user(),
                accessible_room(
                    group_access=False,
                    member_removed_at=removed_at,
                    member_removed_message_id=120,
                ),
            ],
            fetchall_rows=[message_row(120, "제외 안내"), message_row(119)],
        )

        with patch("app.routers.chat.get_connection", return_value=connection):
            result = get_room_messages(100, current_user_id=CURRENT_USER_ID)

        self.assertEqual([message.id for message in result["data"]], [120, 119])
        query, params = connection.cursor_instance.calls[-1]
        self.assertIn("m.id <= %s", query)
        self.assertEqual(params[2:4], (120, 120))

    def test_removed_participant_cannot_send_to_group_chat(self):
        connection = FakeConnection(
            fetchone_rows=[
                verified_user(),
                accessible_room(
                    group_access=False,
                    member_removed_at=datetime.now(timezone.utc),
                    member_removed_message_id=120,
                ),
            ]
        )

        with patch("app.routers.chat.get_connection", return_value=connection):
            with self.assertRaises(HTTPException) as context:
                send_chat_message(
                    100,
                    ChatMessageCreateRequest(body="blocked"),
                    BackgroundTasks(),
                    CURRENT_USER_ID,
                )

        self.assertEqual(context.exception.code, "CHAT_PARTICIPANT_REMOVED")
        self.assertFalse(
            any("INSERT INTO public.chat_messages" in query for query, _ in connection.cursor_instance.calls)
        )

    def test_removed_participant_cannot_advance_read_cursor_past_removal(self):
        connection = FakeConnection(
            fetchone_rows=[
                verified_user(),
                accessible_room(
                    group_access=False,
                    member_removed_at=datetime.now(timezone.utc),
                    member_removed_message_id=120,
                ),
            ]
        )

        with patch("app.routers.chat.get_connection", return_value=connection):
            with self.assertRaises(HTTPException) as context:
                mark_chat_room_read(
                    100,
                    ChatRoomReadRequest(last_read_message_id=121),
                    CURRENT_USER_ID,
                )

        self.assertEqual(context.exception.code, "CHAT_READ_CURSOR_INVALID")
        self.assertEqual(len(connection.cursor_instance.calls), 2)
        self.assertFalse(
            any(
                "INSERT INTO public.chat_room_reads" in query
                for query, _ in connection.cursor_instance.calls
            )
        )

    def test_completed_and_cancelled_group_rooms_reject_message_deletion(self):
        for post_status in ("COMPLETED", "CANCELLED"):
            with self.subTest(post_status=post_status):
                connection = FakeConnection(
                    fetchone_rows=[
                        verified_user(),
                        accessible_room(post_status),
                    ]
                )
                background_tasks = BackgroundTasks()

                with patch(
                    "app.routers.chat.get_connection",
                    return_value=connection,
                ):
                    with self.assertRaises(HTTPException) as context:
                        delete_chat_message(
                            100,
                            99,
                            background_tasks,
                            CURRENT_USER_ID,
                        )

                self.assertEqual(context.exception.status_code, 409)
                self.assertEqual(context.exception.code, "CHAT_ROOM_READ_ONLY")
                self.assertEqual(background_tasks.tasks, [])
                self.assertFalse(
                    any(
                        "UPDATE public.chat_messages" in query
                        for query, _ in connection.cursor_instance.calls
                    )
                )

    def test_sender_can_soft_delete_recent_message_in_direct_room(self):
        now = datetime.now(timezone.utc)
        updated = message_row(created_at=now, deleted_at=now)
        connection = FakeConnection(
            fetchone_rows=[
                verified_user(),
                accessible_room(
                    post_status=None,
                    dm_access=True,
                    room_type="DM",
                ),
                updated,
            ]
        )
        background_tasks = BackgroundTasks()

        with patch("app.routers.chat.get_connection", return_value=connection):
            result = delete_chat_message(
                100,
                99,
                background_tasks,
                CURRENT_USER_ID,
            )

        self.assertEqual(result["data"].body, "삭제된 메시지입니다.")
        self.assertEqual(result["data"].deleted_at, now)
        self.assertEqual(len(background_tasks.tasks), 1)
        self.assertTrue(
            any(
                "SET deleted_at = NOW()" in query
                for query, _ in connection.cursor_instance.calls
            )
        )

    def test_other_user_cannot_delete_message(self):
        connection = FakeConnection(
            fetchone_rows=[
                verified_user(),
                accessible_room(),
                None,
                message_row(sender_id=TARGET_USER_ID),
            ]
        )

        with patch("app.routers.chat.get_connection", return_value=connection):
            with self.assertRaises(HTTPException) as context:
                delete_chat_message(
                    100,
                    99,
                    BackgroundTasks(),
                    CURRENT_USER_ID,
                )

        self.assertEqual(context.exception.status_code, 403)
        self.assertEqual(context.exception.code, "CHAT_MESSAGE_DELETE_FORBIDDEN")

    def test_system_message_cannot_be_deleted(self):
        connection = FakeConnection(
            fetchone_rows=[
                verified_user(),
                accessible_room(),
                None,
                message_row(sender_id=None, message_type="SYSTEM"),
            ]
        )

        with patch("app.routers.chat.get_connection", return_value=connection):
            with self.assertRaises(HTTPException) as context:
                delete_chat_message(
                    100,
                    99,
                    BackgroundTasks(),
                    CURRENT_USER_ID,
                )

        self.assertEqual(context.exception.status_code, 409)
        self.assertEqual(context.exception.code, "SYSTEM_MESSAGE_DELETE_NOT_ALLOWED")

    def test_expired_message_cannot_be_deleted(self):
        connection = FakeConnection(
            fetchone_rows=[
                verified_user(),
                accessible_room(),
                None,
                message_row(),
            ]
        )

        with patch("app.routers.chat.get_connection", return_value=connection):
            with self.assertRaises(HTTPException) as context:
                delete_chat_message(
                    100,
                    99,
                    BackgroundTasks(),
                    CURRENT_USER_ID,
                )

        self.assertEqual(context.exception.status_code, 409)
        self.assertEqual(context.exception.code, "MESSAGE_DELETE_WINDOW_EXPIRED")

    def test_deleting_an_already_deleted_message_is_idempotent(self):
        now = datetime.now(timezone.utc)
        connection = FakeConnection(
            fetchone_rows=[
                verified_user(),
                accessible_room(),
                None,
                message_row(created_at=now, deleted_at=now),
            ]
        )
        background_tasks = BackgroundTasks()

        with patch("app.routers.chat.get_connection", return_value=connection):
            result = delete_chat_message(
                100,
                99,
                background_tasks,
                CURRENT_USER_ID,
            )

        self.assertEqual(result["data"].body, "삭제된 메시지입니다.")
        self.assertEqual(background_tasks.tasks, [])
        self.assertTrue(
            any(
                "UPDATE public.chat_messages" in query
                for query, _ in connection.cursor_instance.calls
            )
        )

    def test_db_failure_does_not_schedule_websocket_delivery(self):
        class FailingCursor(FakeCursor):
            def execute(self, query, params=None):
                super().execute(query, params)
                if "INSERT INTO public.chat_messages" in query:
                    raise RuntimeError("database failure")

        class FailingConnection(FakeConnection):
            def __init__(self):
                self.cursor_instance = FailingCursor(
                    [verified_user(), accessible_room()]
                )

        background_tasks = BackgroundTasks()
        connection = FailingConnection()

        with patch("app.routers.chat.get_connection", return_value=connection):
            with self.assertRaises(RuntimeError):
                send_chat_message(
                    100,
                    ChatMessageCreateRequest(body="메시지"),
                    background_tasks,
                    CURRENT_USER_ID,
                )

        self.assertEqual(background_tasks.tasks, [])

    def test_websocket_connects_and_disconnects_cleanly(self):
        websocket = FakeWebSocket(
            {"authorization": "Bearer access-token"},
            receive_messages=[{"type": "websocket.disconnect", "code": 1000}],
        )
        connection = FakeConnection(
            fetchone_rows=[verified_user(), accessible_room()]
        )
        manager = ConnectionManager()

        with patch("app.routers.chat.get_current_user_id", return_value=CURRENT_USER_ID), patch(
            "app.routers.chat.get_connection", return_value=connection
        ), patch("app.routers.chat.connection_manager", manager):
            import asyncio

            asyncio.run(websocket_chat(websocket, 100))

        self.assertTrue(websocket.accepted)
        self.assertIsNone(websocket.closed_code)
        self.assertEqual(websocket.receive_calls, 1)
        self.assertEqual(manager._connections, {})

    def test_websocket_rejects_user_without_room_access(self):
        websocket = FakeWebSocket({"authorization": "Bearer access-token"})
        connection = FakeConnection(
            fetchone_rows=[verified_user(), accessible_room(group_access=False)]
        )

        with patch("app.routers.chat.get_current_user_id", return_value=CURRENT_USER_ID), patch(
            "app.routers.chat.get_connection", return_value=connection
        ):
            import asyncio

            asyncio.run(websocket_chat(websocket, 100))

        self.assertFalse(websocket.accepted)
        self.assertEqual(websocket.closed_code, 1008)

    def test_websocket_rejects_removed_group_participant(self):
        websocket = FakeWebSocket({"authorization": "Bearer access-token"})
        connection = FakeConnection(
            fetchone_rows=[
                verified_user(),
                accessible_room(
                    group_access=False,
                    member_removed_at=datetime.now(timezone.utc),
                    member_removed_message_id=120,
                ),
            ]
        )

        with patch("app.routers.chat.get_current_user_id", return_value=CURRENT_USER_ID), patch(
            "app.routers.chat.get_connection", return_value=connection
        ):
            import asyncio

            asyncio.run(websocket_chat(websocket, 100))

        self.assertFalse(websocket.accepted)
        self.assertEqual(websocket.closed_code, 1008)

    def test_websocket_broadcast_is_limited_to_one_room(self):
        async def run_test():
            manager = ConnectionManager()
            first_room = FakeWebSocket()
            other_room = FakeWebSocket()
            await manager.connect(100, CURRENT_USER_ID, first_room)
            await manager.connect(200, TARGET_USER_ID, other_room)

            with patch("app.routers.chat._has_chat_access", return_value=True):
                await manager.broadcast(100, {"data": {"body": "안녕하세요"}})

            self.assertEqual(first_room.sent, [{"data": {"body": "안녕하세요"}}])
            self.assertEqual(other_room.sent, [])

        import asyncio

        asyncio.run(run_test())

    def test_websocket_disconnects_a_participant_after_group_removal(self):
        async def run_test():
            manager = ConnectionManager()
            removed_user = FakeWebSocket()
            await manager.connect(100, CURRENT_USER_ID, removed_user)

            with patch("app.routers.chat._has_chat_access", return_value=False):
                await manager.broadcast(100, {"data": {"body": "later message"}})

            self.assertEqual(removed_user.sent, [])
            self.assertEqual(manager._connections, {})

        import asyncio

        asyncio.run(run_test())

    def test_websocket_disconnect_removes_connection(self):
        async def run_test():
            manager = ConnectionManager()
            websocket = FakeWebSocket()
            await manager.connect(100, CURRENT_USER_ID, websocket)
            await manager.disconnect(100, websocket)
            self.assertEqual(manager._connections, {})

        import asyncio

        asyncio.run(run_test())

    def test_direct_chat_is_created_with_two_members_in_one_flow(self):
        connection = FakeConnection(
            fetchone_rows=[
                verified_user(),
                {
                    "id": TARGET_USER_ID,
                    "room_number": "717-2",
                    "dorm_verified": True,
                },
                {"id": 20, "created_at": ROOM_CREATED_AT},
            ]
        )

        with patch("app.routers.chat.get_connection", return_value=connection):
            result = create_direct_chat(TARGET_USER_ID, CURRENT_USER_ID)

        self.assertEqual(result["data"].id, 20)
        self.assertEqual(result["data"].room_type, "DM")
        self.assertEqual(result["data"].other_user_room_number, "717-2")
        self.assertTrue(
            any(
                "INSERT INTO public.chat_room_members" in query
                for query, _ in connection.cursor_instance.calls
            )
        )

    def test_direct_chat_reuses_existing_room_without_product_name_column(self):
        connection = FakeConnection(
            fetchone_rows=[
                verified_user(),
                {
                    "id": TARGET_USER_ID,
                    "room_number": "717-2",
                    "dorm_verified": True,
                },
                None,
                room_row("DM", None, None),
            ]
        )

        with patch("app.routers.chat.get_connection", return_value=connection):
            result = create_direct_chat(TARGET_USER_ID, CURRENT_USER_ID)

        self.assertEqual(result["data"].id, 100)
        self.assertIsNone(result["data"].product_name)
        reuse_query = next(
            query
            for query, _ in connection.cursor_instance.calls
            if "FOR UPDATE" in query
        )
        # FakeCursor does not execute SQL, so assert the fallback SELECT matches
        # the actual chat_rooms schema and supplies the nullable response field.
        self.assertIn("NULL::VARCHAR AS product_name", reuse_query)
        self.assertNotIn("post_id, product_name", reuse_query)
        self.assertFalse(
            any(
                "INSERT INTO public.chat_room_members" in query
                for query, _ in connection.cursor_instance.calls
            )
        )

    def test_self_direct_chat_is_rejected(self):
        with self.assertRaises(HTTPException) as context:
            create_direct_chat(CURRENT_USER_ID, CURRENT_USER_ID)

        self.assertEqual(context.exception.status_code, 409)
        self.assertEqual(context.exception.code, "CHAT_SELF_DM_NOT_ALLOWED")

    def test_unverified_user_cannot_use_chat(self):
        connection = FakeConnection(
            fetchone_rows=[{"room_number": "717-1", "dorm_verified": False}]
        )

        with patch("app.routers.chat.get_connection", return_value=connection):
            with self.assertRaises(HTTPException) as context:
                create_direct_chat(TARGET_USER_ID, CURRENT_USER_ID)

        self.assertEqual(context.exception.status_code, 403)
        self.assertEqual(context.exception.code, "DORM_VERIFICATION_REQUIRED")

    def test_legacy_verified_user_without_room_cannot_use_chat(self):
        connection = FakeConnection(
            fetchone_rows=[{"room_number": None, "dorm_verified": True}]
        )

        with patch("app.routers.chat.get_connection", return_value=connection):
            with self.assertRaises(HTTPException) as context:
                create_direct_chat(TARGET_USER_ID, CURRENT_USER_ID)

        self.assertEqual(context.exception.status_code, 403)
        self.assertEqual(context.exception.code, "ROOM_NUMBER_REQUIRED")

    def test_group_chat_allows_post_author(self):
        connection = FakeConnection(
            fetchone_rows=[
                verified_user(),
                {
                    "id": 10,
                    "author_id": CURRENT_USER_ID,
                    "product_name": "햇반 24개",
                    "can_access": True,
                },
                room_row(),
            ]
        )

        with patch("app.routers.chat.get_connection", return_value=connection):
            result = get_post_chat(10, CURRENT_USER_ID)

        self.assertEqual(result["data"].room_type, "GROUP")
        self.assertEqual(result["data"].product_name, "햇반 24개")
        self.assertTrue(
            any(
                "INSERT INTO public.chat_rooms" in query
                for query, _ in connection.cursor_instance.calls
            )
        )

    def test_group_chat_allows_participant(self):
        connection = FakeConnection(
            fetchone_rows=[
                verified_user(),
                {
                    "id": 10,
                    "author_id": TARGET_USER_ID,
                    "product_name": "햇반 24개",
                    "can_access": True,
                },
                room_row(),
            ]
        )

        with patch("app.routers.chat.get_connection", return_value=connection):
            result = get_post_chat(10, CURRENT_USER_ID)

        self.assertEqual(result["data"].product_name, "햇반 24개")

    def test_group_chat_rejects_non_participant(self):
        connection = FakeConnection(
            fetchone_rows=[
                verified_user(),
                {
                    "id": 10,
                    "author_id": TARGET_USER_ID,
                    "product_name": "햇반 24개",
                    "can_access": False,
                },
            ]
        )

        with patch("app.routers.chat.get_connection", return_value=connection):
            with self.assertRaises(HTTPException) as context:
                get_post_chat(10, CURRENT_USER_ID)

        self.assertEqual(context.exception.status_code, 403)
        self.assertEqual(context.exception.code, "CHAT_ACCESS_FORBIDDEN")

    def test_chat_room_list_contains_only_authorized_room_shapes(self):
        connection = FakeConnection(
            fetchone_rows=[verified_user()],
            fetchall_rows=[
                room_row(),
                room_row("DM", None, None),
            ],
        )

        with patch("app.routers.chat.get_connection", return_value=connection):
            result = get_chat_rooms(CURRENT_USER_ID)

        self.assertEqual(len(result["data"]), 2)
        self.assertEqual(result["data"][0].product_name, "햇반 24개")
        self.assertEqual(result["data"][1].other_user_room_number, "717-2")
        self.assertEqual(result["data"][0].unread_count, 0)
        self.assertIn(
            "chat_room_members",
            connection.cursor_instance.calls[-1][0],
        )

    def test_chat_room_list_counts_unread_other_user_and_system_messages(self):
        connection = FakeConnection(
            fetchone_rows=[verified_user()],
            fetchall_rows=[room_row(unread_count=3)],
        )

        with patch("app.routers.chat.get_connection", return_value=connection):
            result = get_chat_rooms(CURRENT_USER_ID)

        query, params = connection.cursor_instance.calls[-1]
        self.assertEqual(result["data"][0].unread_count, 3)
        self.assertIn("chat_room_reads", query)
        self.assertIn("unread.deleted_at IS NULL", query)
        self.assertIn("unread.sender_id IS DISTINCT FROM %s", query)
        self.assertEqual(params, (CURRENT_USER_ID,) * 6)

    def test_chat_room_list_keeps_removed_group_as_read_only_history(self):
        connection = FakeConnection(
            fetchone_rows=[verified_user()],
            fetchall_rows=[room_row(is_removed=True)],
        )

        with patch("app.routers.chat.get_connection", return_value=connection):
            result = get_chat_rooms(CURRENT_USER_ID)

        self.assertTrue(result["data"][0].is_removed)
        query, _ = connection.cursor_instance.calls[-1]
        self.assertIn("current_participation.removed_at IS NOT NULL", query)
        self.assertIn("unread.id <= current_participation.removed_chat_message_id", query)

    def test_opening_room_advances_read_cursor_monotonically(self):
        connection = FakeConnection(
            fetchone_rows=[
                verified_user(),
                accessible_room(),
                {"id": 123},
                {"last_read_message_id": 123},
            ]
        )

        with patch("app.routers.chat.get_connection", return_value=connection):
            result = mark_chat_room_read(
                100,
                ChatRoomReadRequest(last_read_message_id=123),
                CURRENT_USER_ID,
            )

        self.assertEqual(result["data"].room_id, 100)
        self.assertEqual(result["data"].last_read_message_id, 123)
        query, params = connection.cursor_instance.calls[-1]
        self.assertIn("GREATEST", query)
        self.assertEqual(params, (100, CURRENT_USER_ID, 123))

    def test_read_cursor_must_reference_a_message_in_the_room(self):
        connection = FakeConnection(
            fetchone_rows=[verified_user(), accessible_room(), None]
        )

        with patch("app.routers.chat.get_connection", return_value=connection):
            with self.assertRaises(HTTPException) as context:
                mark_chat_room_read(
                    100,
                    ChatRoomReadRequest(last_read_message_id=123),
                    CURRENT_USER_ID,
                )

        self.assertEqual(context.exception.status_code, 422)
        self.assertEqual(context.exception.code, "CHAT_READ_CURSOR_INVALID")
        self.assertFalse(
            any(
                "INSERT INTO public.chat_room_reads" in query
                for query, _ in connection.cursor_instance.calls
            )
        )

    def test_non_member_cannot_mark_room_read(self):
        connection = FakeConnection(
            fetchone_rows=[verified_user(), accessible_room(group_access=False)]
        )

        with patch("app.routers.chat.get_connection", return_value=connection):
            with self.assertRaises(HTTPException) as context:
                mark_chat_room_read(
                    100,
                    ChatRoomReadRequest(last_read_message_id=123),
                    CURRENT_USER_ID,
                )

        self.assertEqual(context.exception.status_code, 403)
        self.assertFalse(
            any(
                "chat_room_reads" in query
                for query, _ in connection.cursor_instance.calls
            )
        )


if __name__ == "__main__":
    unittest.main()
