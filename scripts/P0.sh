#!/usr/bin/env bash
# =============================================================================
# P0.sh - UHMS v2, Phase 0 (M0 Foundation — refined greenfield spec)
# Aligned with UHMS v2 PDR, TDR, UI/UX Plan & Master Blueprint (no patient web).
#
#   bash P0.sh                      pick your name, then an action
#   bash P0.sh tripti start         no menus
#   bash P0.sh tripti test
#   bash P0.sh tripti submit
#   bash P0.sh abhishek integrate
#
# App files are PROMPTS ONLY (no application code). Tooling (Makefile, dev.ps1,
# Docker, lint/format/pre-commit/sqlfluff configs, contracts, DEV_TOOLS_GUIDE)
# is real, so every branch can be tested offline on its own.
# =============================================================================
set -euo pipefail

PHASE=p0
BASE="$PHASE/base"
INTEG="$PHASE/integration"
LEAD=abhishek
TEAM="harshlata tripti ayush abhishek" # merge order during integration
MARKER="PROMPT FOR LLM IMPLEMENTATION"
VECTORS="services/identity-consent-go/testdata/resolve_access.conformance.json"
WHO=""
SELF=""
CHOICE=""
SEEDED=()
TOOLS=()

# ------------------------------------------------------------------ helpers
say()  { printf '\n==> %s\n' "$*"; }
warn() { printf '  ! %s\n' "$*" >&2; }
die()  { printf '\nERROR: %s\n' "$*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "'$1' is not installed."; }

need_docker() {
  need make
  need docker
  docker compose version >/dev/null 2>&1 || die "Docker Compose v2 is required."
  docker info >/dev/null 2>&1 || die "Docker is not running. Start it and try again."
}

# menu "Title" item...   -> result in $CHOICE (arrow keys, or number if piped)
menu() {
  local title=$1; shift
  local items=("$@") n=$# i=0 k key rest
  if [[ ! -t 0 ]]; then
    echo "$title" >&2
    local PS3="Enter number: "
    select CHOICE in "${items[@]}"; do
      [[ -n $CHOICE ]] && return 0
    done
    die "No selection made."
  fi
  printf '\n%s  (up/down arrows, then Enter)\n' "$title" >&2
  while true; do
    for ((k = 0; k < n; k++)); do
      if ((k == i)); then
        printf '\r\033[K > \033[7m %s \033[0m\n' "${items[k]}" >&2
      else
        printf '\r\033[K    %s\n' "${items[k]}" >&2
      fi
    done
    IFS= read -rsn1 key
    if [[ $key == $'\033' ]]; then
      read -rsn2 rest
      case $rest in
        '[A') i=$(((i + n - 1) % n)) ;;
        '[B') i=$(((i + 1) % n)) ;;
      esac
    elif [[ -z $key ]]; then
      break
    elif [[ $key =~ ^[1-9]$ ]] && ((key <= n)); then
      i=$((key - 1))
      break
    fi
    printf '\033[%dA' "$n" >&2
  done
  CHOICE=${items[i]}
}

first_word_lower() { printf '%s' "${1%% *}" | tr '[:upper:]' '[:lower:]'; }

# ------------------------------------------------------------------ git
fetch()          { git fetch -q --prune origin || die "Cannot reach 'origin'. Check internet and access."; }
current_branch() { git symbolic-ref --short -q HEAD || echo detached; }
local_has()      { git show-ref --verify -q "refs/heads/$1"; }
remote_has()     { git show-ref --verify -q "refs/remotes/origin/$1"; }
contains()       { git merge-base --is-ancestor "$1" HEAD; }

ensure_clean() {
  [[ -z $(git status --porcelain --untracked-files=no) ]] ||
    die "You have uncommitted changes. Commit them first (git add -A && git commit)."
}

# paths each person is allowed to change
owned() {
  case $1 in
    abhishek)  echo "services/ai tests infra .github docker-compose.yml .env.example dev.ps1 .pre-commit-config.yaml .sqlfluff docs/TESTING_GUIDE.md docs/DEV_TOOLS_GUIDE.md docs/tasks/$PHASE-abhishek.md" ;;
    ayush)     echo "apps/web-hospital apps/web-platform packages/ui-tokens docs/tasks/$PHASE-ayush.md" ;;
    tripti)    echo "apps/hospital-api docs/tasks/$PHASE-tripti.md" ;;
    harshlata) echo "services/identity-consent-go docs/tasks/$PHASE-harshlata.md" ;;
  esac
}

under() { # under <file> <person>
  local p
  for p in $(owned "$2"); do
    [[ $1 == "$p" || $1 == "$p"/* ]] && return 0
  done
  return 1
}

changed_files() {
  {
    git diff --name-only --no-renames "origin/$BASE...HEAD"
    git diff --name-only --no-renames HEAD
    git ls-files --others --exclude-standard
  } | sort -u
}

check_ownership() {
  local f m bad=""
  while IFS= read -r f; do
    [[ -z $f ]] && continue
    if [[ $WHO == "$LEAD" ]]; then
      for m in $TEAM; do
        [[ $m != "$LEAD" ]] && under "$f" "$m" && bad+="    $f  (belongs to $m)"$'\n'
      done
    elif [[ $f == "$VECTORS" ]] || ! under "$f" "$WHO"; then
      bad+="    $f"$'\n'
    fi
  done < <(changed_files)
  [[ -z $bad ]] || die "These files are outside your area (merge conflict risk):
$bad  Undo them, or ask $LEAD to make the change on $BASE."
}

# ------------------------------------------------------------------ writers
# put <path>  : real tooling file from stdin (never overwrites)
put() {
  local path=$1
  if [[ -e $path ]]; then
    cat >/dev/null
    warn "exists, kept: $path"
    return 0
  fi
  mkdir -p "$(dirname "$path")"
  cat >"$path"
  TOOLS+=("$path")
}

# seed <path> : prompt-only placeholder, wrapped in that language's comment
seed() {
  local path=$1 body head pkg
  body=$(cat)
  SEEDED+=("$path")
  if [[ -e $path ]]; then
    warn "exists, kept: $path"
    return 0
  fi
  mkdir -p "$(dirname "$path")"
  head="FILE: $path
$MARKER:
(Implement this file, then DELETE this whole prompt block.)
Shared contract: docs/contracts/p0-api.md"
  case $path in
    *.ts | *.tsx | *.css)
      printf '/*\n%s\n\n%s\n*/\n' "$head" "$body" >"$path" ;;
    *.go)
      pkg=$(basename "$(dirname "$path")")
      [[ $path == */cmd/* ]] && pkg=main
      printf '/*\n%s\n\n%s\n*/\npackage %s\n' "$head" "$body" "$pkg" >"$path" ;;
    *.py)
      printf '"""\n%s\n\n%s\n"""\n' "$head" "$body" >"$path" ;;
    *.md | *.html)
      printf '<!--\n%s\n\n%s\n-->\n' "$head" "$body" >"$path" ;;
    *.prisma)
      printf '%s\n\n%s\n' "$head" "$body" | sed 's|^|// |' >"$path" ;;
    *.sql)
      printf '%s\n\n%s\n' "$head" "$body" | sed 's|^|-- |' >"$path" ;;
    *) # Dockerfile, yml, conf, env
      printf '%s\n\n%s\n' "$head" "$body" | sed 's|^|# |' >"$path" ;;
  esac
}

