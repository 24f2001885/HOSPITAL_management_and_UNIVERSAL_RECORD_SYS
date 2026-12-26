SHELL := /bin/bash
.DEFAULT_GOAL := help

export HOST_UID := $(shell id -u)
export HOST_GID := $(shell id -g)

DC  := docker compose -f docker-compose.test.yml
E2E := docker compose -p uhms-e2e --env-file .env.example -f docker-compose.yml
WHO = $(shell git rev-parse --abbrev-ref HEAD 2>/dev/null | sed 's|^p0/||')
PY  := $(shell command -v python3 2>/dev/null || command -v python 2>/dev/null || echo python)

.PHONY: help setup install hooks hooks-run status tags clean \
        lint lint-ci fmt format fmt-check format-check sql-lint check \
        test test-local test-api test-identity test-web test-ai \
        test-isolation test-consent test-all test-integration e2e ci-local \
        test-tripti test-harshlata test-ayush test-abhishek \
        lint-tripti lint-harshlata lint-ayush lint-abhishek \
        fmt-tripti fmt-harshlata fmt-ayush fmt-abhishek \
        build up down restart ps logs logs-api logs-identity logs-ai logs-gateway \
        shell-api shell-identity shell-ai \
        db-upgrade db-migrate db-status db-backup \
        seed submit integrate \
        prod-config policy-check semgrep trivy

##@ Setup & Utilities

help: ## Show this help message
	@awk 'BEGIN {FS = ":.*##"; printf "\n\033[1mUHMS v2 Makefile\033[0m (Windows PowerShell equivalents: .\\dev.ps1 help)\n"} /^[a-zA-Z0-9_.-]+:.*##/ { printf "  \033[36m%-18s\033[0m %s\n", $$1, $$2 } /^##@/ { printf "\n\033[1m%s\033[0m\n", substr($$0, 5) }' $(MAKEFILE_LIST)
	@echo ""

setup: ## Create .env from .env.example (if missing)
	@if [ ! -f .env ] && [ -f .env.example ]; then cp .env.example .env; echo "Created .env from .env.example"; else echo ".env already exists or .env.example missing"; fi

install: ## Install deps in Docker for services present on this branch
	@if [ -f apps/hospital-api/package.json ]; then $(DC) run --rm api-deps; else echo "skip api-deps (apps/hospital-api/package.json not on this branch)"; fi
	@if [ -f services/identity-consent-go/go.mod ]; then $(DC) run --rm identity-deps; else echo "skip identity-deps (services/identity-consent-go/go.mod not on this branch)"; fi
	@if [ -f apps/web-hospital/package.json ] || [ -f apps/web-platform/package.json ]; then $(DC) run --rm web-deps; else echo "skip web-deps (apps/web-* not on this branch)"; fi
	@if [ -f services/ai/requirements.txt ]; then $(DC) run --rm ai-deps; else echo "skip ai-deps (services/ai/requirements.txt not on this branch)"; fi

hooks: ## Install pre-commit git hooks
	$(PY) -m pre_commit install

hooks-run: ## Run all pre-commit hooks manually on all files
	$(PY) -m pre_commit run --all-files

status: ## Show git status and last 5 commits
	git status -sb
	git log -n 5 --oneline

tags: ## List release tags (newest first)
	git tag -l --sort=-creatordate

clean: ## Remove test containers, volumes, and Python caches
	$(DC) down -v --remove-orphans
	find . -maxdepth 4 \( -name __pycache__ -o -name .pytest_cache -o -name .ruff_cache \) -exec rm -rf {} + 2>/dev/null || true

##@ Linting & Formatting

lint: ## Run lint for current p0/<name> branch
	@$(MAKE) --no-print-directory lint-$(WHO)

lint-ci: ## Run blocking CI lint across services present on this branch
	@if [ -f apps/hospital-api/package.json ]; then $(DC) run --rm api-deps && $(DC) run --rm --no-deps api-test npm run lint; fi
	@if [ -f services/identity-consent-go/go.mod ]; then $(DC) run --rm identity-deps && $(DC) run --rm identity-lint; fi
	@if [ -f apps/web-hospital/package.json ] || [ -f apps/web-platform/package.json ]; then $(DC) run --rm web-deps && $(DC) run --rm web-test sh -c 'set -e; for d in apps/web-*; do (cd $$d && npm run lint); done'; fi
	@if [ -f services/ai/requirements.txt ]; then $(DC) run --rm ai-deps && $(DC) run --rm ai-test /venv/bin/ruff check --select=E9,F63,F7,F82 services/ai tests; fi

fmt: ## Auto-format code for current p0/<name> branch
	@$(MAKE) --no-print-directory fmt-$(WHO)

format: fmt ## Alias for fmt

fmt-check: ## Check formatting across services present on this branch (no writes)
	@if [ -f apps/hospital-api/package.json ]; then $(DC) run --rm --no-deps api-test npm run format:check; fi
	@if [ -f services/identity-consent-go/go.mod ]; then $(DC) run --rm identity-lint golangci-lint fmt --diff; fi
	@if [ -f apps/web-hospital/package.json ] || [ -f apps/web-platform/package.json ]; then $(DC) run --rm web-test sh -c 'set -e; for d in apps/web-*; do (cd $$d && npm run format:check); done'; fi
	@if [ -f services/ai/requirements.txt ]; then $(DC) run --rm ai-test /venv/bin/ruff format --no-cache --check services/ai tests; fi

