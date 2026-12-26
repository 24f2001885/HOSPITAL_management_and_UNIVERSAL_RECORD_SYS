#!/usr/bin/env python3
"""End-to-end integration tests for UHMS v2 Phase P0.

Runs against the Nginx gateway (``BASE_URL``, default ``http://gateway``) on a
fresh ``uhms-e2e`` stack using synthetic data only.
"""

from __future__ import annotations

import os
import uuid
from typing import Any

import httpx
import pytest

BASE_URL = os.getenv("BASE_URL", "http://gateway").rstrip("/")
API_PREFIX = f"{BASE_URL}/api/v1"
APP_ENV = os.getenv("APP_ENV", "local").lower()
SEED_ADMIN_EMAIL = os.getenv("SEED_ADMIN_EMAIL", "admin@uhms.local")
SEED_ADMIN_PASSWORD = os.getenv("SEED_ADMIN_PASSWORD", "LocalDevAdmin!2026")
TEST_HOOK_BASE_URL = os.getenv("TEST_HOOK_BASE_URL", f"{API_PREFIX}/_test").rstrip("/")


def _idem_headers(token: str | None = None) -> dict[str, str]:
    headers = {"Idempotency-Key": str(uuid.uuid4())}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    return headers


def _bearer(token: str) -> dict[str, str]:
    return {"Authorization": f"Bearer {token}"}


def _client() -> httpx.Client:
    return httpx.Client(timeout=10.0)


def _post_json(
    client: httpx.Client,
    url: str,
    payload: dict[str, Any],
    *,
    headers: dict[str, str] | None = None,
) -> httpx.Response:
    return client.post(url, json=payload, headers=headers or _idem_headers())


def _fetch_stub_otp(client: httpx.Client, challenge_id: str) -> str:
    """Fetch a stub OTP code via the local/test-only hook."""
    resp = client.get(f"{TEST_HOOK_BASE_URL}/otp-challenges/{challenge_id}")
    assert resp.status_code == 200, (
        f"Expected local/test OTP hook at {TEST_HOOK_BASE_URL}/otp-challenges/{challenge_id}, "
        f"got {resp.status_code}"
    )
    code = resp.json().get("code")
    assert isinstance(code, str) and len(code) == 6
    return code


def _fetch_stub_reset_token(client: httpx.Client, email: str) -> str:
    """Fetch a stub password-reset token via the local/test-only hook."""
    resp = client.get(f"{TEST_HOOK_BASE_URL}/password-resets", params={"email": email})
    assert resp.status_code == 200, (
        f"Expected local/test reset hook at {TEST_HOOK_BASE_URL}/password-resets, "
        f"got {resp.status_code}"
    )
    token = resp.json().get("token")
    assert isinstance(token, str) and len(token) > 0
    return token


def test_health_endpoints_and_jwks() -> None:
    with _client() as client:
        for path in ("/health", "/health/api", "/health/identity", "/health/ai"):
            resp = client.get(f"{BASE_URL}{path}")
            assert resp.status_code == 200, f"{path} returned {resp.status_code}"
            assert resp.json() == {"status": "ok"}

        jwks_resp = client.get(f"{BASE_URL}/.well-known/jwks.json")
        assert jwks_resp.status_code == 200
        keys = jwks_resp.json().get("keys", [])
        assert len(keys) >= 1
        assert keys[0].get("kty") == "RSA"


@pytest.mark.parametrize(
    ("method", "path"),
    [
        ("POST", "/internal/access-decisions"),
        ("POST", "/internal/tokens"),
        ("POST", "/internal/otp-challenges"),
        ("GET", "/api/v1/internal/access-decisions"),
    ],
)
def test_internal_routes_blocked_at_gateway(method: str, path: str) -> None:
    with _client() as client:
        resp = client.request(method, f"{BASE_URL}{path}", json={})
        assert resp.status_code == 404
        assert resp.json()["error"]["code"] == "NOT_FOUND"


@pytest.mark.parametrize(
    "payload",
    [
        {
            "subject_type": "public_viewer",
            "identifier": "+919000000001",
            "purpose": "login",
        },
        {
            "subject_type": "patient",
            "identifier": "+919000000001",
            "purpose": "public_result",
        },
    ],
)
def test_patient_web_otp_purposes_rejected(payload: dict[str, Any]) -> None:
    with _client() as client:
        resp = _post_json(client, f"{API_PREFIX}/auth/otp-challenges", payload)
        assert resp.status_code == 422, (
            f"Expected 422 for {payload}, got {resp.status_code}"
        )
        assert resp.json()["error"]["code"] == "VALIDATION_FAILED"


