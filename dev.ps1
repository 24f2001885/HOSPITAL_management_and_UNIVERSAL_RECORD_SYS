<#
.SYNOPSIS
  UHMS v2 Windows PowerShell dev tools wrapper (mirrors Makefile shortcuts).
.EXAMPLE
  .\dev.ps1 help
  .\dev.ps1 setup
  .\dev.ps1 test
  .\dev.ps1 lint
  .\dev.ps1 check
  .\dev.ps1 test-isolation
  .\dev.ps1 test-consent
  .\dev.ps1 push -Branch main
#>
param(
    [Parameter(Position = 0)]
    [string]$Task = "help",
    [string]$Msg = "",
    [string]$Branch = ""
)

$ErrorActionPreference = "Stop"

# Prefer full Git for Windows over MinGit to avoid "-c: applet not found" on SHA-256 pushes.
$GitExe = "C:\Users\ACER\AppData\Local\Programs\Git\cmd\git.exe"
if (-not (Test-Path $GitExe)) {
    $GitExe = "git"
}

$RepoRoot = (& $GitExe rev-parse --show-toplevel 2>$null)
if (-not $RepoRoot) {
    $RepoRoot = (Get-Location).Path
}
Set-Location $RepoRoot

$DC = @("compose", "-f", "docker-compose.test.yml")
$E2E = @("compose", "-p", "uhms-e2e", "--env-file", ".env.example", "-f", "docker-compose.yml")

function Get-PythonExe {
    if (Get-Command python -ErrorAction SilentlyContinue) { return "python" }
    if (Get-Command python3 -ErrorAction SilentlyContinue) { return "python3" }
    throw "Python is not installed or not on PATH."
}

function Get-GitBash {
    $candidates = @(
        "C:\Users\ACER\AppData\Local\Programs\Git\bin\bash.exe",
        "C:\Program Files\Git\bin\bash.exe"
    )
    foreach ($c in $candidates) {
        if (Test-Path $c) { return $c }
    }
    if (Get-Command bash -ErrorAction SilentlyContinue) { return "bash" }
    throw "Git Bash (bash.exe) not found. Install Git for Windows or use WSL."
}

function Get-Who {
    $b = (& $GitExe rev-parse --abbrev-ref HEAD).Trim()
    if ($b -match '^p0/(.+)$') { return $matches[1] }
    return $b
}

function Invoke-Checked {
    param([string]$Exe, [string[]]$ArgList)
    & $Exe @ArgList
    if ($LASTEXITCODE -ne 0) {
        exit $LASTEXITCODE
    }
}

