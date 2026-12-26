import asyncio
import logging
from collections.abc import Mapping
from contextlib import asynccontextmanager, suppress

from fastapi import FastAPI
from fastapi.exceptions import RequestValidationError
from starlette.exceptions import HTTPException as StarletteHTTPException

from app.configuration import get_environment_mode, validate_startup_environment
from app.api import (
    ApiResponse,
    COMMON_ERROR_RESPONSES,
    http_exception_handler,
    unhandled_exception_handler,
    validation_exception_handler,
)
from app.database import test_connection
from app.routers.participations import router as participations_router
from app.routers.chat import router as chat_router
from app.routers.chat import connection_manager
from app.routers.post_images import router as post_images_router
from app.routers.posts import router as posts_router
from app.routers.pickups import router as pickups_router
from app.routers.products import router as products_router
from app.routers.settlements import router as settlements_router
from app.routers.users import router as users_router
from app.services.recruitment import process_expired_recruitment_once

logger = logging.getLogger(__name__)
RECRUITMENT_SCHEDULER_INTERVAL_SECONDS = 30


async def recruitment_scheduler():
    while True:
        try:
            chat_events = await asyncio.to_thread(
                process_expired_recruitment_once
            )
            for chat_event in chat_events:
                try:
                    await connection_manager.broadcast(
                        chat_event["room_id"],
                        {"data": chat_event["message"]},
                    )
                except Exception:
                    logger.exception("Recruitment chat broadcast failed")
        except Exception:
            logger.exception("Recruitment scheduler failed")

        await asyncio.sleep(RECRUITMENT_SCHEDULER_INTERVAL_SECONDS)


@asynccontextmanager
async def lifespan(app: FastAPI):
    validate_startup_environment()
    scheduler_task = asyncio.create_task(recruitment_scheduler())
    try:
        yield
    finally:
        scheduler_task.cancel()
        with suppress(asyncio.CancelledError):
            await scheduler_task


def hello():
    return {"data": {"message": "DormN"}}

def db_test():
    result = test_connection()

    return {
        "data": {
            "message": "Database connected",
            "result": result[0],
        }
    }


def create_app(environment: Mapping[str, str] | None = None) -> FastAPI:
    environment_mode = get_environment_mode(environment)
    production = environment_mode == "production"
    app = FastAPI(
        lifespan=lifespan,
        responses=COMMON_ERROR_RESPONSES,
        docs_url=None if production else "/docs",
        redoc_url=None if production else "/redoc",
        openapi_url=None if production else "/openapi.json",
    )
    app.add_exception_handler(StarletteHTTPException, http_exception_handler)
    app.add_exception_handler(RequestValidationError, validation_exception_handler)
    app.add_exception_handler(Exception, unhandled_exception_handler)
    app.include_router(posts_router)
    app.include_router(pickups_router)
    app.include_router(post_images_router)
    app.include_router(products_router)
    app.include_router(participations_router)
    app.include_router(chat_router)
    app.include_router(settlements_router)
    app.include_router(users_router)
    app.add_api_route(
        "/hello",
        hello,
        methods=["GET"],
        response_model=ApiResponse[dict[str, str]],
    )
    if not production:
        app.add_api_route(
            "/db-test",
            db_test,
            methods=["GET"],
            response_model=ApiResponse[dict[str, str | int]],
        )
    return app


app = create_app()