format-check: fmt-check ## Alias for fmt-check

sql-lint: ## Lint SQL migrations with sqlfluff (.sqlfluff PostgreSQL dialect)
	@if command -v sqlfluff >/dev/null 2>&1; then \
	  dirs=""; \
	  for d in apps/hospital-api/prisma/migrations services/identity-consent-go/migrations; do \
	    [ -d "$$d" ] && dirs="$$dirs $$d"; \
	  done; \
	  if [ -n "$$dirs" ]; then sqlfluff lint --config .sqlfluff $$dirs; else echo "No SQL migration directories present yet."; fi; \
	else echo "sqlfluff not installed locally; install via: pip install sqlfluff==3.3.1"; fi

check: test ## Full branch quality gate (seed check + deps + lint + test + build)

##@ Testing (Local & Offline Docker)

test: ## Run full offline Docker check for current p0/<name> branch
	@$(MAKE) --no-print-directory test-$(WHO)

test-local: ## Run AI Ruff + pytest locally (uses services/ai/.venv if present)
	@if [ -x services/ai/.venv/bin/ruff ]; then \
	  services/ai/.venv/bin/ruff check services/ai tests && \
	  services/ai/.venv/bin/ruff format --check services/ai tests && \
	  (cd services/ai && .venv/bin/python -m pytest); \
	else \
	  $(PY) -m ruff check --config services/ai/pyproject.toml services/ai tests && \
	  $(PY) -m ruff format --config services/ai/pyproject.toml --check services/ai tests && \
	  (cd services/ai && $(PY) -m pytest); \
	fi

test-api: test-tripti ## Hospital API (NestJS + Prisma + RLS + Docker build)
test-identity: test-harshlata ## Identity & Consent (Go + race + conformance + build)
test-web: test-ayush ## Web apps (web-hospital + web-platform + Docker builds)
test-ai: test-abhishek ## AI service (FastAPI + Ruff + pytest + Docker build)

test-isolation: ## Run two-tenant PostgreSQL RLS isolation spec
	$(DC) run --rm api-deps
	$(DC) run --rm api-test sh -c 'npx prisma generate && npx prisma migrate deploy && npm test -- test/isolation.spec.ts'

test-consent: ## Run Go resolve_access.conformance.json suite (31 vectors)
	$(DC) run --rm identity-deps
	$(DC) run --rm identity-test sh -c 'go test -race -count=1 ./internal/access/...'

test-all: test-harshlata test-tripti test-ayush test-abhishek ## Run all 4 component suites offline in Docker

e2e: ## Start uhms-e2e stack and run tests/integration suite
	$(E2E) up -d --build --wait && \
	MSYS_NO_PATHCONV=1 docker run --rm --network uhms-e2e_default -v "$(CURDIR):/repo" -w /repo \
	  -e BASE_URL=http://gateway -e PYTHONDONTWRITEBYTECODE=1 python:3.13-slim-bookworm \
	  sh -c "pip install -q -r services/ai/requirements.txt && python -m pytest -p no:cacheprovider tests/integration"; \
	  rc=$$?; $(E2E) down -v; exit $$rc

test-integration: test-all e2e ## Full integration gate (test-all + e2e)

ci-local: test-all prod-config policy-check ## Local CI gate mirroring GitHub Actions (offline)
	@echo "Offline CI gate passed."

# --- Role targets (internal; called by test/lint/fmt) ------------------------
test-tripti:
	bash scripts/check-seeds.sh tripti
	$(DC) run --rm api-deps
	$(DC) run --rm api-test
	docker build -q -f apps/hospital-api/Dockerfile .
lint-tripti:
	$(DC) run --rm api-deps
	$(DC) run --rm --no-deps api-test npm run lint
fmt-tripti:
	$(DC) run --rm api-deps
	$(DC) run --rm --no-deps api-test npm run format

test-harshlata:
	bash scripts/check-seeds.sh harshlata
	$(DC) run --rm identity-deps
	$(DC) run --rm identity-lint
	$(DC) run --rm identity-test
	docker build -q -f services/identity-consent-go/Dockerfile .
lint-harshlata:
	$(DC) run --rm identity-deps
	$(DC) run --rm identity-lint
fmt-harshlata:
	$(DC) run --rm identity-deps
	$(DC) run --rm identity-lint golangci-lint fmt

test-ayush:
	bash scripts/check-seeds.sh ayush
	$(DC) run --rm web-deps
	$(DC) run --rm web-test
	docker build -q -f apps/web-hospital/Dockerfile .
	docker build -q -f apps/web-platform/Dockerfile .
lint-ayush:
	$(DC) run --rm web-deps
	$(DC) run --rm web-test sh -c 'set -e; for d in apps/web-*; do (cd $$d && npm run lint); done'
