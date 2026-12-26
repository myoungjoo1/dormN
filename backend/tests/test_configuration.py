import asyncio
import unittest
from unittest.mock import patch

from fastapi import FastAPI

from app.configuration import (
    EnvironmentConfigurationError,
    validate_startup_environment,
)
from app.main import lifespan


def valid_production_environment():
    return {
        "DORMN_ENVIRONMENT": "production",
        "DATABASE_URL": "postgresql://db-user:db-password@db.example.test:5432/postgres",
        "SUPABASE_URL": "https://project.example.test",
        "SUPABASE_ANON_KEY": "publishable-test-key",
        "SUPABASE_SECRET_KEY": "server-test-secret",
        "DORM_LOCATION_LATITUDE": "37.5",
        "DORM_LOCATION_LONGITUDE": "127.0",
        "DORM_LOCATION_RADIUS_METERS": "100",
        "DORM_LOCATION_MAX_ACCURACY_METERS": "30",
        "DORMN_POST_IMAGE_UPLOAD_TTL_HOURS": "24",
        "RUN_SUPABASE_INTEGRATION": "0",
    }


async def _enter_lifespan():
    async with lifespan(FastAPI()):
        pass


class StartupEnvironmentTest(unittest.TestCase):
    def test_unset_mode_defaults_to_development(self):
        self.assertEqual(validate_startup_environment({}), "development")

    def test_test_mode_does_not_require_production_settings(self):
        self.assertEqual(
            validate_startup_environment({"DORMN_ENVIRONMENT": "test"}),
            "test",
        )

    def test_unknown_mode_fails_without_echoing_value(self):
        environment = {"DORMN_ENVIRONMENT": "private-mode-value"}

        with self.assertRaises(EnvironmentConfigurationError) as context:
            validate_startup_environment(environment)

        self.assertIn("DORMN_ENVIRONMENT: unsupported_mode", str(context.exception))
        self.assertNotIn("private-mode-value", str(context.exception))

    def test_missing_production_settings_report_variable_names(self):
        environment = {"DORMN_ENVIRONMENT": "production"}

        with self.assertRaises(EnvironmentConfigurationError) as context:
            validate_startup_environment(environment)

        message = str(context.exception)
        for variable in (
            "DATABASE_URL",
            "SUPABASE_URL",
            "SUPABASE_PUBLISHABLE_KEY",
            "SUPABASE_SECRET_KEY",
            "DORM_LOCATION_LATITUDE",
            "DORM_LOCATION_LONGITUDE",
            "DORM_LOCATION_RADIUS_METERS",
            "DORM_LOCATION_MAX_ACCURACY_METERS",
        ):
            self.assertIn(f"{variable}: missing", message)

    def test_invalid_urls_report_only_variable_and_error_type(self):
        environment = valid_production_environment()
        environment["DATABASE_URL"] = "mysql://private-user:private-password@host/db"
        environment["SUPABASE_URL"] = "http://private-project.example.test"

        with self.assertRaises(EnvironmentConfigurationError) as context:
            validate_startup_environment(environment)

        message = str(context.exception)
        self.assertIn("DATABASE_URL: invalid_format", message)
        self.assertIn("SUPABASE_URL: invalid_format", message)
        self.assertNotIn("private-password", message)
        self.assertNotIn("private-project.example.test", message)

    def test_invalid_location_policy_is_rejected(self):
        environment = valid_production_environment()
        environment["DORM_LOCATION_LATITUDE"] = "91"

        with self.assertRaises(EnvironmentConfigurationError) as context:
            validate_startup_environment(environment)

        self.assertIn("DORM_LOCATION_LATITUDE: invalid", str(context.exception))
        self.assertNotIn("91", str(context.exception))

    def test_invalid_image_ttl_is_rejected(self):
        environment = valid_production_environment()
        environment["DORMN_POST_IMAGE_UPLOAD_TTL_HOURS"] = "not-an-integer"

        with self.assertRaises(EnvironmentConfigurationError) as context:
            validate_startup_environment(environment)

        self.assertIn(
            "DORMN_POST_IMAGE_UPLOAD_TTL_HOURS: invalid",
            str(context.exception),
        )
        self.assertNotIn("not-an-integer", str(context.exception))

    def test_valid_production_settings_accept_anon_key_alias_without_db_access(self):
        environment = valid_production_environment()

        with patch("app.database.get_connection") as get_connection:
            self.assertEqual(validate_startup_environment(environment), "production")

        get_connection.assert_not_called()

    def test_production_rejects_enabled_integration_tests_and_test_ids(self):
        environment = valid_production_environment()
        environment["RUN_SUPABASE_INTEGRATION"] = "1"
        environment["DORMN_HOST_USER_ID"] = "test-host-id"
        environment["DORMN_PARTICIPANT_USER_ID"] = "test-participant-id"
        environment["DORMN_TEST_PARTICIPANT_USER_IDS"] = "test-user-id"

        with self.assertRaises(EnvironmentConfigurationError) as context:
            validate_startup_environment(environment)

        message = str(context.exception)
        self.assertIn("RUN_SUPABASE_INTEGRATION: test_setting_enabled", message)
        self.assertIn("DORMN_HOST_USER_ID: test_setting_present", message)
        self.assertIn("DORMN_PARTICIPANT_USER_ID: test_setting_present", message)
        self.assertIn("DORMN_TEST_PARTICIPANT_USER_IDS: test_setting_present", message)
        self.assertNotIn("test-host-id", message)

    def test_lifespan_stops_before_scheduler_on_configuration_error(self):
        configuration_error = EnvironmentConfigurationError(
            "Production environment configuration invalid: DATABASE_URL: missing"
        )

        with patch(
            "app.main.validate_startup_environment",
            side_effect=configuration_error,
        ):
            with patch("app.main.asyncio.create_task") as create_task:
                with self.assertRaises(EnvironmentConfigurationError):
                    asyncio.run(_enter_lifespan())

        create_task.assert_not_called()


if __name__ == "__main__":
    unittest.main()
