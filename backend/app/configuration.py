import os
from collections.abc import Mapping
from urllib.parse import urlsplit

from app.services.location_verification import (
    LocationVerificationConfigurationError,
    get_location_verification_policy,
)
from app.services.post_image_storage import (
    StorageConfigurationError,
    validate_storage_configuration,
)


ENVIRONMENT_VARIABLE = "DORMN_ENVIRONMENT"
DEFAULT_ENVIRONMENT = "development"
SUPPORTED_ENVIRONMENTS = {"development", "test", "production"}
LOCATION_VARIABLES = (
    "DORM_LOCATION_LATITUDE",
    "DORM_LOCATION_LONGITUDE",
    "DORM_LOCATION_RADIUS_METERS",
    "DORM_LOCATION_MAX_ACCURACY_METERS",
)
TEST_ONLY_VARIABLES = (
    "DORMN_HOST_USER_ID",
    "DORMN_PARTICIPANT_USER_ID",
    "DORMN_TEST_PARTICIPANT_USER_IDS",
)


class EnvironmentConfigurationError(RuntimeError):
    """Raised when the selected runtime mode has invalid configuration."""


def get_environment_mode(
    environment: Mapping[str, str] | None = None,
) -> str:
    values = os.environ if environment is None else environment
    raw_environment = values.get(ENVIRONMENT_VARIABLE, DEFAULT_ENVIRONMENT)
    selected_environment = raw_environment.strip().lower()

    if selected_environment not in SUPPORTED_ENVIRONMENTS:
        raise EnvironmentConfigurationError(
            f"{ENVIRONMENT_VARIABLE}: unsupported_mode"
        )
    return selected_environment


def _is_database_url(value: str) -> bool:
    try:
        parsed = urlsplit(value)
        parsed.port
    except ValueError:
        return False

    return (
        parsed.scheme.lower() in {"postgres", "postgresql"}
        and bool(parsed.hostname)
        and bool(parsed.path.strip("/"))
        and not parsed.fragment
    )


def _is_supabase_url(value: str) -> bool:
    try:
        parsed = urlsplit(value)
        parsed.port
    except ValueError:
        return False

    return (
        parsed.scheme.lower() == "https"
        and bool(parsed.hostname)
        and parsed.username is None
        and parsed.password is None
        and not parsed.query
        and not parsed.fragment
        and parsed.path in {"", "/"}
    )


def _location_error_variable(message: str) -> str:
    for variable in LOCATION_VARIABLES:
        if variable in message:
            return variable
    return "DORM_LOCATION_POLICY"


def validate_startup_environment(
    environment: Mapping[str, str] | None = None,
) -> str:
    values = os.environ if environment is None else environment
    selected_environment = get_environment_mode(values)
    if selected_environment != "production":
        return selected_environment

    errors: list[str] = []

    database_url = values.get("DATABASE_URL", "").strip()
    if not database_url:
        errors.append("DATABASE_URL: missing")
    elif not _is_database_url(database_url):
        errors.append("DATABASE_URL: invalid_format")

    supabase_url = values.get("SUPABASE_URL", "").strip()
    if not supabase_url:
        errors.append("SUPABASE_URL: missing")
    elif not _is_supabase_url(supabase_url):
        errors.append("SUPABASE_URL: invalid_format")

    publishable_key = values.get("SUPABASE_PUBLISHABLE_KEY", "").strip()
    anon_key = values.get("SUPABASE_ANON_KEY", "").strip()
    if not publishable_key and not anon_key:
        errors.append("SUPABASE_PUBLISHABLE_KEY: missing")

    secret_key = values.get("SUPABASE_SECRET_KEY", "").strip()
    if not secret_key:
        errors.append("SUPABASE_SECRET_KEY: missing")

    missing_location = [
        variable for variable in LOCATION_VARIABLES if not values.get(variable, "").strip()
    ]
    errors.extend(f"{variable}: missing" for variable in missing_location)
    if not missing_location:
        try:
            get_location_verification_policy(values)
        except LocationVerificationConfigurationError as exc:
            errors.append(f"{_location_error_variable(str(exc))}: invalid")

    bucket = values.get("SUPABASE_STORAGE_BUCKET")
    if bucket is not None and not bucket.strip():
        errors.append("SUPABASE_STORAGE_BUCKET: empty")
    elif supabase_url and secret_key:
        try:
            validate_storage_configuration(values)
        except StorageConfigurationError:
            errors.append("DORMN_POST_IMAGE_UPLOAD_TTL_HOURS: invalid")

    run_integrations = values.get("RUN_SUPABASE_INTEGRATION", "0").strip()
    if run_integrations not in {"0", "1"}:
        errors.append("RUN_SUPABASE_INTEGRATION: invalid_value")
    elif run_integrations == "1":
        errors.append("RUN_SUPABASE_INTEGRATION: test_setting_enabled")

    for variable in TEST_ONLY_VARIABLES:
        if values.get(variable, "").strip():
            errors.append(f"{variable}: test_setting_present")

    if errors:
        raise EnvironmentConfigurationError(
            "Production environment configuration invalid: " + ", ".join(errors)
        )

    return selected_environment