fmt-ayush:
	$(DC) run --rm web-deps
	$(DC) run --rm web-test sh -c 'set -e; for d in apps/web-*; do (cd $$d && npm run format); done'

test-abhishek:
	bash scripts/check-seeds.sh abhishek
	$(DC) run --rm ai-deps
	$(DC) run --rm ai-test
	$(E2E) config -q
	docker build -q -f services/ai/Dockerfile .
lint-abhishek:
	$(DC) run --rm ai-deps
	$(DC) run --rm ai-test /venv/bin/ruff check services/ai tests
fmt-abhishek:
	$(DC) run --rm ai-deps
	$(DC) run --rm ai-test /venv/bin/ruff format services/ai tests

##@ Docker Development Stack

build: ## Build dev Docker stack images
	$(E2E) build

up: ## Start dev Docker stack in detached mode (wait for health)
	$(E2E) up -d --build --wait

down: ## Stop dev Docker stack
	$(E2E) down

restart: ## Restart dev Docker stack
	$(E2E) restart

ps: ## Show running Docker stack services
	$(E2E) ps

logs: ## Follow logs for all services
	$(E2E) logs -f

logs-api: ## Follow logs for api service only
	$(E2E) logs -f api

logs-identity: ## Follow logs for identity service only
	$(E2E) logs -f identity

logs-ai: ## Follow logs for ai service only
	$(E2E) logs -f ai

logs-gateway: ## Follow logs for nginx gateway only
	$(E2E) logs -f gateway

shell-api: ## Open a shell inside the running api container
	$(E2E) exec api sh

shell-identity: ## Open a shell inside the running identity container
	$(E2E) exec identity sh

shell-ai: ## Open a shell inside the running ai container
	$(E2E) exec ai sh

##@ Database & Migrations (PostgreSQL 18)

db-upgrade: ## Apply pending Prisma + Go migrations
	$(E2E) run --rm api npm run db:deploy
	$(E2E) run --rm identity /app/identity migrate up

db-migrate: ## Create a new Prisma migration: make db-migrate MSG="add_table"
	@test -n "$(MSG)" || { echo 'Usage: make db-migrate MSG="add_table"'; exit 1; }
	$(E2E) run --rm api npx prisma migrate dev --name "$(MSG)"

db-status: ## Show Prisma migration status
	$(E2E) run --rm api npx prisma migrate status

db-backup: ## Dump platform_db and identity_db to backups/
	@mkdir -p backups
	$(E2E) exec -T platform-db sh -c 'pg_dump -U "$$POSTGRES_USER" -d "$$POSTGRES_DB"' > backups/platform_db_$$(date +%Y%m%d_%H%M%S).sql
	$(E2E) exec -T identity-db sh -c 'pg_dump -U "$$POSTGRES_USER" -d "$$POSTGRES_DB"' > backups/identity_db_$$(date +%Y%m%d_%H%M%S).sql
	@echo "Backups written to backups/"

##@ Seeding & Phase P0 Workflow

seed: ## Seed synthetic dev data (refuses when APP_ENV=production)
	$(E2E) run --rm api npm run db:seed

submit: ## Verify ownership, run tests, and push current p0/<name> branch
	bash scripts/P0.sh $(if $(filter integration,$(WHO)),abhishek,$(WHO)) submit

integrate: ## Merge all 4 branches and run test-all + e2e (Abhishek)
	bash scripts/P0.sh abhishek integrate

##@ Policy, Security & Compose Shortcuts

prod-config: ## Validate docker-compose.yml configuration
	$(E2E) config -q

policy-check: ## Block web-public / public_result / demo flags in prod paths
	@$(PY) -c "import pathlib, re, sys; f=re.compile(r'\b(web-public|public_result|public_viewer|DEMO_LOGIN|FAULT_INJECTION|TAMPER_TOGGLE)\b'); c=re.compile(r'^\s*(#|//|/\*|\*|--)'); h=[f'{p}:{i}: {l.strip()}' for r in ('apps','services','infra','docker-compose.yml') if (rp:=pathlib.Path(r)).exists() for p in ([rp] if rp.is_file() else sorted(x for x in rp.rglob('*') if x.is_file())) if not ({'tests','test','testdata'} & set(p.parts)) and p.suffix not in {'.png','.jpg','.ico','.woff2','.pdf'} for i,l in enumerate(p.read_text(encoding='utf-8',errors='ignore').splitlines(),1) if not c.match(l) and f.search(l)]; print('\n'.join(h)) if h else print('Policy guard passed.'); sys.exit(1 if h else 0)"

semgrep: ## Run Semgrep SAST scan (requires local semgrep)
	@if command -v semgrep >/dev/null 2>&1; then semgrep scan --config auto --exclude plandoc --error; else echo "semgrep not installed locally; install via: pip install semgrep"; fi

trivy: ## Run Trivy filesystem vulnerability scan (requires local trivy)
	@if command -v trivy >/dev/null 2>&1; then trivy fs --skip-dirs plandoc --severity CRITICAL,HIGH --ignore-unfixed --exit-code 1 .; else echo "trivy not installed locally; install via winget or Docker"; fi
