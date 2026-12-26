import math
import os
from dataclasses import dataclass
from datetime import datetime, time
from typing import Mapping
from zoneinfo import ZoneInfo


KOREA_TIMEZONE = ZoneInfo("Asia/Seoul")
EARTH_RADIUS_METERS = 6_371_000.0
VERIFICATION_START_TIME = time(0, 0)
VERIFICATION_END_TIME = time(3, 0)


class LocationVerificationConfigurationError(ValueError):
    """Raised when a required location policy is absent or invalid."""


class LocationCheckRejected(ValueError):
    def __init__(self, status_code: int, code: str, message: str):
        super().__init__(message)
        self.status_code = status_code
        self.code = code
        self.message = message


@dataclass(frozen=True)
class LocationVerificationPolicy:
    latitude: float
    longitude: float
    radius_meters: float
    max_accuracy_meters: float


def _required_value(environment: Mapping[str, str], name: str) -> str:
    value = environment.get(name, "").strip()
    if not value:
        raise LocationVerificationConfigurationError(
            f"Missing required location verification setting: {name}"
        )
    return value


def _parse_float(environment: Mapping[str, str], name: str) -> float:
    value = _required_value(environment, name)
    try:
        parsed = float(value)
    except ValueError as exc:
        raise LocationVerificationConfigurationError(
            f"Invalid location verification setting: {name}"
        ) from exc
    if not math.isfinite(parsed):
        raise LocationVerificationConfigurationError(
            f"Invalid location verification setting: {name}"
        )
    return parsed


def get_location_verification_policy(
    environment: Mapping[str, str] | None = None,
) -> LocationVerificationPolicy:
    values = os.environ if environment is None else environment
    policy = LocationVerificationPolicy(
        latitude=_parse_float(values, "DORM_LOCATION_LATITUDE"),
        longitude=_parse_float(values, "DORM_LOCATION_LONGITUDE"),
        radius_meters=_parse_float(values, "DORM_LOCATION_RADIUS_METERS"),
        max_accuracy_meters=_parse_float(
            values,
            "DORM_LOCATION_MAX_ACCURACY_METERS",
        ),
    )

    if not -90 <= policy.latitude <= 90:
        raise LocationVerificationConfigurationError(
            "DORM_LOCATION_LATITUDE must be between -90 and 90"
        )
    if not -180 <= policy.longitude <= 180:
        raise LocationVerificationConfigurationError(
            "DORM_LOCATION_LONGITUDE must be between -180 and 180"
        )
    if policy.radius_meters <= 0:
        raise LocationVerificationConfigurationError(
            "DORM_LOCATION_RADIUS_METERS must be greater than 0"
        )
    if policy.max_accuracy_meters < 0:
        raise LocationVerificationConfigurationError(
            "DORM_LOCATION_MAX_ACCURACY_METERS must not be negative"
        )
    return policy


def to_korea_time(value: datetime) -> datetime:
    if value.tzinfo is None:
        raise ValueError("Location verification timestamps must be timezone-aware")
    return value.astimezone(KOREA_TIMEZONE)


def is_verification_window_open(value: datetime) -> bool:
    local_time = to_korea_time(value).time()
    return VERIFICATION_START_TIME <= local_time < VERIFICATION_END_TIME


def haversine_distance_meters(
    latitude: float,
    longitude: float,
    target_latitude: float,
    target_longitude: float,
) -> float:
    latitude_delta = math.radians(target_latitude - latitude)
    longitude_delta = math.radians(target_longitude - longitude)
    latitude_a = math.radians(latitude)
    latitude_b = math.radians(target_latitude)

    haversine = (
        math.sin(latitude_delta / 2) ** 2
        + math.cos(latitude_a)
        * math.cos(latitude_b)
        * math.sin(longitude_delta / 2) ** 2
    )
    haversine = min(1.0, max(0.0, haversine))
    return 2 * EARTH_RADIUS_METERS * math.asin(math.sqrt(haversine))


def is_within_allowed_radius(
    latitude: float,
    longitude: float,
    policy: LocationVerificationPolicy,
) -> bool:
    distance = haversine_distance_meters(
        latitude,
        longitude,
        policy.latitude,
        policy.longitude,
    )
    return distance <= policy.radius_meters


def validate_location_check(
    *,
    latitude: float,
    longitude: float,
    accuracy_meters: float,
    policy: LocationVerificationPolicy,
    now: datetime,
) -> None:
    if not is_verification_window_open(now):
        raise LocationCheckRejected(
            409,
            "LOCATION_VERIFICATION_TIME_WINDOW_CLOSED",
            "Location verification is available only from 00:00 to 03:00 KST",
        )

    if accuracy_meters > policy.max_accuracy_meters:
        raise LocationCheckRejected(
            422,
            "GPS_ACCURACY_TOO_LOW",
            "GPS accuracy does not meet the verification policy",
        )

    if not is_within_allowed_radius(latitude, longitude, policy):
        raise LocationCheckRejected(
            422,
            "LOCATION_OUTSIDE_DORM_RADIUS",
            "Current location is outside the dormitory verification area",
        )
