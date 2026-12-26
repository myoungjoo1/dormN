import math
import unittest
from datetime import datetime, timezone
from unittest.mock import patch
from uuid import UUID

from fastapi import HTTPException
from pydantic import ValidationError

from app.routers.users import check_my_location
from app.schemas.users import LocationCheckRequest
from app.services.location_verification import (
    LocationCheckRejected,
    LocationVerificationConfigurationError,
    LocationVerificationPolicy,
    get_location_verification_policy,
    haversine_distance_meters,
    is_verification_window_open,
    is_within_allowed_radius,
    validate_location_check,
)


USER_ID = UUID("11111111-1111-1111-1111-111111111111")
UTC_MIDNIGHT_KST = datetime(2026, 11, 23, 15, 0, tzinfo=timezone.utc)
POLICY = LocationVerificationPolicy(
    latitude=37.5665,
    longitude=126.9780,
    radius_meters=100,
    max_accuracy_meters=30,
)


def user_row(*, room_number="717-1", dorm_verified=False):
    return {
        "id": USER_ID,
        "room_number": room_number,
        "dorm_verified": dorm_verified,
        "dorm_verified_at": (
            datetime(2026, 11, 24, tzinfo=timezone.utc) if dorm_verified else None
        ),
        "created_at": datetime(2026, 11, 15, tzinfo=timezone.utc),
    }


class FakeCursor:
    def __init__(self, rows):
        self.rows = list(rows)
        self.calls = []

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc_value, traceback):
        return False

    def execute(self, query, params):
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


class LocationPolicyTest(unittest.TestCase):
    def test_missing_policy_setting_fails_closed(self):
        with self.assertRaises(LocationVerificationConfigurationError):
            get_location_verification_policy({"DORM_LOCATION_LATITUDE": "37.5"})

    def test_policy_uses_only_location_radius_and_accuracy_settings(self):
        policy = get_location_verification_policy(
            {
                "DORM_LOCATION_LATITUDE": "37.5665",
                "DORM_LOCATION_LONGITUDE": "126.9780",
                "DORM_LOCATION_RADIUS_METERS": "100",
                "DORM_LOCATION_MAX_ACCURACY_METERS": "30",
            }
        )
        self.assertEqual(policy, POLICY)

    def test_same_coordinate_is_inside_and_radius_boundary_is_inclusive(self):
        self.assertEqual(
            haversine_distance_meters(
                POLICY.latitude,
                POLICY.longitude,
                POLICY.latitude,
                POLICY.longitude,
            ),
            0,
        )
        distance = haversine_distance_meters(
            POLICY.latitude,
            POLICY.longitude,
            POLICY.latitude + 0.001,
            POLICY.longitude,
        )
        boundary_policy = LocationVerificationPolicy(
            **{**POLICY.__dict__, "radius_meters": distance}
        )
        self.assertTrue(
            is_within_allowed_radius(
                POLICY.latitude + 0.001,
                POLICY.longitude,
                boundary_policy,
            )
        )
        self.assertFalse(
            is_within_allowed_radius(POLICY.latitude + 0.002, POLICY.longitude, POLICY)
        )

    def test_verification_window_uses_korea_time_start_inclusive_end_exclusive(self):
        before_start = datetime(2026, 11, 23, 14, 59, 59, tzinfo=timezone.utc)
        at_start = UTC_MIDNIGHT_KST
        at_end = datetime(2026, 11, 23, 18, 0, tzinfo=timezone.utc)
        self.assertFalse(is_verification_window_open(before_start))
        self.assertTrue(is_verification_window_open(at_start))
        self.assertFalse(is_verification_window_open(at_end))

    def test_one_valid_measurement_is_sufficient(self):
        validate_location_check(
            latitude=POLICY.latitude,
            longitude=POLICY.longitude,
            accuracy_meters=10,
            policy=POLICY,
            now=UTC_MIDNIGHT_KST,
        )

    def test_outside_radius_is_rejected(self):
        with self.assertRaises(LocationCheckRejected) as context:
            validate_location_check(
                latitude=POLICY.latitude + 0.01,
                longitude=POLICY.longitude,
                accuracy_meters=10,
                policy=POLICY,
                now=UTC_MIDNIGHT_KST,
            )
        self.assertEqual(context.exception.code, "LOCATION_OUTSIDE_DORM_RADIUS")

    def test_inaccurate_measurement_is_rejected(self):
        with self.assertRaises(LocationCheckRejected) as context:
            validate_location_check(
                latitude=POLICY.latitude,
                longitude=POLICY.longitude,
                accuracy_meters=31,
                policy=POLICY,
                now=UTC_MIDNIGHT_KST,
            )
        self.assertEqual(context.exception.code, "GPS_ACCURACY_TOO_LOW")

    def test_measurement_outside_time_window_is_rejected(self):
        with self.assertRaises(LocationCheckRejected) as context:
            validate_location_check(
                latitude=POLICY.latitude,
                longitude=POLICY.longitude,
                accuracy_meters=10,
                policy=POLICY,
                now=datetime(2026, 11, 23, 18, 0, tzinfo=timezone.utc),
            )
        self.assertEqual(
            context.exception.code,
            "LOCATION_VERIFICATION_TIME_WINDOW_CLOSED",
        )


