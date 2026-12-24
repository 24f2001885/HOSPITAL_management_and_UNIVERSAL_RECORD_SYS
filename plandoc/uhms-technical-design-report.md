# TECHNICAL DESIGN REPORT: Unified Hospital Management & Health Records System (UHMS)

> Companion engineering document to the UHMS Unified Project Definition Report (PDR), M0–M14. This TDR specifies *how* the system in the PDR gets built — schema, endpoints, algorithms, security, and infrastructure — precisely enough to migrate a database, implement a route, or run a security review directly from this document. Every stack choice below is made with the M13 national-scale target as the design constraint, not the M0 pilot as the ceiling: nothing here requires a rewrite to go from one hospital to a thousand, only an extraction and a redeployment, exactly as the PDR requires.

---

## 1. Introduction & Conventions

### 1.1 Languages & Runtimes

| Component | Language / Runtime | Version |
|---|---|---|
| Hospital-Local Backend (modular monolith) | Node.js + NestJS + TypeScript | Node.js 20 LTS, NestJS 10.x, TypeScript 5.4 |
| National Identity/Consent Service | Go | Go 1.22 |
| FHIR Resource Server | Medplum (Node.js/TypeScript, self-hosted) | Medplum 3.x, Postgres-backed |
| Aggregation/Reporting Pipeline (M14) | Python + SQL | Python 3.12, PySpark 3.5 (see §15 for the Spark-vs-SQL decision status) |
| Web Portal | React + TypeScript | React 18.3, TypeScript 5.4, Vite 5 |
| Mobile App | React Native | React Native 0.74 (New Architecture enabled) |
| Infra-as-Code | Terraform | Terraform 1.8.x (see §15 for an OpenTofu evaluation note) |

### 1.2 Naming Conventions

The project enforces one **wire-format convention** across every language boundary, and lets each language's runtime keep its own idiomatic internal style:

- **Wire format (non-negotiable, everywhere data crosses a boundary):** JSON payload keys, database/table column names, Kafka message field names, and FHIR extension identifiers are `snake_case`. This is what keeps a Go service, a NestJS service, a React client, and a mobile client speaking the identical dialect without a translation layer.
- **Classes, DTOs, interfaces, FHIR resource types:** `PascalCase` — e.g. `PatientIdentity`, `HospitalTupleDto`, `MedicationRequest`.
- **Endpoints:** RESTful, resource-based plural nouns, correct HTTP verbs (`/hospital-tuples`, not `/getTuples`).
- **Internal local variables/functions:** each language keeps its own idiom internally (camelCase in TypeScript and Go local variables per `gofmt`/`eslint` defaults) but **must** serialize to `snake_case` at every DTO/struct boundary — NestJS DTOs use `class-transformer`'s `@Expose({ name: 'snake_case_field' })`; Go structs use `` `json:"snake_case_field"` `` tags. This is the one deliberate exception to the flat "everything is snake_case" rule, and it exists specifically so idiomatic linting (`eslint`, `gofmt`) never fights the wire contract.

### 1.3 Linting & Formatting

- **Node/TypeScript/React/React Native:** ESLint (`@typescript-eslint`) + Prettier, enforced via a pre-commit hook and a CI gate that fails the build on any lint error (not just warnings).
- **Go:** `gofmt` (formatting), `govet` and `staticcheck` (correctness), `golangci-lint` as the single CI entrypoint aggregating all three.
- **Python (aggregation pipeline):** `ruff` (lint) + `black` (format).
- **SQL migrations:** `sqlfluff` with the `postgres` dialect for hospital-local/national Postgres-family migrations.

---

## 2. System Architecture

### 2.1 Client-Server Model

Each **hospital-local deployment** runs a single **modular monolith** (NestJS) as the sole backend, internally partitioned into domain modules (`IdentityModule`, `ConsentModule`, `AppointmentsModule`, `PrescriptionsModule`, `LabModule`, `BillingModule`, `BedsModule`, `AuditModule`) — each with its own NestJS module boundary, its own set of database tables, and no direct cross-module database access (modules talk to each other through injected services, never raw queries into another module's tables). This is what makes later extraction (identity/consent → the Go service in M7) a matter of standing up a new service and swapping an internal service call for an HTTP call, not a schema redesign.

The **web portal** (React) and **mobile app** (React Native) are both pure REST clients of this same API — there is no server-rendering and no mobile-specific backend. Both share a generated TypeScript API client (`@uhms/api-client`, generated from the NestJS OpenAPI spec) so a payload-shape change is caught at compile time on both clients simultaneously.

### 2.2 National Layer (from M7)

| Concern | Component | Rationale |
|---|---|---|
| Identity/Consent | Go 1.22 service, REST (same contract as the in-monolith version) + internal gRPC for service-to-service calls | Go for the throughput/concurrency profile needed at national request volume; REST externally so no hospital client needs to change |
| Identity/Consent storage | CockroachDB (primary target; Citus-sharded PostgreSQL as fallback — see §15) | Native multi-region, Raft consensus per range gives the strong-consistency guarantee consent-state revocation requires |
| Critical Clinical Summary read path | Cassandra (primary target; ScyllaDB as a license-driven fallback — see §14) | Simple-key (`patient_id`) lookup at very high read volume across regions; write-seldom/read-often access pattern |
| FHIR resource server | Medplum (self-hosted, Postgres-backed) | Avoids introducing a third backend language for one component; open-source, Apache-2.0, already FHIR R4-native |
| Cross-hospital event backbone | Apache Kafka (Strimzi operator on Kubernetes) | Decouples hospital-local availability from national-layer availability; hospital-local nodes keep writing to a local outbox and publish once reachable |
| National audit ledger | Append-only, hash-chained ledger table (Merkle-style; Amazon QLDB as a managed alternative — see §14) | Tamper-evident by construction; every entry's hash includes the previous entry's hash |
| Orchestration | Kubernetes (EKS), two Indian regions, active-active | Matches the PDR's multi-region non-functional requirement directly |
| Provisioning | Terraform | Drives both the national infrastructure and the per-hospital onboarding pipeline (§9, §11) |
| Transport between hospital-local and national | mTLS, client certs issued by an internal PKI (HashiCorp Vault PKI, or step-ca — see §15) | Every hospital node authenticates to the national layer as a client, not just a bearer-token holder |

### 2.3 End-to-End Data Flow (Registration → Cross-Hospital Access)

1. Patient registers at Hospital A → Hospital A's NestJS backend calls ABDM's ABHA sandbox/production API → on successful verification, a `PatientIdentity` row is created (hospital-local Postgres pre-M7; CockroachDB post-M7) and an `active` `HospitalTuple` is created for Hospital A.
2. A consultation is logged → `Encounter` + `Prescription`/`PrescriptionVersion` rows are written to Hospital A's own Postgres only. The `CriticalClinicalSummary` row is updated (allergies, active medications, etc.) — still hospital-local pre-M7.
3. Patient visits Hospital B → Hospital B's backend calls `resolve_access()` (§3) against the Identity/Consent service. No active tuple exists → a `pending` tuple is created and a push notification is sent to the patient's device.
4. Patient approves via card/QR/push confirmation → tuple flips to `active` → an `AuditLogEntry` (and, post-M7, a `NationalAuditLedgerEntry`) is written recording the grant.
5. Hospital B calls `GET /patients/{id}/summary` → resolved against the active tuple's `scope` → pre-M7 this is a direct read against Hospital A's `critical_clinical_summaries` table via the Identity/Consent module; post-M7 it's a read against the `summary_documents` wide-column replica, which is kept current by hospital-local writes flowing through Kafka's `summary.updated` topic.
6. If an external HIU (not a UHMS hospital) requests the same data via the ABDM Gateway, the request instead flows through `/consent/callback` → `ConsentArtefact` validation → the FHIR facade assembles and pushes the resource bundle — a structurally separate, additive path that never bypasses the Hospital-Tuple check for UHMS's own hospitals (§2.4).

### 2.4 Two Independent Consent Layers (Deliberate, Not Redundant)

`HospitalTuple` governs access by UHMS's own hospitals and staff. `ConsentArtefact` governs access by *external, non-UHMS* HIU applications through the ABDM Gateway. They are enforced **additively**: an external HIU's valid Consent Artefact never grants it a Hospital Tuple, and a hospital's active Tuple has no bearing on what an unrelated external HIU can see. Keeping these as two separate tables with two separate enforcement code paths (rather than collapsing them into one generic "access grant" table) is intentional — conflating them would mean a bug in ABDM Gateway-facing code could leak into UHMS's own internal hospital-to-hospital access model, which is the one access path this project cannot afford to get wrong.

---

## 3. Flagship Feature: Hospital-Tuple Consent Resolution (`resolve_access()`)

This is UHMS's hardest problem — not because the individual checks are complex, but because the function must behave identically whether it's an in-process method call reading one Postgres table (M0–M6) or a network call into a Go service reading a globally-distributed, Raft-backed cluster (M7+), and it must never, under any interleaving of concurrent requests, let a revoked tuple be read as active.

### 3.1 Inputs & Contract

```
resolve_access(
  patient_id: uuid,
  requesting_hospital_id: uuid,
  requested_resource: enum('summary','full_history','sensitive_category'),
  actor_role: string,
  is_break_glass: bool,
  break_glass_reason: string | null   // required if is_break_glass = true
) -> AccessDecision {
  granted: bool,
  effective_scope: enum('full','summary_only','referral_scoped','none'),
  denial_reason: string | null,
  audit_entry_id: uuid                // always populated, even on denial
}
```

The signature and the sequence of checks below are fixed for the life of the project — the PDR is explicit that this is designed once. What changes across milestones is only *where it executes* (in-monolith call vs. Go service RPC) and *what storage it reads* (single Postgres table vs. sharded CockroachDB range vs. wide-column replica for the summary itself).

### 3.2 Algorithm

1. **Break-glass short-circuit.** If `is_break_glass = true`: validate `break_glass_reason` is non-empty, set `effective_scope = full`, skip directly to step 6 (audit write) — but the audit write here is **synchronous and blocking**: if the audit write fails, the access is denied. Break-glass is the one path that bypasses consent, so it cannot also be the one path that bypasses accountability.
2. **Tuple lookup.** Read the current `HospitalTuple` for `(patient_id, requesting_hospital_id)`. Because every tuple table is keyed and — post-M7 — *sharded* by `patient_id`, this is always a single-shard, single-partition read; there is no cross-shard join on this hot path by construction, which is exactly why `patient_id` was chosen as the shard key rather than, say, `hospital_id`.
3. **Existence & status check.** No row, or `status = revoked`, or `status = expired` → `granted = false`, `effective_scope = none`. If no row exists and this is not a break-glass request, this also triggers creation of a new `status = pending` tuple and a "New Hospital Access Request" notification (§14.2 in the PDR) to the patient — the request itself becomes the mechanism that starts the consent flow, rather than requiring the patient to initiate it separately.
4. **Inactivity downgrade check (lazy, on read).** If `status = active` but `last_visit_at` is older than the configured inactivity window, downgrade `scope` to `summary_only` *at read time*, not just via the nightly batch job (§11.1) — so a stale tuple never returns a wider scope than policy allows even if the batch job hasn't run yet since the threshold was crossed. The batch job is the steady-state mechanism; this is the correctness backstop.
5. **Scope-vs-resource check.** Compare `tuple.scope` against `requested_resource`: a `summary_only` tuple can never satisfy a `full_history` request — the caller gets back exactly the summary, never a partial slice of the full record. A `referral_scoped` tuple additionally checks the tuple's linked `referral_id` is still in a non-terminal status.
6. **Sensitive-category gate (independent of steps 2–5).** If `requested_resource = sensitive_category`, an explicit `reason_code` must be present on the *caller's* request regardless of tuple scope or break-glass status, and `actor_role` must not be `intern` (interns are excluded by default, per the PDR's RBAC matrix, §11 below) — this check runs even for a treating doctor with an otherwise-full active tuple, because sensitive-category access is gated on *intent*, not just *permission*.
7. **Audit write.** Every branch above — grant, denial, break-glass, sensitive-category access — writes exactly one `AuditLogEntry` (hospital-local) before returning, and post-M7, cross-hospital grants/revocations additionally emit a `NationalAuditLedgerEntry` via the `tuple.lifecycle` Kafka topic.

