# MASTER PROJECT BLUEPRINT: Unified Hospital Management & Health Records System (UHMS)

> Milestone numbering note: this blueprint uses `P0`–`P14` for build/sprint sequencing (the convention this project's own tooling — seed scripts, milestone testing — expects). Each `P` milestone maps 1:1 onto the PDR's own `M0`–`M14` milestones; nothing here re-scopes or reorders the PDR's plan, it just gives it the directory structure and Git/Docker mechanics to build against.

## 1. Unified Directory Structure

UHMS is not a single-stack app — the TDR specifies a NestJS hospital-local monolith, a Go national service, a self-hosted Medplum FHIR facade, a Python aggregation pipeline, a React web portal, a React Native mobile app, and Terraform/Kubernetes infra, all sharing one wire contract. The tree below is a monorepo reflecting the **final, national-scale state** (post-M13), with every folder traceable to a specific TDR section.

```
uhms/
├── docker-compose.yml                     # hospital-local stack — Postgres, Redis, NestJS API, Nginx, outbox-worker
├── docker-compose.national.dev.yml        # local emulation of the national layer for dev (CockroachDB, Kafka, Cassandra single-node)
├── .env.example                           # mirrors TDR §16
├── .github/
│   └── workflows/
│       ├── ci-hospital-api.yml            # lint → unit → build → SAST → Trivy → deploy
│       ├── ci-identity-consent-go.yml
│       ├── ci-web-portal.yml
│       ├── ci-mobile-app.yml
│       └── ci-analytics-pipeline.yml
│
├── apps/
│   ├── hospital-api/                      # NestJS modular monolith (TDR §2.1, §4.1)
│   │   ├── src/
│   │   │   ├── main.ts
│   │   │   ├── modules/
│   │   │   │   ├── identity/              # PatientIdentity, ABHA integration
│   │   │   │   ├── consent/               # HospitalTuple, resolve_access() (pre-M7 in-process copy)
│   │   │   │   ├── appointments/
│   │   │   │   ├── prescriptions/         # Prescription, PrescriptionVersion
│   │   │   │   ├── lab/                   # LabTestOrder, LabTestResult
│   │   │   │   ├── beds/                  # Bed, Admission, VitalsLog, DischargeSummary
│   │   │   │   ├── referrals/
│   │   │   │   ├── billing/               # BillingRecord, BillingLineItem
│   │   │   │   ├── sensitive-records/     # dedicated `sensitive` schema access
│   │   │   │   ├── notifications/
│   │   │   │   ├── support-tickets/
│   │   │   │   └── audit/                 # AuditLogEntry (insert-only)
│   │   │   ├── common/
│   │   │   │   ├── guards/                # RolePermissionGuard, SensitiveAccessGuard, BreakGlassGuard (TDR §6.4-6.5)
│   │   │   │   ├── interceptors/          # trace_id propagation (TDR §12.4)
│   │   │   │   └── dto/
│   │   │   └── prisma/
│   │   │       ├── schema.prisma          # every table in TDR §4.1
│   │   │       └── migrations/
│   │   └── test/
│   │       ├── unit/
│   │       ├── integration/               # Testcontainers: Postgres, Redis, Kafka
│   │       └── contract/                  # Pact suite — replayed against identity-consent-go from M7 (TDR §3.5, §10)
│   │
│   ├── web-portal/                        # React 18 + TS + Vite + Tailwind (TDR §7.1)
│   │   ├── src/
│   │   │   ├── components/
│   │   │   ├── layouts/
│   │   │   │   ├── SidebarLayout.tsx      # staff/admin roles (Design Plan §2)
│   │   │   │   └── TopNavLayout.tsx       # patient web
│   │   │   ├── pages/
│   │   │   │   ├── public/
│   │   │   │   ├── patient/
│   │   │   │   ├── clinical-staff/
│   │   │   │   ├── nursing-ward/
│   │   │   │   ├── diagnostics-pharmacy/
│   │   │   │   ├── front-desk-billing/
│   │   │   │   ├── emergency/
│   │   │   │   ├── hospital-admin/
│   │   │   │   ├── platform-admin/
│   │   │   │   └── analyst/
│   │   │   ├── store/                     # Zustand stores
│   │   │   └── api/                       # consumes packages/api-client
│   │   └── tests/                         # Playwright E2E (TDR §10)
│   │
│   └── mobile-app/                        # React Native 0.74 (TDR §7.2)
│       ├── src/
│       │   ├── screens/
│       │   │   ├── patient/                # primary experience
│       │   │   └── staff-companion/        # lightweight Doctor/Nurse ward-round subset
│       │   ├── navigation/                 # bottom-tab nav
│       │   ├── nfc/                        # react-native-nfc-manager wrapper
│       │   ├── qr/                         # scan + generate
│       │   └── api/
│       └── tests/                          # Detox E2E
│
├── services/
│   ├── identity-consent-go/                # National Identity/Consent service, Go 1.22 (TDR §2.2, §3, §4.2 — from P7)
│   │   ├── cmd/identity-consent/main.go
│   │   ├── internal/
│   │   │   ├── resolveaccess/              # resolve_access() — the flagship algorithm (TDR §3)
│   │   │   ├── tuples/
│   │   │   ├── consentartefacts/           # ABDM Consent Artefact handling
│   │   │   ├── onboarding/                 # HospitalOnboardingRequest, Terraform trigger
│   │   │   └── platform/                   # PlatformAdminAccount, HipHiuCredential, mTLSCertificate
│   │   ├── migrations/                     # golang-migrate SQL against CockroachDB
│   │   └── test/
│   │       └── conformance/                # resolve_access.conformance.json vectors (TDR §3.5)
│   │
│   ├── fhir-facade/                        # Medplum deployment + custom logic (TDR §2.2, §4.5 — from P9)
│   │   └── mappings/                       # PatientIdentity→Patient, PrescriptionVersion→MedicationRequest, etc.
│   │
│   └── analytics-pipeline/                 # M14 aggregation job (TDR §11.7 — P14)
│       ├── jobs/
│       │   └── aggregate_health_stats.py   # k-anonymity enforcement at write time
│       └── tests/
│
├── packages/
│   └── api-client/                         # shared generated TS client + Zod schemas — web + mobile (TDR §7.2)
│
├── infra/
│   ├── terraform/
│   │   ├── modules/
│   │   │   ├── hospital-onboarding/        # per-hospital provisioning (TDR §9.3 — from P12)
│   │   │   ├── national-eks/               # two-region EKS (TDR §9.2 — from P7/P11)
│   │   │   └── mtls-pki/                   # internal PKI issuance/rotation
│   │   └── environments/
│   │       ├── pilot/
│   │       └── national/
│   ├── kubernetes/
│   │   └── helm/
│   │       ├── identity-consent-go/
│   │       ├── fhir-facade/
│   │       ├── kafka/                      # Strimzi operator config
│   │       └── cassandra/                  # or scylla — TDR §15 pending decision
│   └── docker/
│       └── hospital-local/
│           └── Dockerfile
│
└── docs/
    ├── uhms-unified-project-definition-report.md
    ├── uhms-technical-design-report.md
    ├── ui-ux-design-plan.md
    └── master-project-blueprint.md          # this file
```

## 2. Git + Docker Workflow

- **One feature branch per milestone**, named `feature/pN-short-slug` (e.g. `feature/p2-clinical-core`, `feature/p7-identity-extraction`).
- **Docker Compose is the local gate.** `docker compose up` must succeed cleanly (no crash-looping containers) before any commit lands on a milestone branch — hospital-local features against `docker-compose.yml`, national-layer features (P7+) additionally against `docker-compose.national.dev.yml`.
- **Definition of "done" for a milestone branch, before it can merge:**
  1. `npm run test` / `go test ./...` (unit) passes inside the container, not just on a local machine.
  2. `npm run test:e2e` (Testcontainers integration) passes.
  3. `npx prisma migrate deploy` (or `migrate up` for the Go service) applies cleanly against a fresh container.
  4. If the branch touches `identity/`, `consent/`, or `identity-consent-go/`: the `resolve_access.conformance.json` suite passes against **both** implementations (TDR §3.5) — this is non-negotiable from P7 onward, since it's the concrete backward-compatibility gate.
  5. If the branch touches a FHIR-mapped resource (from P9): the ABDM FHIR validator container run passes.
- **Commit message convention:** `<type>(pN): <description>` — e.g. `feat(p3): add lab result verification endpoint`, `fix(p7): correct tuple shard key on cross-shard read`, `test(p2): add prescription versioning conformance cases`.
- **No hospital-facing API contract change ships without updating `packages/api-client`** in the same PR — the generated client is the single source of truth both frontends compile against, so a drift here is a silent breakage, not a loud one.

## 3. Milestone → Feature → Commit Map

| Milestone | Goal | Features Delivered |
|---|---|---|
| **P0** | Foundation | Repo scaffold; `docker-compose.yml`; `hospital-api` NestJS skeleton with `identity`/`consent` modules only; Prisma schema for `hospitals`, `staff_accounts`, `roles`, `role_permissions`, `patient_identities`, `hospital_tuples`; ABHA sandbox integration; card/QR/OTP auth scaffolding; CI stub (`ci-hospital-api.yml`) |
| **P1** | Core Hospital Operations | Patient registration/onboarding screens (Design Plan §3.2); Receptionist check-in flow; `appointments` module + Appointment screens; `staff_accounts`/`role_permissions` management UI (Hospital Admin §3.8) |
| **P2** | Clinical Core | `prescriptions`/`prescription_versions` module + versioning UI (flow §4.5); `encounters` (consultation) entry; Pharmacy Dispensing Queue; `critical_clinical_summaries` structure and My Critical Clinical Summary screen |
| **P3** | Diagnostics & Billing | `lab` module (`lab_test_orders`, `lab_test_results`, verified/unverified tagging, flow §4.6); `billing`/`billing_line_items` module + itemized billing screens |
| **P4** | Bed & Ward Management | `beds`, `admissions`, `vitals_logs`, `discharge_summaries`; Bed Assignment Board, Vitals Log, auto-generated Discharge Summary (flow §4.7); occupancy + forecast view |
| **P5** | Referrals & Emergency Flows | `referrals` module + non-digital fallback (flow §4.3); all three break-glass pathways + `BreakGlassGuard` (flow §4.4); `sensitive-records` module with the dedicated `sensitive` schema and `SensitiveAccessGuard` |
| **P6** | Resilience, Compliance & Pilot Go-Live | Offline LAN caching + append-only sync; `audit` module hardening (insert-only enforcement); DPDP compliance review; SAST/DAST CI gates; penetration test; **pilot hospital go-live** |
| **P7** | National Foundation | `identity-consent-go` service stood up; CockroachDB cluster; `resolve_access()` ported with full conformance suite (TDR §3.5); mTLS PKI issuance; Pact contract suite proving pilot hospitals need zero client changes |
| **P8** | ABDM HIP/HIU Integration | `consentartefacts` package; `/consent/callback` webhook; Linking/Token flows; My External Consent Artefacts screen (flow §4.9); sandbox HIP/HIU certification kicked off |
| **P9** | FHIR Facade | `fhir-facade` (Medplum) deployment; `fhir_resource_mappings` table + mapping bots; Data Flow push tested against the ABDM sandbox Gateway; FHIR validator CI gate |
| **P10** | Event Backbone & Summary Store | Kafka cluster (`tuple.lifecycle`, `referral.status`, `summary.updated`, `audit.forward` topics); idempotent consumers (TDR §11.3); `summary_documents` Cassandra/ScyllaDB dual-write and cutover |
| **P11** | Multi-Region & HSM | Second Indian region stood up active-active; CloudHSM integration for national signing keys; mTLS rollout completed to every hospital-local node |
| **P12** | Automated Onboarding | `terraform/modules/hospital-onboarding`; `hospital_onboarding_requests` + Hospital Onboarding Queue screen (flow §4.8); Platform Admin Console (§3.9); national audit ledger migration |
| **P13** | Hardening & National Go-Live | Mandatory third-party penetration test; DPDP/ABDM compliance sign-off; k6 load testing at national-scale target; phased rollout beyond the pilot group |
| **P14** | Aggregated Public Health Analytics *(post-national-launch)* | `analytics-pipeline` batch job; `aggregated_health_stats` table with k-anonymity enforcement at write time (TDR §11.7); Public Health Analyst Dashboard (§3.10); government reporting-endpoint integration |

Every role named in the UI/UX Design Plan (§3) has a corresponding module/screen group above by the milestone it first appears in, and every Key User Flow in Design Plan §4 lands in exactly one milestone's feature list — nothing in the sitemap is orphaned from the build plan.