# =============================================================================
# SHARED BASE (written once by the lead onto p0/base)
# =============================================================================
write_base() {
  local line
  say "Writing shared tooling and contracts"

  [[ -f .gitignore ]] || : >.gitignore
  for line in node_modules/ dist/ 'src/generated/' __pycache__/ .pytest_cache/ .ruff_cache/ .env '.env.*' '!.env.example' \
    '*.pem' '*.key' '*.log' /P0.sh; do
    grep -qxF -- "$line" .gitignore || printf '%s\n' "$line" >>.gitignore
  done
  TOOLS+=(.gitignore)

  put .gitattributes <<'EOF'
* text=auto eol=lf
*.ps1 text eol=crlf
EOF

  put .dockerignore <<'EOF'
.git
**/node_modules
**/dist
**/__pycache__
**/.pytest_cache
**/.ruff_cache
.env
plandoc
EOF

  put .sqlfluff <<'EOF'
[sqlfluff]
dialect = postgres
templater = raw
max_line_length = 120
exclude_rules = LT05,ST06

[sqlfluff:indentation]
indent_unit = space
tab_space_size = 2

[sqlfluff:rules:capitalisation.keywords]
capitalisation_policy = upper
EOF

  put .pre-commit-config.yaml <<'EOF'
# UHMS v2 pre-commit hooks (install: pre-commit install)
repos:
  - repo: https://github.com/pre-commit/pre-commit-hooks
    rev: v5.0.0
    hooks:
      - id: check-yaml
      - id: check-json
      - id: check-merge-conflict
      - id: detect-private-key
      - id: end-of-file-fixer
      - id: trailing-whitespace
  - repo: https://github.com/astral-sh/ruff-pre-commit
    rev: v0.11.0
    hooks:
      - id: ruff
        args: [--config, services/ai/pyproject.toml, --fix]
        files: ^(services/ai|tests)/.*\.py$
      - id: ruff-format
        args: [--config, services/ai/pyproject.toml]
        files: ^(services/ai|tests)/.*\.py$
  - repo: https://github.com/sqlfluff/sqlfluff
    rev: 3.3.1
    hooks:
      - id: sqlfluff-lint
        args: [--config, .sqlfluff]
        files: \.(sql)$
        exclude: ^plandoc/
EOF

  mkdir -p scripts
  if [[ $SELF != "$PWD/scripts/P0.sh" ]]; then cp "$SELF" scripts/P0.sh; fi
  chmod +x scripts/P0.sh
  TOOLS+=(scripts/P0.sh)

  put scripts/check-seeds.sh <<'EOF'
#!/usr/bin/env bash
# Fails while any file in a person's task list is missing or still a prompt.
set -euo pipefail
list="docs/tasks/p0-$1.md"
[[ -f $list ]] || { echo "Missing $list"; exit 1; }
bad=0
while IFS= read -r f; do
  if [[ ! -f $f ]]; then
    echo "  missing:         $f"; bad=1
  elif grep -q "PROMPT FOR LLM IMPLEMENTATION" "$f"; then
    echo "  not implemented: $f"; bad=1
  fi
done < <(sed -n 's/^- \[.\] //p' "$list" | tr -d '\r')
if ((bad)); then echo "Finish these files (and delete their prompt blocks)."; fi
exit "$bad"
EOF

  # Recipes are written with a leading '>' and converted to real tabs.
  if [[ ! -e Makefile ]]; then
    sed "s/^>/$(printf '\t')/" >Makefile <<'EOF'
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
>@echo "UHMS v2 shortcuts (see docs/DEV_TOOLS_GUIDE.md for Windows dev.ps1 equivalents):"
>@echo "  setup | install | hooks | hooks-run | check | ci-local | status | tags | clean"
>@echo "  test | test-api | test-identity | test-web | test-ai | test-isolation | test-consent | test-all | e2e"
>@echo "  lint | lint-ci | fmt | fmt-check | sql-lint"
>@echo "  up | down | logs | logs-api | logs-identity | logs-ai | db-migrate | db-upgrade | seed | prod-config"
>@echo "  submit | integrate"

setup:
>@if [ ! -f .env ] && [ -f .env.example ]; then cp .env.example .env; echo "Created .env from .env.example"; else echo ".env already exists or .env.example missing"; fi

install:
>$(DC) run --rm api-deps
>$(DC) run --rm identity-deps
>$(DC) run --rm web-deps
>$(DC) run --rm ai-deps

hooks:
>$(PY) -m pre_commit install

hooks-run:
>$(PY) -m pre_commit run --all-files

status:
>git status -sb
>git log -n 5 --oneline

tags:
>git tag -l --sort=-creatordate

test:
>@$(MAKE) --no-print-directory test-$(WHO)
lint:
>@$(MAKE) --no-print-directory lint-$(WHO)
fmt:
>@$(MAKE) --no-print-directory fmt-$(WHO)

lint-ci:
>$(DC) run --rm api-deps
>$(DC) run --rm --no-deps api-test npm run lint
>$(DC) run --rm identity-deps
>$(DC) run --rm identity-lint
>$(DC) run --rm web-deps
>$(DC) run --rm web-test sh -c 'set -e; for d in apps/web-*; do (cd $$d && npm run lint); done'
>$(DC) run --rm ai-deps
>$(DC) run --rm ai-test /venv/bin/ruff check --select=E9,F63,F7,F82 services/ai tests

fmt-check:
>$(DC) run --rm --no-deps api-test npm run format:check
>$(DC) run --rm identity-lint golangci-lint fmt --diff
>$(DC) run --rm web-test sh -c 'set -e; for d in apps/web-*; do (cd $$d && npm run format:check); done'
>$(DC) run --rm ai-test /venv/bin/ruff format --no-cache --check services/ai tests

sql-lint:
>@if command -v sqlfluff >/dev/null 2>&1; then \
>  sqlfluff lint --config .sqlfluff apps/hospital-api/prisma/migrations services/identity-consent-go/migrations; \
>else echo "sqlfluff not installed locally; install via pip install sqlfluff"; fi

check: test

ci-local: test-all prod-config
>@! grep -rnE "web-public|public_result|public_viewer" apps/ services/ infra/ docker-compose.yml 2>/dev/null || \
>  { echo "ERROR: removed patient-web artifact detected!"; exit 1; }
>@echo "Offline CI gate passed."

# --- Aliases by component ----------------------------------------------------
test-api: test-tripti
test-identity: test-harshlata
test-web: test-ayush
test-ai: test-abhishek

test-isolation:
>$(DC) run --rm api-deps
>$(DC) run --rm api-test sh -c 'npx prisma generate && npx prisma migrate deploy && npm test -- test/isolation.spec.ts'

test-consent:
>$(DC) run --rm identity-deps
>$(DC) run --rm identity-test sh -c 'go test -race -count=1 ./internal/access/...'

# --- Tripti: hospital API (NestJS) -------------------------------------------
test-tripti:
>bash scripts/check-seeds.sh tripti
>$(DC) run --rm api-deps
>$(DC) run --rm api-test
>docker build -q -f apps/hospital-api/Dockerfile .
lint-tripti:
>$(DC) run --rm api-deps
>$(DC) run --rm --no-deps api-test npm run lint
fmt-tripti:
>$(DC) run --rm api-deps
>$(DC) run --rm --no-deps api-test npm run format

# --- Harshlata: identity and consent (Go) ------------------------------------
test-harshlata:
>bash scripts/check-seeds.sh harshlata
>$(DC) run --rm identity-deps
>$(DC) run --rm identity-lint
>$(DC) run --rm identity-test
>docker build -q -f services/identity-consent-go/Dockerfile .
lint-harshlata:
>$(DC) run --rm identity-deps
>$(DC) run --rm identity-lint
fmt-harshlata:
>$(DC) run --rm identity-deps
>$(DC) run --rm identity-lint golangci-lint fmt

# --- Ayush: web apps (staff + platform only; no patient web) -----------------
test-ayush:
>bash scripts/check-seeds.sh ayush
>$(DC) run --rm web-deps
>$(DC) run --rm web-test
>docker build -q -f apps/web-hospital/Dockerfile .
>docker build -q -f apps/web-platform/Dockerfile .
lint-ayush:
>$(DC) run --rm web-deps
>$(DC) run --rm web-test sh -c 'set -e; for d in apps/web-*; do (cd $$d && npm run lint); done'
fmt-ayush:
>$(DC) run --rm web-deps
>$(DC) run --rm web-test sh -c 'set -e; for d in apps/web-*; do (cd $$d && npm run format); done'

# --- Abhishek: AI skeleton, wiring, integration ------------------------------
test-abhishek:
>bash scripts/check-seeds.sh abhishek
>$(DC) run --rm ai-deps
>$(DC) run --rm ai-test
>$(E2E) config -q
>docker build -q -f services/ai/Dockerfile .
lint-abhishek:
>$(DC) run --rm ai-deps
>$(DC) run --rm ai-test /venv/bin/ruff check services/ai tests
fmt-abhishek:
>$(DC) run --rm ai-deps
>$(DC) run --rm ai-test /venv/bin/ruff format services/ai tests

# --- Runtime stack helpers ---------------------------------------------------
up:
>$(E2E) up -d --build --wait
down:
>$(E2E) down
logs:
>$(E2E) logs -f
logs-api:
>$(E2E) logs -f api
logs-identity:
>$(E2E) logs -f identity
logs-ai:
>$(E2E) logs -f ai
db-migrate:
>$(E2E) run --rm api npx prisma migrate dev --name "$(MSG)"
db-upgrade:
>$(E2E) run --rm api npm run db:deploy
>$(E2E) run --rm identity /app/identity migrate up
seed:
>$(E2E) run --rm api npm run db:seed
prod-config:
>$(E2E) config -q

# --- Whole phase -------------------------------------------------------------
test-all: test-harshlata test-tripti test-ayush test-abhishek
test-integration: test-all e2e

e2e:
>$(E2E) up -d --build --wait && \
>MSYS_NO_PATHCONV=1 docker run --rm --network uhms-e2e_default -v "$(CURDIR):/repo" -w /repo \
>  -e BASE_URL=http://gateway -e PYTHONDONTWRITEBYTECODE=1 python:3.13-slim-bookworm \
>  sh -c "pip install -q -r services/ai/requirements.txt && python -m pytest -p no:cacheprovider tests/integration"; \
>  rc=$$?; $(E2E) down -v; exit $$rc

submit:
>bash scripts/P0.sh $(if $(filter integration,$(WHO)),abhishek,$(WHO)) submit
integrate:
>bash scripts/P0.sh abhishek integrate
clean:
>$(DC) down -v --remove-orphans
>find . -maxdepth 4 \( -name __pycache__ -o -name .pytest_cache -o -name .ruff_cache \) -exec rm -rf {} + 2>/dev/null || true
EOF
    TOOLS+=(Makefile)
  else
    warn "exists, kept: Makefile (merge the P0 targets by hand)"
  fi

  # Copy sibling dev.ps1 if running alongside plandoc/script/dev.ps1; else generate minimal stub.
  if [[ -f "$(dirname "$SELF")/dev.ps1" && ! -e dev.ps1 ]]; then
    cp "$(dirname "$SELF")/dev.ps1" dev.ps1
    TOOLS+=(dev.ps1)
  elif [[ ! -e dev.ps1 ]]; then
    warn "sibling dev.ps1 not found; copy plandoc/script/dev.ps1 to repo root for Windows shortcuts"
  fi

  # Copy sibling DEV_TOOLS_GUIDE.md if present alongside plandoc/.
  if [[ -f "$(dirname "$SELF")/../DEV_TOOLS_GUIDE.md" && ! -e docs/DEV_TOOLS_GUIDE.md ]]; then
    mkdir -p docs
    cp "$(dirname "$SELF")/../DEV_TOOLS_GUIDE.md" docs/DEV_TOOLS_GUIDE.md
    TOOLS+=(docs/DEV_TOOLS_GUIDE.md)
  fi

  put docker-compose.test.yml <<'EOF'
# Test runners. *-deps containers may use the internet; *-test containers cannot.
name: uhms-test

networks:
  offline:
    internal: true

volumes:
  npm_cache: {}
  api_modules: {}
  hospital_modules: {}
  platform_modules: {}
  gomod: {}
  gobuild: {}
  lintcache: {}
  ai_venv: {}

services:
  platform-db:
    image: pgvector/pgvector:pg18
    environment: { POSTGRES_USER: uhms_owner, POSTGRES_PASSWORD: test, POSTGRES_DB: platform_db }
    volumes: ["./infra/db/init-platform.sql:/docker-entrypoint-initdb.d/10-roles.sql:ro"]
    tmpfs: ["/var/lib/postgresql"]
    networks: [offline]
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -h 127.0.0.1 -U uhms_owner -d platform_db"]
      interval: 2s
      retries: 30

  identity-db:
    image: postgres:18
    environment: { POSTGRES_USER: identity_app, POSTGRES_PASSWORD: test, POSTGRES_DB: identity_db }
    tmpfs: ["/var/lib/postgresql"]
    networks: [offline]
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -h 127.0.0.1 -U identity_app -d identity_db"]
      interval: 2s
      retries: 30

  valkey:
    image: valkey/valkey:9
    networks: [offline]

  api-deps:
    image: node:24-bookworm
    working_dir: /app
    volumes: ["./apps/hospital-api:/app", "api_modules:/app/node_modules", "npm_cache:/root/.npm"]
    environment: { HOST_UID: "${HOST_UID:-0}", HOST_GID: "${HOST_GID:-0}" }
    command: >
      sh -c 'npm install --no-audit --no-fund --prefer-offline &&
      npx prisma version >/dev/null &&
      { chown "$$HOST_UID:$$HOST_GID" package-lock.json 2>/dev/null || true; }'

  api-test:
    image: node:24-bookworm
    working_dir: /app
    volumes: ["./apps/hospital-api:/app", "api_modules:/app/node_modules"]
    networks: [offline]
    depends_on:
      platform-db: { condition: service_healthy }
      valkey: { condition: service_started }
    environment:
      APP_ENV: test
      CHECKPOINT_DISABLE: "1"
      HOST_UID: "${HOST_UID:-0}"
      HOST_GID: "${HOST_GID:-0}"
      MIGRATION_DATABASE_URL: postgresql://uhms_owner:test@platform-db:5432/platform_db
      DATABASE_URL: postgresql://uhms_app_login:test@platform-db:5432/platform_db
      EXCHANGE_DATABASE_URL: postgresql://uhms_exchange_login:test@platform-db:5432/platform_db
      PATIENT_DATABASE_URL: postgresql://uhms_patient_login:test@platform-db:5432/platform_db
      AUTH_DATABASE_URL: postgresql://uhms_auth_login:test@platform-db:5432/platform_db
      PLATFORM_DATABASE_URL: postgresql://uhms_platform_login:test@platform-db:5432/platform_db
      VALKEY_URL: redis://valkey:6379
      IDENTITY_SERVICE_URL: http://identity.invalid
    command: >
      sh -c 'npx prisma generate && npx prisma migrate deploy && npm run lint &&
      npm run format:check && npm run typecheck && npm test; rc=$$?;
      chown -R "$$HOST_UID:$$HOST_GID" src/generated 2>/dev/null; exit $$rc'

  identity-deps:
    image: golang:1.27-bookworm
    working_dir: /app
    volumes: ["./services/identity-consent-go:/app", "gomod:/go/pkg/mod"]
    environment: { HOST_UID: "${HOST_UID:-0}", HOST_GID: "${HOST_GID:-0}" }
    command: >
      sh -c 'go mod tidy && { chown "$$HOST_UID:$$HOST_GID" go.mod go.sum 2>/dev/null || true; }'

  identity-lint:
    image: golangci/golangci-lint:v2.16.0
    working_dir: /app
    volumes:
      - ./services/identity-consent-go:/app
      - gomod:/go/pkg/mod
      - lintcache:/root/.cache
    networks: [offline]
    environment: { GOPROXY: "off", GOFLAGS: "-mod=readonly" }
    command: sh -c 'golangci-lint fmt --diff && golangci-lint run ./...'

  identity-test:
    image: golang:1.27-bookworm
    working_dir: /app
    volumes:
      - ./services/identity-consent-go:/app
      - gomod:/go/pkg/mod
      - gobuild:/root/.cache/go-build
    networks: [offline]
    depends_on:
      identity-db: { condition: service_healthy }
    environment:
      APP_ENV: test
      GOPROXY: "off"
      GOFLAGS: "-mod=readonly"
      TEST_DATABASE_URL: postgresql://identity_app:test@identity-db:5432/identity_db?sslmode=disable
    command: >
      sh -c 'test -z "$$(gofmt -l .)" && go vet ./... && go test -race -p 1 -count=1 ./...'

  web-deps:
    image: node:24-bookworm
    working_dir: /repo
    volumes:
      - ./:/repo
      - hospital_modules:/repo/apps/web-hospital/node_modules
      - platform_modules:/repo/apps/web-platform/node_modules
      - npm_cache:/root/.npm
    environment: { HOST_UID: "${HOST_UID:-0}", HOST_GID: "${HOST_GID:-0}" }
    command: >
      sh -c 'set -e; for d in apps/web-hospital apps/web-platform; do
      (cd $$d && npm install --no-audit --no-fund --prefer-offline);
      chown "$$HOST_UID:$$HOST_GID" $$d/package-lock.json 2>/dev/null || true; done'

  web-test:
    image: node:24-bookworm
    working_dir: /repo
    volumes:
      - ./:/repo
      - hospital_modules:/repo/apps/web-hospital/node_modules
      - platform_modules:/repo/apps/web-platform/node_modules
    networks: [offline]
    command: >
      sh -c 'set -e; for d in apps/web-hospital apps/web-platform; do
      (cd $$d && npm run lint && npm run format:check && npm run typecheck &&
      npm test && npm run build -- --outDir /tmp/dist --emptyOutDir); done'

  ai-deps:
    image: python:3.13-slim-bookworm
    working_dir: /repo
    volumes: ["./:/repo", "ai_venv:/venv"]
    command: >
      sh -c 'python -m venv /venv && /venv/bin/pip install -q -r services/ai/requirements.txt'

  ai-test:
    image: python:3.13-slim-bookworm
    working_dir: /repo
    volumes: ["./:/repo", "ai_venv:/venv"]
    networks: [offline]
    environment: { PYTHONDONTWRITEBYTECODE: "1" }
    command: >
      sh -c '/venv/bin/ruff check --no-cache services/ai tests &&
      /venv/bin/ruff format --no-cache --check services/ai tests &&
      cd services/ai && /venv/bin/python -m pytest -p no:cacheprovider'
EOF

  put infra/db/init-platform.sql <<'EOF'
-- LOCAL AND TEST ONLY. Production roles and passwords come from Terraform.
CREATE ROLE uhms_app      NOLOGIN NOBYPASSRLS;
CREATE ROLE uhms_exchange NOLOGIN NOBYPASSRLS;
CREATE ROLE uhms_patient  NOLOGIN NOBYPASSRLS;
CREATE ROLE uhms_auth     NOLOGIN NOBYPASSRLS;
CREATE ROLE uhms_platform NOLOGIN NOBYPASSRLS;
CREATE ROLE uhms_app_login      LOGIN PASSWORD 'test' IN ROLE uhms_app;
CREATE ROLE uhms_exchange_login LOGIN PASSWORD 'test' IN ROLE uhms_exchange;
CREATE ROLE uhms_patient_login  LOGIN PASSWORD 'test' IN ROLE uhms_patient;
CREATE ROLE uhms_auth_login     LOGIN PASSWORD 'test' IN ROLE uhms_auth;
CREATE ROLE uhms_platform_login LOGIN PASSWORD 'test' IN ROLE uhms_platform;
EOF

  write_contract
  write_vectors

  put README.md <<'EOF'
# UHMS v2 - Phase P0 (Foundation)

| Person    | Branch       | Builds                                        |
| --------- | ------------ | --------------------------------------------- |
| Abhishek  | p0/abhishek  | AI skeleton, compose, gateway, CI, e2e, merge |
| Ayush     | p0/ayush     | web-hospital, web-platform, UI tokens         |
| Tripti    | p0/tripti    | hospital API (NestJS, Prisma, RLS)            |
| Harshlata | p0/harshlata | identity and consent service (Go)             |

Needs: git, make, Docker with Compose v2 (on Windows use WSL).

1. `bash P0.sh` -> your name -> Start
2. Build the files listed in `docs/tasks/p0-<you>.md`
3. `make test`
4. `make submit` (pushes your branch; teammates are done here)
5. Abhishek: `make integrate`, then `make submit` on p0/integration (pushes main)
EOF
}

