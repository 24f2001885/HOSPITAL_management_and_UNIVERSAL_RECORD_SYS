"""UHMS v2 AI service skeleton (P0).

Exposes only ``GET /health`` in P0 with structured JSON logging (TDR §12).
Holds no database credentials and must never import a database driver.
"""

from __future__ import annotations

import logging
import os
import sys
import uuid
from collections.abc import Awaitable, Callable
from contextvars import ContextVar

import structlog
from fastapi import FastAPI, Request, Response
from fastapi.responses import JSONResponse
from starlette.exceptions import HTTPException as StarletteHTTPException

SERVICE_NAME = "ai"
_trace_id_var: ContextVar[str] = ContextVar("trace_id", default="")


def _inject_service_fields(
    logger: structlog.types.WrappedLogger,
    method_name: str,
    event_dict: structlog.types.EventDict,
) -> structlog.types.EventDict:
    event_dict.setdefault("service", SERVICE_NAME)
    event_dict.setdefault("trace_id", _trace_id_var.get() or "")
    event_dict.setdefault("tenant_id", None)
    event_dict.setdefault("actor_id", None)
    event_dict.setdefault("action", event_dict.get("event", ""))
    event_dict.setdefault("message", event_dict.get("event", ""))
    event_dict.setdefault("metadata", {})
    return event_dict


def configure_logging() -> None:
    log_level_name = os.getenv("LOG_LEVEL", "INFO").upper()
    log_level = getattr(logging, log_level_name, logging.INFO)

    logging.basicConfig(format="%(message)s", stream=sys.stdout, level=log_level)
    structlog.configure(
        processors=[
            structlog.stdlib.add_log_level,
            structlog.processors.TimeStamper(fmt="iso", utc=True, key="timestamp"),
            _inject_service_fields,
            structlog.processors.JSONRenderer(),
        ],
        logger_factory=structlog.stdlib.LoggerFactory(),
        wrapper_class=structlog.stdlib.BoundLogger,
        cache_logger_on_first_use=True,
    )


def _extract_trace_id(request: Request) -> str:
    traceparent = request.headers.get("traceparent", "")
    parts = traceparent.split("-")
    if len(parts) == 4 and len(parts[1]) == 32:
        return parts[1]
    return request.headers.get("x-request-id") or uuid.uuid4().hex


configure_logging()
logger = structlog.get_logger(SERVICE_NAME)

app = FastAPI(title="UHMS AI Service", version="0.1.0", docs_url=None, redoc_url=None)


@app.middleware("http")
async def request_context_middleware(
    request: Request,
    call_next: Callable[[Request], Awaitable[Response]],
) -> Response:
    trace_id = _extract_trace_id(request)
    token = _trace_id_var.set(trace_id)
    try:
        response = await call_next(request)
        response.headers["x-request-id"] = trace_id
        return response
    finally:
        _trace_id_var.reset(token)


@app.exception_handler(StarletteHTTPException)
async def http_exception_handler(request: Request, exc: StarletteHTTPException) -> JSONResponse:
    code = "NOT_FOUND" if exc.status_code == 404 else "REQUEST_ERROR"
    request_id = _trace_id_var.get() or _extract_trace_id(request)
    message = str(exc.detail) if exc.detail else "Request failed."
    return JSONResponse(
        status_code=exc.status_code,
        content={"error": {"code": code, "message": message, "request_id": request_id}},
    )


@app.get("/health")
async def health() -> dict[str, str]:
    logger.info("health_check", action="health_check", message="AI service healthy")
    return {"status": "ok"}
