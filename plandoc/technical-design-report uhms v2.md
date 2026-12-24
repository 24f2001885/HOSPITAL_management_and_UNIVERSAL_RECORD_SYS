# TECHNICAL DESIGN REPORT: UHMS v2 (Unified Hospital Management & Health Records System)

Companion to the UHMS v2 PDR (M0–M15). Clean greenfield specification · 24 December 2026 · No patient web portal (`web-public` removed).

---

## 1. Introduction & Conventions

### 1.1 Languages and Runtimes
| Component | Stack |
|---|---|
| Hospital platform | Node.js 24 LTS, NestJS 11, TypeScript, Prisma |
| Identity & Consent service | Go 1.27 |
| AI service | Python 3.13, FastAPI |
| Hospital and platform web | React 19, TypeScript, Vite, Tailwind CSS (no patient web) |
| Patient and doctor apps | React Native 0.87+ (New Architecture) |
| Databases | PostgreSQL 18; YugabyteDB from M7 (aligned with PDR) |
| Cache & queues | Valkey (BSD-3-Clause) |

Exact patch versions are pinned in lockfiles at M0.

### 1.2 Naming
- `snake_case`: database names, JSON keys, event fields, enum values, Python code.
- `PascalCase`: classes, DTOs, types.
- TypeScript and Go internals use their idiomatic `camelCase` and convert to `snake_case` at every DTO or struct boundary (exception carried over from v1).
- REST paths: plural nouns in kebab-case under `/api/v1`, for example `/api/v1/lab-orders`.

### 1.3 Linting
ESLint and Prettier; `gofmt` and `golangci-lint`; `ruff`; `sqlfluff`. A custom ESLint rule forbids using the Prisma client outside the tenancy module.

---

## 2. System Architecture

### 2.1 Components
```
Patient App    Hospital Web (private)    Platform Console    Doctor App (M15)
     └──────────────────┬────────────────────────┴──────────────────┘
                          API Gateway (TLS, rate limits)
          ┌──────────────────────┼────────────────────────┐
   Hospital Platform      Identity & Consent          AI Service
   (NestJS modules)          (Go service)        (no database access)
          │                      │               STT · TTS · LLM · OCR
     platform_db            identity_db
   (PostgreSQL + RLS)        (PostgreSQL)
          │
   Valkey · Object storage · Workers · Source adapters (dedicated UHMS, OpenMRS)
```

**Platform modules:** `tenancy`, `auth`, `patients`, `appointments`, `queue`, `encounters`, `prescriptions`, `safety`, `reports`, `beds`, `nursing`, `theatre`, `pharmacy`, `equipment`, `rostering`, `billing`, `referrals`, `emergency`, `sensitive`, `record_exchange`, `intake`, `briefs`, `notifications`, `support`, `audit`, `sync`. A module reads another module's data only through its service interface.

### 2.2 Ownership Rules
- Identity, consent and emergency grants live only in `identity_db`.
- Clinical data is tenant-owned and lives in `platform_db` (shared) or the tenant's own copy of it (dedicated).
- Patient uploads and intake drafts are patient-owned.
- The AI service receives a context bundle and returns JSON. It holds no database credentials.

### 2.3 Deployment Models
| Model | Runs | Notes |
|---|---|---|
| Shared | One platform, many tenants | Row-level security on every tenant table |
| Dedicated / on-premises | Same containers for one tenant | Calls the central identity service over mTLS; exposes the source API; holds an on-site signing key for offline device transfer |
| Local dev / test | Docker Compose, synthetic data | Includes optional OpenMRS profile |

### 2.4 End-to-End Flow
1. Patient completes intake in the app and submits it to a hospital with an appointment.
2. The platform stores a tenant-owned copy and queues a brief job.
3. At reception the patient shows a share QR; redeeming it activates a consent grant.
4. `record_exchange` asks the identity service for an access decision, then reads permitted records from each source.
5. The platform de-identifies the context and calls the AI service; the doctor sees the brief.
6. The doctor signs the note and prescription; the safety check is re-run on the server.
7. An outbox event creates reminders and notifies the patient app.

---

## 3. Flagship Feature: Consent-Gated Record Access (`resolve_access()`)

The hardest problem: many hospitals share one platform, yet each sees another's records only with permission, and a revoke must hold immediately.

### 3.1 Contract
```
resolve_access({
  patient_id, requester: { subject_type, subject_id, tenant_id, roles },
  resource_types: [summary | encounter | prescription | lab_result | document | admission | sensitive],
  purpose: treatment | emergency | self | nominee,
  emergency_access_id?, sensitive_unlock_id?
}) -> {
  granted, effective_scope, grant_id, grant_version,
  allowed: { resource_types, item_ids?, source_tenant_ids? },
  denial_code, audit_entry_id, decision_token
}
```

### 3.2 Algorithm
1. Verify the requester is active and, for staff, the tenant is active. Role permissions were already checked by the platform; both checks must pass.
2. `self`: the token subject must equal `patient_id`. `nominee`: the nominee must be verified with `view_records`. Both see only signed or released records, never briefs or drafts.
3. `emergency`: require an unexpired `emergency_accesses` row for this patient, tenant and staff member. Scope is `emergency`.
4. Otherwise select active, unexpired grants for (patient, requesting tenant) `FOR SHARE`. None means deny.
5. If a standing grant has `last_visit_at` older than 180 days, treat it as `summary_only` now, without waiting for the nightly job.
6. Apply the scope matrix.
7. Sensitive records require an unexpired `sensitive_unlocks` row and a non-intern. Across tenants the grant must also include that category explicitly. Emergency access never includes it.
8. Write the audit entry in the same transaction. If the write fails, deny.
9. Return a signed `decision_token` (30 s expiry, audience = source deployment).

| Scope | Summary | Selected items | Referral attachments | Full history |
|---|---|---|---|---|
| `summary_only` | yes | no | no | no |
| `selected_records` | yes | listed only | no | no |
| `referral_scoped` | yes | no | yes, while referral is open | no |
| `full` | yes | yes | yes | yes |
| `emergency` | yes | yes | yes | yes, 60 minutes |

Bills, internal remarks, unsigned drafts and AI briefs are never shared across tenants at any scope.

### 3.3 Record Exchange
1. Platform guard checks role permission and feature flags.
2. `record_exchange` calls `resolve_access()`; decisions are **never cached**.
3. Shared-platform sources are read in a transaction as the `uhms_exchange` role, with `app.patient_id` and `app.source_tenant_id` set.
4. Dedicated sources are called with the decision token. OpenMRS is called through its adapter after the decision.
5. Results are merged and labelled by source. Unreachable sources are listed in `missing_sources` and queued for retry.
6. Foreign records are returned for display and are not copied into the requester's tables.

### 3.4 Guarantees and Edge Cases
- **Revocation:** every decision requested after a revoke commits is denied. A request already in flight may finish. Open screens get a server-sent event and clear the data. Anything already printed or noted cannot be recalled.
- **Duplicate requests:** a partial unique index and `Idempotency-Key` stop duplicate grants.
- **No hidden side effects:** a denied read does not create a consent request. Staff request consent explicitly with `POST /consents`, rate-limited per tenant.
- **Identity service down:** cross-tenant reads fail closed; a tenant's own records keep working.
- **Merged identities:** follow `merged_into_id`; grants given to a temporary identity need fresh confirmation.
- **Probing:** "no such patient" and "no permission" return the same response.
- **Tests:** `resolve_access.conformance.json` holds input and expected decision for every branch and runs on every change.

---

## 4. Database Design

### 4.0 Common Rules
- Every table has `id` (UUID v7, Primary Key) and `created_at` (TIMESTAMPTZ, Not Null, Default `now()`). Mutable tables also have `updated_at` (TIMESTAMPTZ, Not Null). These are not repeated below.
- **[T] tenant table:** adds `tenant_id` (UUID, Not Null, FK → tenants.id), Unique (`tenant_id`, `id`), row-level security. References between [T] tables are composite: (`tenant_id`, `x_id`) → parent (`tenant_id`, `id`), because PostgreSQL foreign-key checks bypass row-level security.
- **[P] patient link:** adds `patient_id` (UUID, Not Null); (`tenant_id`, `patient_id`) → `tenant_patients`.
- **[O] patient-owned:** adds `patient_id` (UUID, Not Null); visible only to that patient unless shared.
- `_at` = TIMESTAMPTZ. `FK x` = foreign key to `x.id`. `NN` = Not Null. Status fields are ENUMs.

### 4.0.1 Row-Level Security
```sql
ALTER TABLE encounters ENABLE ROW LEVEL SECURITY;
ALTER TABLE encounters FORCE ROW LEVEL SECURITY;

CREATE POLICY tenant_isolation ON encounters TO uhms_app
  USING      (tenant_id = NULLIF(current_setting('app.tenant_id', true), '')::uuid)
  WITH CHECK (tenant_id = NULLIF(current_setting('app.tenant_id', true), '')::uuid);

CREATE POLICY exchange_read ON encounters FOR SELECT TO uhms_exchange
  USING (tenant_id  = NULLIF(current_setting('app.source_tenant_id', true), '')::uuid
     AND patient_id = NULLIF(current_setting('app.patient_id', true), '')::uuid
     AND status IN ('signed','amended'));

CREATE POLICY patient_self ON encounters FOR SELECT TO uhms_patient
  USING (patient_id = NULLIF(current_setting('app.patient_id', true), '')::uuid
     AND status IN ('signed','amended'));
```
Context is set with `set_config(name, value, true)` inside each transaction, so it cannot leak through the connection pool. An unset context returns no rows. No runtime role owns tables or has `BYPASSRLS`. Workers use `uhms_app` and set the context per job. Shareable child tables without `patient_id` (`prescription_versions`, `lab_result_values`) get exchange and patient policies that check the parent row with `EXISTS`. Database roles: `uhms_owner` (migrations), `uhms_app`, `uhms_exchange`, `uhms_patient`, `uhms_auth`, `uhms_platform` (no grants on clinical tables).