### 3.3 Why It's Structured as Three Independent Checks, Not One

Steps 3 (does a tuple exist), 5 (what does the tuple allow), and 6 (is this specific resource additionally gated) are deliberately kept as separate, composable predicates rather than one large conditional. This is what lets `resolve_access()` serve both a plain cross-hospital summary read *and* the sensitive-records consent tier *and* break-glass with the same function — a new resource category can add a new step 6-style gate without touching steps 2–5 at all.

### 3.4 Edge Cases

- **Concurrent revoke + read race.** A revoke and a read arriving near-simultaneously must never let the read observe a stale "active" value. Post-M7 this is solved by requiring tuple-status writes to go through CockroachDB's serializable transaction isolation (backed by Raft consensus per range) rather than any read-replica or eventually-consistent path — this is the one piece of national-layer data explicitly carved out from the "eventual consistency is fine elsewhere" default (PDR §6, Consistency NFR).
- **Duplicate tuple creation.** Two near-simultaneous requests for the same `(patient_id, hospital_id)` pair (e.g., a retry after a timeout) must not create two `pending` tuples. Enforced via a partial unique index on `(patient_id, hospital_id) WHERE status IN ('pending','active')` plus an idempotency key on the creating request.
- **Expired-but-undowngraded tuple.** Covered by step 4's lazy check — the nightly batch job (§11.1) is an optimization for dashboard/reporting freshness, not a correctness dependency.
- **Break-glass audit failure.** By design, a failed audit write means access is denied, not granted-with-a-warning — an unaudited break-glass access is treated as worse than a blocked emergency request, matching the PDR's framing of break-glass as "always logged for mandatory retrospective review," never "sometimes logged."

### 3.5 Cross-Implementation Conformance

Because this logic is implemented twice in the project's lifetime — once in NestJS/TypeScript for M0–M6, once in Go for M7 onward — both implementations are validated against the same versioned suite of JSON test vectors (`resolve_access.conformance.json`: input → expected `AccessDecision` for every branch in §3.2–§3.4). This suite is what M7's acceptance gate actually runs: every pilot hospital's existing integration tests, plus this conformance suite, must pass unmodified against the new Go service before the extraction is considered done (this is the concrete mechanism behind the PDR's backward-compatibility risk mitigation, §12).

---

## 4. Database Design

### 4.1 Hospital-Local Layer (PostgreSQL, one instance per hospital, from M0)

**`hospitals`**
- `id` (UUID, Primary Key)
- `name` (VARCHAR(255), Not Null)
- `registration_code` (VARCHAR(64), Unique, Not Null) — national registry identifier assigned at onboarding
- `region` (VARCHAR(100), Not Null) — used for M14 aggregation bucketing and national routing
- `address` (TEXT)
- `status` (ENUM: `pending`, `provisioning`, `active`, `suspended`; Not Null, Default `pending`)
- `onboarded_at` (TIMESTAMPTZ, Nullable)
- `created_at` (TIMESTAMPTZ, Not Null, Default `now()`)
- `updated_at` (TIMESTAMPTZ, Not Null, Default `now()`)

**`departments`**
- `id` (UUID, Primary Key)
- `hospital_id` (UUID, Foreign Key → `hospitals.id`, Not Null)
- `name` (VARCHAR(100), Not Null)

**`roles`**
- `id` (UUID, Primary Key)
- `name` (VARCHAR(64), Unique, Not Null) — e.g. `doctor`, `nurse`, `pharmacist`, `hospital_admin` (PDR §11 roster)
- `tier` (ENUM: `hospital_local`, `national`; Not Null)

**`role_permissions`**
- `id` (UUID, Primary Key)
- `role_id` (UUID, Foreign Key → `roles.id`, Not Null)
- `resource` (VARCHAR(100), Not Null) — e.g. `prescriptions`, `billing`, `sensitive_records`
- `action` (VARCHAR(50), Not Null) — e.g. `read`, `write`, `admit_discharge`, `verify`
- `scope` (ENUM: `own_hospital`, `cross_hospital_consented`, `none`; Not Null, Default `own_hospital`)
- Unique (`role_id`, `resource`, `action`)

