# UHMS v2 Dev Tools Command Guide

Quick reference for every tool used across the **UHMS v2** monorepo (`apps/`, `services/`, `packages/`, `infra/`, `tests/`) and `plandoc/script/P0.sh`.

> Based on the refined **UHMS v2 PDR, TDR, UI/UX Plan & Master Project Blueprint** (no patient web portal / no `web-public`). Once `P0.sh` runs `abhishek start`, it copies `dev.ps1` and this guide into the repo root (`dev.ps1`, `docs/DEV_TOOLS_GUIDE.md`).

---

## 1. Shortcuts (`make` & Windows `dev.ps1`)

| Task | Linux / Mac / Git Bash / WSL | Windows PowerShell |
| --- | --- | --- |
| List all shortcuts | `make help` | `.\dev.ps1 help` |
| Create `.env` from `.env.example` | `make setup` | `.\dev.ps1 setup` |
| Install all deps in Docker | `make install` | `.\dev.ps1 install` |
| Install git hooks (`pre-commit`) | `make hooks` | `.\dev.ps1 hooks` |
| Run all hooks manually | `make hooks-run` | `.\dev.ps1 hooks-run` |
| Run your branch's full check | `make check` / `make test` | `.\dev.ps1 check` / `.\dev.ps1 test` |
| Offline CI gate (all 4 + no `web-public` check) | `make ci-local` | `.\dev.ps1 ci-local` |
| Clean test volumes & Python caches | `make clean` | `.\dev.ps1 clean` |

---

## 2. Linting, Formatting & Pre-commit

Configs generated on `p0/base` (per TDR §1.3):
- **TypeScript / React (`apps/hospital-api`, `apps/web-hospital`, `apps/web-platform`):** `eslint.config.*` + `.prettierignore`
  - `apps/hospital-api/eslint.config.mjs` **blocks** importing `@prisma/client` or `**/generated/prisma/**` outside `src/modules/tenancy/**`.
- **Go (`services/identity-consent-go`):** `.golangci.yml` (`golangci-lint` v2 + `gofmt` + `goimports`)
- **Python (`services/ai`, `tests/`):** `services/ai/pyproject.toml` (`ruff` lint + format, `pytest`)
- **SQL (migrations):** `.sqlfluff` (PostgreSQL dialect)
- **Git hooks:** `.pre-commit-config.yaml` (YAML/JSON/private-key/whitespace + `ruff` + `sqlfluff`)

| Tool | Command | Purpose |
| --- | --- | --- |
| **Role lint** | `make lint` / `.\dev.ps1 lint` | Lint for current `p0/<name>` branch |
| **Blocking CI lint (all 4 stacks)** | `make lint-ci` / `.\dev.ps1 lint-ci` | ESLint + `golangci-lint` + `ruff E9,F63,F7,F82` |
| **Role auto-format** | `make fmt` / `.\dev.ps1 fmt` | Prettier / `golangci-lint fmt` / `ruff format` |
| **Format check (all 4 stacks)** | `make fmt-check` / `.\dev.ps1 fmt-check` | Non-mutating check across all services |
| **SQL lint (migrations)** | `make sql-lint` / `.\dev.ps1 sql-lint` | `sqlfluff` PostgreSQL dialect check |
| **Ruff (Python direct)** | `python -m ruff check services/ai tests` | Fast lint (`E,F,I,B,UP`) |
| **Ruff (auto-fix + format)** | `python -m ruff check --fix services/ai tests && python -m ruff format services/ai tests` | Fix lint & format Python |
| **Pre-commit install** | `make hooks` / `.\dev.ps1 hooks` | Auto-run checks on every `git commit` |
| **Pre-commit all files** | `make hooks-run` / `.\dev.ps1 hooks-run` | Run all configured hooks manually |

---

## 3. Testing (Offline Docker — `docker-compose.test.yml`)

All `*-test` containers run on an `internal: true` Docker network with real **PostgreSQL 18 (`pgvector`)**, **PostgreSQL 18 (`identity_db`)**, and **Valkey 9** — no internet access.

| Task | `make` | PowerShell |
| --- | --- | --- |
| Current branch suite | `make test` | `.\dev.ps1 test` |
| Hospital API (NestJS + Prisma + Jest + RLS + build) | `make test-api` | `.\dev.ps1 test-api` |
| Identity & Consent (Go + race + conformance + build) | `make test-identity` | `.\dev.ps1 test-identity` |
| Web apps (`web-hospital` + `web-platform`, Vitest + build) | `make test-web` | `.\dev.ps1 test-web` |
| AI service (FastAPI + Ruff + pytest + build) | `make test-ai` | `.\dev.ps1 test-ai` |
| Two-tenant PostgreSQL **RLS isolation** test | `make test-isolation` | `.\dev.ps1 test-isolation` |
| Go **`resolve_access.conformance.json`** suite (31 vectors) | `make test-consent` | `.\dev.ps1 test-consent` |
| All 4 component suites | `make test-all` | `.\dev.ps1 test-all` |
| Full stack **E2E** (`uhms-e2e` + `tests/integration`) | `make e2e` | `.\dev.ps1 e2e` |
| Full integration gate (`test-all` + `e2e`) | `make test-integration` | `.\dev.ps1 test` *(on `p0/integration`)* |