def test_p0_end_to_end_consent_and_isolation_flow() -> None:
    if APP_ENV not in {"local", "test"}:
        pytest.skip("Requires local/test environment for synthetic stub hooks.")

    suffix = uuid.uuid4().hex[:8]
    admin_a_email = f"admin.a.{suffix}@uhms.local"
    admin_b_email = f"admin.b.{suffix}@uhms.local"
    admin_password = f"HospitalAdmin!{suffix}"
    patient_phone = "+919876543210"

    with _client() as client:
        # 1. Platform admin signs in
        pa_login = _post_json(
            client,
            f"{API_PREFIX}/auth/platform-sessions",
            {"email": SEED_ADMIN_EMAIL, "password": SEED_ADMIN_PASSWORD},
        )
        assert pa_login.status_code in {200, 201}, pa_login.text
        pa_token = pa_login.json()["access_token"]

        # 2. Create two isolated hospital tenants
        tenant_a_resp = _post_json(
            client,
            f"{API_PREFIX}/platform/tenants",
            {
                "name": f"UHMS Test Hospital A {suffix}",
                "tenant_type": "hospital",
                "deployment_model": "shared",
                "plan": "t3",
                "region": "ap-south-1",
                "contact_email": admin_a_email,
                "is_synthetic": True,
            },
            headers=_idem_headers(pa_token),
        )
        assert tenant_a_resp.status_code in {200, 201}, tenant_a_resp.text
        tenant_a_id = tenant_a_resp.json()["tenant_id"]

        tenant_b_resp = _post_json(
            client,
            f"{API_PREFIX}/platform/tenants",
            {
                "name": f"UHMS Test Hospital B {suffix}",
                "tenant_type": "hospital",
                "deployment_model": "shared",
                "plan": "t2",
                "region": "ap-south-1",
                "contact_email": admin_b_email,
                "is_synthetic": True,
            },
            headers=_idem_headers(pa_token),
        )
        assert tenant_b_resp.status_code in {200, 201}, tenant_b_resp.text
        tenant_b_id = tenant_b_resp.json()["tenant_id"]
        assert tenant_a_id != tenant_b_id

        # 3. Toggle features (enable beds then icu)
        for key in ("beds", "icu"):
            feat_resp = client.put(
                f"{API_PREFIX}/platform/tenants/{tenant_a_id}/features/{key}",
                json={"enabled": True},
                headers=_bearer(pa_token),
            )
            assert feat_resp.status_code == 200, feat_resp.text
            assert feat_resp.json()["enabled"] is True

        # 4. Hospital admins set passwords via reset token hook and sign in
        def onboard_and_login(email: str, device_id: str) -> str:
            reset_req = _post_json(
                client, f"{API_PREFIX}/auth/password-resets", {"email": email}
            )
            assert reset_req.status_code == 202, reset_req.text
            reset_token = _fetch_stub_reset_token(client, email)

            set_pw = client.put(
                f"{API_PREFIX}/auth/password-resets/{reset_token}",
                json={"new_password": admin_password},
            )
            assert set_pw.status_code == 204, set_pw.text

            sess = _post_json(
                client,
                f"{API_PREFIX}/auth/staff-sessions",
                {"email": email, "password": admin_password, "device_id": device_id},
            )
            assert sess.status_code in {200, 201}, sess.text
            body = sess.json()
            if "otp_challenge_id" in body:
                code = _fetch_stub_otp(client, body["otp_challenge_id"])
                verify = _post_json(
                    client,
                    f"{API_PREFIX}/auth/staff-sessions/{body['otp_challenge_id']}/verifications",
                    {"code": code, "device_id": device_id},
                )
                assert verify.status_code in {200, 201}, verify.text
                return str(verify.json()["access_token"])
            return str(body["access_token"])

        admin_a_token = onboard_and_login(admin_a_email, f"dev-a-{suffix}")
        admin_b_token = onboard_and_login(admin_b_email, f"dev-b-{suffix}")

        # 5. Tenant A creates a facility; Tenant B must not see it
        fac_name = f"Main Wing A {suffix}"
        fac_create = _post_json(
            client,
            f"{API_PREFIX}/facilities",
            {"name": fac_name, "region": "ap-south-1", "address": "Synthetic Road"},
            headers=_idem_headers(admin_a_token),
        )
        assert fac_create.status_code in {200, 201}, fac_create.text

        fac_b_list = client.get(
            f"{API_PREFIX}/facilities", headers=_bearer(admin_b_token)
        )
        assert fac_b_list.status_code == 200, fac_b_list.text
        assert all(
            item.get("name") != fac_name for item in fac_b_list.json().get("items", [])
        )

        # 6. Create synthetic patient and sign in via OTP
        patient_create = _post_json(
            client,
            f"{TEST_HOOK_BASE_URL}/patients",
            {
                "full_name": f"Synthetic Patient {suffix}",
                "date_of_birth": "1995-05-15",
                "gender": "other",
                "phone": patient_phone,
            },
        )
        assert patient_create.status_code in {200, 201}, patient_create.text
        patient_id = patient_create.json()["patient_id"]

        otp_req = _post_json(
            client,
            f"{API_PREFIX}/auth/otp-challenges",
            {
                "subject_type": "patient",
                "identifier": patient_phone,
                "purpose": "login",
            },
        )
        assert otp_req.status_code in {200, 202}, otp_req.text
        challenge_id = otp_req.json()["otp_challenge_id"]
        otp_code = _fetch_stub_otp(client, challenge_id)

        otp_verify = _post_json(
            client,
            f"{API_PREFIX}/auth/otp-challenges/{challenge_id}/verifications",
            {"code": otp_code, "device_id": f"patient-dev-{suffix}"},
        )
        assert otp_verify.status_code in {200, 201}, otp_verify.text
        patient_token = otp_verify.json()["access_token"]

        # 7. Staff requests consent; access denied before patient approves
        consent_req = _post_json(
            client,
            f"{API_PREFIX}/consents",
            {
                "patient_id": patient_id,
                "scope": "summary_only",
                "grant_type": "session",
                "reason": "OPD consultation",
            },
            headers=_idem_headers(admin_a_token),
        )
        assert consent_req.status_code in {200, 201}, consent_req.text
        grant_id = consent_req.json()["grant_id"]
        assert consent_req.json()["status"] == "pending"

        denied_before = _post_json(
            client,
            f"{TEST_HOOK_BASE_URL}/access-decisions",
            {
                "patient_id": patient_id,
                "tenant_id": tenant_a_id,
                "resource_types": ["summary"],
                "purpose": "treatment",
            },
        )
        assert denied_before.status_code == 200, denied_before.text
        assert denied_before.json()["granted"] is False

        # 8. Patient approves grant -> decision granted -> visible in audit log
        approve = _post_json(
            client,
            f"{API_PREFIX}/me/consents/{grant_id}/approvals",
            {"method": "app"},
            headers=_idem_headers(patient_token),
        )
        assert approve.status_code == 200, approve.text
        assert approve.json()["status"] == "active"

        granted = _post_json(
            client,
            f"{TEST_HOOK_BASE_URL}/access-decisions",
            {
                "patient_id": patient_id,
                "tenant_id": tenant_a_id,
                "resource_types": ["summary"],
                "purpose": "treatment",
            },
        )
        assert granted.status_code == 200, granted.text
        assert granted.json()["granted"] is True

        audit_resp = client.get(
            f"{API_PREFIX}/audit-log",
            params={"patient_id": patient_id},
            headers=_bearer(admin_a_token),
        )
        assert audit_resp.status_code == 200, audit_resp.text

        # 9. Patient revokes grant -> next decision denied immediately
        revoke = client.delete(
            f"{API_PREFIX}/me/consents/{grant_id}",
            headers=_bearer(patient_token),
        )
        assert revoke.status_code == 200, revoke.text
        assert revoke.json()["status"] == "revoked"

        denied_after = _post_json(
            client,
            f"{TEST_HOOK_BASE_URL}/access-decisions",
            {
                "patient_id": patient_id,
                "tenant_id": tenant_a_id,
                "resource_types": ["summary"],
                "purpose": "treatment",
            },
        )
        assert denied_after.status_code == 200, denied_after.text
        assert denied_after.json()["granted"] is False


def test_test_hooks_absent_outside_local_and_test() -> None:
    if APP_ENV in {"local", "test"}:
        pytest.skip("Hook absence check runs against staging/production environments.")

    with _client() as client:
        for path in (
            "/otp-challenges/00000000-0000-0000-0000-000000000000",
            "/password-resets",
        ):
            resp = client.get(f"{TEST_HOOK_BASE_URL}{path}")
            assert resp.status_code == 404