write_contract() {
  put docs/contracts/p0-api.md <<'EOF'
# P0 shared contract

Everyone builds against this file. Only Abhishek changes it (on p0/base).
Items marked (added) are not in the v2 TDR.

## Rules
- Base path `/api/v1`. JSON keys are snake_case. Lists: `?cursor&limit` -> `{items, next_cursor}`.
- Errors: `{"error":{"code","message","request_id"}}`. No stack traces or SQL.
- Creating POSTs require `Idempotency-Key`.
- Codes: VALIDATION_FAILED 422, UNAUTHENTICATED 401, ACCESS_DENIED 403, FEATURE_DISABLED 403,
  NOT_FOUND 404, RATE_LIMITED 429, FEATURE_APPROVAL_REQUIRED 409 (added),
  FEATURE_DEPENDENCY_MISSING 409 (added).
- JWT: RS256, 15 min, iss=uhms-identity, aud=uhms-api, claims sub, sub_type, tid, roles, sid, exp, jti.
- Refresh: rotated on use; reuse revokes the family. Staff 7 days, patient 30 days.
- Web refresh token is an HttpOnly, Secure, SameSite=Strict cookie plus CSRF header X-CSRF-Token.
- OTP: 6 digits, 5 min, 5 attempts, 3 sends per 15 min. Never reveal whether an account exists.
- No patient web portal (`web-public` removed). `otp_challenges.subject_type` is `patient|staff|nominee`
  and `purpose` is `login|password_reset|consent|nominee|referral_pdf_passcode` (no `public_viewer`/`public_result`).
  Non-app printed slips (`GET /patients/{id}/slip-pdf`) arrive in P3; encrypted PDF referral dispatches
  (`POST /referrals/{id}/dispatches`) arrive in P5.

## Who serves what
Gateway service name `gateway`, port 80. API `api:3000`, identity `identity:8443`, AI `ai:8000`.
Every service answers `GET /health` -> `{"status":"ok"}`.
Gateway paths `/health/api`, `/health/identity`, `/health/ai` proxy to them (added).

### identity (Harshlata)
- POST /auth/otp-challenges, POST /auth/otp-challenges/{id}/verifications  (patient)
- POST /auth/tokens, DELETE /auth/sessions/current
- GET /me/consents, POST /me/consents/{id}/approvals, DELETE /me/consents/{id}, POST /consents
- GET /.well-known/jwks.json (added; not under /api/v1)

### api (Tripti)
- POST /auth/staff-sessions {email,password,device_id} -> {access_token,expires_in} | {otp_challenge_id}
- POST /auth/staff-sessions/{otp_challenge_id}/verifications {code,device_id} -> tokens (added)
- POST /auth/platform-sessions {email,password} -> tokens (added)
- POST /auth/password-resets {email} -> 202; PUT /auth/password-resets/{token} {new_password} -> 204
- GET,POST /platform/tenants; GET (added), PATCH /platform/tenants/{id}
  item {tenant_id,name,tenant_type,deployment_model,plan,status,region,is_synthetic}
  POST also takes contact_email and creates the first hospital_admin (added)
  GET by id adds features[{feature_key,enabled,min_plan,depends_on,requires_regulatory_approval}]
- PUT /platform/tenants/{id}/features/{feature_key} {enabled}
- GET,POST /platform/regulatory-approvals {feature_key,reference_no,valid_from,valid_to} (added)
- GET /features -> {items:[feature_key]}
- GET,POST /facilities {id,name,hfr_id,address,region}
- GET,POST /departments {id,facility_id,name}; /wards {id,facility_id,department_id,name}
- GET,POST,PATCH /report-templates {id,kind,name,test_code,schema,body_template,is_active}
- GET,POST /staff-accounts, GET,PATCH /staff-accounts/{id}
  {staff_account_id,full_name,email,role_ids,facility_id,is_intern,hpr_id,is_active}
- GET /roles {id,name,permissions:[{resource,action,scope}]} (added)
- GET /audit-log?patient_id&actor_id&from&to
  item {id,actor_type,actor_id,patient_id,action,resource_type,resource_id,is_break_glass,reason,created_at}

## Internal (never exposed by the gateway)
mTLS per TDR 6.5. In local/test with MTLS_* unset, plain HTTP on the Docker network is allowed;
both services must refuse to start without mTLS when APP_ENV=production.
- POST /internal/access-decisions            resolve_access()
- POST /internal/tokens                      {subject_type,subject_id,tenant_id,roles,device_id} (added)
- POST /internal/otp-challenges              {subject_type,subject_id,purpose,destination} (added)
- POST /internal/otp-challenges/{id}/verify  {code} -> {subject_id,purpose} (added)
- POST /internal/subjects/{type}/{id}/revoke-sessions (added)
- PUT  /internal/tenants/{tenant_id}         {name,status} (added)
- POST /internal/patients                    {abha_number?,full_name,date_of_birth,gender,phone}
                                             -> {patient_id,abha_status} (added)

## Seeds
Roles: hospital_admin, doctor, intern, nurse, receptionist, bed_manager, lab_staff, pharmacist,
billing, emergency_staff, anaesthetist.
Features by plan: t1 registration queue consultation prescription billing;
t2 lab pharmacy beds nursing referrals; t3 icu ot radiology emergency inventory equipment rostering.
Flags: scribe, qr_scan, advanced_analytics, rx_safety_check*, ai_hints*  (* needs approval).
Dependencies (added): icu->beds, ot->beds, nursing->beds.

## resolve_access()
Request {patient_id, requester{subject_type,subject_id,tenant_id,roles}, resource_types[],
purpose, emergency_access_id?, sensitive_unlock_id?}
Response {granted, effective_scope, grant_id, grant_version,
allowed{resource_types,item_ids,source_tenant_ids}, denial_code, audit_entry_id, decision_token}
- granted=true if at least one requested type is allowed; `allowed` lists only those.
- decision_token: signed, 30 s, audience = source deployment.
- Test cases: services/identity-consent-go/testdata/resolve_access.conformance.json
- Open question (not tested): may a patient read their own sensitive records without an unlock?
  PDR section 11 says yes; TDR 3.2 step 7 does not say. Ask before implementing.
EOF
}

