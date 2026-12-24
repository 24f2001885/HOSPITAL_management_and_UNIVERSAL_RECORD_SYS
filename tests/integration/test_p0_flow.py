"""
FILE: tests/integration/test_p0_flow.py
PROMPT FOR LLM IMPLEMENTATION:
(Implement this file, then DELETE this whole prompt block.)
Shared contract: docs/contracts/p0-api.md

pytest + httpx against BASE_URL (the gateway). One end-to-end story with synthetic data:
platform admin signs in -> creates two tenants -> toggles features -> hospital admins set passwords ->
staff sign in -> tenant B cannot see tenant A's data -> patient created, OTP sign-in ->
staff requests consent -> access denied -> patient approves -> access decision granted (visible through
the access log) -> patient revokes -> denied again.
Where a stub code or link is needed, use a test-only hook that exists only when APP_ENV is local or test,
and test that it is absent otherwise.
DEBUGGING: # print("[DEBUG]", step, response.status_code)
OFFLINE DOCKER TEST CASES:
- the whole story passes on a fresh stack
- /internal/* is unreachable from outside
- POST /auth/otp-challenges rejects public_viewer and public_result with 422
"""
