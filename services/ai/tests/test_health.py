"""Tests for the UHMS v2 AI service skeleton."""

import sys

from fastapi.testclient import TestClient

from app.main import app

client = TestClient(app)


def test_health_returns_ok() -> None:
    response = client.get("/health")
    assert response.status_code == 200
    assert response.json() == {"status": "ok"}
    assert response.headers.get("x-request-id")


def test_unknown_route_returns_error_envelope() -> None:
    response = client.get("/does-not-exist")
    assert response.status_code == 404
    body = response.json()
    assert "error" in body
    assert body["error"]["code"] == "NOT_FOUND"
    assert body["error"]["request_id"]


def test_traceparent_propagated_as_request_id() -> None:
    trace_id = "0af7651916cd43dd8448eb211c80319c"
    response = client.get(
        "/health",
        headers={"traceparent": f"00-{trace_id}-b7ad6b7169203331-01"},
    )
    assert response.status_code == 200
    assert response.headers.get("x-request-id") == trace_id


def test_no_database_driver_imported() -> None:
    forbidden = {"psycopg", "psycopg2", "asyncpg", "sqlalchemy", "prisma", "pymongo"}
    loaded = set(sys.modules) & forbidden
    assert not loaded