### 4.1 identity_db

`patient_identities`
- `abha_number` (VARCHAR(17), Unique, Nullable) — null only for temporary identities
- `abha_address` (VARCHAR(100), Nullable)
- `abha_status` (ENUM verified|pending|temporary, NN)
- `full_name` (VARCHAR(255), NN)
- `date_of_birth` (DATE, Nullable)
- `gender` (VARCHAR(20))
- `phone_e164` (VARCHAR(16), Nullable) — not unique; families share phones
- `preferred_language` (VARCHAR(10), NN, Default 'en')
- `merged_into_id` (UUID, FK patient_identities, Nullable)

`patient_devices`
- `patient_id` (UUID, FK patient_identities, NN)
- `platform` (ENUM android|ios, NN)
- `public_key` (TEXT, NN) — P-256
- `push_token` (TEXT)
- `revoked_at`

`tenant_registry`
- `tenant_id` (UUID, Unique, NN)
- `name` (VARCHAR(255), NN)
- `status` (ENUM active|suspended, NN)
- `source_api_url` (TEXT, Nullable) — dedicated tenants

`consent_grants`
- `patient_id` (UUID, FK patient_identities, NN)
- `grantee_tenant_id` (UUID, FK tenant_registry.tenant_id, NN)
- `scope` (ENUM summary_only|selected_records|referral_scoped|full, NN)
- `grant_type` (ENUM session|standing|referral, NN)
- `status` (ENUM pending|active|revoked|expired, NN, Default pending)
- `requested_by_staff_id` (UUID, Nullable)
- `referral_id` (UUID, Nullable)
- `approved_via` (ENUM app|qr|card|otp|nominee, Nullable)
- `nominee_id` (UUID, FK nominees, Nullable)
- `includes_sensitive` (TEXT[], NN, Default '{}')
- `activated_at`, `expires_at`, `revoked_at`, `last_visit_at`
- `version` (BIGINT, NN, Default 1)
- Partial Unique (`patient_id`, `grantee_tenant_id`, `grant_type`) WHERE status IN ('pending','active')

`consent_grant_items`
- `grant_id` (UUID, FK consent_grants, NN)
- `source_tenant_id` (UUID, Nullable) — null for patient uploads
- `resource_type` (VARCHAR(40), NN)
- `resource_id` (UUID, NN)
- Unique (`grant_id`, `resource_type`, `resource_id`)

`share_tokens`
- `patient_id` (UUID, FK patient_identities, NN)
- `token_hash` (CHAR(64), Unique, NN)
- `short_code_hmac` (CHAR(64), NN)
- `scope`, `grant_type` (as in consent_grants, NN)
- `items` (JSONB)
- `expires_at` (NN) — 5 minutes
- `consumed_at`, `consumed_by_tenant_id` (UUID)

`nominees`
- `patient_id` (UUID, FK patient_identities, NN)
- `name` (VARCHAR(255), NN)
- `phone_e164` (VARCHAR(16), NN)
- `relationship` (VARCHAR(40), NN)
- `is_guardian` (BOOLEAN, NN, Default false)
- `permissions` (TEXT[], NN) — manage_consent, view_records, receive_alerts
- `status` (ENUM pending|verified|revoked, NN)
- `verified_at`

`dependent_profiles`
- `guardian_patient_id` (UUID, FK patient_identities, NN)
- `dependent_patient_id` (UUID, FK patient_identities, NN)
- `display_label` (VARCHAR(100), NN)
- `relationship` (VARCHAR(40), NN) — child, parent, spouse, ward, other
- `consent_basis` (ENUM legal_guardian|caregiver_mandate, NN)
- `review_required_at` (DATE, Nullable) — e.g. 18th birthday for minors
- `status` (ENUM active|pending_review|revoked, NN, Default active)
- Unique (`guardian_patient_id`, `dependent_patient_id`)

`nfc_cards`
- `patient_id` (UUID, FK patient_identities, NN)
- `card_uid_hmac` (CHAR(64), Unique, NN)
- `status` (ENUM active|lost|deactivated, NN)

`otp_challenges`
- `subject_type` (ENUM patient|staff|nominee, NN)
- `subject_id` (UUID, NN)
- `purpose` (ENUM login|password_reset|consent|nominee|referral_pdf_passcode, NN)
- `code_hmac` (CHAR(64), NN)
- `attempts` (SMALLINT, NN, Default 0)
- `expires_at` (NN), `consumed_at`

`refresh_tokens`
- `subject_type` (ENUM patient|staff|platform_admin, NN)
- `subject_id` (UUID, NN)
- `family_id` (UUID, NN)
- `token_hash` (CHAR(64), Unique, NN)
- `device_id` (UUID)
- `expires_at` (NN), `rotated_at`, `revoked_at`

`emergency_accesses`
- `patient_id` (UUID, FK patient_identities, NN)
- `tenant_id` (UUID, NN), `staff_id` (UUID, NN)
- `pathway` (ENUM conscious|unconscious_attended|unidentified, NN)
- `reason` (TEXT, NN, CHECK length ≥ 10)
- `expires_at` (NN, CHECK ≤ created_at + 60 minutes)
- `disputed_at`, `reviewed_at`, `reviewed_by` (UUID), `review_outcome` (VARCHAR(40))

`sensitive_unlocks`
- `patient_id` (UUID, NN), `tenant_id` (UUID, NN), `staff_id` (UUID, NN)
- `category` (ENUM mental_health|hiv_reproductive|substance_abuse|minor, NN)
- `reason` (TEXT, NN), `expires_at` (NN)

`identity_audit_entries` (insert-only)
- `actor_type` (VARCHAR(30), NN), `actor_id` (UUID, NN)
- `patient_id` (UUID), `tenant_id` (UUID)
- `action` (VARCHAR(100), NN)
- `decision` (ENUM granted|denied|n_a, NN)
- `grant_id` (UUID), `metadata` (JSONB)

### 4.2 platform_db: Tenancy and Staff

`tenants`
- `name` (VARCHAR(255), NN)
- `tenant_type` (ENUM hospital|clinic|solo_practice, NN)
- `deployment_model` (ENUM shared|dedicated, NN)
- `plan` (ENUM t1|t2|t3|solo, NN)
- `status` (ENUM pending|provisioning|active|suspended, NN)
- `region` (VARCHAR(100), NN)
- `data_key_ref` (VARCHAR(255), NN)
- `is_synthetic` (BOOLEAN, NN, Default false) — set at creation, immutable

`facilities` [T]
- `name` (VARCHAR(255), NN), `hfr_id` (VARCHAR(40)), `address` (TEXT), `region` (VARCHAR(100), NN)

`feature_catalogue`
- `feature_key` (VARCHAR(64), Unique, NN)
- `min_plan` (ENUM t1|t2|t3|solo, NN)
- `depends_on` (TEXT[], NN, Default '{}')
- `requires_regulatory_approval` (BOOLEAN, NN, Default false)

`tenant_features` [T]
- `feature_key` (VARCHAR(64), FK feature_catalogue.feature_key, NN)
- `enabled` (BOOLEAN, NN), `changed_by` (UUID, NN)
- Unique (`tenant_id`, `feature_key`)

`regulatory_approvals`
- `feature_key` (VARCHAR(64), NN), `reference_no` (VARCHAR(100), NN)
- `valid_from` (DATE, NN), `valid_to` (DATE)

`tenant_signing_keys` [T]
- `kid` (VARCHAR(64), Unique, NN), `public_key` (TEXT, NN), `kms_key_ref` (VARCHAR(255), NN), `revoked_at`

`platform_admin_accounts`
- `full_name` (VARCHAR(255), NN), `email` (VARCHAR(255), Unique, NN), `password_hash` (VARCHAR(255), NN)

`staff_login_directory` (readable only by `uhms_auth`, used before tenant context exists)
- `email` (CITEXT, Unique, NN), `tenant_id` (UUID, NN), `staff_account_id` (UUID, NN)

`staff_accounts` [T]
- `full_name` (VARCHAR(255), NN), `email` (CITEXT, Unique, NN)
- `password_hash` (VARCHAR(255), NN)
- `hpr_id` (VARCHAR(40)), `is_intern` (BOOLEAN, NN, Default false), `is_active` (BOOLEAN, NN, Default true)

`staff_devices` [T]
- `staff_account_id` (UUID, FK staff_accounts, NN), `device_hash` (CHAR(64), NN), `trusted_until`

`roles`
- `tenant_id` (UUID, Nullable) — null = system role
- `name` (VARCHAR(64), NN); Unique NULLS NOT DISTINCT (`tenant_id`, `name`)

`role_permissions`
- `role_id` (UUID, FK roles, NN), `resource` (VARCHAR(64), NN), `action` (VARCHAR(32), NN)
- `scope` (ENUM own_tenant|assigned|consented, NN)
- Unique (`role_id`, `resource`, `action`)

`departments` [T]
- `facility_id` (UUID, FK facilities, NN), `name` (VARCHAR(100), NN)

`staff_role_assignments` [T]
- `staff_account_id` (UUID, FK staff_accounts, NN), `role_id` (UUID, FK roles, NN)
- `facility_id` (UUID, NN), `department_id` (UUID)

`duty_shifts` [T]
- `staff_account_id` (UUID, NN), `department_id` (UUID, NN), `during` (TSTZRANGE, NN), `is_on_call` (BOOLEAN, NN)

### 4.3 platform_db: Patients, Visits, Prescriptions

`tenant_patients` — Primary Key (`tenant_id`, `patient_id`)
- `local_mrn` (VARCHAR(40), NN), `full_name` (VARCHAR(255), NN), `date_of_birth` (DATE), `gender` (VARCHAR(20)), `phone_e164` (VARCHAR(16))
- Unique (`tenant_id`, `local_mrn`)