---

## 4. Docker Compose & Databases (PostgreSQL 18 + Valkey 9)

| Task | `make` | PowerShell |
| --- | --- | --- |
| Start runtime stack (`uhms-e2e`) | `make up` | `.\dev.ps1 up` |
| Stop runtime stack | `make down` | `.\dev.ps1 down` |
| Tail all logs | `make logs` | `.\dev.ps1 logs` |
| Tail service logs | `make logs-api` / `logs-identity` / `logs-ai` | `.\dev.ps1 logs-api` / `logs-identity` / `logs-ai` |
| Create Prisma migration | `make db-migrate MSG="add_table"` | `.\dev.ps1 db-migrate -Msg "add_table"` |
| Apply Prisma + Go migrations | `make db-upgrade` | `.\dev.ps1 db-upgrade` |
| Seed synthetic dev data *(refuses in prod)* | `make seed` | `.\dev.ps1 seed` |
| Validate `docker-compose.yml` | `make prod-config` | `.\dev.ps1 prod-config` |

> **No patient web service:** `docker-compose.yml` runs only `gateway`, `api`, `identity`, `ai`, `web-hospital`, `web-platform`, `platform-db`, `identity-db`, `valkey`, and one-shot `keygen`, `api-migrate`, `identity-migrate`.

---

## 5. Phase 0 Team Workflow (`plandoc/script/P0.sh`)

Run from the git repo root (interactive menu or direct args):

```bash
# Interactive
bash plandoc/script/P0.sh

# Direct (non-interactive)
bash plandoc/script/P0.sh <name> start      # abhishek | ayush | tripti | harshlata
bash plandoc/script/P0.sh <name> test       # runs check-seeds + deps + lint + tests + docker build
bash plandoc/script/P0.sh <name> submit     # verifies ownership + tests + pushes p0/<name>
bash plandoc/script/P0.sh abhishek integrate # merges all 4 + runs test-all + e2e
```

| Owner | Branch | Owns |
| --- | --- | --- |
| **Abhishek** *(lead)* | `p0/abhishek` | `services/ai`, `tests`, `infra`, `.github`, `docker-compose.yml`, `.env.example`, `dev.ps1`, `.pre-commit-config.yaml`, `.sqlfluff`, `docs/TESTING_GUIDE.md`, `docs/DEV_TOOLS_GUIDE.md` |
| **Ayush** | `p0/ayush` | `apps/web-hospital`, `apps/web-platform`, `packages/ui-tokens` |
| **Tripti** | `p0/tripti` | `apps/hospital-api` |
| **Harshlata** | `p0/harshlata` | `services/identity-consent-go` *(contract vectors in `testdata/` are locked on `p0/base`)* |

After `abhishek integrate` passes, run `make submit` (or `.\dev.ps1 submit`) on `p0/integration` to publish `main` and tag `p0`.

---

## 6. Git, SHA-256 Repo & GitHub Actions CI

```bash
make status     # git status -sb + last 5 commits
make tags       # list release tags (p0 -> p1 -> ...)
```

- **CI (`.github/workflows/ci.yml`):** runs on PRs and pushes to `p0/**` and `main` — component lint/format/typecheck/unit tests, PostgreSQL RLS isolation tests, `resolve_access.conformance.json` suite, advisory `sqlfluff` migration lint, blocking check rejecting `web-public` / `public_result` / `public_viewer` / demo flags in production builds, Semgrep, Trivy, and `make e2e` on `p0/integration` and `main`.
- **Windows Git tip (SHA-256 repo):** This repository uses `--object-format=sha256`. If default `git` on `PATH` resolves to **MinGit** and hangs with `-c: applet not found` on push, use `.\dev.ps1 push` or full Git for Windows directly:
  ```powershell
  & "C:\Users\ACER\AppData\Local\Programs\Git\cmd\git.exe" push origin main
  ```
- **Windows Docker volume tip:** `Makefile`'s `e2e` target sets `MSYS_NO_PATHCONV=1` so Git Bash does not rewrite `/repo` paths; PowerShell users can run `.\dev.ps1 e2e` directly.