write_vectors() {
  put "$VECTORS" <<'EOF'
{
  "version": 1,
  "notes": "Symbols (P1, T1, S1) map to test UUIDs. Defaults: staff and tenant active, patient P1, requester = doctor S1 of T1, purpose treatment.",
  "cases": [
    {"name":"no_grant","resource_types":["summary"],"expect":{"granted":false,"denial_code":"NO_GRANT"}},
    {"name":"unknown_patient_looks_the_same","patient_id":"P_UNKNOWN","resource_types":["summary"],"expect":{"granted":false,"denial_code":"NO_GRANT"}},
    {"name":"pending_grant","grants":[{"scope":"full","status":"pending"}],"resource_types":["summary"],"expect":{"granted":false,"denial_code":"NO_GRANT"}},
    {"name":"revoked_grant","grants":[{"scope":"full","status":"revoked"}],"resource_types":["summary"],"expect":{"granted":false,"denial_code":"NO_GRANT"}},
    {"name":"past_expiry_still_marked_active","grants":[{"scope":"full","status":"active","expired_days_ago":1}],"resource_types":["summary"],"expect":{"granted":false,"denial_code":"NO_GRANT"}},
    {"name":"grant_for_other_tenant","grants":[{"tenant_id":"T2","scope":"full","status":"active"}],"resource_types":["summary"],"expect":{"granted":false,"denial_code":"NO_GRANT"}},
    {"name":"full_grant","grants":[{"scope":"full","status":"active"}],"resource_types":["summary","prescription","lab_result"],"expect":{"granted":true,"effective_scope":"full","allowed":["summary","prescription","lab_result"]}},
    {"name":"summary_only_filters","grants":[{"scope":"summary_only","status":"active"}],"resource_types":["summary","encounter"],"expect":{"granted":true,"effective_scope":"summary_only","allowed":["summary"]}},
    {"name":"summary_only_history","grants":[{"scope":"summary_only","status":"active"}],"resource_types":["encounter"],"expect":{"granted":false,"denial_code":"SCOPE_DOES_NOT_COVER"}},
    {"name":"selected_items_only","grants":[{"scope":"selected_records","status":"active","items":[{"resource_type":"document","resource_id":"D1"}]}],"resource_types":["summary","document","prescription"],"expect":{"granted":true,"effective_scope":"selected_records","allowed":["summary","document"],"item_ids":["D1"]}},
    {"name":"referral_open","grants":[{"scope":"referral_scoped","status":"active","referral_open":true,"items":[{"resource_type":"document","resource_id":"D1"}]}],"resource_types":["summary","document"],"expect":{"granted":true,"effective_scope":"referral_scoped","allowed":["summary","document"],"item_ids":["D1"]}},
    {"name":"referral_closed","grants":[{"scope":"referral_scoped","status":"active","referral_open":false,"items":[{"resource_type":"document","resource_id":"D1"}]}],"resource_types":["summary","document"],"expect":{"granted":true,"effective_scope":"referral_scoped","allowed":["summary"]}},
    {"name":"stale_standing_grant","grants":[{"scope":"full","grant_type":"standing","status":"active","last_visit_days_ago":181}],"resource_types":["summary","encounter"],"expect":{"granted":true,"effective_scope":"summary_only","allowed":["summary"]}},
    {"name":"standing_grant_exact_180_days","grants":[{"scope":"full","grant_type":"standing","status":"active","last_visit_days_ago":180}],"resource_types":["summary","encounter"],"expect":{"granted":true,"effective_scope":"full","allowed":["summary","encounter"]}},
    {"name":"widest_of_two_grants","grants":[{"scope":"summary_only","grant_type":"standing","status":"active"},{"scope":"full","grant_type":"session","status":"active"}],"resource_types":["encounter"],"expect":{"granted":true,"effective_scope":"full","allowed":["encounter"]}},
    {"name":"inactive_staff","staff_active":false,"grants":[{"scope":"full","status":"active"}],"resource_types":["summary"],"expect":{"granted":false,"denial_code":"REQUESTER_INACTIVE"}},
    {"name":"inactive_tenant","tenant_active":false,"grants":[{"scope":"full","status":"active"}],"resource_types":["summary"],"expect":{"granted":false,"denial_code":"TENANT_INACTIVE"}},
    {"name":"self_read","requester":{"subject_type":"patient","subject_id":"P1"},"purpose":"self","resource_types":["prescription"],"expect":{"granted":true,"effective_scope":"full","allowed":["prescription"]}},
    {"name":"self_other_patient","requester":{"subject_type":"patient","subject_id":"P2"},"purpose":"self","resource_types":["prescription"],"expect":{"granted":false,"denial_code":"NOT_SELF"}},
    {"name":"verified_nominee","requester":{"subject_type":"nominee","subject_id":"N1"},"purpose":"nominee","nominee":{"status":"verified","permissions":["view_records"]},"resource_types":["summary"],"expect":{"granted":true,"effective_scope":"full","allowed":["summary"]}},
    {"name":"nominee_missing_view_permission","requester":{"subject_type":"nominee","subject_id":"N1"},"purpose":"nominee","nominee":{"status":"verified","permissions":["receive_alerts"]},"resource_types":["summary"],"expect":{"granted":false,"denial_code":"NOMINEE_NOT_PERMITTED"}},
    {"name":"pending_nominee","requester":{"subject_type":"nominee","subject_id":"N1"},"purpose":"nominee","nominee":{"status":"pending","permissions":["view_records"]},"resource_types":["summary"],"expect":{"granted":false,"denial_code":"NOMINEE_NOT_PERMITTED"}},
    {"name":"emergency_valid","purpose":"emergency","emergency":{"staff_id":"S1","expires_in_minutes":30},"resource_types":["encounter"],"expect":{"granted":true,"effective_scope":"emergency","allowed":["encounter"]}},
    {"name":"emergency_expired","purpose":"emergency","emergency":{"staff_id":"S1","expires_in_minutes":-1},"resource_types":["encounter"],"expect":{"granted":false,"denial_code":"NO_EMERGENCY_ACCESS"}},
    {"name":"emergency_of_other_staff","purpose":"emergency","emergency":{"staff_id":"S2","expires_in_minutes":30},"resource_types":["encounter"],"expect":{"granted":false,"denial_code":"NO_EMERGENCY_ACCESS"}},
    {"name":"emergency_never_sensitive","purpose":"emergency","emergency":{"staff_id":"S1","expires_in_minutes":30},"resource_types":["sensitive"],"expect":{"granted":false,"denial_code":"SENSITIVE_NOT_ALLOWED"}},
    {"name":"sensitive_without_unlock","grants":[{"scope":"full","status":"active","includes_sensitive":["mental_health"]}],"resource_types":["sensitive"],"expect":{"granted":false,"denial_code":"SENSITIVE_UNLOCK_REQUIRED"}},
    {"name":"sensitive_intern","requester":{"subject_type":"staff","subject_id":"S1","tenant_id":"T1","roles":["intern"]},"unlock":{"category":"mental_health"},"grants":[{"scope":"full","status":"active","includes_sensitive":["mental_health"]}],"resource_types":["sensitive"],"expect":{"granted":false,"denial_code":"INTERN_EXCLUDED"}},
    {"name":"sensitive_not_in_grant","unlock":{"category":"mental_health"},"grants":[{"scope":"full","status":"active","includes_sensitive":[]}],"resource_types":["sensitive"],"expect":{"granted":false,"denial_code":"SENSITIVE_NOT_IN_GRANT"}},
    {"name":"sensitive_allowed","unlock":{"category":"mental_health"},"grants":[{"scope":"full","status":"active","includes_sensitive":["mental_health"]}],"resource_types":["sensitive"],"expect":{"granted":true,"effective_scope":"full","allowed":["sensitive"]}},
    {"name":"audit_write_fails","audit_fails":true,"grants":[{"scope":"full","status":"active"}],"resource_types":["summary"],"expect":{"granted":false,"denial_code":"AUDIT_WRITE_FAILED"}}
  ]
}
EOF
}