`appointments` [T][P]
- `facility_id` (UUID, NN), `doctor_staff_id` (UUID, NN)
- `slot_start` (NN), `slot_end` (NN)
- `source` (ENUM online|counter|referral, NN)
- `status` (ENUM booked|confirmed|completed|no_show|cancelled|superseded, NN)
- `priority` (SMALLINT, NN, Default 0), `superseded_by_id` (UUID)
- Partial Unique (`tenant_id`, `doctor_staff_id`, `slot_start`) WHERE status IN ('booked','confirmed')

`queue_counters` [T]
- `doctor_staff_id` (UUID, NN), `queue_date` (DATE, NN), `last_token` (INTEGER, NN)
- Unique (`tenant_id`, `doctor_staff_id`, `queue_date`)

`queue_tokens` [T][P]
- `appointment_id` (UUID), `doctor_staff_id` (UUID, NN), `queue_date` (DATE, NN), `token_number` (INTEGER, NN)
- `triage` (ENUM emergency|priority|normal, NN)
- `status` (ENUM waiting|called|in_consultation|done|skipped, NN)
- Unique (`tenant_id`, `doctor_staff_id`, `queue_date`, `token_number`)

`encounters` [T][P]
- `facility_id` (UUID, NN), `doctor_staff_id` (UUID, NN), `appointment_id` (UUID)
- `visit_type` (ENUM opd|ipd|emergency|referral, NN)
- `notes` (TEXT), `internal_remarks` (TEXT), `diagnoses` (JSONB)
- `status` (ENUM open|signed|amended, NN), `signed_at`

`encounter_amendments` [T][P]
- `encounter_id` (UUID, NN), `body` (TEXT, NN), `reason` (TEXT, NN), `authored_by` (UUID, NN)

`summary_entries` [T][P]
- `entry_type` (ENUM allergy|allergy_none_known|condition|medication|diagnosis|blood_group, NN)
- `code` (VARCHAR(32)), `display_text` (VARCHAR(255), NN)
- `status` (ENUM active|resolved|entered_in_error, NN), `recorded_by` (UUID, NN)

`prescriptions` [T][P]
- `encounter_id` (UUID, NN), `prescribing_staff_id` (UUID, NN)
- `current_version_id` (UUID), `status` (ENUM active|stopped, NN)

`prescription_versions` [T]
- `prescription_id` (UUID, NN), `version_number` (INTEGER, NN)
- `items` (JSONB, NN) — drug_concept_code, name, dose, route, frequency, duration_days, quantity, advice
- `prior_version_id` (UUID), `is_superseded` (BOOLEAN, NN, Default false)
- `signed_at`, `signed_by` (UUID), `co_signed_by` (UUID), `safety_check_id` (UUID)
- Unique (`tenant_id`, `prescription_id`, `version_number`); signed rows cannot be updated except `is_superseded`

`dispense_lines` [T]
- `prescription_version_id` (UUID, NN), `item_index` (SMALLINT, NN)
- `quantity_prescribed` (NUMERIC(10,2), NN)
- `quantity_dispensed` (NUMERIC(10,2), NN, Default 0, CHECK ≤ quantity_prescribed)
- Unique (`tenant_id`, `prescription_version_id`, `item_index`); rows are created on signing, and a superseded version cannot be dispensed

`prescription_templates` [T]
- `owner_staff_id` (UUID, NN), `is_shared` (BOOLEAN, NN, Default false)
- `name` (VARCHAR(120), NN), `diagnosis_hint` (VARCHAR(255))
- `items` (JSONB, NN) — drug_concept_code, name, dose, route, frequency, duration_days, quantity, advice
- `is_active` (BOOLEAN, NN, Default true)

`follow_up_reminders` [T][P]
- `encounter_id` (UUID, NN), `doctor_staff_id` (UUID, NN)
- `due_date` (DATE, NN), `reason` (VARCHAR(255), NN), `instructions` (TEXT)
- `appointment_id` (UUID, Nullable)
- `status` (ENUM scheduled|sent|completed|cancelled, NN, Default scheduled)

### 4.4 platform_db: Drug Safety

`drug_concepts` (global)
- `code` (VARCHAR(32), Unique, NN) — SNOMED CT
- `name` (VARCHAR(255), NN), `ingredient_codes` (TEXT[], NN), `drug_classes` (TEXT[], NN)

`drug_brand_map` (global)
- `brand_name` (VARCHAR(255), NN), `drug_concept_code` (VARCHAR(32), NN)

`safety_rules` (global)
- `rule_type` (ENUM allergy|condition|renal|interaction|duplicate, NN)
- `severity` (ENUM critical|warning|info, NN)
- `drug_selector` (JSONB, NN), `condition` (JSONB, NN), `message` (TEXT, NN)
- `ruleset_version` (INTEGER, NN), `source` (TEXT, NN), `reviewed_by` (VARCHAR(255), NN)

`safety_checks` [T][P]
- `prescription_version_id` (UUID, NN), `ruleset_version` (INTEGER, NN), `input_hash` (CHAR(64), NN)
- `result` (ENUM alerts|no_alerts|incomplete, NN)
- `missing_data` (JSONB, NN), `sources_checked` (JSONB, NN)

`safety_alerts` [T]
- `safety_check_id` (UUID, NN), `rule_id` (UUID, FK safety_rules, NN), `severity` (NN), `evidence` (JSONB, NN)

`safety_overrides` [T]
- `safety_alert_id` (UUID, NN), `staff_id` (UUID, NN), `reason` (TEXT, NN, CHECK length ≥ 10)

### 4.5 platform_db: Reports and Documents

`lab_test_orders` [T][P]
- `encounter_id` (UUID), `ordering_staff_id` (UUID, NN)
- `test_code` (VARCHAR(32)), `test_type` (VARCHAR(255), NN)
- `status` (ENUM ordered|sample_collected|in_progress|completed|cancelled, NN)

`lab_test_results` [T][P]
- `order_id` (UUID), `version_number` (INTEGER, NN), `prior_result_id` (UUID), `document_id` (UUID)
- `source` (ENUM lab_verified|external_unverified, NN)
- `status` (ENUM uploaded|verified|released, NN)
- `verified_by_staff_id` (UUID), `verified_at`, `released_at`, `is_critical` (BOOLEAN, NN, Default false)

`lab_result_values` [T]
- `result_id` (UUID, NN), `analyte_code` (VARCHAR(20)) — LOINC
- `value_num` (NUMERIC), `value_text` (TEXT), `unit` (VARCHAR(20)), `ref_low` (NUMERIC), `ref_high` (NUMERIC)
- `measured_at` (NN), `is_confirmed` (BOOLEAN, NN, Default false)

`report_templates` [T]
- `kind` (ENUM lab|radiology, NN), `name` (VARCHAR(120), NN), `test_code` (VARCHAR(32))
- `schema` (JSONB, NN) — analytes/units/reference ranges or structured findings fields
- `body_template` (TEXT), `is_active` (BOOLEAN, NN, Default true)

`medical_documents` [T][P]
- `kind` (ENUM lab_report|radiology|prescription_scan|discharge|consent_form|other, NN)
- `storage_key` (TEXT, NN), `sha256` (CHAR(64), NN), `mime_type` (VARCHAR(100), NN), `size_bytes` (BIGINT, NN)
- `source` (ENUM lab_verified|external_unverified, NN)
- `ocr_status` (ENUM pending|done|failed, NN), `ocr_text` (TEXT), `dicom_study_uid` (VARCHAR(128))

`patient_documents` [O]
- `kind`, `storage_key`, `sha256`, `mime_type`, `size_bytes` (as above, NN)
- `ocr_status` (NN), `ocr_text` (TEXT) — always shown as patient-uploaded, unverified

`sensitive.records` [T][P] (separate schema)
- `encounter_id` (UUID), `category` (ENUM as in sensitive_unlocks, NN)
- `content_ciphertext` (BYTEA, NN), `key_version` (INTEGER, NN)

### 4.6 platform_db: Beds, Nursing, Theatre

`wards` [T]
- `facility_id` (UUID, NN), `department_id` (UUID), `name` (VARCHAR(100), NN)

`bed_types` [T]
- `name` (VARCHAR(60), NN), `is_critical_care` (BOOLEAN, NN)

`beds` [T]
- `ward_id` (UUID, NN), `bed_type_id` (UUID, NN), `code` (VARCHAR(30), NN)
- `status` (ENUM available|reserved|occupied|cleaning|maintenance|blocked, NN)
- Unique (`tenant_id`, `ward_id`, `code`)

`admissions` [T][P]
- `encounter_id` (UUID, NN), `admitting_staff_id` (UUID, NN)
- `status` (ENUM admitted|discharge_pending|discharged, NN)
- `admitted_at` (NN), `estimated_discharge_at`, `discharged_at`

`bed_allocations` [T][P]
- `bed_id` (UUID, NN), `admission_id` (UUID), `referral_id` (UUID)
- `during` (TSTZRANGE, NN), `status` (ENUM reserved|active|ended|expired|cancelled, NN)
```sql
CREATE EXTENSION IF NOT EXISTS btree_gist;
ALTER TABLE bed_allocations ADD CONSTRAINT bed_no_overlap
  EXCLUDE USING gist (bed_id WITH =, during WITH &&)
  WHERE (status IN ('reserved','active'));
```

`bed_state_events` [T]
- `bed_id` (UUID, NN), `from_status` (NN), `to_status` (NN), `actor_staff_id` (UUID), `reason` (TEXT)

`housekeeping_tasks` [T]
- `bed_id` (UUID, NN), `status` (ENUM open|in_progress|done, NN), `assigned_to` (UUID), `completed_at`

`care_plans` [T][P]
- `admission_id` (UUID, NN), `body` (JSONB, NN), `is_active` (BOOLEAN, NN)

