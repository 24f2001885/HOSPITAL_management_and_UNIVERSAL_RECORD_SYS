"""
FILE: services/ai/app/main.py
PROMPT FOR LLM IMPLEMENTATION:
(Implement this file, then DELETE this whole prompt block.)
Shared contract: docs/contracts/p0-api.md

FastAPI skeleton only (no models in P0): GET /health -> {"status":"ok"}. structlog JSON logs.
The AI service holds NO database credentials and must not import a database driver.
DEBUGGING: # log.debug("[DEBUG] health called")
OFFLINE DOCKER TEST CASES:
- /health returns 200
"""
