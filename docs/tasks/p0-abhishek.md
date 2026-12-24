# P0 tasks - abhishek

Branch: `p0/abhishek`

## Files you build (9)

- [ ] services/ai/app/main.py
- [ ] services/ai/tests/test_health.py
- [ ] services/ai/Dockerfile
- [ ] docker-compose.yml
- [ ] .env.example
- [ ] infra/nginx/nginx.conf
- [ ] tests/integration/test_p0_flow.py
- [ ] .github/workflows/ci.yml
- [ ] docs/TESTING_GUIDE.md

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

## Integration (after all teammates have pushed)

    make submit      # first push your own branch
    make integrate   # merges every branch into p0/integration and runs all tests + e2e
    make submit      # on p0/integration: tests again, then pushes main and tag p0

To share a fix with everyone early, commit it on p0/base and push.