`vitals_logs` [T][P] (append-only)
- `admission_id` (UUID, NN), `logged_by` (UUID, NN), `vitals` (JSONB, NN), `measured_at` (NN)
- `client_id` (UUID, NN), `corrects_log_id` (UUID)
- Unique (`tenant_id`, `client_id`)

`medication_administrations` [T][P] (append-only)
- `admission_id` (UUID, NN), `prescription_version_id` (UUID, NN), `item_index` (SMALLINT, NN)
- `status` (ENUM given|missed|refused, NN), `administered_at` (NN), `administered_by` (UUID, NN), `client_id` (UUID, NN)
- Unique (`tenant_id`, `client_id`)

`shift_handovers` [T]
- `ward_id` (UUID, NN), `from_staff_id` (UUID, NN), `to_staff_id` (UUID, NN), `notes` (TEXT, NN)

`discharge_summaries` [T][P]
- `admission_id` (UUID, NN), `summary` (JSONB, NN), `status` (ENUM draft|signed, NN), `signed_by` (UUID), `signed_at`
- Unique (`tenant_id`, `admission_id`)

`operation_theatres` [T]
- `facility_id` (UUID, NN), `name` (VARCHAR(100), NN), `status` (ENUM open|maintenance|closed, NN)

`surgery_bookings` [T][P]
- `theatre_id` (UUID, NN), `admission_id` (UUID), `during` (TSTZRANGE, NN), `procedure_code` (VARCHAR(32), NN)
- `urgency` (ENUM elective|urgent|emergency, NN)
- `status` (ENUM scheduled|checked_in|in_progress|completed|cancelled|bumped, NN)
- `consent_document_id` (UUID), `bumped_by_id` (UUID)
- Exclude (`theatre_id` =, `during` &&) WHERE status IN ('scheduled','checked_in','in_progress')

`surgery_team_members` [T]
- `booking_id` (UUID, NN), `staff_account_id` (UUID, NN), `team_role` (VARCHAR(40), NN)
- `during` (TSTZRANGE, NN), `is_active` (BOOLEAN, NN)
- Exclude (`staff_account_id` =, `during` &&) WHERE is_active

`surgery_checklists` [T]
- `booking_id` (UUID, NN), `phase` (ENUM pre_op|sign_in|time_out|sign_out, NN), `items` (JSONB, NN), `completed_by` (UUID), `completed_at`
- Unique (`tenant_id`, `booking_id`, `phase`)

`operation_notes` [T][P]
- `booking_id` (UUID, NN), `note_type` (ENUM operation|anaesthesia, NN), `body` (TEXT, NN), `signed_by` (UUID), `signed_at`

### 4.7 platform_db: Pharmacy, Equipment, Billing

`pharmacy_items` [T]
- `drug_concept_code` (VARCHAR(32)), `name` (VARCHAR(255), NN), `unit` (VARCHAR(20), NN), `reorder_level` (NUMERIC(10,2), NN)

`stock_batches` [T]
- `item_id` (UUID, NN), `batch_no` (VARCHAR(60), NN), `expiry_date` (DATE, NN), `quantity` (NUMERIC(12,2), NN, CHECK ≥ 0)

`stock_movements` [T] (append-only)
- `batch_id` (UUID, NN), `movement_type` (ENUM purchase|dispense|consume|adjust|expire, NN), `quantity` (NUMERIC(12,2), NN), `ref_type` (VARCHAR(40)), `ref_id` (UUID), `actor_staff_id` (UUID, NN)

`equipment` [T]
- `asset_tag` (VARCHAR(60), NN), `name` (VARCHAR(255), NN), `ward_id` (UUID), `status` (ENUM available|in_use|maintenance|retired, NN)
- Unique (`tenant_id`, `asset_tag`)

`equipment_assignments` [T]
- `equipment_id` (UUID, NN), `admission_id` (UUID, NN), `during` (TSTZRANGE, NN)

`maintenance_logs` [T]
- `equipment_id` (UUID, NN), `performed_on` (DATE, NN), `next_due_on` (DATE), `notes` (TEXT)

`tariffs` [T]
- `code` (VARCHAR(40), NN), `name` (VARCHAR(255), NN), `amount` (NUMERIC(12,2), NN)

`billing_records` [T][P]
- `encounter_id` (UUID), `total_amount` (NUMERIC(12,2), NN), `status` (ENUM open|finalised|cancelled, NN)

`billing_line_items` [T]
- `billing_record_id` (UUID, NN), `description` (VARCHAR(255), NN), `quantity` (NUMERIC(10,2), NN), `amount` (NUMERIC(12,2), NN), `source_type` (VARCHAR(40)), `source_id` (UUID)

`payment_records` [T] (record only; no money is processed)
- `billing_record_id` (UUID, NN), `amount` (NUMERIC(12,2), NN), `method` (VARCHAR(30), NN), `external_reference` (VARCHAR(100))

### 4.8 platform_db: Referrals, Intake and AI

`referrals` [T][P] — extra policy lets the destination tenant select rows addressed to it
- `referring_staff_id` (UUID, NN), `destination_tenant_id` (UUID), `destination_name` (VARCHAR(255), NN), `destination_contact` (VARCHAR(255))
- `reason` (TEXT, NN), `attached_items` (JSONB, NN), `grant_id` (UUID)
- `channel` (ENUM in_network|email|whatsapp, NN)
- `status` (ENUM sent|viewed|accepted|declined|patient_arrived|completed|cancelled, NN)

`external_referral_dispatches` [T][P] (encrypted PDF packets for non-UHMS hospitals; no web viewer)
- `referral_id` (UUID, NN), `channel` (ENUM email|whatsapp, NN), `recipient_contact` (VARCHAR(255), NN)
- `document_id` (UUID, NN) — encrypted PDF in object storage
- `passcode_hmac` (CHAR(64), NN) — opening passcode sent out-of-band via SMS/voice
- `delivery_status` (ENUM queued|sent|failed|revoked, NN, Default queued)
- `expires_at` (NN), `sent_at`, `revoked_at`

`intake_sessions` [O]
- `language` (VARCHAR(10), NN), `status` (ENUM in_progress|awaiting_confirmation|submitted|abandoned, NN), `structured_report` (JSONB), `client_id` (UUID, Unique, NN)

`intake_messages` [O]
- `session_id` (UUID, FK intake_sessions, NN), `seq` (INTEGER, NN), `sender` (ENUM patient|assistant, NN), `input_mode` (ENUM voice|text, NN), `body` (TEXT, NN)
- Unique (`session_id`, `seq`)

`intake_submissions` [T][P] — the tenant's own copy
- `session_id` (UUID, NN), `appointment_id` (UUID), `report` (JSONB, NN), `transcript` (JSONB, NN)

`red_flag_rules` (global)
- `code` (VARCHAR(40), Unique, NN), `patterns` (JSONB, NN) — per language, `advice_key` (VARCHAR(60), NN)

`red_flag_events` [O]
- `session_id` (UUID, NN), `rule_id` (UUID, NN)

`scribe_consents` [T][P]
- `encounter_id` (UUID, NN), `method` (ENUM verbal_recorded|app, NN), `withdrawn_at`

`scribe_sessions` [T][P]
- `encounter_id` (UUID, NN), `consent_id` (UUID, NN), `audio_storage_key` (TEXT), `audio_deleted_at`, `transcript` (TEXT), `draft` (JSONB), `status` (ENUM recording|drafting|ready|signed|failed, NN)

`record_embeddings` [T][P]
- `resource_type` (VARCHAR(40), NN), `resource_id` (UUID, NN), `embedding` (VECTOR, NN), `model_id` (VARCHAR(100), NN)

`clinical_briefs` [T][P]
- `intake_submission_id` (UUID), `appointment_id` (UUID), `content` (JSONB), `source_refs` (JSONB, NN), `model_id` (VARCHAR(100), NN), `prompt_version` (VARCHAR(30), NN), `status` (ENUM generating|ready|failed, NN)

`ai_hints` [T]
- `brief_id` (UUID, NN), `condition_text` (VARCHAR(255), NN), `supporting` (JSONB, NN), `opposing` (JSONB, NN), `status` (ENUM suggested|accepted|rejected, NN), `decided_by` (UUID), `decided_at`

`ai_call_logs`
- `task` (VARCHAR(30), NN), `model_id` (VARCHAR(100), NN), `latency_ms` (INTEGER, NN), `succeeded` (BOOLEAN, NN) — no patient data

### 4.9 platform_db: Cross-Cutting and Integration

`reminder_schedules` [O]
- `source_tenant_id` (UUID, NN), `prescription_version_id` (UUID, NN), `item_index` (SMALLINT, NN), `times` (JSONB, NN), `start_date` (DATE, NN), `end_date` (DATE), `status` (ENUM active|cancelled|finished, NN)

`notifications`
- `recipient_type` (ENUM patient|staff|nominee|platform_admin, NN), `recipient_id` (UUID, NN), `tenant_id` (UUID), `template` (VARCHAR(60), NN), `payload` (JSONB) — no clinical text
- `channel` (ENUM push|in_app|sms|email|whatsapp, NN), `status` (ENUM queued|sent|failed, NN), `read_at`

`support_tickets`
- `raised_by_type` (ENUM patient|staff, NN), `raised_by_id` (UUID, NN), `tenant_id` (UUID), `category` (ENUM record_dispute|consent_dispute|technical|onboarding|platform, NN), `description` (TEXT, NN), `status` (ENUM open|in_progress|resolved, NN), `routed_to` (ENUM hospital_admin|platform_admin, NN)

`audit_log_entries` [T] (insert-only; `UPDATE`, `DELETE`, `TRUNCATE` revoked)
- `actor_type` (VARCHAR(30), NN), `actor_id` (UUID, NN), `patient_id` (UUID), `action` (VARCHAR(100), NN), `resource_type` (VARCHAR(40)), `resource_id` (UUID), `is_break_glass` (BOOLEAN, NN, Default false), `reason` (TEXT), `metadata` (JSONB)