class LocationRequestValidationTest(unittest.TestCase):
    def test_invalid_coordinates_and_accuracy_are_rejected(self):
        for values in (
            {"latitude": 91, "longitude": 126, "accuracy_meters": 10},
            {"latitude": 37, "longitude": -181, "accuracy_meters": 10},
            {"latitude": 37, "longitude": 126, "accuracy_meters": -1},
            {"latitude": math.nan, "longitude": 126, "accuracy_meters": 10},
        ):
            with self.assertRaises(ValidationError):
                LocationCheckRequest(**values)


class LocationApiTest(unittest.TestCase):
    def _request(self, *, accuracy_meters=10):
        return LocationCheckRequest(
            latitude=POLICY.latitude,
            longitude=POLICY.longitude,
            accuracy_meters=accuracy_meters,
        )

    def _patch_policy_and_time(self, now=UTC_MIDNIGHT_KST):
        return (
            patch(
                "app.routers.users.get_location_verification_policy",
                return_value=POLICY,
            ),
            patch("app.routers.users._utc_now", return_value=now),
        )

    def test_one_valid_request_immediately_updates_profile(self):
        connection = FakeConnection([user_row(), user_row(dorm_verified=True)])
        policy_patch, time_patch = self._patch_policy_and_time()
        with policy_patch, time_patch, patch(
            "app.routers.users.get_connection",
            return_value=connection,
        ):
            result = check_my_location(self._request(), USER_ID)

        self.assertTrue(result["data"].dorm_verified)
        queries = [query for query, _ in connection.cursor_instance.calls]
        self.assertEqual(len(queries), 2)
        self.assertIn("FOR UPDATE", queries[0])
        self.assertIn("SET dorm_verified = TRUE", queries[1])
        self.assertTrue(all("location_verifications" not in query for query in queries))
        self.assertTrue(
            all(params == (USER_ID,) for _, params in connection.cursor_instance.calls)
        )

    def test_accuracy_failure_does_not_touch_database(self):
        policy_patch, time_patch = self._patch_policy_and_time()
        with policy_patch, time_patch, patch(
            "app.routers.users.get_connection"
        ) as get_connection:
            with self.assertRaises(HTTPException) as context:
                check_my_location(self._request(accuracy_meters=31), USER_ID)

        self.assertEqual(context.exception.code, "GPS_ACCURACY_TOO_LOW")
        get_connection.assert_not_called()

    def test_outside_radius_does_not_touch_database(self):
        request = LocationCheckRequest(
            latitude=POLICY.latitude + 0.01,
            longitude=POLICY.longitude,
            accuracy_meters=10,
        )
        policy_patch, time_patch = self._patch_policy_and_time()
        with policy_patch, time_patch, patch(
            "app.routers.users.get_connection"
        ) as get_connection:
            with self.assertRaises(HTTPException) as context:
                check_my_location(request, USER_ID)

        self.assertEqual(context.exception.code, "LOCATION_OUTSIDE_DORM_RADIUS")
        get_connection.assert_not_called()

    def test_time_window_failure_does_not_touch_database(self):
        policy_patch, time_patch = self._patch_policy_and_time(
            datetime(2026, 11, 23, 18, 0, tzinfo=timezone.utc)
        )
        with policy_patch, time_patch, patch(
            "app.routers.users.get_connection"
        ) as get_connection:
            with self.assertRaises(HTTPException) as context:
                check_my_location(self._request(), USER_ID)

        self.assertEqual(
            context.exception.code,
            "LOCATION_VERIFICATION_TIME_WINDOW_CLOSED",
        )
        get_connection.assert_not_called()

    def test_missing_room_does_not_mark_user_verified(self):
        connection = FakeConnection(
            [user_row(room_number=None, dorm_verified=True)]
        )
        policy_patch, time_patch = self._patch_policy_and_time()
        with policy_patch, time_patch, patch(
            "app.routers.users.get_connection",
            return_value=connection,
        ):
            with self.assertRaises(HTTPException) as context:
                check_my_location(self._request(), USER_ID)

        self.assertEqual(context.exception.code, "ROOM_NUMBER_REQUIRED")
        self.assertEqual(len(connection.cursor_instance.calls), 1)


if __name__ == "__main__":
    unittest.main()
