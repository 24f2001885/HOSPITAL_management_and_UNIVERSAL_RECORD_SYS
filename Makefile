SHELL := /bin/bash
export HOST_UID := $(shell id -u)
export HOST_GID := $(shell id -g)
DC  := docker compose -f docker-compose.test.yml
E2E := docker compose -p uhms-e2e --env-file .env.example -f docker-compose.yml
WHO = $(shell git rev-parse --abbrev-ref HEAD | sed 's|^p0/||')
PY  := $(shell command -v python3 2>/dev/null || command -v python 2>/dev/null || echo python)

.PHONY: help setup install hooks hooks-run check ci-local status tags \
        test lint lint-ci fmt fmt-check sql-lint submit integrate e2e clean \
        test-all test-integration test-api test-identity test-web test-ai \
        test-isolation test-consent \
        test-tripti test-harshlata test-ayush test-abhishek \
        lint-tripti lint-harshlata lint-ayush lint-abhishek \
        fmt-tripti fmt-harshlata fmt-ayush fmt-abhishek \
        up down logs logs-api logs-identity logs-ai db-migrate db-upgrade seed prod-config

help:
	@echo "UHMS v2 shortcuts (see docs/DEV_TOOLS_GUIDE.md for Windows dev.ps1 equivalents):"
	@echo "  setup | install | hooks | hooks-run | check | ci-local | status | tags | clean"
	@echo "  test | test-api | test-identity | test-web | test-ai | test-isolation | test-consent | test-all | e2e"
	@echo "  lint | lint-ci | fmt | fmt-check | sql-lint"
	@echo "  up | down | logs | logs-api | logs-identity | logs-ai | db-migrate | db-upgrade | seed | prod-config"
	@echo "  submit | integrate"

setup:
	@if [ ! -f .env ] && [ -f .env.example ]; then cp .env.example .env; echo "Created .env from .env.example"; else echo ".env already exists or .env.example missing"; fi

install:
	$(DC) run --rm api-deps
	$(DC) run --rm identity-deps
	$(DC) run --rm web-deps
	$(DC) run --rm ai-deps

hooks:
	$(PY) -m pre_commit install

hooks-run:
	$(PY) -m pre_commit run --all-files

status:
	git status -sb
	git log -n 5 --oneline

tags:
	git tag -l --sort=-creatordate

test:
	@$(MAKE) --no-print-directory test-$(WHO)
lint:
	@$(MAKE) --no-print-directory lint-$(WHO)
fmt:
	@$(MAKE) --no-print-directory fmt-$(WHO)

lint-ci:
	$(DC) run --rm api-deps
	$(DC) run --rm --no-deps api-test npm run lint
	$(DC) run --rm identity-deps
	$(DC) run --rm identity-lint
	$(DC) run --rm web-deps
	$(DC) run --rm web-test sh -c 'set -e; for d in apps/web-*; do (cd $$d && npm run lint); done'
	$(DC) run --rm ai-deps
	$(DC) run --rm ai-test /venv/bin/ruff check --select=E9,F63,F7,F82 services/ai tests

fmt-check:
	$(DC) run --rm --no-deps api-test npm run format:check
	$(DC) run --rm identity-lint golangci-lint fmt --diff
	$(DC) run --rm web-test sh -c 'set -e; for d in apps/web-*; do (cd $$d && npm run format:check); done'
	$(DC) run --rm ai-test /venv/bin/ruff format --no-cache --check services/ai tests

sql-lint:
	@if command -v sqlfluff >/dev/null 2>&1; then \
	  sqlfluff lint --config .sqlfluff apps/hospital-api/prisma/migrations services/identity-consent-go/migrations; \
	else echo "sqlfluff not installed locally; install via pip install sqlfluff"; fi

check: test

ci-local: test-all prod-config
	@! grep -rnE "web-public|public_result|public_viewer" apps/ services/ infra/ docker-compose.yml 2>/dev/null || \
	  { echo "ERROR: removed patient-web artifact detected!"; exit 1; }
	@echo "Offline CI gate passed."

# --- Aliases by component ----------------------------------------------------
test-api: test-tripti
test-identity: test-harshlata
test-web: test-ayush
test-ai: test-abhishek

test-isolation:
	$(DC) run --rm api-deps
	$(DC) run --rm api-test sh -c 'npx prisma generate && npx prisma migrate deploy && npm test -- test/isolation.spec.ts'

test-consent:
	$(DC) run --rm identity-deps
	$(DC) run --rm identity-test sh -c 'go test -race -count=1 ./internal/access/...'

# --- Tripti: hospital API (NestJS) -------------------------------------------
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

# --- Harshlata: identity and consent (Go) ------------------------------------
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

# --- Ayush: web apps (staff + platform only; no patient web) -----------------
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

# --- Abhishek: AI skeleton, wiring, integration ------------------------------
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

# --- Runtime stack helpers ---------------------------------------------------
up:
	$(E2E) up -d --build --wait
down:
	$(E2E) down
logs:
	$(E2E) logs -f
logs-api:
	$(E2E) logs -f api
logs-identity:
	$(E2E) logs -f identity
logs-ai:
	$(E2E) logs -f ai
db-migrate:
	$(E2E) run --rm api npx prisma migrate dev --name "$(MSG)"
db-upgrade:
	$(E2E) run --rm api npm run db:deploy
	$(E2E) run --rm identity /app/identity migrate up
seed:
	$(E2E) run --rm api npm run db:seed
prod-config:
	$(E2E) config -q

# --- Whole phase -------------------------------------------------------------
test-all: test-harshlata test-tripti test-ayush test-abhishek
test-integration: test-all e2e

e2e:
	$(E2E) up -d --build --wait && \
	MSYS_NO_PATHCONV=1 docker run --rm --network uhms-e2e_default -v "$(CURDIR):/repo" -w /repo \
	  -e BASE_URL=http://gateway -e PYTHONDONTWRITEBYTECODE=1 python:3.13-slim-bookworm \
	  sh -c "pip install -q -r services/ai/requirements.txt && python -m pytest -p no:cacheprovider tests/integration"; \
	  rc=$$?; $(E2E) down -v; exit $$rc

submit:
	bash scripts/P0.sh $(if $(filter integration,$(WHO)),abhishek,$(WHO)) submit
integrate:
	bash scripts/P0.sh abhishek integrate
clean:
	$(DC) down -v --remove-orphans
	find . -maxdepth 4 \( -name __pycache__ -o -name .pytest_cache -o -name .ruff_cache \) -exec rm -rf {} + 2>/dev/null || true