switch ($Task.ToLower()) {
    "help" {
        Write-Host @"
UHMS v2 Windows Dev Tools (.\dev.ps1 <task>)

Shortcuts:
  help              Show this list
  setup             Create .env from .env.example
  install           Install deps in Docker (api, identity, web, ai)
  hooks             Install pre-commit git hooks
  hooks-run         Run pre-commit on all files
  check             Run tests + lint + format + build for current p0/<name> branch
  ci-local          Offline CI gate (all components + compose + no web-public check)
  clean             Remove test containers/volumes and Python caches

Lint & Format:
  lint              Run lint for current branch role
  lint-ci           Run blocking lint across all 4 stacks
  fmt               Auto-format current branch role
  fmt-check         Check formatting across all 4 stacks
  sql-lint          Run sqlfluff on SQL migrations (requires local sqlfluff)

Testing (offline Docker):
  test              Run test target for current p0/<name> branch
  test-api          Hospital API (NestJS + Prisma + RLS + build)
  test-identity     Identity & Consent (Go + golangci-lint + conformance + build)
  test-web          Web apps (web-hospital + web-platform; no patient web)
  test-ai           AI service (FastAPI + Ruff + pytest + build)
  test-isolation    Two-tenant PostgreSQL RLS isolation spec
  test-consent      Go resolve_access.conformance.json suite
  test-all          Run all 4 component suites
  e2e               Start uhms-e2e stack and run tests/integration

Docker & DB:
  up                Start dev stack (docker compose up -d --build --wait)
  down              Stop dev stack
  logs              Follow all logs
  logs-api          Follow api logs
  logs-identity     Follow identity logs
  logs-ai           Follow ai logs
  db-migrate        Create Prisma migration (use -Msg "name")
  db-upgrade        Apply Prisma + Go migrations
  seed              Run idempotent synthetic seed (non-production only)
  prod-config       Validate docker-compose.yml

Git & Phase Script:
  status            git status -sb + last 5 commits
  tags              List release tags
  push              Push using full Git for Windows (use -Branch main)
  submit            Run P0.sh submit for current branch
  integrate         Run P0.sh abhishek integrate
"@
    }

    "setup" {
        if (-not (Test-Path ".env") -and (Test-Path ".env.example")) {
            Copy-Item ".env.example" ".env"
            Write-Host "Created .env from .env.example"
        } else {
            Write-Host ".env already exists or .env.example is missing."
        }
    }

    "install" {
        Invoke-Checked "docker" ($DC + @("run", "--rm", "api-deps"))
        Invoke-Checked "docker" ($DC + @("run", "--rm", "identity-deps"))
        Invoke-Checked "docker" ($DC + @("run", "--rm", "web-deps"))
        Invoke-Checked "docker" ($DC + @("run", "--rm", "ai-deps"))
    }

    "hooks" {
        $py = Get-PythonExe
        Invoke-Checked $py @("-m", "pre_commit", "install")
    }

    "hooks-run" {
        $py = Get-PythonExe
        Invoke-Checked $py @("-m", "pre_commit", "run", "--all-files")
    }

    "status" {
        Invoke-Checked $GitExe @("status", "-sb")
        Invoke-Checked $GitExe @("log", "-n", "5", "--oneline")
    }

    "tags" {
        Invoke-Checked $GitExe @("tag", "-l", "--sort=-creatordate")
    }

    "push" {
        $target = if ($Branch) { $Branch } else { (& $GitExe rev-parse --abbrev-ref HEAD).Trim() }
        Write-Host "Pushing $target using $GitExe ..."
        Invoke-Checked $GitExe @("push", "origin", $target)
    }

    "sql-lint" {
        if (Get-Command sqlfluff -ErrorAction SilentlyContinue) {
            Invoke-Checked "sqlfluff" @("lint", "--config", ".sqlfluff", "apps/hospital-api/prisma/migrations", "services/identity-consent-go/migrations")
        } else {
            Write-Host "sqlfluff is not installed locally. Install with: pip install sqlfluff"
        }
    }

    "test-api" {
        $bash = Get-GitBash
        Invoke-Checked $bash @("scripts/check-seeds.sh", "tripti")
        Invoke-Checked "docker" ($DC + @("run", "--rm", "api-deps"))
        Invoke-Checked "docker" ($DC + @("run", "--rm", "api-test"))
        Invoke-Checked "docker" @("build", "-q", "-f", "apps/hospital-api/Dockerfile", ".")
    }

    "test-identity" {
        $bash = Get-GitBash
        Invoke-Checked $bash @("scripts/check-seeds.sh", "harshlata")
        Invoke-Checked "docker" ($DC + @("run", "--rm", "identity-deps"))
        Invoke-Checked "docker" ($DC + @("run", "--rm", "identity-lint"))
        Invoke-Checked "docker" ($DC + @("run", "--rm", "identity-test"))
        Invoke-Checked "docker" @("build", "-q", "-f", "services/identity-consent-go/Dockerfile", ".")
    }

    "test-web" {
        $bash = Get-GitBash
        Invoke-Checked $bash @("scripts/check-seeds.sh", "ayush")
        Invoke-Checked "docker" ($DC + @("run", "--rm", "web-deps"))
        Invoke-Checked "docker" ($DC + @("run", "--rm", "web-test"))
        Invoke-Checked "docker" @("build", "-q", "-f", "apps/web-hospital/Dockerfile", ".")
        Invoke-Checked "docker" @("build", "-q", "-f", "apps/web-platform/Dockerfile", ".")
    }

    "test-ai" {
        $bash = Get-GitBash
        Invoke-Checked $bash @("scripts/check-seeds.sh", "abhishek")
        Invoke-Checked "docker" ($DC + @("run", "--rm", "ai-deps"))
        Invoke-Checked "docker" ($DC + @("run", "--rm", "ai-test"))
        Invoke-Checked "docker" ($E2E + @("config", "-q"))
        Invoke-Checked "docker" @("build", "-q", "-f", "services/ai/Dockerfile", ".")
    }

    "test-isolation" {
        Invoke-Checked "docker" ($DC + @("run", "--rm", "api-deps"))
        Invoke-Checked "docker" ($DC + @("run", "--rm", "api-test", "sh", "-c", "npx prisma generate && npx prisma migrate deploy && npm test -- test/isolation.spec.ts"))
    }

    "test-consent" {
        Invoke-Checked "docker" ($DC + @("run", "--rm", "identity-deps"))
        Invoke-Checked "docker" ($DC + @("run", "--rm", "identity-test", "sh", "-c", "go test -race -count=1 ./internal/access/..."))
    }

    "test-all" {
        & $PSCommandPath "test-identity"
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
        & $PSCommandPath "test-api"
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
        & $PSCommandPath "test-web"
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
        & $PSCommandPath "test-ai"
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    }

    "check" {
        & $PSCommandPath "test"
    }

    "test" {
        $who = Get-Who
        switch ($who) {
            "tripti"    { & $PSCommandPath "test-api" }
            "harshlata" { & $PSCommandPath "test-identity" }
            "ayush"     { & $PSCommandPath "test-web" }
            "abhishek"  { & $PSCommandPath "test-ai" }
            "integration" {
                & $PSCommandPath "test-all"
                if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
                & $PSCommandPath "e2e"
            }
            default { throw "Not on a p0/<name> branch (current: $who). Run test-api | test-identity | test-web | test-ai | test-all." }
        }
    }

    "lint" {
        $who = Get-Who
        switch ($who) {
            "tripti" {
                Invoke-Checked "docker" ($DC + @("run", "--rm", "api-deps"))
                Invoke-Checked "docker" ($DC + @("run", "--rm", "--no-deps", "api-test", "npm", "run", "lint"))
            }
            "harshlata" {
                Invoke-Checked "docker" ($DC + @("run", "--rm", "identity-deps"))
                Invoke-Checked "docker" ($DC + @("run", "--rm", "identity-lint"))
            }
            "ayush" {
                Invoke-Checked "docker" ($DC + @("run", "--rm", "web-deps"))
                Invoke-Checked "docker" ($DC + @("run", "--rm", "web-test", "sh", "-c", "set -e; for d in apps/web-*; do (cd `$d && npm run lint); done"))
            }
            "abhishek" {
                Invoke-Checked "docker" ($DC + @("run", "--rm", "ai-deps"))
                Invoke-Checked "docker" ($DC + @("run", "--rm", "ai-test", "/venv/bin/ruff", "check", "services/ai", "tests"))
            }
            default { & $PSCommandPath "lint-ci" }
        }
    }

    "lint-ci" {
        Invoke-Checked "docker" ($DC + @("run", "--rm", "api-deps"))
        Invoke-Checked "docker" ($DC + @("run", "--rm", "--no-deps", "api-test", "npm", "run", "lint"))
        Invoke-Checked "docker" ($DC + @("run", "--rm", "identity-deps"))
        Invoke-Checked "docker" ($DC + @("run", "--rm", "identity-lint"))
        Invoke-Checked "docker" ($DC + @("run", "--rm", "web-deps"))
        Invoke-Checked "docker" ($DC + @("run", "--rm", "web-test", "sh", "-c", "set -e; for d in apps/web-*; do (cd `$d && npm run lint); done"))
        Invoke-Checked "docker" ($DC + @("run", "--rm", "ai-deps"))
        Invoke-Checked "docker" ($DC + @("run", "--rm", "ai-test", "/venv/bin/ruff", "check", "--select=E9,F63,F7,F82", "services/ai", "tests"))
    }

    "fmt" {
        $who = Get-Who
        switch ($who) {
            "tripti" {
                Invoke-Checked "docker" ($DC + @("run", "--rm", "api-deps"))
                Invoke-Checked "docker" ($DC + @("run", "--rm", "--no-deps", "api-test", "npm", "run", "format"))
            }
            "harshlata" {
                Invoke-Checked "docker" ($DC + @("run", "--rm", "identity-deps"))
                Invoke-Checked "docker" ($DC + @("run", "--rm", "identity-lint", "golangci-lint", "fmt"))
            }
            "ayush" {
                Invoke-Checked "docker" ($DC + @("run", "--rm", "web-deps"))
                Invoke-Checked "docker" ($DC + @("run", "--rm", "web-test", "sh", "-c", "set -e; for d in apps/web-*; do (cd `$d && npm run format); done"))
            }
            "abhishek" {
                Invoke-Checked "docker" ($DC + @("run", "--rm", "ai-deps"))
                Invoke-Checked "docker" ($DC + @("run", "--rm", "ai-test", "/venv/bin/ruff", "format", "services/ai", "tests"))
            }
            default { throw "Not on a p0/<name> branch (current: $who)." }
        }
    }

    "fmt-check" {
        Invoke-Checked "docker" ($DC + @("run", "--rm", "--no-deps", "api-test", "npm", "run", "format:check"))
        Invoke-Checked "docker" ($DC + @("run", "--rm", "identity-lint", "golangci-lint", "fmt", "--diff"))
        Invoke-Checked "docker" ($DC + @("run", "--rm", "web-test", "sh", "-c", "set -e; for d in apps/web-*; do (cd `$d && npm run format:check); done"))
        Invoke-Checked "docker" ($DC + @("run", "--rm", "ai-test", "/venv/bin/ruff", "format", "--no-cache", "--check", "services/ai", "tests"))
    }

    "ci-local" {
        & $PSCommandPath "test-all"
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
        Invoke-Checked "docker" ($E2E + @("config", "-q"))
        $targets = @("apps", "services", "infra", "docker-compose.yml") | Where-Object { Test-Path $_ }
        if ($targets.Count -gt 0) {
            $hits = Select-String -Path (Get-ChildItem -Path $targets -Recurse -File -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName) -Pattern "web-public|public_result|public_viewer" -ErrorAction SilentlyContinue
            if ($hits) {
                $hits | ForEach-Object { Write-Host "  FORBIDDEN: $($_.Path):$($_.LineNumber)" -ForegroundColor Red }
                throw "Removed patient-web artifact detected!"
            }
        }
        Write-Host "Offline CI gate passed." -ForegroundColor Green
    }

    "e2e" {
        Invoke-Checked "docker" ($E2E + @("up", "-d", "--build", "--wait"))
        try {
            $mount = "${RepoRoot}:/repo"
            & docker run --rm --network uhms-e2e_default -v $mount -w /repo -e BASE_URL=http://gateway -e PYTHONDONTWRITEBYTECODE=1 python:3.13-slim-bookworm sh -c "pip install -q -r services/ai/requirements.txt && python -m pytest -p no:cacheprovider tests/integration"
            $rc = $LASTEXITCODE
        } finally {
            & docker @E2E down -v
        }
        exit $rc
    }

    "up"            { Invoke-Checked "docker" ($E2E + @("up", "-d", "--build", "--wait")) }
    "down"          { Invoke-Checked "docker" ($E2E + @("down")) }
    "logs"          { Invoke-Checked "docker" ($E2E + @("logs", "-f")) }
    "logs-api"      { Invoke-Checked "docker" ($E2E + @("logs", "-f", "api")) }
    "logs-identity" { Invoke-Checked "docker" ($E2E + @("logs", "-f", "identity")) }
    "logs-ai"       { Invoke-Checked "docker" ($E2E + @("logs", "-f", "ai")) }
    "prod-config"   { Invoke-Checked "docker" ($E2E + @("config", "-q")) }
    "seed"          { Invoke-Checked "docker" ($E2E + @("run", "--rm", "api", "npm", "run", "db:seed")) }

    "db-migrate" {
        if (-not $Msg) { throw 'Provide migration name: .\dev.ps1 db-migrate -Msg "add_table"' }
        Invoke-Checked "docker" ($E2E + @("run", "--rm", "api", "npx", "prisma", "migrate", "dev", "--name", $Msg))
    }

    "db-upgrade" {
        Invoke-Checked "docker" ($E2E + @("run", "--rm", "api", "npm", "run", "db:deploy"))
        Invoke-Checked "docker" ($E2E + @("run", "--rm", "identity", "/app/identity", "migrate", "up"))
    }

    "submit" {
        $bash = Get-GitBash
        $who = Get-Who
        if ($who -eq "integration") { $who = "abhishek" }
        Invoke-Checked $bash @("scripts/P0.sh", $who, "submit")
    }

    "integrate" {
        $bash = Get-GitBash
        Invoke-Checked $bash @("scripts/P0.sh", "abhishek", "integrate")
    }

    "clean" {
        Invoke-Checked "docker" ($DC + @("down", "-v", "--remove-orphans"))
        Get-ChildItem -Recurse -Directory -Force -Include "__pycache__", ".pytest_cache", ".ruff_cache" -ErrorAction SilentlyContinue |
            Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
        Write-Host "Cleaned test volumes and Python caches."
    }

    default {
        Write-Host "Unknown task '$Task'. Run '.\dev.ps1 help'." -ForegroundColor Yellow
        exit 1
    }
}