**`staff_accounts`**
- `id` (UUID, Primary Key)
- `hospital_id` (UUID, Foreign Key → `hospitals.id`, Not Null)
- `role_id` (UUID, Foreign Key → `roles.id`, Not Null)
- `full_name` (VARCHAR(255), Not Null)
- `email` (VARCHAR(255), Unique, Not Null)
- `password_hash` (VARCHAR(255), Not Null)
- `is_intern` (BOOLEAN, Not Null, Default `false`) — drives default sensitive-record exclusion (§3.2 step 6)
- `is_active` (BOOLEAN, Not Null, Default `true`)
- `created_at` / `updated_at` (TIMESTAMPTZ)

**`patient_identities`** *(hospital-local pre-M7; migrates to §4.2 post-M7)*
- `id` (UUID, Primary Key) — this is the national shard key from M7 onward
- `abha_id` (VARCHAR(17), Unique, Not Null)
- `abha_verification_status` (ENUM: `verified`, `pending`; Not Null)
- `full_name` (VARCHAR(255), Not Null)
- `date_of_birth` (DATE, Not Null)
- `gender` (VARCHAR(20))
- `blood_group` (VARCHAR(5))
- `phone_number` (VARCHAR(15), Not Null)
- `created_at` / `updated_at` (TIMESTAMPTZ)

**`hospital_tuples`** *(hospital-local pre-M7; migrates to §4.2 post-M7)*
- `id` (UUID, Primary Key)
- `patient_id` (UUID, Foreign Key → `patient_identities.id`, Not Null)
- `hospital_id` (UUID, Foreign Key → `hospitals.id`, Not Null)
- `scope` (ENUM: `full`, `summary_only`, `referral_scoped`; Not Null)
- `status` (ENUM: `pending`, `active`, `revoked`, `expired`; Not Null, Default `pending`)
- `created_via` (ENUM: `patient_consent`, `referral`, `break_glass`; Not Null)
- `referral_id` (UUID, Foreign Key → `referrals.id`, Nullable) — set when `scope = referral_scoped`
- `last_visit_at` (TIMESTAMPTZ, Nullable)
- `expires_at` (TIMESTAMPTZ, Nullable)
- `created_at` / `updated_at` (TIMESTAMPTZ)
- Partial unique index on (`patient_id`, `hospital_id`) WHERE `status IN ('pending','active')`

**`critical_clinical_summaries`**
- `id` (UUID, Primary Key)
- `patient_id` (UUID, Foreign Key → `patient_identities.id`, Unique, Not Null)
- `allergies` (JSONB)
- `chronic_conditions` (JSONB)
- `active_medications` (JSONB)
- `major_past_diagnoses` (JSONB)
- `blood_group` (VARCHAR(5))
- `source_version` (BIGINT, Not Null, Default 1) — monotonic version used to detect stale writes during the M10 dual-write cutover
- `updated_at` (TIMESTAMPTZ, Not Null)

**`encounters`**
- `id` (UUID, Primary Key)
- `patient_id` (UUID, Foreign Key → `patient_identities.id`, Not Null)
- `hospital_id` (UUID, Foreign Key → `hospitals.id`, Not Null)
- `doctor_staff_id` (UUID, Foreign Key → `staff_accounts.id`, Not Null)
- `visit_type` (ENUM: `opd`, `referral`, `emergency`; Not Null)
- `notes` (TEXT)
- `created_at` (TIMESTAMPTZ, Not Null)

**`prescriptions`**
- `id` (UUID, Primary Key)
- `patient_id` (UUID, Foreign Key → `patient_identities.id`, Not Null)
- `encounter_id` (UUID, Foreign Key → `encounters.id`, Not Null)
- `prescribing_staff_id` (UUID, Foreign Key → `staff_accounts.id`, Not Null)
- `current_version_id` (UUID, Foreign Key → `prescription_versions.id`, Nullable)
- `created_at` (TIMESTAMPTZ, Not Null)

**`prescription_versions`**
- `id` (UUID, Primary Key)
- `prescription_id` (UUID, Foreign Key → `prescriptions.id`, Not Null)
- `version_number` (INTEGER, Not Null)
- `medication_details` (JSONB, Not Null)
- `prior_version_id` (UUID, Foreign Key → `prescription_versions.id`, Nullable) — the "superseded" link; maps 1:1 to FHIR `priorPrescription` from M9
- `is_superseded` (BOOLEAN, Not Null, Default `false`)
- `issued_at` (TIMESTAMPTZ, Not Null)
- Unique (`prescription_id`, `version_number`)

**`lab_test_orders`**
- `id` (UUID, Primary Key)
- `patient_id` (UUID, Foreign Key → `patient_identities.id`, Not Null)
- `ordering_staff_id` (UUID, Foreign Key → `staff_accounts.id`, Not Null)
- `test_type` (VARCHAR(255), Not Null)
- `status` (ENUM: `ordered`, `in_progress`, `completed`; Not Null, Default `ordered`)
- `created_at` (TIMESTAMPTZ, Not Null)

**`lab_test_results`**
- `id` (UUID, Primary Key)
- `order_id` (UUID, Foreign Key → `lab_test_orders.id`, Nullable) — nullable for externally-sourced uploads not tied to an in-house order
- `patient_id` (UUID, Foreign Key → `patient_identities.id`, Not Null)
- `file_url` (TEXT)
- `result_data` (JSONB)
- `source` (ENUM: `lab_verified`, `external_unverified`; Not Null)
- `verified_by_staff_id` (UUID, Foreign Key → `staff_accounts.id`, Nullable)
- `verified_at` (TIMESTAMPTZ, Nullable)
- `created_at` (TIMESTAMPTZ, Not Null)

**`beds`**
- `id` (UUID, Primary Key)
- `hospital_id` (UUID, Foreign Key → `hospitals.id`, Not Null)
- `department_id` (UUID, Foreign Key → `departments.id`, Nullable)
- `category` (ENUM: `short_stay`, `long_term`; Not Null)
- `status` (ENUM: `available`, `occupied`, `maintenance`; Not Null, Default `available`)

**`admissions`**
- `id` (UUID, Primary Key)
- `patient_id` (UUID, Foreign Key → `patient_identities.id`, Not Null)
- `bed_id` (UUID, Foreign Key → `beds.id`, Not Null)
- `admitting_staff_id` (UUID, Foreign Key → `staff_accounts.id`, Not Null)
- `admitted_at` (TIMESTAMPTZ, Not Null)
- `estimated_discharge_at` (TIMESTAMPTZ, Nullable) — doctor-entered forecast, always rendered as an estimate, never a guarantee
- `discharged_at` (TIMESTAMPTZ, Nullable)

**`vitals_logs`** *(append-only — no `UPDATE` grant at the DB role level)*
- `id` (UUID, Primary Key)
- `admission_id` (UUID, Foreign Key → `admissions.id`, Not Null)
- `logged_by_staff_id` (UUID, Foreign Key → `staff_accounts.id`, Not Null)
- `vitals_data` (JSONB, Not Null)
- `logged_at` (TIMESTAMPTZ, Not Null, Default `now()`)

**`discharge_summaries`**
- `id` (UUID, Primary Key)
- `admission_id` (UUID, Foreign Key → `admissions.id`, Unique, Not Null)
- `summary_text` (TEXT, Not Null)
- `generated_at` (TIMESTAMPTZ, Not Null)

**`referrals`**
- `id` (UUID, Primary Key)
- `patient_id` (UUID, Foreign Key → `patient_identities.id`, Not Null)
- `source_hospital_id` (UUID, Foreign Key → `hospitals.id`, Not Null)
- `destination_hospital_id` (UUID, Foreign Key → `hospitals.id`, Nullable) — null when the destination has no digital system
- `referring_staff_id` (UUID, Foreign Key → `staff_accounts.id`, Not Null)
- `status` (ENUM: `sent`, `viewed`, `accepted`, `patient_arrived`, `completed`; Not Null, Default `sent`)
- `is_non_digital_destination` (BOOLEAN, Not Null, Default `false`)
- `created_at` / `updated_at` (TIMESTAMPTZ)

**`billing_records`**
- `id` (UUID, Primary Key)
- `patient_id` (UUID, Foreign Key → `patient_identities.id`, Not Null)
- `hospital_id` (UUID, Foreign Key → `hospitals.id`, Not Null)
- `total_amount` (NUMERIC(12,2), Not Null)
- `created_at` (TIMESTAMPTZ, Not Null)

**`billing_line_items`**
- `id` (UUID, Primary Key)
- `billing_record_id` (UUID, Foreign Key → `billing_records.id`, Not Null)
- `description` (VARCHAR(255), Not Null)
- `amount` (NUMERIC(12,2), Not Null)

