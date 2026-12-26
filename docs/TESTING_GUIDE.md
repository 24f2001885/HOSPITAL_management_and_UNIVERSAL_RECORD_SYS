# UHMS v2 Testing Guide (Phase P0)

For the full shortcut reference (`make`, Windows `.\dev.ps1`, linters, `pre-commit`, `sqlfluff`, Docker helpers, and the Windows Git SHA-256 push tip), see [DEV_TOOLS_GUIDE.md](./DEV_TOOLS_GUIDE.md).

## 1. Branch Ownership

| Coder | Branch | Owns |
| --- | --- | --- |
| **Abhishek** *(lead)* | `p0/abhishek` | `services/ai`, `tests`, `infra`, `.github`, `docker-compose.yml`, `.env.example`, `dev.ps1`, `.pre-commit-config.yaml`, `.sqlfluff`, `docs/TESTING_GUIDE.md`, `docs/DEV_TOOLS_GUIDE.md` |
| **Ayush** | `p0/ayush` | `apps/web-hospital`, `apps/web-platform`, `packages/ui-tokens` |
| **Tripti** | `p0/tripti` | `apps/hospital-api` |
| **Harshlata** | `p0/harshlata` | `services/identity-consent-go` (`testdata/resolve_access.conformance.json` is locked on `p0/base`) |

There is **no patient web portal** (`web-public` is removed). Patients use `mobile-patient` (starting P1).

## 2. Running Tests Offline in Docker

All `*-test` services in `docker-compose.test.yml` run on an `internal: true` network with no outside internet access.

```bash
# Run checks for your current p0/<name> branch (seed check + deps + lint + tests + Docker build)
make test
# Windows PowerShell:
.\dev.ps1 test

# Individual focused suites
make test-isolation     # Two-tenant PostgreSQL RLS isolation spec (apps/hospital-api/test/isolation.spec.ts)
make test-consent       # Go resolve_access.conformance.json suite (31 vectors)
make test-all           # All 4 component suites

# Full integrated stack E2E (runs against the Nginx gateway on uhms-e2e)
make e2e
# Windows PowerShell:
.\dev.ps1 e2e
```

## 3. Reading Failures

- **`scripts/check-seeds.sh` fails:** One or more files in `docs/tasks/p0-<name>.md` is missing or still contains the seed prompt header block. Replace the prompt block completely with real code.
- **`test-isolation` fails:** A table with `tenant_id` is missing `ENABLE/FORCE ROW LEVEL SECURITY`, lacks a `tenant_isolation` policy, or leaked context across pooled connections. Always query through `withTenant()`.
- **`test-consent` fails:** Do **not** edit `services/identity-consent-go/testdata/resolve_access.conformance.json`. Fix the decision logic in `internal/access/resolve.go`.
- **`ruff` / `eslint` / `golangci-lint` fails:** Run `make fmt` (or `.\dev.ps1 fmt`) for formatting, then re-run `make lint`.
- **`e2e` fails on `/internal/*`:** Ensure Nginx blocks both `/internal/` and `/api/v1/internal/` with HTTP `404`.
- **`e2e` fails on OTP rejection:** `POST /api/v1/auth/otp-challenges` must reject `public_viewer` and `public_result` with HTTP `422`.

## 4. Debugging Containers & Logs

```bash
# Tail logs for the runtime stack (uhms-e2e)
docker compose -p uhms-e2e --env-file .env.example -f docker-compose.yml logs -f
docker compose -p uhms-e2e --env-file .env.example -f docker-compose.yml logs -f gateway api identity ai

# Check service health status
docker compose -p uhms-e2e --env-file .env.example -f docker-compose.yml ps

# Validate compose configuration without starting containers
docker compose -p uhms-e2e --env-file .env.example -f docker-compose.yml config -q

# Inspect the offline test stack logs
docker compose -f docker-compose.test.yml logs -f platform-db identity-db

# Tear down test containers and volumes cleanly
make clean
```

## 5. Resolving Merge Conflicts During Integration

Only **Abhishek** runs `make integrate` (on `p0/integration`) after all 4 branches are pushed:

1. Conflicts should be rare because `check_ownership()` isolates each coder to their own directories.
2. If a conflict occurs during `git merge --no-ff --no-edit origin/p0/<name>`:
   - Keep shared tooling/contract changes from `p0/base` unless an approved fix supersedes them.
   - Do not modify `resolve_access.conformance.json` unless agreed on `p0/base` first.
   - Run `git add <resolved-files>` and `git commit`.
   - Re-run `make integrate` until `make test-integration` (`test-all` + `e2e`) passes.
3. Publish to `main` and tag `p0` with `make submit` on `p0/integration`.