# =============================================================================
# TRIPTI - hospital API
# =============================================================================
seed_tripti() {
  local d=apps/hospital-api

  put $d/package.json <<'EOF'
{
  "name": "hospital-api",
  "version": "0.0.0",
  "private": true,
  "scripts": {
    "build": "tsc -p tsconfig.build.json",
    "start": "node dist/main.js",
    "lint": "eslint .",
    "format": "prettier --write .",
    "format:check": "prettier --check .",
    "typecheck": "tsc --noEmit",
    "test": "jest --runInBand",
    "db:deploy": "prisma migrate deploy",
    "db:seed": "tsx prisma/seed.ts"
  },
  "dependencies": {
    "@nestjs/common": "^11.1.0",
    "@nestjs/core": "^11.1.0",
    "@nestjs/platform-express": "^11.1.0",
    "@prisma/adapter-pg": "~7.10.1",
    "@prisma/client": "~7.10.1",
    "argon2": "^0.44.0",
    "jose": "^6.1.0",
    "pg": "^8.16.0",
    "pino": "^10.0.0",
    "reflect-metadata": "^0.2.2",
    "rxjs": "^7.8.2",
    "zod": "^4.1.0"
  },
  "devDependencies": {
    "@eslint/js": "^10.0.1",
    "@nestjs/testing": "^11.1.0",
    "@swc/core": "^1.15.0",
    "@swc/jest": "^0.2.39",
    "@types/express": "^5.0.0",
    "@types/jest": "^30.0.0",
    "@types/node": "^24.0.0",
    "@types/pg": "^8.15.0",
    "@types/supertest": "^6.0.0",
    "eslint": "^10.0.0",
    "jest": "^30.0.0",
    "prettier": "^3.6.0",
    "prisma": "~7.10.1",
    "supertest": "^7.1.0",
    "tsx": "^4.20.0",
    "typescript": "~6.0.3",
    "typescript-eslint": "^8.60.0"
  },
  "jest": {
    "testEnvironment": "node",
    "testMatch": [
      "<rootDir>/test/**/*.spec.ts"
    ],
    "transform": {
      "^.+\\.(t|j)s$": "@swc/jest"
    },
    "transformIgnorePatterns": [
      "/node_modules/(?!jose)"
    ]
  }
}
EOF

  put $d/.swcrc <<'EOF'
{
  "jsc": {
    "parser": { "syntax": "typescript", "decorators": true },
    "transform": { "legacyDecorator": true, "decoratorMetadata": true },
    "target": "es2023"
  },
  "module": { "type": "commonjs" }
}
EOF

  put $d/tsconfig.json <<'EOF'
{
  "compilerOptions": {
    "target": "es2023",
    "module": "nodenext",
    "moduleResolution": "nodenext",
    "strict": true,
    "experimentalDecorators": true,
    "emitDecoratorMetadata": true,
    "esModuleInterop": true,
    "skipLibCheck": true,
    "types": ["node", "jest"]
  },
  "include": ["src/**/*.ts", "test/**/*.ts", "prisma/**/*.ts"]
}
EOF

  put $d/tsconfig.build.json <<'EOF'
{
  "extends": "./tsconfig.json",
  "compilerOptions": { "rootDir": "src", "outDir": "dist" },
  "include": ["src/**/*.ts"]
}
EOF

  put $d/eslint.config.mjs <<'EOF'
import js from "@eslint/js";
import { defineConfig } from "eslint/config";
import tseslint from "typescript-eslint";

export default defineConfig(
  { ignores: ["dist/**", "src/generated/**"] },
  js.configs.recommended,
  tseslint.configs.recommended,
  {
    files: ["src/**/*.ts"],
    ignores: ["src/modules/tenancy/**"],
    rules: {
      "no-restricted-imports": [
        "error",
        {
          patterns: [
            {
              group: ["**/generated/prisma/**", "@prisma/client"],
              message: "Use the database service from the tenancy module.",
            },
          ],
        },
      ],
    },
  },
);
EOF

  put $d/.prettierignore <<'EOF'
dist
src/generated
package-lock.json
prisma/migrations
EOF

  put $d/prisma.config.ts <<'EOF'
import { defineConfig } from "prisma/config";

export default defineConfig({
  schema: "prisma/schema.prisma",
  migrations: { path: "prisma/migrations" },
  datasource: { url: process.env.MIGRATION_DATABASE_URL ?? "" },
});
EOF

  seed $d/Dockerfile <<'P'
Multi-stage build on node:24-bookworm(-slim). Build context is the REPO ROOT.
- Stage 1: copy apps/hospital-api, npm ci, npx prisma generate, npm run build.
- Stage 2: non-root user; dist, node_modules, prisma, prisma.config.ts; CMD node dist/main.js; port 3000.
- The runtime compose runs "npm run db:deploy && npm run db:seed" from this image, so keep what that needs.
DEBUGGING: # RUN echo "[DEBUG] node $(node -v)"
OFFLINE DOCKER TEST CASES:
- docker build -f apps/hospital-api/Dockerfile . succeeds
- the container does not run as root
P

  seed $d/prisma/schema.prisma <<'P'
generator client { provider "prisma-client", output "../src/generated/prisma", moduleFormat "cjs" }
datasource db { provider postgresql }  (URL lives in prisma.config.ts)
Models exactly as TDR 4.0 and 4.2, snake_case, UUID v7 ids, created_at/updated_at:
tenants, facilities, departments, wards, feature_catalogue, tenant_features, regulatory_approvals,
platform_admin_accounts, staff_login_directory, staff_accounts, staff_devices, roles,
role_permissions, staff_role_assignments, report_templates, audit_log_entries, outbox_events,
idempotency_keys, password_reset_tokens (added: id, staff_account_id, tenant_id, token_hash, expires_at, used_at).
[T] tables: tenant_id plus unique(tenant_id, id); foreign keys between them are composite.
DEBUGGING: // enable query logging only when APP_ENV=test
OFFLINE DOCKER TEST CASES:
- npx prisma generate succeeds with no network
- every [T] model has tenant_id and unique(tenant_id, id)
P

  seed $d/prisma/migrations/0001_init/migration.sql <<'P'
Create every table of schema.prisma, then add what Prisma cannot express (TDR 4.0.1):
- ENABLE and FORCE ROW LEVEL SECURITY on every tenant table, policy tenant_isolation TO uhms_app using
  current_setting('app.tenant_id', true); an unset context returns no rows.
- Roles already exist (infra/db/init-platform.sql). Only GRANT here. No runtime role owns a table.
- staff_login_directory readable only by uhms_auth. uhms_platform gets no grant on clinical tables.
- audit_log_entries: insert-only (REVOKE UPDATE, DELETE, TRUNCATE).
DEBUGGING: -- DO $$ BEGIN RAISE NOTICE '[DEBUG] rls applied'; END $$;
OFFLINE DOCKER TEST CASES:
- prisma migrate deploy succeeds on an empty database
- UPDATE on audit_log_entries as uhms_app_login fails
- SELECT on staff_accounts without app.tenant_id returns 0 rows
P

  seed $d/prisma/seed.ts <<'P'
Idempotent SYNTHETIC seed: system roles and permissions (PDR section 11), feature catalogue and
dependencies (contract), one platform admin from SEED_ADMIN_EMAIL / SEED_ADMIN_PASSWORD.
Refuse to run when APP_ENV=production. No demo login endpoints or patient directories.
DEBUGGING: // console.debug('[DEBUG] seeded roles', count)
OFFLINE DOCKER TEST CASES:
- running twice creates no duplicates
- exits non-zero when APP_ENV=production
P

  seed $d/src/main.ts <<'P'
Bootstrap NestJS 11 on port 3000 with global prefix api/v1 (GET /health stays unprefixed).
Register the error filter, request_id, and pino JSON logs with the fields in TDR 12 (no names or PII).
Refuse to start without MTLS_* when APP_ENV=production.
DEBUGGING: // logger.debug({ trace_id }, '[DEBUG] request')
OFFLINE DOCKER TEST CASES:
- GET /health returns 200 {"status":"ok"}
- an unknown route returns the standard error envelope
P

  seed $d/src/app.module.ts <<'P'
Wire modules tenancy, auth, audit and the messaging stubs; add *.module.ts files inside their folders.
Guard order (TDR 6.4): Authentication -> TenantContext -> FeatureFlag -> RolePermission -> handler.
A module reaches another module's data only through its service.
DEBUGGING: // console.debug('[DEBUG] modules loaded')
OFFLINE DOCKER TEST CASES:
- the testing module compiles with a stubbed identity client
P

  seed $d/src/common/errors.ts <<'P'
AppError(code, httpStatus, message) and a global exception filter producing the contract envelope.
Map Zod errors to VALIDATION_FAILED 422. Hide internal messages and SQL.
DEBUGGING: // logger.debug({ code, request_id }, '[DEBUG] error mapped')
OFFLINE DOCKER TEST CASES:
- a thrown database error returns 500 with no SQL text
- a bad body returns 422 VALIDATION_FAILED
P

  seed $d/src/common/guards.ts <<'P'
AuthGuard: verify RS256 JWT with the identity JWKS (cache by kid), check iss, aud, exp.
TenantContext: tid comes ONLY from the token, never from body, query or header.
FeatureGuard: disabled module -> 403 FEATURE_DISABLED. RolePermissionGuard: resource + action.
PlatformAdminGuard: sub_type platform_admin only; platform admins never reach tenant clinical routes.
DEBUGGING: // logger.debug({ sub_type, tid }, '[DEBUG] guard')
OFFLINE DOCKER TEST CASES:
- expired or wrong-audience token -> 401
- tenant_id sent in the body is ignored
- disabled feature -> 403 FEATURE_DISABLED
P

  seed $d/src/common/idempotency.ts <<'P'
Interceptor for creating POSTs using idempotency_keys (subject_id, key, request_hash, response, expires_at).
Same key and body replays the stored response; same key with a different body is rejected (422).
DEBUGGING: // logger.debug('[DEBUG] idempotent replay')
OFFLINE DOCKER TEST CASES:
- two identical POSTs create one row
P

  seed $d/src/modules/tenancy/database.service.ts <<'P'
The ONLY place that creates Prisma clients (ESLint enforces this), with @prisma/adapter-pg.
withTenant(tenantId, fn): transaction, then set_config('app.tenant_id', id, true), then fn(tx).
Separate pools for DATABASE_URL, AUTH_DATABASE_URL, PLATFORM_DATABASE_URL.
DEBUGGING: // logger.debug({ tenant_id }, '[DEBUG] tenant tx')
OFFLINE DOCKER TEST CASES:
- after withTenant ends, the pooled connection has no tenant context
- tenant A cannot insert a row for tenant B (WITH CHECK)
P

  seed $d/src/modules/tenancy/features.service.ts <<'P'
Effective features = catalogue filtered by plan, tenant_features, dependencies and approvals.
Disabling never deletes data. Changes take effect on the next request. GET /features.
DEBUGGING: // logger.debug({ tenant_id, feature_key }, '[DEBUG] feature check')
OFFLINE DOCKER TEST CASES:
- enabling ai_hints with no approval (non-synthetic tenant) -> 409 FEATURE_APPROVAL_REQUIRED
- enabling icu with beds off -> 409 FEATURE_DEPENDENCY_MISSING
P

  seed $d/src/modules/tenancy/platform.controller.ts <<'P'
Platform console API: tenants (list, create, detail, patch), feature toggle, regulatory approvals.
Create tenant: is_synthetic is immutable; create the first hospital_admin for contact_email; email a
set-password link through the stub; PUT /internal/tenants/{id} on identity. Audit every change.
DEBUGGING: // logger.debug({ tenant_id }, '[DEBUG] tenant created')
OFFLINE DOCKER TEST CASES:
- a hospital_admin token on /platform/* -> 403
- PATCH is_synthetic is rejected
P

  seed $d/src/modules/tenancy/admin.controller.ts <<'P'
Hospital Admin API: facilities, departments, wards, report-templates, roles (read), audit-log.
All through withTenant. Only hospital_admin may write.
DEBUGGING: // logger.debug({ tenant_id, resource }, '[DEBUG] admin write')
OFFLINE DOCKER TEST CASES:
- a nurse POSTing a ward -> 403
- tenant B never sees tenant A's facilities
P

  seed $d/src/modules/auth/auth.controller.ts <<'P'
staff-sessions, staff OTP verification, platform-sessions, password-resets (see contract).
Argon2id 19 MiB, 2 iterations, parallelism 1. New device -> OTP through identity; trusted devices in
staff_devices. Tokens are issued by identity (/internal/tokens), never signed here.
Same response for unknown email and wrong password. Reset token >= 128 random bits, stored hashed,
single use; success revokes all sessions. Web refresh cookie and CSRF per TDR 6.2 and 6.3.
DEBUGGING: // logger.debug('[DEBUG] login result', { otp_required })
OFFLINE DOCKER TEST CASES:
- wrong password and unknown email give identical responses
- new device returns otp_challenge_id and no token
- a used reset token fails the second time
P

  seed $d/src/modules/auth/staff.controller.ts <<'P'
staff-accounts list, detail, create, patch (roles, is_active, is_intern, hpr_id).
Keep staff_login_directory in step. Deactivating revokes sessions through identity. Audit changes.
DEBUGGING: // logger.debug({ staff_account_id }, '[DEBUG] staff changed')
OFFLINE DOCKER TEST CASES:
- a deactivated account cannot sign in
- duplicate email is rejected without revealing which tenant owns it
P

  seed $d/src/modules/auth/identity.client.ts <<'P'
Typed client for every /internal/* route in the contract (IDENTITY_SERVICE_URL, mTLS when set),
3 s timeout, fail closed. Export an interface so tests can inject a fake.
DEBUGGING: // logger.debug({ path, status }, '[DEBUG] identity call')
OFFLINE DOCKER TEST CASES:
- identity unreachable -> request is denied, never allowed
P

  seed $d/src/modules/audit/audit.service.ts <<'P'
record(tx, {actor_type, actor_id, patient_id?, action, resource_type?, resource_id?, metadata?})
written in the SAME transaction as the change. No update or delete method.
DEBUGGING: // logger.debug({ action }, '[DEBUG] audit')
OFFLINE DOCKER TEST CASES:
- if the audit insert fails, the change rolls back
P

  seed $d/src/integrations/messaging.stub.ts <<'P'
SmsProvider and EmailProvider interfaces with in-memory stubs for local and test.
Bodies carry no clinical text. Production must fail to start if only stubs are configured.
DEBUGGING: // console.debug('[DEBUG] stub message queued', { template })
OFFLINE DOCKER TEST CASES:
- the stub records template and recipient and makes no network call
P

  seed $d/test/isolation.spec.ts <<'P'
Jest against the real platform-db. Create two tenants; for EVERY table with tenant_id assert that
tenant A's context returns none of B's rows, and that no context returns zero rows.
Fail the test if a tenant table has no RLS policy (read pg_class and pg_policies).
Include a pooled-connection context leak test. Connect as uhms_app_login, not the owner.
DEBUGGING: // console.debug('[DEBUG] checking table', table)
OFFLINE DOCKER TEST CASES:
- all of the above pass with no network
P

  seed $d/test/auth.spec.ts <<'P'
Supertest with a fake identity client: login, OTP branch, password reset, deactivated staff, JWT guard.
DEBUGGING: // console.debug('[DEBUG] status', res.status)
OFFLINE DOCKER TEST CASES:
- every case listed in auth.controller.ts and guards.ts
P

  seed $d/test/admin.spec.ts <<'P'
Supertest: platform tenant creation, feature dependencies and approvals, role permissions, audit rows.
DEBUGGING: // console.debug('[DEBUG] body', res.body)
OFFLINE DOCKER TEST CASES:
- every case listed in platform.controller.ts and features.service.ts
P
}

# =============================================================================
# HARSHLATA - identity and consent (Go)
# =============================================================================
seed_harshlata() {
  local d=services/identity-consent-go

  put $d/go.mod <<'EOF'
module github.com/uhms/identity-consent-go

go 1.27
EOF

  put $d/.golangci.yml <<'EOF'
version: "2"
linters:
  default: standard
formatters:
  enable:
    - gofmt
    - goimports
EOF

  seed $d/Dockerfile <<'P'
Build on golang:1.27-bookworm, static binary /app/identity, minimal non-root runtime. Port 8443.
Build context is the REPO ROOT. Copy migrations too: "/app/identity migrate up" must work.
DEBUGGING: # RUN go version && echo "[DEBUG] building identity"
OFFLINE DOCKER TEST CASES:
- docker build -f services/identity-consent-go/Dockerfile . succeeds
P

  seed $d/cmd/identity/main.go <<'P'
Subcommands: serve (default) and "migrate up|down" (golang-migrate). Env: IDENTITY_DATABASE_URL,
JWT_PRIVATE_KEY_PATH, OTP_HMAC_SECRET, MTLS_*, APP_ENV. zap JSON logs (no PII). Graceful shutdown.
Libraries: chi, pgx/v5, golang-migrate, zap, testify, golang-jwt/jwt/v5.
Refuse to start without mTLS in production.
DEBUGGING: // logger.Debug("[DEBUG] config loaded")
OFFLINE DOCKER TEST CASES:
- missing required env exits non-zero with a clear message
P

  seed $d/internal/httpapi/router.go <<'P'
chi router for GET /health, the public identity routes and /internal/* routes in the contract.
Standard error envelope, request_id, rate limits, traceparent. Keep handlers thin.
DEBUGGING: // logger.Debug("[DEBUG] request", zap.String("path", path))
OFFLINE DOCKER TEST CASES:
- GET /health returns 200
- an unknown route returns the error envelope
P

  seed $d/migrations/0001_init.up.sql <<'P'
identity_db tables exactly as TDR 4.1: patient_identities, patient_devices, tenant_registry,
consent_grants, consent_grant_items, nominees, dependent_profiles, otp_challenges (plus claims JSONB, added),
refresh_tokens, emergency_accesses, sensitive_unlocks, identity_audit_entries (insert-only;
REVOKE UPDATE, DELETE, TRUNCATE).
Enforce otp_challenges subject_type ENUM (patient|staff|nominee) and purpose ENUM
(login|password_reset|consent|nominee|referral_pdf_passcode) — NO public_viewer or public_result.
(share_tokens and nfc_cards land in P1.)
Include the partial unique index on consent_grants and all CHECK constraints
(including emergency_accesses expires_at <= created_at + interval '60 minutes').
DEBUGGING: -- DO $$ BEGIN RAISE NOTICE '[DEBUG] identity schema'; END $$;
OFFLINE DOCKER TEST CASES:
- migrate up then down then up succeeds
- UPDATE on identity_audit_entries fails
- inserting public_viewer into otp_challenges fails
P

  seed $d/migrations/0001_init.down.sql <<'P'
Drop everything created by the up migration, in dependency order.
DEBUGGING: -- DO $$ BEGIN RAISE NOTICE '[DEBUG] identity schema dropped'; END $$;
OFFLINE DOCKER TEST CASES:
- no identity tables remain after down
P

  seed $d/internal/identity/patients.go <<'P'
Create or find a patient (POST /internal/patients): UUID v7, unique abha_number, phone NOT unique
(families share phones). abha_status verified | pending | temporary; follow merged_into_id.
DEBUGGING: // logger.Debug("[DEBUG] patient resolved", zap.String("patient_id", id))
OFFLINE DOCKER TEST CASES:
- same abha_number twice returns the same patient
- two patients may share a phone
P

  seed $d/internal/abdm/abha.go <<'P'
ABHA provider interface (V3) with a stub for local and test. ABDM unavailable -> status pending.
No real network calls in P0. The stub must be impossible to select when APP_ENV=production.
DEBUGGING: // logger.Debug("[DEBUG] abha stub verify")
OFFLINE DOCKER TEST CASES:
- unavailable provider yields pending, not an error
P

  seed $d/internal/tokens/jwt.go <<'P'
Sign RS256 access tokens with the claims in the contract; publish JWKS with kid; support rotation.
DEBUGGING: // logger.Debug("[DEBUG] token issued", zap.String("sub_type", t))
OFFLINE DOCKER TEST CASES:
- token verifies against the published JWKS and expires in 15 minutes
P

  seed $d/internal/tokens/refresh.go <<'P'
Opaque >= 128-bit refresh tokens, stored as SHA-256, rotated on use, family revocation on reuse.
POST /auth/tokens, DELETE /auth/sessions/current, revoke-sessions for a subject.
DEBUGGING: // logger.Debug("[DEBUG] rotated", zap.String("family_id", f))
OFFLINE DOCKER TEST CASES:
- reusing a rotated token revokes the whole family
P

  seed $d/internal/tokens/otp.go <<'P'
6 digits from crypto/rand, stored as HMAC-SHA-256, 5 minute life, 5 attempts, 3 sends per 15 minutes.
Constant-time compare. Public patient flow and internal staff flow (see contract).
The response never reveals whether an account exists. Never log codes.
DEBUGGING: // logger.Debug("[DEBUG] otp challenge", zap.String("purpose", p))
OFFLINE DOCKER TEST CASES:
- sixth attempt is locked; expired code fails; fourth send is 429
P

  seed $d/internal/notify/sms.go <<'P'
SmsSender interface plus an in-memory stub for local and test. No clinical content.
DEBUGGING: // logger.Debug("[DEBUG] sms stub")
OFFLINE DOCKER TEST CASES:
- stub captures the message and opens no socket
P

  seed $d/internal/consent/grants.go <<'P'
Request (pending), approve (patient only), revoke, list. Statuses pending -> active -> revoked or
expired. Bump version on each change. Idempotency-Key plus the partial unique index stop duplicates.
Rate limit staff requests per tenant. Audit in the same transaction.
DEBUGGING: // logger.Debug("[DEBUG] grant state", zap.String("grant_id", g))
OFFLINE DOCKER TEST CASES:
- staff cannot activate a grant
- concurrent duplicate requests create one pending grant
P

  seed $d/internal/access/resolve.go <<'P'
resolve_access() exactly as TDR 3.2 and the contract:
1 requester and tenant active; 2 self / nominee; 3 emergency row; 4 active unexpired grants FOR SHARE;
5 standing grant idle > 180 days acts as summary_only; 6 scope matrix; 7 sensitive rules;
8 audit in the same transaction, deny if it fails; 9 signed decision_token (30 s).
Never cache decisions. Inject the clock and the audit writer for tests.
DEBUGGING: // logger.Debug("[DEBUG] decision", zap.Bool("granted", ok), zap.String("code", c))
OFFLINE DOCKER TEST CASES:
- every case in testdata/resolve_access.conformance.json
- a revoke committed during a read denies the next decision
P

  seed $d/internal/access/resolve_test.go <<'P'
Table-driven test that loads ../../testdata/resolve_access.conformance.json and runs every case against
identity-db (TEST_DATABASE_URL). Do NOT edit the JSON file. Add the revoke-during-read test.
DEBUGGING: // t.Logf("[DEBUG] case %s", tc.Name)
OFFLINE DOCKER TEST CASES:
- the test fails if the file holds zero cases
P

  seed $d/internal/audit/audit.go <<'P'
Insert-only writer for identity_audit_entries, taking the caller's pgx.Tx.
No update or delete methods; migration revokes UPDATE, DELETE, TRUNCATE on the table.
DEBUGGING: // logger.Debug("[DEBUG] audit", zap.String("action", a))
OFFLINE DOCKER TEST CASES:
- denied and granted decisions both write one row
P

  seed $d/internal/tokens/tokens_test.go <<'P'
Tests for JWT claims, refresh rotation and reuse, OTP limits.
DEBUGGING: // t.Log("[DEBUG] tokens")
OFFLINE DOCKER TEST CASES:
- all cases listed in jwt.go, refresh.go and otp.go
P

  seed $d/internal/consent/grants_test.go <<'P'
Tests for the grant lifecycle against identity-db.
DEBUGGING: // t.Log("[DEBUG] consent")
OFFLINE DOCKER TEST CASES:
- all cases listed in grants.go
P
}

# =============================================================================
# AYUSH - web apps
# =============================================================================
web_tooling() { # web_tooling <app-dir> <name>
  put "$1/package.json" <<EOF
{
  "name": "$2",
  "version": "0.0.0",
  "private": true,
  "type": "module",
  "scripts": {
    "dev": "vite",
    "build": "vite build",
    "lint": "eslint .",
    "format": "prettier --write .",
    "format:check": "prettier --check .",
    "typecheck": "tsc --noEmit",
    "test": "vitest run"
  },
  "dependencies": {
    "@tanstack/react-query": "^5.90.0",
    "react": "^19.2.0",
    "react-dom": "^19.2.0",
    "react-hook-form": "^7.65.0",
    "react-router": "^7.9.0",
    "zod": "^4.1.0",
    "zustand": "^5.0.0"
  },
  "devDependencies": {
    "@eslint/js": "^10.0.1",
    "@tailwindcss/vite": "^4.3.0",
    "@testing-library/dom": "^10.4.0",
    "@testing-library/react": "^16.3.0",
    "@types/react": "^19.2.0",
    "@types/react-dom": "^19.2.0",
    "@vitejs/plugin-react": "^6.0.0",
    "eslint": "^10.0.0",
    "jsdom": "^27.0.0",
    "prettier": "^3.6.0",
    "tailwindcss": "^4.3.0",
    "typescript": "~6.0.3",
    "typescript-eslint": "^8.60.0",
    "vite": "^8.0.0",
    "vitest": "^5.0.0"
  }
}
EOF

  put "$1/tsconfig.json" <<'EOF'
{
  "compilerOptions": {
    "target": "es2023",
    "lib": ["es2023", "dom", "dom.iterable"],
    "module": "esnext",
    "moduleResolution": "bundler",
    "jsx": "react-jsx",
    "strict": true,
    "noEmit": true,
    "skipLibCheck": true,
    "types": ["vite/client"]
  },
  "include": ["src", "tests", "vite.config.ts"]
}
EOF

  put "$1/vite.config.ts" <<'EOF'
/// <reference types="vitest/config" />
import tailwindcss from "@tailwindcss/vite";
import react from "@vitejs/plugin-react";
import { defineConfig } from "vite";

export default defineConfig({
  plugins: [react(), tailwindcss()],
  server: { proxy: { "/api": "http://localhost:80" } },
  test: { environment: "jsdom", include: ["tests/**/*.test.tsx"] },
});
EOF

  put "$1/eslint.config.js" <<'EOF'