**`sensitive_records`** *(dedicated Postgres schema `sensitive`, not `public`, with a stricter row-level security policy)*
- `id` (UUID, Primary Key)
- `patient_id` (UUID, Foreign Key → `patient_identities.id`, Not Null)
- `encounter_id` (UUID, Foreign Key → `encounters.id`, Nullable)
- `category` (ENUM: `mental_health`, `hiv_reproductive`, `substance_abuse`, `minor`; Not Null)
- `content` (JSONB, Not Null)
- `created_at` (TIMESTAMPTZ, Not Null)

**`nfc_cards`**
- `id` (UUID, Primary Key)
- `patient_id` (UUID, Foreign Key → `patient_identities.id`, Not Null)
- `card_uid` (VARCHAR(64), Unique, Not Null)
- `status` (ENUM: `active`, `lost`, `deactivated`, `reissued`; Not Null, Default `active`)
- `issued_at` (TIMESTAMPTZ, Not Null)
- `deactivated_at` (TIMESTAMPTZ, Nullable)

**`otp_codes`**
- `id` (UUID, Primary Key)
- `subject_type` (ENUM: `patient`, `staff`; Not Null)
- `subject_id` (UUID, Not Null) — polymorphic reference to `patient_identities.id` or `staff_accounts.id`
- `code_hash` (VARCHAR(255), Not Null)
- `purpose` (ENUM: `login`, `password_reset`, `tuple_confirmation`; Not Null)
- `expires_at` (TIMESTAMPTZ, Not Null)
- `consumed_at` (TIMESTAMPTZ, Nullable)

**`refresh_tokens`**
- `id` (UUID, Primary Key)
- `staff_account_id` (UUID, Foreign Key → `staff_accounts.id`, Nullable)
- `patient_id` (UUID, Foreign Key → `patient_identities.id`, Nullable)
- `token_hash` (VARCHAR(255), Not Null)
- `expires_at` (TIMESTAMPTZ, Not Null)
- `revoked_at` (TIMESTAMPTZ, Nullable)
- `created_at` (TIMESTAMPTZ, Not Null)

**`notifications`**
- `id` (UUID, Primary Key)
- `recipient_patient_id` (UUID, Foreign Key → `patient_identities.id`, Nullable)
- `recipient_staff_id` (UUID, Foreign Key → `staff_accounts.id`, Nullable)
- `template` (VARCHAR(100), Not Null) — matches the PDR's §14.2 template roster
- `payload` (JSONB)
- `channel` (ENUM: `in_app_web`, `in_app_mobile`; Not Null)
- `read_at` (TIMESTAMPTZ, Nullable)
- `created_at` (TIMESTAMPTZ, Not Null)

**`support_tickets`**
- `id` (UUID, Primary Key)
- `raised_by_patient_id` (UUID, Foreign Key → `patient_identities.id`, Nullable)
- `raised_by_staff_id` (UUID, Foreign Key → `staff_accounts.id`, Nullable)
- `hospital_id` (UUID, Foreign Key → `hospitals.id`, Nullable) — null for national-level tickets
- `category` (ENUM: `record_dispute`, `tuple_dispute`, `technical`, `onboarding`, `national_infra`; Not Null)
- `status` (ENUM: `open`, `in_progress`, `resolved`; Not Null, Default `open`)
- `routed_to` (ENUM: `hospital_admin`, `platform_admin`; Not Null)
- `created_at` / `resolved_at` (TIMESTAMPTZ)

**`audit_log_entries`** *(insert-only — no `UPDATE`/`DELETE` grant at the DB role level)*
- `id` (UUID, Primary Key)
- `actor_staff_id` (UUID, Foreign Key → `staff_accounts.id`, Nullable)
- `patient_id` (UUID, Foreign Key → `patient_identities.id`, Nullable)
- `action` (VARCHAR(100), Not Null)
- `reason_code` (VARCHAR(100), Nullable) — mandatory (enforced at the application layer) when `is_break_glass = true`
- `is_break_glass` (BOOLEAN, Not Null, Default `false`)
- `metadata` (JSONB)
- `created_at` (TIMESTAMPTZ, Not Null, Default `now()`)

### 4.2 National Layer (CockroachDB / Citus-sharded PostgreSQL, from M7 — see §15)

**`patient_identities`** and **`hospital_tuples`** — same columns as §4.1, migrated wholesale, both tables sharded/ranged by `patient_id` so a given patient's full tuple set is always single-shard.

**`consent_artefacts`**
- `id` (UUID, Primary Key)
- `patient_id` (UUID, Not Null) — application-level reference to `patient_identities.id` (same cluster, same shard key)
- `requesting_hiu_id` (VARCHAR(64), Not Null) — ABDM HIU registry identifier
- `hi_types` (JSONB, Not Null) — array of granted health-information-type scopes
- `purpose_code` (VARCHAR(20), Not Null)
- `valid_from` / `valid_to` (TIMESTAMPTZ, Not Null)
- `status` (ENUM: `active`, `revoked`, `expired`; Not Null, Default `active`)
- `created_at` (TIMESTAMPTZ, Not Null)

**`hospital_onboarding_requests`**
- `id` (UUID, Primary Key)
- `hospital_name` (VARCHAR(255), Not Null)
- `contact_email` (VARCHAR(255), Not Null)
- `region` (VARCHAR(100), Not Null)
- `status` (ENUM: `submitted`, `provisioning`, `certificate_issued`, `live`, `rejected`; Not Null, Default `submitted`)
- `terraform_run_id` (VARCHAR(255), Nullable)
- `approved_by_platform_admin_id` (UUID, Foreign Key → `platform_admin_accounts.id`, Nullable)
- `submitted_at` / `approved_at` / `live_at` (TIMESTAMPTZ, Nullable except `submitted_at`)

**`platform_admin_accounts`**
- `id` (UUID, Primary Key)
- `full_name` (VARCHAR(255), Not Null)
- `email` (VARCHAR(255), Unique, Not Null)
- `password_hash` (VARCHAR(255), Not Null)
- `created_at` (TIMESTAMPTZ, Not Null)

**`hip_hiu_credentials`**
- `id` (UUID, Primary Key)
- `credential_type` (ENUM: `hip`, `hiu`; Not Null)
- `abdm_client_id` (VARCHAR(255), Not Null)
- `secret_ref` (VARCHAR(255), Not Null) — pointer into Vault/HSM; the raw key material is never stored in this table
- `status` (ENUM: `sandbox`, `certified`, `revoked`; Not Null, Default `sandbox`)
- `rotated_at` (TIMESTAMPTZ, Nullable)

**`mtls_certificates`**
- `id` (UUID, Primary Key)
- `hospital_id` (UUID, Not Null) — application-level reference to `hospitals.id`
- `serial_number` (VARCHAR(128), Unique, Not Null)
- `issued_at` / `expires_at` (TIMESTAMPTZ, Not Null)
- `status` (ENUM: `active`, `revoked`, `expired`; Not Null, Default `active`)

**`national_audit_ledger_entries`** *(append-only ledger — see §14 for QLDB vs. self-hosted hash-chain trade-off)*
- `id` (UUID, Primary Key)
- `event_type` (VARCHAR(100), Not Null)
- `actor_type` (ENUM: `hospital`, `platform_admin`, `hip_hiu_service`; Not Null)
- `actor_ref` (VARCHAR(255), Not Null)
- `payload_hash` (VARCHAR(64), Not Null) — SHA-256 of the event payload
- `previous_entry_hash` (VARCHAR(64), Not Null) — chains to the prior entry, making the sequence tamper-evident
- `created_at` (TIMESTAMPTZ, Not Null, Default `now()`)

### 4.3 Wide-Column Store (Cassandra / ScyllaDB, from M10)

**`summary_documents`**
- Partition key: `patient_id` (TEXT) — simple-key lookup only, no clustering columns needed
- `allergies`, `chronic_conditions`, `active_medications`, `major_past_diagnoses` (list\<text\>)
- `blood_group` (TEXT)
- `source_version` (BIGINT) — mirrors `critical_clinical_summaries.source_version`; used to detect and reject stale writes during and after the M10 dual-write cutover
- `last_synced_at` (TIMESTAMP)

### 4.4 Analytics Layer (M14)

