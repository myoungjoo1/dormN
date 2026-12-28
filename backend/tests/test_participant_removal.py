import unittest
from datetime import datetime, timezone
from unittest.mock import patch
from uuid import UUID

from fastapi import BackgroundTasks, HTTPException

from app.routers.participations import remove_participant


HOST_ID = UUID("11111111-1111-1111-1111-111111111111")
PARTICIPANT_ID = UUID("22222222-2222-2222-2222-222222222222")
REMOVED_AT = datetime(2026, 12, 29, 2, 0, tzinfo=timezone.utc)


class FakeCursor:
    def __init__(self, rows):
        self.rows = list(rows)
        self.calls = []

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc_value, traceback):
        return False

    def execute(self, query, params=None):
        self.calls.append((query, params))

    def fetchone(self):
        return self.rows.pop(0) if self.rows else None


class FakeConnection:
    def __init__(self, rows):
        self.cursor_instance = FakeCursor(rows)

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc_value, traceback):
        return False

    def cursor(self, row_factory=None):
        return self.cursor_instance


def post_row(**changes):
    row = {
        "id": 10,
        "author_id": HOST_ID,
        "status": "RECRUITING",
        "deadline": datetime(2026, 12, 30, tzinfo=timezone.utc),
        "total_quantity": 12,
        "host_quantity": 2,
    }
    row.update(changes)
    return row


def active_participation(**changes):
    row = {
        "id": 55,
        "quantity": 3,
        "removed_at": None,
        "room_number": "718-2",
    }
    row.update(changes)
    return row


class ParticipantRemovalTest(unittest.TestCase):
    def call_remove(self, connection, background_tasks=None, user_id=HOST_ID):
        with patch(
            "app.routers.participations.get_connection",
            return_value=connection,
        ), patch(
            "app.routers.participations.create_group_system_message",
            return_value={
                "room_id": 100,
                "message": {
                    "id": 120,
                    "sender_id": None,
                    "message_type": "SYSTEM",
                    "body": "718-2님이 모집자와의 합의로 공동구매 참여에서 제외되었습니다.",
                },
            },
        ) as create_message:
            result = remove_participant(
                10,
                PARTICIPANT_ID,
                user_id,
                background_tasks=background_tasks,
            )
        return result["data"], create_message

    def test_host_removal_returns_quantity_and_preserves_history(self):
        connection = FakeConnection(
            [
                post_row(),
                {"deadline_expired": False},
                active_participation(),
                {"removed_at": REMOVED_AT},
                {"joined_quantity": 2},
            ]
        )
        background_tasks = BackgroundTasks()

        result, create_message = self.call_remove(connection, background_tasks)

        self.assertEqual(result.participation_id, 55)
        self.assertEqual(result.quantity_returned, 3)
        self.assertEqual(result.remaining_quantity, 8)
        self.assertEqual(result.removed_at, REMOVED_AT)
        create_message.assert_called_once()
        self.assertEqual(create_message.call_args.args[1:], (10, "PARTICIPANT_REMOVED"))
        self.assertIn("718-2", create_message.call_args.kwargs["body_override"])
        self.assertEqual(len(background_tasks.tasks), 1)

        queries = [query for query, _ in connection.cursor_instance.calls]
        self.assertIn("FOR UPDATE", queries[0])
        removal_update = next(query for query in queries if "SET removed_at" in query)
        self.assertIn("removed_by = %s", removal_update)
        self.assertIn("removed_chat_message_id = %s", removal_update)
        self.assertIn("post.deadline > clock_timestamp()", removal_update)
        quantity_query = next(query for query in queries if "SUM(quantity)" in query)
        self.assertIn("removed_at IS NULL", quantity_query)

    def test_non_host_cannot_remove_participant(self):
        connection = FakeConnection([post_row()])

        with self.assertRaises(HTTPException) as context:
            self.call_remove(connection, user_id=PARTICIPANT_ID)

        self.assertEqual(context.exception.code, "POST_AUTHOR_REQUIRED")
        self.assertEqual(len(connection.cursor_instance.calls), 1)

    def test_closed_or_expired_post_cannot_remove_participant(self):
        cases = [
            ([post_row(status="CLOSED")], "POST_NOT_RECRUITING"),
            (
                [post_row(), {"deadline_expired": True}],
                "RECRUITMENT_DEADLINE_PASSED",
            ),
        ]
        for rows, expected_code in cases:
            with self.subTest(expected_code=expected_code):
                connection = FakeConnection(rows)
                with self.assertRaises(HTTPException) as context:
                    self.call_remove(connection)
                self.assertEqual(context.exception.code, expected_code)

    def test_previously_removed_participant_is_idempotently_rejected(self):
        connection = FakeConnection(
            [
                post_row(),
                {"deadline_expired": False},
                active_participation(removed_at=REMOVED_AT),
            ]
        )

        with self.assertRaises(HTTPException) as context:
            self.call_remove(connection)

        self.assertEqual(context.exception.code, "PARTICIPATION_ALREADY_REMOVED")
        self.assertFalse(
            any("UPDATE public.participations" in query for query, _ in connection.cursor_instance.calls)
        )

    def test_route_is_host_only_delete_and_not_self_leave(self):
        from app.main import app

        operations = app.openapi()["paths"]["/posts/{post_id}/participants/{user_id}"]
        self.assertEqual(set(operations), {"delete"})
        self.assertNotIn("/posts/{post_id}/leave", app.openapi()["paths"])


if __name__ == "__main__":
    unittest.main()