`outbox_events`
- `tenant_id` (UUID), `event_type` (VARCHAR(100), NN), `aggregate_id` (UUID, NN), `payload` (JSONB, NN), `published_at`

`processed_events` — Primary Key (`consumer`, `event_id`)
- `consumer` (VARCHAR(60), NN), `event_id` (UUID, NN)

`retry_jobs` [T][P]
- `source_ref` (UUID, NN), `attempts` (SMALLINT, NN), `next_attempt_at` (NN), `status` (ENUM pending|done|dead, NN)

`idempotency_keys`
- `subject_id` (UUID, NN), `key` (VARCHAR(100), NN), `request_hash` (CHAR(64), NN), `response` (JSONB), `expires_at` (NN)
- Unique (`subject_id`, `key`)

`external_sources`
- `name` (VARCHAR(255), NN), `adapter` (ENUM openmrs|fhir, NN), `base_url` (TEXT, NN), `credential_ref` (VARCHAR(255), NN), `is_active` (BOOLEAN, NN)

`external_patient_links`
- `source_id` (UUID, FK external_sources, NN), `patient_id` (UUID, NN), `external_ref` (VARCHAR(255), NN)
- Unique (`source_id`, `external_ref`)

`fhir_resource_mappings`
- `entity_type` (VARCHAR(50), NN), `entity_id` (UUID, NN), `fhir_type` (VARCHAR(50), NN), `fhir_id` (VARCHAR(255), NN)
- Unique (`entity_type`, `entity_id`, `fhir_type`)

### 4.10 National and Analytics (M7 onward)
`consent_artefacts` (identity_db)
- `patient_id` (UUID, NN), `abdm_artefact_id` (VARCHAR(100), Unique, NN), `requesting_hiu_id` (VARCHAR(64), NN), `hi_types` (JSONB, NN), `purpose_code` (VARCHAR(20), NN), `valid_from` (NN), `valid_to` (NN), `status` (ENUM active|revoked|expired, NN)

`hip_hiu_credentials`
- `credential_type` (ENUM hip|hiu, NN), `abdm_client_id` (VARCHAR(255), NN), `secret_ref` (VARCHAR(255), NN), `status` (ENUM sandbox|certified|revoked, NN), `rotated_at`

`mtls_certificates`
- `tenant_id` (UUID, NN), `serial_number` (VARCHAR(128), Unique, NN), `expires_at` (NN), `status` (ENUM active|revoked|expired, NN)

`tenant_onboarding_requests`
- `name` (VARCHAR(255), NN), `contact_email` (VARCHAR(255), NN), `region` (VARCHAR(100), NN), `deployment_model` (NN), `status` (ENUM submitted|provisioning|certificate_issued|live|rejected, NN), `terraform_run_id` (VARCHAR(255)), `approved_by` (UUID)

`national_audit_ledger_entries` (insert-only, hash-chained)
- `event_type` (VARCHAR(100), NN), `actor_ref` (VARCHAR(255), NN), `payload_hash` (CHAR(64), NN), `previous_entry_hash` (CHAR(64), NN), `entry_hash` (CHAR(64), Unique, NN)

`summary_documents` (Cassandra, only if adopted; partition key `patient_id`, clustering key `source_tenant_id`)
- `entries` (list<frozen<summary_entry>>), `source_version` (BIGINT), `last_synced_at` (TIMESTAMP)

`aggregated_health_stats` (separate reporting database; no patient reference)
- `region` (VARCHAR(100), NN), `age_bucket` (VARCHAR(20), NN), `disease_category` (VARCHAR(100), NN), `time_period` (VARCHAR(20), NN), `count` (INTEGER, NN, CHECK ≥ 20)
- Unique (`region`, `age_bucket`, `disease_category`, `time_period`)

---

## 5. REST API Design

Base path `/api/v1` (omitted below). JSON in `snake_case`. `Authorization: Bearer` unless marked public. Creating `POST`s require `Idempotency-Key`. Lists take `?cursor&limit` and return `{ items, next_cursor }`. Roles follow the PDR section 11 matrix.

### 5.1 Authentication
| Endpoint | Request | Response |
|---|---|---|
| POST /auth/staff-sessions (public) | `{email, password, device_id}` | `{access_token, expires_in}` or `{otp_challenge_id}` |
| POST /auth/otp-challenges (public) | `{subject_type, identifier, purpose}` | `202 {otp_challenge_id, expires_at}` |
| POST /auth/otp-challenges/{id}/verifications (public) | `{code, device_id, device_public_key?}` | `{access_token, refresh_token, expires_in}` |
| POST /auth/tokens | `{refresh_token}` | `{access_token, refresh_token}` |
| DELETE /auth/sessions/current | – | `204` |
| POST /auth/password-resets (public) | `{email}` | `202` |
| PUT /auth/password-resets/{token} (public) | `{new_password}` | `204` |

### 5.2 Platform Console (Platform Admin)
| Endpoint | Request | Response |
|---|---|---|
| GET /platform/tenants | – | list |
| POST /platform/tenants | `{name, tenant_type, deployment_model, plan, region, contact_email, is_synthetic}` | `{tenant_id, status}` |
| PATCH /platform/tenants/{id} | `{status?, plan?}` | tenant |
| PUT /platform/tenants/{id}/features/{feature_key} | `{enabled}` | `{feature_key, enabled}`; `409` if approval or dependency missing |
| GET /platform/operations | – | `{services, retry_queue_depth, active_grant_count}` |
| POST /platform/onboarding-requests (public) | `{name, contact_email, region, deployment_model}` | `{request_id, status}` |
| POST /platform/onboarding-requests/{id}/approvals | – | `{status: "provisioning", terraform_run_id}` |
| GET /platform/audit-ledger | `?event_type&from&to` | list |

### 5.3 Hospital Admin
| Endpoint | Request | Response |
|---|---|---|
| GET /features | – | enabled features |
| GET, POST /facilities · /departments · /wards · /bed-types · /beds · /operation-theatres · /tariffs | fields of the matching table | record or list |
| GET, POST, PATCH /report-templates | `kind, name, test_code?, schema, body_template?, is_active?` | template or list |
| GET /staff-accounts | `?role_id&facility_id&is_active` | list |
| GET /staff-accounts/{id} | – | staff detail |
| POST /staff-accounts | `{full_name, email, role_ids, facility_id, is_intern, hpr_id?}` | `{staff_account_id}` |
| PATCH /staff-accounts/{id} | `{role_ids?, is_active?}` | staff |
| GET /audit-log | `?patient_id&actor_id&from&to` | list |

### 5.4 Patients, Consent, Sharing, Nominees
| Endpoint | Request | Response |
|---|---|---|
| POST /patients | `{abha_number?, full_name, date_of_birth, gender, phone}` | `{patient_id, local_mrn, abha_status}` |
| POST /patient-lookups | one of `{abha_number}`, `{card_uid}` | `{patient_id, display_name, age}` |
| GET /hospitals | `?city&department&search` | active UHMS hospitals for booking |
| GET /hospitals/{id}/doctors | `?department_id` | doctors accepting appointments |
| POST /share-tokens (patient) | `{scope, grant_type, items?}` | `{token, short_code, expires_at}` |
| POST /share-token-redemptions | `{token}` or `{short_code, phone}` | `{grant_id, status, patient}` |
| POST /consents (staff) | `{patient_id, scope, grant_type, reason}` | `{grant_id, status: "pending"}` |
| GET /me/consents | – | list |
| POST /me/consents/{id}/approvals | `{method, scope?, includes_sensitive?}` | `{grant_id, status: "active"}` |
| DELETE /me/consents/{id} | – | `{grant_id, status: "revoked"}` |
| GET /me/dependents | – | linked family/dependent profiles |
| POST /me/dependents | `{full_name, date_of_birth, gender, relationship, consent_basis, abha_number?}` | `{dependent_profile_id, dependent_patient_id}` |
| PATCH /me/dependents/{id}; DELETE /me/dependents/{id} | `{display_label?, status?}` | profile or `204` |
| POST /me/nominees | `{name, phone, relationship, permissions}` | `{nominee_id, status: "pending"}` |
| POST /nominees/{id}/verifications (public) | `{code}` | `{status: "verified"}` |
| DELETE /me/nominees/{id} | – | `204` |
| GET /me/access-log | – | `[{action, actor_role, tenant_name, is_break_glass, created_at}]` |

A verified nominee or guardian signs in by OTP and may call permitted `/me` endpoints with `X-On-Behalf-Of: {patient_id}`; permissions are checked on every request and audited.

### 5.5 Records and Documents
| Endpoint | Request | Response |
|---|---|---|
| GET /me/timeline | `?types&cursor` | entries from all sources, `missing_sources` |
| GET /patients/{id}/summary | – | `{allergy_status, allergies, conditions, medications, diagnoses, blood_group, sources, missing_sources}` |
| GET /patients/{id}/records | `?types&cursor` | permitted records, `missing_sources` |
| POST /me/documents | multipart file, `kind` | `{document_id, source: "patient_uploaded"}` |
| POST /patients/{id}/documents | multipart file, `kind` | `{document_id}` |
| GET /documents/{id}/download-url | – | `{url, expires_in: 60}` |

### 5.6 Appointments and Queue
| Endpoint | Request | Response |
|---|---|---|
| GET /doctors/{id}/slots | `?date` | free slots |
| POST /appointments | `{patient_id, doctor_staff_id, slot_start, source}` | `{appointment_id, status}`; `409 SLOT_TAKEN` |
| GET /me/appointments | `?status&from&to` | patient's appointments across hospitals |
| PATCH /appointments/{id} | `{status?, slot_start?}` | appointment |
| POST /queue-tokens | `{patient_id, doctor_staff_id, appointment_id?, triage}` | `{queue_token_id, token_number}` |
| GET /doctors/{id}/queue | – | ordered tokens |
| PATCH /queue-tokens/{id} | `{status}` | token |
| GET /me/queue-status | – | `{token_number, ahead_of_you}` |