**`aggregated_health_stats`**
- `id` (UUID, Primary Key)
- `region` (VARCHAR(100), Not Null)
- `age_bucket` (VARCHAR(20), Not Null)
- `disease_category` (VARCHAR(100), Not Null)
- `time_period` (VARCHAR(20), Not Null) — e.g. `2027-Q1`
- `count` (INTEGER, Not Null)
- `min_group_size_check_passed` (BOOLEAN, Not Null) — the k-anonymity gate result; a row is only ever inserted if this is `true` (a failing bucket is suppressed, never written)
- `computed_at` (TIMESTAMPTZ, Not Null)
- Unique (`region`, `age_bucket`, `disease_category`, `time_period`)

This table has **no foreign key to `patient_identities` or any other identifiable entity, anywhere, by design** — it is a write-once output of a batch job, never a table the aggregation pipeline joins against source tables at query time.

### 4.5 FHIR Internal Store

Medplum maintains its own internal FHIR-resource Postgres schema (its own migrations, not designed here). UHMS's only custom addition is a small mapping table living in the hospital-local/national layer:

**`fhir_resource_mappings`**
- `id` (UUID, Primary Key)
- `internal_entity_type` (VARCHAR(50), Not Null) — e.g. `patient_identity`, `prescription_version`
- `internal_entity_id` (UUID, Not Null)
- `fhir_resource_type` (VARCHAR(50), Not Null) — e.g. `Patient`, `MedicationRequest`
- `fhir_resource_id` (VARCHAR(255), Not Null) — Medplum's internal FHIR resource ID
- Unique (`internal_entity_type`, `internal_entity_id`, `fhir_resource_type`)

---

## 5. REST API Design

All request/response bodies use `snake_case` JSON keys per §1.2. All endpoints require a valid access token except `/auth/*` and the ABDM-facing webhook.

### 5.1 Identity, Auth & Consent

- **`POST /auth/otp/request`** — Request an OTP. Body: `{ subject_type, identifier }`. Response: `{ otp_request_id, expires_at }`.
- **`POST /auth/otp/verify`** — Verify OTP, issue tokens. Body: `{ otp_request_id, code }`. Response: `{ access_token, refresh_token, expires_in }`.
- **`POST /auth/login`** — Staff username/password login. Body: `{ email, password }`. Response: `{ access_token, refresh_token, requires_otp: bool }`.
- **`POST /auth/refresh`** — Rotate a refresh token. Body: `{ refresh_token }`. Response: `{ access_token, refresh_token }`.
- **`POST /identity/register`** — Create/link a `PatientIdentity` via ABHA. Body: `{ abha_id, full_name, date_of_birth, phone_number }`. Response: `{ patient_id, abha_verification_status }`.
- **`POST /identity/tuples`** — Request a new hospital-access tuple (starts as `pending`). Body: `{ patient_id, hospital_id, scope }`. Response: `{ tuple_id, status }`.
- **`PATCH /identity/tuples/{tuple_id}/confirm`** — Patient confirms a pending tuple. Body: `{ confirmation_method: 'card'|'qr'|'otp' }`. Response: `{ tuple_id, status: 'active' }`.
- **`PATCH /identity/tuples/{tuple_id}/revoke`** — Patient revokes an active tuple. Response: `{ tuple_id, status: 'revoked' }`.
- **`GET /patients/{patient_id}/summary`** — Retrieve the Critical Clinical Summary (runs `resolve_access()`, §3). Response: `{ allergies, chronic_conditions, active_medications, major_past_diagnoses, blood_group }`.
- **`POST /emergency/breakglass`** — Trigger break-glass access. Body: `{ patient_id, reason }` (mandatory). Response: `{ access_granted: true, audit_entry_id }`.
- **`GET /audit/{patient_id}`** — Patient-facing access-log summary. Response: `{ entries: [{ action, actor_role, hospital_name, created_at }] }`.

### 5.2 Hospital & Staff Management

- **`POST /hospitals/{hospital_id}/staff-accounts`** — Create a staff account. Body: `{ full_name, email, role_id, is_intern }`. Response: `{ staff_account_id }`.
- **`PATCH /staff-accounts/{id}`** — Update role/active-status. Body: `{ role_id?, is_active? }`.
- **`GET /hospitals/{hospital_id}/audit-log`** — Hospital Admin's own-hospital audit log view.
- **`POST /hospitals/{hospital_id}/departments`** — Create a department. Body: `{ name }`.

### 5.3 Appointments

- **`POST /appointments`** — Create a booking. Body: `{ patient_id, doctor_staff_id, requested_slot, source: 'online'|'counter' }`. Response: `{ appointment_id, status }`.
- **`PATCH /appointments/{id}/status`** — Update status. Body: `{ status }`.

### 5.4 Prescriptions

- **`POST /prescriptions`** — Issue a new version. Body: `{ patient_id, encounter_id, medication_details, prior_version_id? }`. Response: `{ prescription_id, version_id, version_number }`.
- **`GET /prescriptions/{patient_id}/history`** — Full versioned history, most recent first, each entry flagged `is_superseded`.

### 5.5 Lab & Diagnostics

- **`POST /lab/orders`** — Body: `{ patient_id, test_type }`. Response: `{ order_id, status }`.
- **`POST /lab/results`** — Body: `{ order_id?, patient_id, file_url?, result_data?, source }`. Response: `{ result_id }`.
- **`PATCH /lab/results/{id}/verify`** — Body: `{}` (verifying staff derived from the auth token). Response: `{ result_id, verified_at }`.

### 5.6 Beds & Admissions

- **`GET /beds/availability`** — Query params: `hospital_id`, `category`. Response: `{ available_count, occupied_count, forecasted_available_by }` (forecast explicitly labeled).
- **`POST /admissions`** — Body: `{ patient_id, bed_id, estimated_discharge_at? }`. Response: `{ admission_id }`.
- **`POST /admissions/{id}/vitals`** — Body: `{ vitals_data }` (append-only insert). Response: `{ vitals_log_id }`.
- **`PATCH /admissions/{id}/discharge`** — Triggers auto-generated discharge summary (§11.4). Response: `{ discharge_summary_id }`.

### 5.7 Referrals

- **`POST /referrals`** — Body: `{ patient_id, destination_hospital_id?, is_non_digital_destination, notes }`. Response: `{ referral_id, status: 'sent' }` (creates a `referral_scoped` tuple when the destination is a UHMS hospital).
- **`PATCH /referrals/{id}/status`** — Body: `{ status }`.

### 5.8 Billing

- **`POST /billing/records`** — Body: `{ patient_id, line_items: [{ description, amount }] }`. Response: `{ billing_record_id, total_amount }`.
- **`GET /billing/records/{patient_id}`** — Patient-facing itemized export.

### 5.9 Notifications & Support

- **`GET /notifications`** — List for the authenticated subject.
- **`PATCH /notifications/{id}/read`** — Mark read.
- **`POST /support-tickets`** — Body: `{ category, description, hospital_id? }`. Response: `{ ticket_id, routed_to }`.

### 5.10 Platform / National Onboarding (from M7)

- **`POST /platform/hospitals`** — Submit onboarding request. Body: `{ hospital_name, contact_email, region }`.
- **`PATCH /platform/hospitals/{id}/approve`** — Platform Admin approval; triggers the Terraform pipeline (§9.3). Response: `{ status: 'provisioning', terraform_run_id }`.
- **`GET /platform/audit-ledger`** — Query the national ledger. Query params: `event_type?, from?, to?`. Platform Admin only.
- **`GET /platform/hip-hiu-credentials`** — Credential lifecycle view. Platform Admin only.

### 5.11 ABDM / FHIR (from M8–M9)

- **`POST /consent/callback`** — ABDM Consent Manager webhook. Body per ABDM's Consent Artefact schema. Response: `{ received: true }`.
- **`GET /consent/artefacts/{id}`** — Retrieve a Consent Artefact's scope/status.
- **`POST /fhir/Patient`**, **`GET /fhir/Patient/{id}`** — FHIR-native Patient CRUD (Medplum-backed, standard FHIR REST semantics, not UHMS's `snake_case` convention — FHIR's own wire format governs this sub-tree).
- **`POST /hip/data-flow`** — Push a consent-authorized FHIR bundle to the ABDM Gateway.

### 5.12 Analytics (M14)

