import asyncio
import unittest
from unittest.mock import patch

from app.main import create_app


async def _request_status(application, path: str) -> int:
    messages = []
    request_delivered = False

    async def receive():
        nonlocal request_delivered
        if not request_delivered:
            request_delivered = True
            return {"type": "http.request", "body": b"", "more_body": False}
        return {"type": "http.disconnect"}

    async def send(message):
        messages.append(message)

    await application(
        {
            "type": "http",
            "asgi": {"version": "3.0", "spec_version": "2.3"},
            "http_version": "1.1",
            "method": "GET",
            "scheme": "http",
            "path": path,
            "raw_path": path.encode("ascii"),
            "query_string": b"",
            "root_path": "",
            "headers": [(b"host", b"testserver")],
            "client": ("127.0.0.1", 12345),
            "server": ("testserver", 80),
        },
        receive,
        send,
    )
    return next(
        message["status"]
        for message in messages
        if message["type"] == "http.response.start"
    )


class EnvironmentRouteAccessTest(unittest.TestCase):
    def test_development_keeps_docs_and_openapi_available(self):
        app = create_app({"DORMN_ENVIRONMENT": "development"})

        for path in ("/docs", "/redoc", "/openapi.json"):
            with self.subTest(path=path):
                self.assertEqual(asyncio.run(_request_status(app, path)), 200)

    def test_development_keeps_db_test_available_without_database_access(self):
        app = create_app({"DORMN_ENVIRONMENT": "development"})

        with patch("app.main.test_connection", return_value=(1,)) as test_connection:
            status_code = asyncio.run(_request_status(app, "/db-test"))

        self.assertEqual(status_code, 200)
        test_connection.assert_called_once_with()

    def test_production_returns_404_for_diagnostic_and_documentation_routes(self):
        app = create_app({"DORMN_ENVIRONMENT": "production"})

        with patch("app.main.test_connection") as test_connection:
            for path in ("/db-test", "/docs", "/redoc", "/openapi.json"):
                with self.subTest(path=path):
                    self.assertEqual(asyncio.run(_request_status(app, path)), 404)

        test_connection.assert_not_called()

    def test_hello_remains_available_in_both_modes(self):
        for environment_mode in ("development", "production"):
            with self.subTest(environment_mode=environment_mode):
                app = create_app({"DORMN_ENVIRONMENT": environment_mode})
                self.assertEqual(asyncio.run(_request_status(app, "/hello")), 200)


if __name__ == "__main__":
    unittest.main()
