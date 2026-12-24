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