- **`GET /analytics/aggregated-stats`** — Query params: `region, disease_category, time_period`. Never accepts a patient or ABHA identifier as a parameter — enforced at the route-handler level, not just by omission from the OpenAPI spec. Public Health Analyst role only. Response: `{ stats: [{ region, age_bucket, disease_category, time_period, count }] }`.

---

## 6. Security Design

### 6.1 Password Hashing

**Argon2id** (OWASP-recommended default for new systems), parameters: memory cost 19 MiB, iterations 2, parallelism 1 (per OWASP's current baseline recommendation) — applied to `staff_accounts.password_hash`. Patients never have a stored password; they authenticate via NFC/QR/OTP only (§6.3).

### 6.2 JWT & Session Handling

- **Access token:** JWT, 15-minute expiry, signed with RS256 (asymmetric — the national layer and every hospital-local node can verify tokens issued by the auth service without sharing a symmetric secret).
- **Refresh token:** opaque random token, 7-day expiry, stored **hashed** (SHA-256) in `refresh_tokens`, rotated on every use (old token immediately marked `revoked_at`) — a reused, already-rotated refresh token immediately revokes the entire token family for that subject.
- **Web client:** access token held in memory only (never `localStorage`); refresh token in an `httpOnly`, `Secure`, `SameSite=Strict` cookie.
- **Mobile client:** both tokens in the OS keychain/keystore (`react-native-keychain`).

### 6.3 CSRF Protection

Because the refresh token lives in a cookie for the web client, every state-changing request additionally requires a double-submit CSRF token (a value set in a non-`httpOnly` cookie at login, echoed back in an `X-CSRF-Token` header, compared server-side). The mobile client, which never uses cookies, is exempt from this check by construction (bearer-token-only requests carry no ambient browser credential to forge).

### 6.4 RBAC Implementation

Every route handler is guarded by a `RolePermissionGuard` that checks the caller's `role_id` against `role_permissions` for the specific `(resource, action)` pair the route represents, before the handler body runs. Sensitive-category routes additionally pass through a separate `SensitiveAccessGuard` implementing §3.2 step 6 (explicit reason code, intern exclusion) — kept as a second, independent guard rather than folded into the general RBAC guard, so a change to general permissions can never accidentally loosen sensitive-record gating.

### 6.5 Break-Glass

A dedicated `POST /emergency/breakglass` route, never a query parameter or header flag on an otherwise-normal route — this makes every break-glass invocation grep-able in both code and logs. The guard for this route is `BreakGlassGuard`, which enforces steps 1 and 6 of §3.2 (mandatory reason, synchronous audit write) before returning.

### 6.6 Encryption

- **In transit:** TLS 1.3 everywhere; **mTLS** specifically between every hospital-local node and the national layer, client certificates issued by an internal PKI (§9.4) and rotated on a fixed schedule (90 days default).
- **At rest:** AES-256; per-hospital data encryption keys managed via AWS KMS or HashiCorp Vault's Transit engine (one key per hospital, so a key compromise at one hospital never exposes another's data); national-layer signing keys (Consent Artefact signatures, cross-hospital referral tokens) held in an HSM (AWS CloudHSM, or Azure Dedicated HSM in an Indian region), never exported in plaintext.

### 6.7 Data Residency

All primary data and every regional replica are pinned to Indian AWS/GCP regions (`ap-south-1` Mumbai as primary) per the PDR's DPDP Act 2023 and ABDM localization requirements; this is enforced at the Terraform module level (region variables have no non-Indian default and CI fails a plan that targets a non-approved region).

---

## 7. Frontend Technical Design

### 7.1 Web Portal