### 5.7 Consultation and Prescriptions
| Endpoint | Request | Response |
|---|---|---|
| POST /encounters | `{patient_id, appointment_id?, visit_type}` | `{encounter_id}` |
| PATCH /encounters/{id} | `{notes?, diagnoses?, internal_remarks?}` (open only) | encounter |
| POST /encounters/{id}/signatures | – | `{status: "signed"}` |
| POST /encounters/{id}/amendments | `{body, reason}` | `{amendment_id}` |
| POST /encounters/{id}/follow-ups | `{due_date, reason, instructions?}` | `{follow_up_id}` |
| GET /me/follow-ups | `?status` | patient's follow-up reminders |
| GET, POST, PATCH /prescription-templates | `{name, diagnosis_hint?, items, is_shared?}` | template or list |
| POST /prescription-drafts | `{encounter_id, text}` | `{items, parser: "llm" or "basic"}` |
| POST /prescriptions | `{patient_id, encounter_id, items}` | `{prescription_id, version_id, version_number}` |
| POST /prescriptions/{id}/versions | `{items}` | `{version_id, version_number}` |
| POST /safety-checks | `{prescription_version_id}` | `{safety_check_id, result, alerts, missing_data}` |
| POST /prescription-versions/{id}/signatures | `{safety_check_id?, overrides: [{alert_id, reason}]}` | `{signed_at}`; `409 SAFETY_BLOCK` |
| GET /patients/{id}/prescriptions | – | version history |
| GET /dispense-queue | `?facility_id&status` | pending active prescription lines |
| POST /dispense-lines/{id}/dispenses | `{batch_id, quantity}` | `{quantity_dispensed}`; `409 OVER_DISPENSE` |

### 5.8 Lab and Radiology
| Endpoint | Request | Response |
|---|---|---|
| GET /lab-orders | `?status&facility_id&patient_id` | order worklist |
| GET /lab-orders/{id} | – | order detail |
| POST /lab-orders | `{patient_id, encounter_id?, test_type, test_code?}` | `{order_id, status}` |
| PATCH /lab-orders/{id} | `{status}` | order |
| GET /lab-results/{id} | – | result detail with values and versions |
| GET /lab-results/trends | `?patient_id&analyte_code&from&to` | repeated-test time series |
| POST /lab-results | `{patient_id, order_id?, source, document_id?}` | `{result_id, version_number}` |
| PUT /lab-results/{id}/values | `{values: [...]}` | values |
| POST /lab-results/{id}/verifications | – | `{verified_at}` |
| POST /lab-results/{id}/releases | – | `{released_at}` |

### 5.9 Beds, Admissions, Nursing
| Endpoint | Request | Response |
|---|---|---|
| GET /bed-board | `?facility_id&ward_id` | beds with status and forecast (labelled estimate) |
| POST /bed-reservations | `{bed_id, patient_id, referral_id?, expires_at}` | `{allocation_id}`; `409 BED_TAKEN` |
| DELETE /bed-reservations/{id} | – | `204` |
| GET /admissions | `?ward_id&status` | admitted patient list |
| GET /admissions/{id} | – | admission detail, current bed, active care plan |
| POST /admissions | `{patient_id, encounter_id, bed_id, estimated_discharge_at?}` | `{admission_id}` |
| POST /admissions/{id}/transfers | `{to_bed_id, reason}` | `{allocation_id}` |
| GET /admissions/{id}/vitals | `?from&to` | append-only vitals history |
| POST /admissions/{id}/vitals | `{client_id, vitals, measured_at}` | `{vitals_log_id}` |
| GET /admissions/{id}/medication-administrations | `?from&to` | MAR history |
| POST /admissions/{id}/medication-administrations | `{client_id, prescription_version_id, item_index, status, administered_at}` | `{id}` |
| GET /admissions/{id}/discharge-summary | – | current draft or signed summary |
| POST /admissions/{id}/discharge-summaries | – | draft summary |
| POST /discharge-summaries/{id}/signatures | – | `{status: "signed", discharged_at}` |
| POST /wards/{id}/handovers | `{to_staff_id, notes}` | `{handover_id}` |
| PATCH /housekeeping-tasks/{id} | `{status}` | task |

### 5.10 Operation Theatre
| Endpoint | Request | Response |
|---|---|---|
| GET /operation-theatres/{id}/schedule | `?from&to` | bookings |
| POST /surgery-bookings | `{patient_id, theatre_id, start, end, procedure_code, urgency, team}` | `{booking_id}`; `409 THEATRE_CONFLICT` or `STAFF_CONFLICT` |
| PATCH /surgery-bookings/{id} | `{status?, start?, end?}` | booking |
| PUT /surgery-bookings/{id}/checklists/{phase} | `{items}` | checklist |
| POST /surgery-bookings/{id}/notes | `{note_type, body}` | `{note_id}` |

### 5.11 Pharmacy, Equipment, Rostering, Billing
| Endpoint | Request | Response |
|---|---|---|
| GET, POST /pharmacy-items | item fields | item or list |
| POST /stock-batches | `{item_id, batch_no, expiry_date, quantity}` | `{batch_id}` |
| GET /stock-alerts | – | low and expiring stock |
| GET, POST /equipment; PATCH /equipment/{id} | equipment fields | record |
| GET, POST /duty-shifts | shift fields | record |
| GET, POST /billing-records | `{patient_id, encounter_id?}` / `?status&patient_id` | `{billing_record_id}` or list |
| GET /billing-records/{id} | – | itemised bill and payment records |
| POST /billing-records/{id}/line-items | `{description, quantity, amount, source_type?, source_id?}` | `{total_amount}` |
| POST /billing-records/{id}/payments | `{amount, method, external_reference?}` | `{payment_id}` |
| GET /me/bills | – | itemised bills |

### 5.12 Referrals, Emergency, Sensitive Records
| Endpoint | Request | Response |
|---|---|---|
| POST /referrals | `{patient_id, destination_tenant_id?, destination_name, destination_contact?, reason, attached_items, channel}` | `{referral_id, status: "sent"}` |
| POST /referrals/{id}/dispatches | `{channel: "email" \| "whatsapp", recipient_contact}` | `{dispatch_id, delivery_status, expires_at}` (encrypted PDF; passcode sent out-of-band) |
| GET /referrals | `?direction=incoming or outgoing` | list |
| GET /me/referrals | `?status` | patient's referrals and progress |
| PATCH /referrals/{id} | `{status, bed_id?, reservation_expires_at?}` | referral |
| POST /emergency-accesses | `{patient_id, pathway, reason}` | `{emergency_access_id, expires_at}` |
| GET /me/emergency-accesses | – | emergency access events for review/dispute |
| POST /me/emergency-accesses/{id}/disputes | `{note}` | `202` |
| POST /sensitive-unlocks | `{patient_id, category, reason}` | `{sensitive_unlock_id, expires_at}` |
| GET /patients/{id}/sensitive-records | `X-Unlock-Id` header | records |

### 5.13 AI
| Endpoint | Request | Response |
|---|---|---|
| POST /me/intake-sessions | `{client_id, language}` | `{session_id}` |
| POST /me/intake-sessions/{id}/messages | `{text}` or multipart audio | `{transcript, reply_text, reply_audio_url?, red_flag?, is_complete}` |
| POST /me/intake-sessions/{id}/submissions | `{tenant_id, appointment_id?, report}` | `{submission_id}` |
| POST /encounters/{id}/scribe-consents | `{method}` | `{consent_id}` |
| POST /encounters/{id}/scribe-sessions | `{consent_id}` | `{session_id}` |
| POST /scribe-sessions/{id}/audio-chunks | multipart audio, `seq` | `202` |
| GET /scribe-sessions/{id} | – | `{status, transcript, draft}` |
| GET /encounters/{id}/brief | – | `{status, content, hints}` (doctors only) |
| PATCH /ai-hints/{id} | `{status}` | hint |
| POST /me/explanations | `{resource_type, resource_id, language}` | `{available, in_simple_words, watch_out_for, daily_tip, sources}` |
| POST /me/speech-syntheses | `{text, language}` | audio stream |

### 5.14 Printed Slips & Non-App Delivery (staff-authenticated; no public web portal)
| Endpoint | Request | Response |
|---|---|---|
| GET /patients/{id}/slip-pdf | `?type=lab_result\|prescription\|summary\|bill&ref_id=` | printable PDF containing the released record and an app-install QR (audited) |

### 5.15 Devices, Offline, Reminders
| Endpoint | Request | Response |
|---|---|---|
| PUT /me/devices/{id} | `{platform, public_key, push_token}` | `204` |
| GET /tenant-signing-keys | – | public keys and revocations |
| POST /transfer-bundles | `{patient_id, device_id}` | `{bundle}` |
| POST /sync-batches | `{items: [{client_id, type, recorded_at, payload}]}` | `{results: [{client_id, status, server_id?}]}` |
| GET /me/reminders; PATCH /me/reminders/{id} | `{status?, times?}` | reminders |

### 5.16 Notifications and Support
| Endpoint | Request | Response |
|---|---|---|
| GET /notifications | – | list |
| PATCH /notifications/{id} | `{read: true}` | notification |
| GET /events | server-sent events stream | bed, queue, consent events |
| POST /support-tickets | `{category, description}` | `{ticket_id, routed_to}` |
| GET /support-tickets; PATCH /support-tickets/{id} | `{status}` | tickets |