import js from "@eslint/js";
import { defineConfig } from "eslint/config";
import tseslint from "typescript-eslint";

export default defineConfig(
  { ignores: ["dist/**"] },
  js.configs.recommended,
  tseslint.configs.recommended,
);
EOF

  put "$1/.prettierignore" <<'EOF'
dist
package-lock.json
EOF
}

seed_ayush() {
  local h=apps/web-hospital p=apps/web-platform a
  web_tooling $h web-hospital
  web_tooling $p web-platform

  seed packages/ui-tokens/theme.css <<'P'
Tailwind 4 @theme tokens (UI plan section 7, Proposed): primary #0B5C8E, secondary #0F766E,
success #15803D, warning #B45309, error #B91C1C, info #1D4ED8, neutral #475569,
exceptional #7E22CE, surface #F8FAFC, text #0F172A. Noto Sans and Noto Sans Mono with system
fallbacks (no CDN fonts). Base 14px, 4px spacing grid.
DEBUGGING: /* outline: 1px dashed red;  temporary layout debug */
OFFLINE DOCKER TEST CASES:
- both web apps build and use these tokens
P

  for a in $h $p; do
    seed $a/Dockerfile <<'P'
Build with node:24-bookworm, serve static files with nginx:stable-alpine on port 80 (listen 80; SPA fallback).
Build context is the REPO ROOT (copy packages/ui-tokens too). No external CDN font/script URLs.
DEBUGGING: # RUN echo "[DEBUG] building web"
OFFLINE DOCKER TEST CASES:
- docker build from the repo root succeeds
P
    seed $a/index.html <<'P'
Vite entry: lang="en", viewport meta, title, <div id="root">, module script /src/main.tsx.
DEBUGGING: a comment marking the mount node
OFFLINE DOCKER TEST CASES:
- vite build succeeds and references no external URL
P
    seed $a/src/index.css <<'P'
@import "tailwindcss"; then @import "../../../packages/ui-tokens/theme.css"; visible focus styles.
DEBUGGING: /* temporary outline helper */
OFFLINE DOCKER TEST CASES:
- build output contains the token colours
P
  done

  seed $h/src/main.tsx <<'P'
React 19 root with QueryClientProvider, router and index.css.
DEBUGGING: // if (import.meta.env.DEV) console.debug('[DEBUG] app start')
OFFLINE DOCKER TEST CASES:
- app renders the sign-in screen when signed out
P

  seed $h/src/app/routes.tsx <<'P'
Routes: sign-in, otp, forgot and set password, admin screens, access-denied, feature-disabled,
not-found. Guard by session, role and GET /features.
NO patient web routes (patients use mobile-patient exclusively).
DEBUGGING: // console.debug('[DEBUG] route guard', path)
OFFLINE DOCKER TEST CASES:
- a disabled module's route shows "feature disabled"
- signed-out users are redirected to sign-in
P

  seed $h/src/app/api.ts <<'P'
Fetch wrapper for /api/v1: access token in memory only, refresh cookie, X-CSRF-Token,
Idempotency-Key on creating POSTs, parse the error envelope, one refresh retry on 401.
Zod schemas for every response in the contract.
DEBUGGING: // console.debug('[DEBUG] api', method, path, status)
OFFLINE DOCKER TEST CASES:
- tokens never reach localStorage or sessionStorage
P

  seed $h/src/app/session.ts <<'P'
Zustand session store (user, roles, facility). Lock after 10 idle minutes and clear screens.
DEBUGGING: // console.debug('[DEBUG] session state')
OFFLINE DOCKER TEST CASES:
- fake timers: 10 idle minutes locks the app
P

  seed $h/src/components/Layout.tsx <<'P'
Left sidebar showing only modules enabled AND permitted, top bar (facility, sync state, alerts),
main area, right drawer. Collapsible 768-1279px, single column below 768px. Keyboard accessible.
DEBUGGING: // console.debug('[DEBUG] visible nav', items)
OFFLINE DOCKER TEST CASES:
- a nurse does not see admin navigation
P

  seed $h/src/components/StatusBadge.tsx <<'P'
Badge with text AND icon AND colour (mandatory for WCAG 2.1 AA), following UI plan section 6:
green (final/active), amber (waiting/caution), red (stop/act now), blue (in motion/info),
grey (inactive), purple (break-glass / sensitive unlock), and dashed outline (AI draft / suggested hint).
DEBUGGING: // console.debug('[DEBUG] unknown status', status)
OFFLINE DOCKER TEST CASES:
- every badge has readable text for screen readers
P

  seed $h/src/features/auth/SignInPage.tsx <<'P'
Email and password with react-hook-form and Zod; go to OTP when otp_challenge_id is returned.
Generic error text.
DEBUGGING: // console.debug('[DEBUG] otp required')
OFFLINE DOCKER TEST CASES:
- OTP branch navigates to the OTP screen
P

  seed $h/src/features/auth/OtpPage.tsx <<'P'
6-digit input, 5 minute countdown, resend limit 3 per 15 minutes, locked state after 5 wrong codes.
DEBUGGING: // console.debug('[DEBUG] otp attempts', n)
OFFLINE DOCKER TEST CASES:
- locked state appears after 5 failures
P

  seed $h/src/features/auth/PasswordPages.tsx <<'P'
Forgot password (always the same success message) and set password from the reset link.
DEBUGGING: // console.debug('[DEBUG] reset submitted')
OFFLINE DOCKER TEST CASES:
- message is identical for any email
P

  seed $h/src/features/system/SystemPages.tsx <<'P'
AccessDenied, FeatureDisabled, NotFound and IdleLock screens.
DEBUGGING: // console.debug('[DEBUG] system page')
OFFLINE DOCKER TEST CASES:
- each has a heading and a way back
P

  seed $h/src/features/admin/FacilitiesPage.tsx <<'P'
Facilities, departments and wards: list with cursor paging and create forms.
DEBUGGING: // console.debug('[DEBUG] facilities', data?.items.length)
OFFLINE DOCKER TEST CASES:
- loading, empty and error states render
P

  seed $h/src/features/admin/StaffPages.tsx <<'P'
Staff list with filters and staff form (roles, facility, intern flag, HPR ID, active).
DEBUGGING: // console.debug('[DEBUG] staff form values changed')
OFFLINE DOCKER TEST CASES:
- invalid email blocks submit
P

  seed $h/src/features/admin/RolesPage.tsx <<'P'
Read-only roles and permission table from GET /roles.
DEBUGGING: // console.debug('[DEBUG] roles', data)
OFFLINE DOCKER TEST CASES:
- table has column headers
P

  seed $h/src/features/admin/ModulesPage.tsx <<'P'
Enabled modules for this tenant from GET /features, grouped by T1/T2/T3 (including rostering) and
regulatory-gated flags (rx_safety_check, ai_hints). Toggling is done in the platform console.
DEBUGGING: // console.debug('[DEBUG] features', items)
OFFLINE DOCKER TEST CASES:
- disabled modules are not listed as enabled
P

  seed $h/src/features/admin/ReportTemplatesPage.tsx <<'P'
List, create and edit lab or radiology report templates (analytes, units, reference ranges).
DEBUGGING: // console.debug('[DEBUG] template saved')
OFFLINE DOCKER TEST CASES:
- a template without a name cannot be saved
P

  seed $h/src/features/admin/AuditLogPage.tsx <<'P'
Audit log with patient, actor and date filters; break-glass entries carry a purple badge.
DEBUGGING: // console.debug('[DEBUG] audit filters', filters)
OFFLINE DOCKER TEST CASES:
- filters are sent as query parameters
P

  seed $h/tests/auth.test.tsx <<'P'
Vitest + Testing Library with mocked fetch: sign-in, OTP branch, locked OTP, idle lock, route guards.
DEBUGGING: // screen.debug()
OFFLINE DOCKER TEST CASES:
- all cases listed in the auth and routes files
P

  seed $h/tests/admin.test.tsx <<'P'
Admin screens: empty, error, validation and permission-based navigation.
DEBUGGING: // screen.debug()
OFFLINE DOCKER TEST CASES:
- all cases listed in the admin files
P

  seed $p/src/main.tsx <<'P'
Platform console root: providers, router, sidebar. Platform admins only. NO clinical screens.
DEBUGGING: // console.debug('[DEBUG] console start')
OFFLINE DOCKER TEST CASES:
- signed out shows sign-in
P

  seed $p/src/api.ts <<'P'
Same rules as the hospital api.ts, for /auth/platform-sessions and /platform/*. Zod schemas.
DEBUGGING: // console.debug('[DEBUG] api', path, status)
OFFLINE DOCKER TEST CASES:
- 409 feature errors surface a readable message
P

  seed $p/src/features/SignInPage.tsx <<'P'
Platform admin email and password sign-in with a generic error.
DEBUGGING: // console.debug('[DEBUG] platform sign-in')
OFFLINE DOCKER TEST CASES:
- wrong credentials show the generic error
P

  seed $p/src/features/TenantListPage.tsx <<'P'
Tenant table with status badges and cursor paging.
DEBUGGING: // console.debug('[DEBUG] tenants', data?.items.length)
OFFLINE DOCKER TEST CASES:
- empty and loading states render
P

  seed $p/src/features/CreateTenantPage.tsx <<'P'
Form: name, tenant_type, deployment_model, plan, region, contact_email, is_synthetic (with a note that
it cannot be changed later).
DEBUGGING: // console.debug('[DEBUG] create tenant')
OFFLINE DOCKER TEST CASES:
- required fields block submit
P

  seed $p/src/features/TenantDetailPage.tsx <<'P'
Details, status and plan change, feature toggles showing dependency and approval errors.
DEBUGGING: // console.debug('[DEBUG] toggle', feature_key)
OFFLINE DOCKER TEST CASES:
- FEATURE_APPROVAL_REQUIRED leaves the toggle off with an explanation
P

  seed $p/src/features/ApprovalsPage.tsx <<'P'
List and add regulatory approvals.
DEBUGGING: // console.debug('[DEBUG] approvals')
OFFLINE DOCKER TEST CASES:
- valid_to before valid_from is rejected
P

  seed $p/tests/tenants.test.tsx <<'P'
Vitest + Testing Library: list, create validation, feature toggle errors.
DEBUGGING: // screen.debug()
OFFLINE DOCKER TEST CASES:
- all cases listed in the platform pages
P
}

# =============================================================================
# ABHISHEK - AI skeleton, wiring, integration tests
# =============================================================================
seed_abhishek() {
  local d=services/ai

  put $d/requirements.txt <<'EOF'
fastapi>=0.120,<1
uvicorn>=0.38,<1
pydantic>=2.12,<3
httpx>=0.28,<1
structlog>=25.4
pytest>=9,<10
ruff>=0.17,<0.18
EOF

  put $d/pyproject.toml <<'EOF'
[tool.ruff]
target-version = "py313"
line-length = 100

[tool.ruff.lint]
select = ["E", "F", "I", "B", "UP"]

[tool.ruff.format]
quote-style = "double"
indent-style = "space"

[tool.pytest.ini_options]
pythonpath = ["."]
testpaths = ["tests"]
EOF

  seed $d/app/main.py <<'P'
FastAPI skeleton only (no models in P0): GET /health -> {"status":"ok"}. structlog JSON logs.
The AI service holds NO database credentials and must not import a database driver.
DEBUGGING: # log.debug("[DEBUG] health called")
OFFLINE DOCKER TEST CASES:
- /health returns 200
P

  seed $d/tests/test_health.py <<'P'
pytest with fastapi TestClient for /health.
DEBUGGING: # print("[DEBUG]", response.json())
OFFLINE DOCKER TEST CASES:
- 200 and {"status": "ok"}
P

  seed $d/Dockerfile <<'P'
python:3.13-slim-bookworm, install requirements, non-root, uvicorn on 8000.
Build context is the REPO ROOT.
DEBUGGING: # RUN echo "[DEBUG] building ai"
OFFLINE DOCKER TEST CASES:
- docker build -f services/ai/Dockerfile . succeeds
P

  seed docker-compose.yml <<'P'
Runtime stack used by "make e2e" (project uhms-e2e, env file .env.example). Services:
gateway (nginx, only published port), api, identity, ai, platform-db (pgvector pg18, mounting
infra/db/init-platform.sql), identity-db (postgres:18), valkey (valkey/valkey:9), web-hospital,
web-platform (NO web-public / patient web service), and one-shot api-migrate (db:deploy + db:seed),
identity-migrate, keygen (RSA key into a volume). Healthchecks everywhere so "up --wait" works;
dependents use service_completed_successfully. Pin images by digest once verified. No secrets in the file.
DEBUGGING: # LOG_LEVEL: debug
OFFLINE DOCKER TEST CASES:
- docker compose config -q passes
- up --wait reaches healthy
P

  seed .env.example <<'P'
Every variable docker-compose.yml needs, with SAFE LOCAL DUMMY values (e2e uses this file as is),
including APP_ENV=local, SEED_ADMIN_EMAIL, SEED_ADMIN_PASSWORD. Never a real secret.
DEBUGGING: # LOG_LEVEL=debug
OFFLINE DOCKER TEST CASES:
- compose config has no unset-variable warnings
P

  seed infra/nginx/nginx.conf <<'P'
Route /api/v1 paths to identity or api as listed in the contract, /.well-known/jwks.json to identity,
/health/{api,identity,ai} to each service. NEVER route /internal/. Basic rate limits and headers.
DEBUGGING: # error_log /dev/stderr debug;
OFFLINE DOCKER TEST CASES:
- GET /internal/access-decisions through the gateway returns 404
P

  seed tests/integration/test_p0_flow.py <<'P'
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
P

  seed .github/workflows/ci.yml <<'P'
GitHub Actions on pushes to p0/** and main and on PRs:
- make test-* for the areas present (lint, format check, typecheck, unit, RLS isolation, conformance JSON)
- advisory sqlfluff lint on SQL migrations using .sqlfluff
- blocking check rejecting web-public, public_result, public_viewer, or demo flags in production builds
- make e2e on p0/integration and main
- Semgrep and Trivy scans. Pin actions by commit SHA.
DEBUGGING: # run: docker compose version
OFFLINE DOCKER TEST CASES:
- the workflow file passes YAML validation
P

  seed docs/TESTING_GUIDE.md <<'P'
How to run make test, make e2e, make test-isolation, make test-consent and read failures;
what each branch owns; how to resolve merge conflicts during integration.
Cross-link docs/DEV_TOOLS_GUIDE.md for the full command reference (make, Windows dev.ps1,
linters, pre-commit, sqlfluff, Docker, and Git for Windows SHA-256 push tip).
DEBUGGING: list useful "docker compose logs" commands
OFFLINE DOCKER TEST CASES:
- every command in the guide runs as written
P
}

# =============================================================================
# ACTIONS
# =============================================================================
write_tasks() {
  local f="docs/tasks/$PHASE-$WHO.md" s
  mkdir -p docs/tasks
  {
    printf '# P0 tasks - %s\n\nBranch: `%s/%s`\n\n## Files you build (%s)\n\n' \
      "$WHO" "$PHASE" "$WHO" "${#SEEDED[@]}"
    for s in "${SEEDED[@]}"; do printf -- '- [ ] %s\n' "$s"; done
    cat <<'EOF'

## How to work

1. Open a file. The block at the top is its prompt.
2. Give your LLM that prompt plus `docs/contracts/p0-api.md`.
3. Replace the whole prompt block with real code.
4. Stay inside your own folders.

## Test

    make test      # lint + tests + image build  (Windows: .\dev.ps1 test)
    make check     # local verification gate     (Windows: .\dev.ps1 check)
    make fmt       # auto-format                 (Windows: .\dev.ps1 fmt)
    make help      # all shortcuts (full guide: docs/DEV_TOOLS_GUIDE.md)

## Submit

    make submit    # tests, commits, then pushes your branch
EOF
    if [[ $WHO == "$LEAD" ]]; then
      cat <<'EOF'

## Integration (after all teammates have pushed)

    make submit      # first push your own branch
    make integrate   # merges every branch into p0/integration and runs all tests + e2e
    make submit      # on p0/integration: tests again, then pushes main and tag p0

To share a fix with everyone early, commit it on p0/base and push.
EOF
    fi
  } >"$f"
}

guide() {
  local f="docs/tasks/$PHASE-$WHO.md"
  echo
  echo "====================================================="
  echo " Milestone P0 seeded - branch $PHASE/$WHO is ready"
  echo "====================================================="
  echo " Files to build:"
  sed -n 's/^- \[.\] /   /p' "$f"
  echo
  echo " Task sheet : $f"
  echo " Test       : make test"
  echo " Submit     : make submit    (pushes your branch)"
  if [[ $WHO == "$LEAD" ]]; then
    echo " Then       : make integrate, then make submit (pushes main)"
  else
    echo " After a successful submit, your part of P0 is done."
  fi
  echo "====================================================="
}

create_base() {
  say "Creating $BASE (done once, by $LEAD)"
  if [[ -z $(git ls-remote --heads origin) ]]; then
    if ! git rev-parse -q --verify HEAD >/dev/null; then
      git symbolic-ref HEAD refs/heads/main
      git commit -q --allow-empty -m "chore: initial commit"
    fi
    git push -q origin HEAD:refs/heads/main
    fetch
  fi
  remote_has main || die "origin has no 'main' branch."
  if local_has "$BASE"; then
    git checkout -q "$BASE"
  else
    git checkout -q -b "$BASE" --no-track origin/main
    TOOLS=()
    write_base
    git add -f -- "${TOOLS[@]}"
    git diff --cached --quiet || git commit -q -m "chore(p0): shared tooling, contract and seed script"
  fi
  git push -q -u origin "$BASE" || die "Could not push $BASE."
  fetch
}

do_start() {
  local branch="$PHASE/$WHO"
  fetch
  ensure_clean
  if ! remote_has "$BASE"; then
    [[ $WHO == "$LEAD" ]] || die "$BASE does not exist yet. Ask $LEAD to run Start first."
    create_base
  fi

  if local_has "$branch"; then
    git checkout -q "$branch"
    say "Resumed existing branch $branch"
  elif remote_has "$branch"; then
    git checkout -q -b "$branch" --track "origin/$branch"
    say "Downloaded your branch $branch"
  else
    git checkout -q -b "$branch" --no-track "origin/$BASE"
    say "Seeding your prompt files"
    SEEDED=()
    TOOLS=()
    "seed_$WHO"
    write_tasks
    git add -f -- "${SEEDED[@]}" ${TOOLS[@]+"${TOOLS[@]}"} "docs/tasks/$PHASE-$WHO.md"
    git commit -q -m "chore($PHASE): seed tasks for $WHO"
  fi

  if ! contains "origin/$BASE"; then
    say "Getting the latest shared files"
    git merge -q --no-edit "origin/$BASE" || die "Merge conflict with $BASE. Fix it, then git commit."
  fi
  guide
}

do_test() {
  local branch
  branch=$(current_branch)
  need_docker
  if [[ $branch == "$INTEG" && $WHO == "$LEAD" ]]; then
    make test-integration
  elif [[ $branch == "$PHASE/$WHO" ]]; then
    make "test-$WHO"
  else
    die "You are on '$branch'. Run Start first to switch to $PHASE/$WHO."
  fi
}

submit_branch() {
  local branch="$PHASE/$WHO"
  need_docker
  fetch
  check_ownership
  git add -A
  git diff --cached --quiet || git commit -q -m "feat($PHASE): $WHO work"
  if ! contains "origin/$BASE"; then
    git merge -q --no-edit "origin/$BASE" || die "Merge conflict with $BASE. Fix it, commit, submit again."
  fi

  say "Testing your part"
  make "test-$WHO" || die "Tests failed. Nothing was pushed. Fix and submit again."

  check_ownership
  git add -A # lock files made by the test run
  git diff --cached --quiet || git commit -q -m "chore($PHASE): lock dependencies ($WHO)"
  git push -u origin "$branch" || die "Push failed. Run 'git pull --rebase' on $branch and submit again."

  echo
  echo "====================================================="
  echo " All tests passed. $branch is now online."
  if [[ $WHO == "$LEAD" ]]; then
    echo " When all teammates have pushed: make integrate"
  else
    echo " Your task for P0 is DONE. Tell $LEAD."
  fi
  echo "====================================================="
}

check_all_merged() {
  local m
  for m in $TEAM; do
    remote_has "$PHASE/$m" || die "$PHASE/$m has not been pushed."
    contains "origin/$PHASE/$m" || die "$PHASE/$m has new commits. Run Integrate again."
  done
  contains "origin/$BASE" || die "$BASE has new commits. Run Integrate again."
}

submit_main() {
  [[ $WHO == "$LEAD" ]] || die "Only $LEAD can push main."
  need_docker
  ensure_clean
  fetch
  if ! contains origin/main; then
    git merge --no-ff --no-edit origin/main || die "Conflict with main. Fix it, commit, submit again."
  fi
  check_all_merged

  say "Final test of the whole phase"
  make test-integration || die "Tests failed. main was NOT changed."
  ensure_clean

  git push origin "HEAD:refs/heads/$INTEG" || die "Could not push $INTEG."
  git push origin HEAD:refs/heads/main ||
    die "main rejected the push (moved, or protected). If protected, open a pull request from $INTEG."
  git tag -f "$PHASE" >/dev/null
  git push origin "refs/tags/$PHASE" || warn "Tag $PHASE already exists online; not moved."

  echo
  echo "====================================================="
  echo " Milestone P0 complete. main is updated. Next: P1."
  echo "====================================================="
}

do_submit() {
  local branch
  branch=$(current_branch)
  if [[ $branch == "$INTEG" ]]; then
    submit_main
  elif [[ $branch == "$PHASE/$WHO" ]]; then
    submit_branch
  else
    die "You are on '$branch'. Submit from $PHASE/$WHO."
  fi
}

do_integrate() {
  local m ref missing=""
  [[ $WHO == "$LEAD" ]] || die "Only $LEAD integrates."
  need_docker
  ensure_clean
  fetch
  for m in $TEAM; do
    remote_has "$PHASE/$m" || missing+=" $m"
  done
  [[ -z $missing ]] || die "Still waiting for:$missing"

  if local_has "$INTEG"; then
    git checkout -q "$INTEG"
    if remote_has "$INTEG"; then
      git merge -q --no-edit "origin/$INTEG" || die "Conflict. Fix, git commit, run Integrate again."
    fi
  elif remote_has "$INTEG"; then
    git checkout -q -b "$INTEG" --track "origin/$INTEG"
  else
    git checkout -q -b "$INTEG" --no-track "origin/$BASE"
  fi

  for ref in "$BASE" $(for m in $TEAM; do echo "$PHASE/$m"; done); do
    say "Merging $ref"
    git merge --no-ff --no-edit "origin/$ref" ||
      die "Conflict while merging $ref. Fix files, git add, git commit, then run Integrate again."
  done

  say "Testing the integrated phase (unit, lint, images, end-to-end)"
  make test-integration ||
    die "Integration tests failed. Fix on $INTEG, commit, and run Integrate again."

  git add -A
  git diff --cached --quiet || git commit -q -m "chore($PHASE): integration fixes"
  git push -q -u origin "$INTEG" || die "Could not push $INTEG."

  echo
  echo "====================================================="
  echo " Integration passed. You are on $INTEG."
  echo " To publish to main: make submit"
  echo "====================================================="
}

main() {
  local who=${1:-} action=${2:-} root
  SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/$(basename "${BASH_SOURCE[0]}")"
  need git
  root=$(git rev-parse --show-toplevel 2>/dev/null) ||
    die "Run this inside the cloned project: git clone <repo-url> && cd <repo> && bash P0.sh"
  cd "$root"
  git remote get-url origin >/dev/null 2>&1 || die "No 'origin' remote: git remote add origin <repo-url>"
  git config user.email >/dev/null || die "Set git identity: git config --global user.name / user.email"

  if [[ -z $who ]]; then
    menu "Who are you?" \
      "Abhishek  - integration, testing, merge to main" \
      "Ayush     - UI" \
      "Tripti    - backend: hospital API (NestJS)" \
      "Harshlata - backend: identity and consent (Go)"
    who=$(first_word_lower "$CHOICE")
  fi
  WHO=$(first_word_lower "$who")
  case $WHO in
    abhishek | ayush | tripti | harshlata) ;;
    *) die "Unknown name '$who'." ;;
  esac

  if [[ -z $action ]]; then
    local options=(
      "Start     - create my branch and task files"
      "Test      - lint and test my part"
      "Submit    - test, and push if everything passes"
    )
    [[ $WHO == "$LEAD" ]] && options+=("Integrate - merge all P0 branches and test")
    menu "What do you want to do?" "${options[@]}"
    action=$(first_word_lower "$CHOICE")
  fi

  case $action in
    start) do_start ;;
    test) do_test ;;
    submit) do_submit ;;
    integrate) do_integrate ;;
    *) die "Unknown action '$action' (start | test | submit | integrate)." ;;
  esac
}

main "$@"; exit $?