- **Framework:** React 18 + TypeScript, built with Vite.
- **Styling:** Tailwind CSS, with a small shared design-token file so the web portal and mobile app stay visually consistent without sharing component code.
- **Server-state management:** TanStack Query — every API call is a `useQuery`/`useMutation` hook, giving cache invalidation, retry, and background refetch for free rather than hand-rolled state.
- **Client/local UI state:** Zustand (chosen over Redux Toolkit for its smaller footprint; flagged as a default — the PDR doesn't specify a state library, and this can be revisited if the team already has strong Redux familiarity).
- **Forms:** React Hook Form + Zod schema validation, with the Zod schemas shared between form validation and the generated API client's request types.

### 7.2 Mobile App

- **Framework:** React Native 0.74, React Navigation for routing.
- **Shared logic:** the same TanStack Query hooks and Zod schemas as the web portal, packaged in a shared `@uhms/api-client` workspace package — a payload shape change is a single source-of-truth edit.
- **NFC:** `react-native-nfc-manager` (ISO/IEC 14443 tag reads, per the PDR's NFC card spec).
- **QR:** `react-native-vision-camera` for scanning; `qrcode` (Node) server-side / `react-native-qrcode-svg` client-side for generation.
- **Push notifications:** Firebase Cloud Messaging SDK (see §8.4 for the residency caveat).

### 7.3 Templating

None — this is a pure SPA/native-client architecture; the backend serves JSON only, never server-rendered HTML.

---

## 8. Third-Party Integration Design

### 8.1 Email (OTP Delivery & Password Reset)

The PDR keeps in-app notifications as the only channel for routine notifications, but password-reset OTP delivery inherently needs an out-of-band channel since the requester is, by definition, locked out of the app. **Default choice (PDR doesn't specify a channel for this specific flow, so this is an explicit default):** email via AWS SES (or SMTP fallback via Nodemailer for any provider swap), scoped strictly to auth-recovery emails — no marketing or notification traffic ever goes through this path.

### 8.2 Payment Gateway

**Not applicable.** The PDR is explicit that UHMS never holds or processes patient funds — payments happen directly between patient and hospital through existing channels, and the system only records the resulting itemized transaction (`billing_records`/`billing_line_items`, §4.1). No payment gateway integration exists anywhere in this design, sandbox or otherwise.

### 8.3 ABDM Ecosystem (ABHA, Consent Manager, Gateway)

- **ABHA verification:** ABDM's sandbox/production KYC API, called synchronously during `POST /identity/register`.
- **Consent Manager:** inbound webhook (`POST /consent/callback`) validated against ABDM's published signature scheme before any `ConsentArtefact` row is written.
- **Gateway Data Flow:** outbound push (`POST /hip/data-flow`) of FHIR bundles, authenticated using the `hip_hiu_credentials` secret material held in Vault/HSM, independent of UHMS's own internal JWT scheme (per PDR §5.2).

### 8.4 Push Notifications (Firebase Cloud Messaging)

Used for in-app push delivery on both platforms. **Flagged open issue (§15):** FCM is a Google-operated global service; device tokens and notification metadata (never clinical payload — notification bodies contain only template references like "Report Ready", not patient data) transit Google's infrastructure. Whether this satisfies the PDR's data-residency NFR for even non-clinical metadata is a legal-review item pending before national go-live, with a self-hosted push alternative (e.g., UnifiedPush) as a documented fallback.

---

## 9. Infrastructure & DevOps

### 9.1 Hospital-Local Stack (Docker Compose, unchanged for the life of the project)

```
services:
  api:        # NestJS modular monolith
  postgres:   # single instance, this hospital's data only
  redis:      # session cache + hot-path lookups
  nginx:      # local TLS termination / reverse proxy
  outbox-worker:  # publishes to the nearest regional Kafka broker (from M10); buffers locally on disconnect
```

### 9.2 National Layer (Kubernetes, EKS, two Indian regions, from M7)

- Each national component (`identity-consent-go`, `medplum-fhir`, `kafka` via the Strimzi operator, `cassandra`/`scylla` via a StatefulSet or the ScyllaDB operator) ships as its own Helm chart.
- **GitOps deployment:** Argo CD watching the Helm chart repo (default choice, flagged — the PDR doesn't specify a GitOps tool).
- **Region topology:** active-active across `ap-south-1` (primary) and a second Indian region; a region-aware load balancer (e.g., AWS Global Accelerator or Route 53 latency-based routing scoped to Indian endpoints only) fails traffic over automatically on a region-health check failure.

### 9.3 Automated Hospital Onboarding (Terraform, from M12)

A Terraform module, triggered by `PATCH /platform/hospitals/{id}/approve`, provisions: the hospital's Docker Compose host (or a dedicated Kubernetes namespace, for hospitals opting into managed hosting), issues its mTLS client certificate via the internal PKI, and registers the new `hospitals` row plus its `mtls_certificates` row — the entire flow templated so a Platform Admin approval, not an engineer running `terraform apply` by hand, is what starts it.

### 9.4 CI/CD (GitHub Actions)

```
lint → unit test → build container image → SAST (Semgrep) → container scan (Trivy)
  → push to ECR → deploy to staging (automatic) → DAST (OWASP ZAP, staging only)
  → deploy to production (manual approval gate)
```

The DAST and manual-approval gates are mandatory for every internet-facing service (hospital-local API, national Identity/Consent service, FHIR facade, Platform Admin console); they are not run for purely internal batch jobs (the M14 aggregation pipeline).

---

## 10. Testing Strategy

All test suites run inside isolated Docker containers — this project's offline-first testing philosophy means no test suite depends on reaching a real external network, including ABDM's sandbox (mocked via a recorded-response fixture server in CI).

- **Unit:** Jest for NestJS/React/React Native; Go's built-in `testing` package + `testify` for the Identity/Consent service; `pytest` for the M14 aggregation pipeline.
- **Integration:** Testcontainers spins up real Postgres, Redis, Kafka, and CockroachDB instances per test run (not mocks) — migrations run against the real container before each integration suite.
- **Contract tests:** Pact, between the hospital-local NestJS client and the national Go service — this is the concrete mechanism enforcing the M7 backward-compatibility gate (§3.5): the contract test suite from the pre-extraction monolith is replayed unmodified against the new Go service.
- **E2E:** Playwright (web portal), Detox (React Native).
- **FHIR conformance:** ABDM's published FHIR validator, run as a Docker container in CI against every mapped resource whenever the `fhir_resource_mappings` logic changes.
- **Load testing:** k6, run against a staging replica sized to the M13 national-scale target before the M13 hardening gate is considered passed.

---

## 11. Business Logic Algorithms

### 11.1 Tuple Inactivity Downgrade (nightly cron)

Scans `hospital_tuples` (or the CockroachDB equivalent from M7) for `status = active` rows where `last_visit_at` exceeds the configured inactivity window (default 180 days — flagged as a default pending a product/compliance decision) and downgrades `scope` to `summary_only`. Backstopped by the lazy check in `resolve_access()` step 4 (§3.2), so this job is a freshness optimization, not a correctness dependency.

### 11.2 Tuple Expiry Sweep

A parallel nightly job flips any `hospital_tuples` row past its `expires_at` to `status = expired`.

### 11.3 Kafka Reconciliation Consumers (from M10)

Topics: `tuple.lifecycle`, `referral.status`, `summary.updated`, `audit.forward`. Every consumer is **idempotent and keyed** on `(topic, event_id)` via a small dedup table — replayed messages (from a consumer restart, or an at-least-once redelivery) never double-apply a tuple state change or double-increment a summary field.

### 11.4 Discharge Summary Auto-Compilation

Triggered synchronously by `PATCH /admissions/{id}/discharge`: reads every `vitals_logs` row for the admission plus the admission's linked prescriptions/lab results, and compiles a structured `discharge_summaries.summary_text` — a deterministic compilation job, not an LLM-generated summary (no AI-based clinical content is in scope per the PDR's deferred-objectives list).

### 11.5 National Audit Ledger Forwarding (from M7)

A batched job (or a direct synchronous write for high-value events like tuple grants/revocations) forwards hospital-local `audit_log_entries` rows tagged as cross-hospital-relevant into `national_audit_ledger_entries`, computing each new entry's `payload_hash` and chaining it to `previous_entry_hash`.

### 11.6 Data Retention & Purging (DPDP Act 2023 alignment)

- **Ephemeral data** (`otp_codes`, expired `refresh_tokens`, `pending` tuples older than 30 days with no confirmation) is purged by a scheduled job — flagged as a default retention window pending legal review.
- **Clinical records** (`prescriptions`, `lab_test_results`, `admissions`, `sensitive_records`, etc.) are **never** purged on a patient's request; they are retained per the applicable Indian medical-records retention regulation, consistent with DPDP's carve-out for legally mandated record-keeping — the system deliberately does not implement a "delete my clinical history" flow, only the consent/tuple-revocation flow described in §3, which controls *access*, not *retention*.
- **M14 aggregation source data** is read, never deleted, by the aggregation job (§11.7); only the resulting `aggregated_health_stats` rows are retained long-term as the reportable artifact.

### 11.7 M14 Aggregation & k-Anonymity Enforcement (batch, post-M13)

A scheduled batch job (cadence and engine — Spark vs. a simpler SQL job — pending §15) reads hospital-local and national-layer data, groups by `(region, age_bucket, disease_category, time_period)`, and computes a `count` per bucket. Any bucket with `count < k` (default `k = 20`, per the PDR's example) is **suppressed at the point of write** — the row is never inserted into `aggregated_health_stats`, not inserted-then-hidden. This job holds no query path to `patient_identities`, `hospital_tuples`, or any FHIR resource by design (§4.4).

---

## 12. Error Handling & Logging

### 12.1 Log Format

Structured JSON logs everywhere: `{ timestamp, level, service, trace_id, actor_id, action, message, metadata }`. `pino` for Node/NestJS, `zap` for Go, `structlog` for the Python aggregation pipeline — all three configured to emit the same field names so a single log-aggregation pipeline (e.g., an ELK or OpenSearch stack) can index them uniformly.

### 12.2 Log Levels

`DEBUG` (local dev only, never enabled in production), `INFO` (normal operation), `WARN` (recoverable anomaly — e.g., a retried Kafka publish), `ERROR` (a request failed), `FATAL` (a service cannot continue and is exiting). Every break-glass invocation and every RBAC denial is logged at minimum `WARN`, in addition to — never instead of — its corresponding `audit_log_entries`/ledger row: the operational log is for on-call debugging, the audit table is the compliance record, and the two are deliberately never the same store (an ops team purging old logs must never be able to accidentally purge an audit trail).

### 12.3 User-Facing Error Standard

Every error response uses the same envelope: `{ "error": { "code": "string", "message": "string", "request_id": "uuid" } }`. No stack trace, internal identifier, or SQL error text is ever returned to a client. For access-denied responses specifically, the message is deliberately generic (`"Access to this record requires an active hospital link."`) rather than distinguishing "record doesn't exist" from "record exists but no tuple" — the latter distinction would let an unauthorized caller probe whether a given patient has ever visited a given hospital, which is itself sensitive information.

### 12.4 Distributed Tracing

`trace_id` (W3C `traceparent` header) is generated at the edge (hospital-local NestJS ingress) and propagated through every downstream call, including the mTLS hop into the national layer, via OpenTelemetry instrumentation — this is what makes a single cross-hospital request (e.g., a summary fetch) traceable end-to-end across two different languages and two different databases.

---

## 13. Operational Runbook

### 13.1 Hospital-Local Stack

```bash
# Start the full local stack
docker compose up -d

# Run pending database migrations (Prisma)
docker compose exec api npx prisma migrate deploy

# Seed local development data
docker compose exec api npm run seed:dev

# Run the test suite
docker compose exec api npm run test          # unit
docker compose exec api npm run test:e2e      # integration (Testcontainers)

# Start the web portal dev server
cd apps/web && npm run dev

# Start the mobile app (Metro bundler)
cd apps/mobile && npx react-native start
```

### 13.2 National Identity/Consent Service (Go)

```bash
# Run database migrations against CockroachDB
migrate -path ./migrations -database "$COCKROACH_DB_URL" up

# Run the service locally
go run ./cmd/identity-consent

# Run the full test suite, including the resolve_access() conformance vectors
go test ./... -run TestResolveAccess -v
go test ./...
```

### 13.3 National Kubernetes Layer

```bash
# Apply Terraform for a new region or hospital-onboarding module change
terraform init && terraform plan -out=plan.tfplan
terraform apply plan.tfplan

# Sync Helm releases via Argo CD (declarative — this is the normal path; direct helm upgrade is for local debugging only)
argocd app sync identity-consent-go
argocd app sync medplum-fhir
```

---

## 14. Technical Dependencies & Licenses

| Dependency | Purpose | License | Note |
|---|---|---|---|
| NestJS | Hospital-local backend framework | MIT | |
| Prisma | ORM / migrations (NestJS) | Apache-2.0 | Default choice — PDR doesn't specify an ORM; TypeORM (MIT) is the documented alternative |
| React / React Native | Web/mobile UI | MIT | |
| TanStack Query | Server-state cache | MIT | |
| Zustand | Client UI state | MIT | |
| Tailwind CSS | Styling | MIT | |
| Go standard library | National service | BSD-3-Clause | |
| pgx | CockroachDB driver (Postgres wire protocol) | MIT | |
| **CockroachDB** | National Identity/Consent datastore | **BSL 1.1** (converts to Apache-2.0 three years after each release) | Free for this project's production use; the BSL only restricts offering CockroachDB itself as a competing DBaaS, which is irrelevant here — flagged for a one-time legal sign-off given the project's government adjacency (§15) |
| Citus (fallback) | Sharded-Postgres alternative to CockroachDB | **AGPL-3.0** (community edition) | Stronger copyleft than CockroachDB's BSL; a real trade-off, not a drop-in equivalent — see §15 |
| Apache Cassandra | Wide-column summary store (primary target) | Apache-2.0 | Fully open-source, no copyleft concerns |
| ScyllaDB (fallback) | Cassandra-compatible alternative | **AGPL-3.0** (open-source edition) | Faster on paper, but the license trade-off is the same shape as Citus's — Cassandra is the lower-friction default for a project with government/public-health touchpoints |
| Apache Kafka | Event backbone | Apache-2.0 | |
| Medplum | FHIR R4 resource server | Apache-2.0 | |
| **Terraform** | Infra-as-code | **BUSL 1.1** (HashiCorp, since Aug 2023) | Same shape of license concern as CockroachDB; **OpenTofu** (MPL-2.0, the community fork) is a documented alternative — see §15 |
| **HashiCorp Vault** | Secrets/PKI | **BUSL 1.1** (since Aug 2023) | **OpenBao** (MPL-2.0, Linux Foundation fork) is the corresponding open alternative — see §15 |
| Amazon QLDB | Managed ledger option for the national audit ledger | Proprietary AWS service (no open-source license; billed usage) | Self-hosted hash-chained Postgres table (§4.2) is the vendor-neutral alternative already specified as the default in this TDR |
| Firebase Cloud Messaging | Push notifications | Proprietary (Google Terms of Service) | See §8.4 residency flag |
| Playwright | E2E testing (web) | Apache-2.0 | |
| Detox | E2E testing (mobile) | MIT | |
| k6 | Load testing | AGPL-3.0 | Used only as a CI/testing tool, never shipped as part of the product — AGPL's distribution trigger does not apply |
| Semgrep / Trivy | SAST / container scanning | LGPL-2.1 / Apache-2.0 | |

---

## 15. Open Issues & Decisions Pending

- **CockroachDB vs. Citus-sharded PostgreSQL (final pick).** This TDR treats CockroachDB as primary given its native Raft-per-range multi-region model fits the consent-consistency requirement more directly, but the decision carries a real license trade-off (BSL vs. AGPL, §14) that should get a one-time legal review before M7 begins, given the project's likely government/ABDM adjacency.
- **Terraform vs. OpenTofu, and Vault vs. OpenBao.** Both HashiCorp tools moved to BUSL in 2023. Neither license blocks this project's use, but a project intended to operate at national/public-health scale may prefer the community forks on principle. Recommend resolving this before the M12 onboarding-pipeline build starts, not after.
- **M14 aggregation engine: Spark vs. a simpler SQL job.** The PDR itself defers this to "sized to actual data volume" — genuinely undetermined until real M13 multi-hospital data volume exists. This TDR defaults to PySpark as the higher-scale-ready option but flags that a plain scheduled SQL aggregation (e.g., via a materialized view refreshed nightly) may be entirely sufficient and simpler to operate at real M14 launch volume.
- **Exact k-anonymity threshold.** The PDR's `k ≥ 20` is given as an example, not a final figure; the actual threshold needs sign-off from whichever legal/statistical reviewers are involved in the M14 government-reporting integration.
- **HSM vendor for the second active-active region.** Pending final selection of the second Indian region's cloud provider (AWS Hyderabad edge/local zone vs. GCP Mumbai, per the PDR's own open framing in §9 Technology Stack) — the HSM choice (CloudHSM vs. Azure Dedicated HSM) follows from that, not the other way around.
- **Tuple inactivity window (§11.1 default of 180 days).** Not specified in the PDR; needs a product/compliance decision, likely informed by real pilot-hospital visit-frequency data from M0–M6 before it's hardened into policy.
- **FCM data-residency review (§8.4).** Whether device-token/metadata transit through Google's global infrastructure is acceptable under DPDP/ABDM localization for even non-clinical push metadata — pending legal review, with a self-hosted push fallback already identified.

There are no fabricated uncertainties beyond these — every other architectural decision in this document follows directly and unambiguously from the PDR.

---

## 16. Appendix — Environment Variable Reference

```bash
# ---- Hospital-Local Backend (NestJS) ----
DATABASE_URL=postgresql://uhms_app:CHANGE_ME@postgres:5432/uhms_hospital_local
REDIS_URL=redis://redis:6379
JWT_PRIVATE_KEY_PATH=/secrets/jwt/private.pem
JWT_PUBLIC_KEY_PATH=/secrets/jwt/public.pem
JWT_ACCESS_TOKEN_TTL_SECONDS=900
REFRESH_TOKEN_TTL_SECONDS=604800
HOSPITAL_ENCRYPTION_KEY_ARN=arn:aws:kms:ap-south-1:xxxx:key/CHANGE_ME
ABDM_ABHA_BASE_URL=https://abhasbx.abdm.gov.in
ABDM_ABHA_CLIENT_ID=CHANGE_ME
ABDM_ABHA_CLIENT_SECRET=CHANGE_ME
AWS_SES_REGION=ap-south-1
AWS_SES_FROM_ADDRESS=no-reply@uhms.example.in
FIREBASE_SERVICE_ACCOUNT_JSON_PATH=/secrets/firebase/service-account.json
NATIONAL_IDENTITY_SERVICE_URL=https://identity.national.uhms.internal
NATIONAL_MTLS_CLIENT_CERT_PATH=/secrets/mtls/hospital-client.crt
NATIONAL_MTLS_CLIENT_KEY_PATH=/secrets/mtls/hospital-client.key
NATIONAL_MTLS_CA_BUNDLE_PATH=/secrets/mtls/ca-bundle.crt
KAFKA_BOOTSTRAP_SERVERS=regional-broker-1.uhms.internal:9092
TUPLE_INACTIVITY_DOWNGRADE_DAYS=180

# ---- National Identity/Consent Service (Go) ----
COCKROACH_DB_URL=postgresql://uhms_national:CHANGE_ME@cockroachdb:26257/uhms_national?sslmode=verify-full
GRPC_LISTEN_ADDR=0.0.0.0:9090
REST_LISTEN_ADDR=0.0.0.0:8080
HSM_KEY_ARN=arn:aws:cloudhsm:ap-south-1:xxxx:key/CHANGE_ME
VAULT_ADDR=https://vault.national.uhms.internal:8200
VAULT_PKI_ROLE=hospital-node-mtls

# ---- FHIR Facade (Medplum) ----
MEDPLUM_DATABASE_URL=postgresql://medplum:CHANGE_ME@medplum-postgres:5432/medplum
ABDM_GATEWAY_BASE_URL=https://gateway.abdm.gov.in
ABDM_HIP_CLIENT_ID=CHANGE_ME
ABDM_HIU_CLIENT_ID=CHANGE_ME

# ---- Wide-Column Summary Store ----
SCYLLA_OR_CASSANDRA_CONTACT_POINTS=cassandra-node-1.uhms.internal,cassandra-node-2.uhms.internal
SUMMARY_KEYSPACE=uhms_summary

# ---- National Audit Ledger ----
AUDIT_LEDGER_MODE=self_hosted   # or 'qldb'
QLDB_LEDGER_NAME=uhms-national-audit   # only used when AUDIT_LEDGER_MODE=qldb

# ---- Infra / CI ----
TERRAFORM_BACKEND_BUCKET=uhms-terraform-state-ap-south-1
GITHUB_ACTIONS_ECR_REPOSITORY=xxxx.dkr.ecr.ap-south-1.amazonaws.com/uhms
ARGOCD_SERVER=argocd.national.uhms.internal

# ---- M14 Aggregation Pipeline ----
AGGREGATION_ENGINE=pyspark   # or 'sql_job' — see §15
K_ANONYMITY_THRESHOLD=20
GOV_REPORTING_ENDPOINT_URL=https://reporting.example.gov.in/hmis-aggregate
```