### 5.17 Internal and External (mTLS, not public)
| Endpoint | Caller | Purpose |
|---|---|---|
| POST /internal/access-decisions | platform → identity | run `resolve_access()` |
| GET /exchange/v1/records | exchange → source | returns records after verifying `decision_token` |
| POST /ai/v1/transcriptions · /intake-turns · /briefs · /drafts · /explanations · /ocr | platform → AI | stateless tasks, schema-validated JSON |
| POST /api/v3/hip/patient/share | ABDM | Scan and Share callback (path set by ABDM) |
| Other ABDM V3 callbacks | ABDM | consent and data-flow callbacks, paths per ABDM V3 |
| /fhir/* | authorised services | Medplum FHIR R4 (FHIR naming applies) |
| GET /api/v1/analytics/aggregated-stats | Public Health Analyst | `?region&disease_category&time_period`; no patient parameter accepted |

---

## 6. Security Design

### 6.1 Passwords and OTP
- Staff and admin passwords: Argon2id, 19 MiB, 2 iterations, parallelism 1. Patients have no server password; app PIN and biometrics unlock a device key.
- OTP: 6 digits from a secure random source, stored as HMAC-SHA-256 with a server secret, 5-minute life, 5 attempts, 3 sends per 15 minutes.
- Share, link and refresh tokens: at least 128 random bits, stored hashed. Share tokens are consumed atomically.

### 6.2 Sessions
- Access token: RS256 JWT, 15 minutes, claims `iss, sub, sub_type, tid, roles, sid, aud, exp, jti`; keys published by JWKS with `kid` rotation.
- Refresh token: opaque, rotated on each use; reuse revokes the family. Staff 7 days, patient app 30 days (device-bound).
- Web: access token in memory, refresh token in an `HttpOnly; Secure; SameSite=Strict` cookie.
- Mobile: tokens in Keychain or Keystore.
- Shared hospital workstations lock after 10 idle minutes.

### 6.3 CSRF
Cookie-authenticated requests need a signed double-submit token in `X-CSRF-Token` and a matching `Origin`. Bearer-only mobile requests are exempt.

### 6.4 RBAC and Tenant Isolation
Guard order: Authentication → TenantContext → FeatureFlag → RolePermission → Sensitive or Emergency → handler. `tid` comes only from the verified token. A patient-initiated write, such as a booking, runs in the chosen tenant's context only after `patient_id` is matched to the token subject. RLS (4.0.1) is the second barrier. CI creates two tenants and asserts that every tenant table returns nothing across them; a new table without a policy fails the build.

### 6.5 Encryption
- TLS 1.3 externally; mTLS between services, dedicated sites and the national layer, certificates rotated every 90 days.
- Volume encryption for all databases. Per-tenant data keys (envelope, AES-256-GCM) protect sensitive records and files. Ordinary columns rely on volume encryption and RLS.
- Signing keys live in KMS, and national keys in an HSM. Keys are never exported.

### 6.6 Files, Requests and AI
- Uploads: 20 MB limit, content-type sniffing, malware scan, image re-encoding, 60-second download URLs.
- Rate limits per IP, subject and tenant. Source URLs are allow-listed by Platform Admin (no SSRF).
- Uploaded and foreign text is data, never instructions. The model has no tools and cannot write or share. Output must match a JSON schema.
- Demo endpoints (fault injection, demo login) exist only in `demo` builds; CI rejects a production image containing them.
- The operations view requires Platform Admin login. The hospital web app is reachable only by VPN or IP allow-list.

---

## 7. Frontend Technical Design

| App | Users | Notes |
|---|---|---|
| `web-hospital` | staff | Internal only (VPN / allow-listed); screens follow enabled features |
| `web-platform` | platform admins | No clinical screens |
| `mobile-patient` | patients, nominees | Sole digital patient surface (no patient web portal) |
| `mobile-doctor` | doctors (M15) | Reuses shared packages |

- **Templating:** none. All clients are single-page or native; the server returns JSON.
- **State:** TanStack Query for server data; Zustand for UI state; React Hook Form with Zod.
- **Shared packages:** `@uhms/api-client` (generated from OpenAPI), `@uhms/schemas`, `@uhms/ui-tokens`.
- **Live updates:** server-sent events for bed board, queue and revocation.
- **Offline:** hospital web is a PWA with an encrypted IndexedDB queue for allowed writes; the app uses encrypted SQLite with its key in Keychain or Keystore.
- **Mobile features:** NFC, QR, microphone, BLE, push, local reminders.
- **Access:** WCAG 2.1 AA, Indian-language strings, scalable text, screen-reader labels, status shown by text as well as colour.

---

## 8. Third-Party Integration Design

### 8.1 Email, SMS and OTP
- Email: Amazon SES (SMTP fallback through Nodemailer) for staff password reset and password-protected referral PDF packets.
- SMS: a gateway behind an `SmsProvider` interface, with DLT-registered templates, for OTP, "report ready" notifications (open the UHMS app or collect printed copy; no web results link), referral PDF passcodes, and nominee emergency alerts.
- WhatsApp: Business API for password-protected referral PDF packets only.
- No message body carries clinical content (encrypted PDF attachments require the out-of-band passcode).

### 8.2 Payment Gateway
Not applicable. UHMS records payments made through the hospital's own channels and never processes money.

### 8.3 ABDM
ABHA creation and verification, Scan and Share, HIP and HIU flows on **V3 APIs**. Each facility needs an HFR ID and each doctor an HPR ID. Sandbox first, then certification. CI uses recorded responses.

### 8.4 AI Models (behind a provider interface)
| Task | Default candidate | Rule |
|---|---|---|
| Speech to text | AI4Bharat IndicConformer or Bhashini | chosen by word error rate per language |
| Text to speech | Indic Parler-TTS or Bhashini | |
| LLM | open-weight model served by vLLM in India | chosen on a clinical evaluation set |
| OCR | PaddleOCR | values need human confirmation |

Hosted APIs such as Gemini are allowed only for `is_synthetic` tenants.

### 8.5 Push and External Systems
- Firebase Cloud Messaging carries template IDs only.
- OpenMRS adapter: REST/FHIR, read-only, credentials from the secret store, 5 s timeout, circuit breaker.

---

## 9. Infrastructure & DevOps

### 9.1 Local and Dedicated (Docker Compose)
```yaml
services:
  gateway:     { image: nginx }
  api:         { build: apps/hospital-api }
  worker:      { build: apps/hospital-api, command: worker }
  identity:    { build: services/identity-consent-go }
  ai:          { build: services/ai }
  postgres:    { image: pgvector/pgvector:pg18 }
  identity-db: { image: postgres:18 }
  valkey:      { image: valkey/valkey }
  objects:     { image: chrislusf/seaweedfs }
  llm:         { profiles: [gpu] }       # vLLM
  orthanc:     { profiles: [imaging] }
  openmrs:     { profiles: [demo] }
```
Image tags are pinned by digest in the real file. Secrets are mounted files.

### 9.2 Shared and National
EKS in `ap-south-1`; Helm charts deployed by Argo CD; managed PostgreSQL with point-in-time recovery; GPU node pool for AI. `ap-south-2` (Hyderabad) becomes the second region at M11. Terraform provisions infrastructure and dedicated tenants. A plan targeting a non-Indian region fails CI.

### 9.3 CI/CD (GitHub Actions)
`lint → unit → build → integration and isolation tests → Semgrep → Trivy → push → staging → ZAP scan → manual approval → production`. Migrations are backward compatible (expand, then contract).

---

## 10. Testing Strategy
All suites run in Docker with no external network.

| Level | Tools and coverage |
|---|---|
| Unit | Jest, Go `testing` with testify, pytest |
| Integration | Testcontainers with real PostgreSQL and Valkey |
| Isolation | two-tenant RLS tests, pooled-connection context leak test |
| Consent | `resolve_access.conformance.json`; revoke-during-read test |
| Concurrency | parallel bed, slot, theatre, share-token and dispense attempts yield one winner |
| Safety rules | golden cases per rule, including incomplete data |
| Contract | Pact between platform, identity and AI services |
| E2E | Playwright (web), Detox (mobile) |
| AI evaluation | per-language transcription error, brief omissions and unsupported statements, red-flag sensitivity; offline and versioned |
| FHIR | ABDM validator in a container |
| Load and recovery | k6; quarterly restore drill |

---

## 11. Business Logic Algorithms

### 11.1 Prescription Safety Check
1. Map each item to a drug concept through `drug_brand_map`. An unmapped item adds `unknown_drug` to `missing_data`.
2. Collect allergies, conditions, active medicines and latest eGFR from the tenant and consented sources. Unreachable sources, unrecorded allergy status, or an eGFR older than 180 days are `missing_data`.
3. Evaluate allergy (ingredient and class), condition, renal, interaction and duplicate rules.
4. `result` is `alerts` if any fired; else `incomplete` if data is missing; else `no_alerts`. Missing data is shown even when alerts fired.
5. Signing re-runs the check in the signing transaction. A critical alert without an override returns `409 SAFETY_BLOCK`. Client results are never trusted.
6. If `rx_safety_check` is not enabled for the tenant, signing works without it and the screen says the check is off.

### 11.2 Bed and Theatre Allocation
Lock bed rows in ID order, insert the allocation, update status, write a state event and outbox event in one transaction. An exclusion violation returns `409`. Transfer ends the current range and opens the new one together. Emergency theatre override marks the displaced booking `bumped`, links it, and notifies its team.

### 11.3 AI Intake and Brief
- Up to 8 follow-up questions. Red-flag rules run on **both** the raw patient text and extracted symptoms on every turn. A match shows fixed advice to seek emergency care (112). The LLM does not decide this.
- Audio is deleted once the patient confirms the transcript.
- Brief: the platform assembles permitted context (no sensitive records), removes identifiers, retrieves relevant records with pgvector filtered by patient, and calls the model.
- Each history statement must cite a record ID present in the context; others are dropped and counted.
- Hints are generated only if `ai_hints` is enabled (approval on file, or a synthetic tenant).
- On failure the doctor sees the raw intake.

### 11.4 Offline Sync and Device Transfer
- Offline writes allowed: vitals, medicine administration, draft notes, temporary registration, intake. Each has a `client_id`, so replays are harmless.
- Online only: consent changes, bed and theatre allocation, prescription signing, dispensing.
- Bundle: signed with ES256 (tenant key), then encrypted to the device with ECDH-ES P-256 and A256GCM. The app checks signature, patient ID, expiry and unused `bundle_id`. **Deployment constraint:** signing requires an on-site tenant signing key, so offline device transfer is supported only for dedicated, on-premises, or edge-node sites (not pure-cloud shared-platform hospitals with no internet connection).

### 11.5 Background Jobs
| Job | Frequency | Action |
|---|---|---|
| Outbox dispatcher | continuous | notifications and events |
| Retry sources | exponential backoff, max 24 h | refetch, then notify |
| Expire reservations | 1 min | free the bed |
| Expire grants and emergency access | 1 min | status `expired` |
| Inactivity downgrade | nightly | standing grants to `summary_only` |
| Reminder sync | on sign, new version or stop | cancel old, create new |
| Stock alerts | daily | low and expiring batches |
| Audio deletion | hourly | after signature, and always after 72 h |
| Purge | daily | OTPs, share tokens, expired referral PDFs, pending consents older than 30 days |
| Audit anchor | daily | hash each tenant's day of audit rows into the ledger |
| Analytics (M14) | monthly | group, suppress counts under 20 and any value derivable by subtraction |

### 11.6 Retention
Clinical records are not deleted on request where law requires retention; revoking consent controls access, not retention. Security logs are kept at least one year. Exact periods need legal sign-off.

---

## 12. Error Handling & Logging
- **Log format:** JSON with `timestamp, level, service, trace_id, tenant_id, actor_id, action, message, metadata`. Libraries: pino, zap, structlog. No names, identifiers, transcripts or clinical text in logs.
- **Levels:** DEBUG (local only), INFO, WARN (retries, denials, break-glass), ERROR, FATAL.
- **Tracing:** OpenTelemetry with W3C `traceparent` across services.
- **Error body:** `{"error": {"code", "message", "request_id"}}`; no stack traces or SQL.

| Code | HTTP |
|---|---|
| VALIDATION_FAILED | 422 |
| UNAUTHENTICATED | 401 |
| ACCESS_DENIED ("Access to this record requires an active hospital link.") | 403 |
| FEATURE_DISABLED | 403 |
| NOT_FOUND | 404 |
| SLOT_TAKEN, BED_TAKEN, THEATRE_CONFLICT, STAFF_CONFLICT, OVER_DISPENSE, SAFETY_BLOCK | 409 |
| RATE_LIMITED | 429 |

A partly unavailable source returns `200` with `missing_sources`, never a silent gap.

**Incidents:** CERT-In reporting within 6 hours; DPDP breach intimation with the detailed report within 72 hours (DPDP obligations apply from 13 May 2027).

---

## 13. Operational Runbook
```bash
cp .env.example .env                       # fill in values
docker compose up -d                       # add --profile demo --profile gpu as needed
docker compose exec api npx prisma migrate deploy
docker compose exec identity /app/identity migrate up
docker compose exec api npm run seed:dev   # synthetic data only

docker compose exec api npm run test
docker compose exec api npm run test:e2e
docker compose -f docker-compose.test.yml run --rm identity-test go test ./...
docker compose -f docker-compose.test.yml run --rm ai-test pytest

npm run dev --workspace web-hospital
npm run start --workspace mobile-patient

docker compose exec -T postgres sh -c 'pg_dump -U "$POSTGRES_USER" -Fc "$POSTGRES_DB"' > platform.dump
docker compose logs -f api identity
```

---

## 14. Technical Dependencies & Licenses
| Dependency | Use | Licence |
|---|---|---|
| NestJS, React, React Native, Tailwind CSS, TanStack Query, Zustand, Zod, BullMQ, pino, jose, node-argon2 | apps | MIT |
| Prisma | ORM (exclusion constraints and RLS in raw SQL migrations) | Apache-2.0 |
| Go standard library; chi, pgx, golang-migrate, zap, testify | identity service | BSD-3-Clause; MIT |
| FastAPI, Pydantic, structlog, pytest | AI service | MIT (structlog also Apache-2.0) |
| vLLM, PaddleOCR | inference, OCR | Apache-2.0 |
| IndicConformer, Indic Parler-TTS, LLM weights | models | check each model card |
| PostgreSQL, pgvector | data | PostgreSQL Licence |
| Valkey | cache and queues | BSD-3-Clause |
| SeaweedFS, Kafka, Cassandra, Medplum | storage, events, FHIR | Apache-2.0 |
| YugabyteDB core | distributed SQL (M7) | Apache-2.0 |
| Orthanc | imaging, separate service | GPLv3 |
| ClamAV | malware scan, separate service | GPLv2 |
| Terraform, Vault | infra, secrets | BUSL 1.1 (OpenTofu and OpenBao are open alternatives) |
| Jest, Detox | tests | MIT |
| Playwright; k6 | tests | Apache-2.0; AGPL-3.0 (test only) |
| Firebase Cloud Messaging | push | Google terms |

Amazon QLDB from TDR v1 is removed: AWS has ended the service. A hash-chained PostgreSQL ledger replaces it.

---

## 15. Open Issues & Decisions Pending
1. **Drug knowledge base.** A licensed, reviewed source with Indian brand mapping is needed before safety checks reach real patients.
2. **Regulatory class** of the safety check and AI hints under CDSCO guidance CDSCO/MD/GD/MDSW/01/2026.
3. **Doctor-only notes** against patient access rights: legal review.
4. **Break-glass:** dispute instead of instant revoke needs clinical and legal confirmation.
5. **Sensitive records across tenants:** default here requires explicit patient inclusion in the grant.
6. **Defaults to validate:** 180-day inactivity and eGFR windows, 8 intake questions, 72-hour audio limit, token lifetimes.
7. **Cassandra** may be unnecessary for a small summary; decide from M10 load tests.
8. **Push residency** and HSM availability in the second region.

*(Resolved in this revision: **YugabyteDB** adopted as M7+ distributed SQL target in both PDR and TDR; **Valkey** adopted for cache/queues in both PDR and TDR; **offline device transfer** scoped to dedicated/on-premises/edge-node deployments in both PDR and TDR; **`web-public` / patient web** removed in favour of `mobile-patient` + printed/PDF slips + encrypted PDF referral dispatch.)*

---

## 16. Appendix: Environment Variable Reference
```bash
# Platform
DATABASE_URL=postgresql://uhms_app_login:CHANGE_ME@postgres:5432/platform_db
MIGRATION_DATABASE_URL=postgresql://uhms_owner:CHANGE_ME@postgres:5432/platform_db
EXCHANGE_DATABASE_URL=postgresql://uhms_exchange_login:CHANGE_ME@postgres:5432/platform_db
PATIENT_DATABASE_URL=postgresql://uhms_patient_login:CHANGE_ME@postgres:5432/platform_db
AUTH_DATABASE_URL=postgresql://uhms_auth_login:CHANGE_ME@postgres:5432/platform_db
VALKEY_URL=redis://valkey:6379
DEPLOYMENT_MODEL=shared
IDENTITY_SERVICE_URL=https://identity:8443
AI_SERVICE_URL=https://ai:8000
MTLS_CERT_PATH=/secrets/mtls/client.crt
MTLS_KEY_PATH=/secrets/mtls/client.key
MTLS_CA_PATH=/secrets/mtls/ca.crt
JWT_PRIVATE_KEY_PATH=/secrets/jwt/private.pem
JWT_PUBLIC_KEY_PATH=/secrets/jwt/public.pem
CSRF_SECRET=CHANGE_ME
OTP_HMAC_SECRET=CHANGE_ME
KMS_KEY_ARN=CHANGE_ME
S3_ENDPOINT=http://objects:8333
S3_BUCKET=uhms-documents
S3_ACCESS_KEY=CHANGE_ME
S3_SECRET_KEY=CHANGE_ME

# Identity service
IDENTITY_DATABASE_URL=postgresql://identity_app:CHANGE_ME@identity-db:5432/identity_db
DECISION_SIGNING_KEY_REF=CHANGE_ME

# Integrations
ABDM_BASE_URL=CHANGE_ME
ABDM_CLIENT_ID=CHANGE_ME
ABDM_CLIENT_SECRET=CHANGE_ME
SES_REGION=ap-south-1
SES_FROM_ADDRESS=no-reply@example.in
SMS_API_KEY=CHANGE_ME
SMS_DLT_ENTITY_ID=CHANGE_ME
WHATSAPP_API_TOKEN=CHANGE_ME
FCM_SERVICE_ACCOUNT_PATH=/secrets/fcm.json
OPENMRS_BASE_URL=http://openmrs:8080/openmrs
OPENMRS_USERNAME=CHANGE_ME
OPENMRS_PASSWORD=CHANGE_ME

# AI
LLM_BASE_URL=http://llm:8000/v1
LLM_MODEL=CHANGE_ME
STT_MODEL=CHANGE_ME
TTS_MODEL=CHANGE_ME
EXTERNAL_AI_API_KEY=             # synthetic tenants only

# National (M7+)
KAFKA_BOOTSTRAP_SERVERS=CHANGE_ME
DISTRIBUTED_DB_URL=CHANGE_ME
MEDPLUM_DATABASE_URL=CHANGE_ME
HSM_KEY_ARN=CHANGE_ME
VAULT_ADDR=CHANGE_ME
AGGREGATION_DATABASE_URL=CHANGE_ME
K_ANONYMITY_THRESHOLD=20
```
