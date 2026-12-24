# PROJECT DEFINITION REPORT: Unified Hospital Management & Health Records System (UHMS)
### Unified Build — Pilot Hospital to National Scale (Single Continuous Project)

> This report merges the original Phase 1 PDR (pilot hospital build) and Phase 2 PDR (national-scale extension) into **one project**. Nothing here is "future scope" or "out of scope for now" — everything both source reports described is in-scope for this build, sequenced across fourteen milestones (M0–M13) rather than split into two separately-scoped documents. Where the original reports described an evolution (e.g., Identity/Consent moving from an in-monolith module to a standalone national service), this report describes it as one capability that matures across milestones, not two different features.

## SIH Hackathon Prototype Scope — What Actually Gets Built for the Demo

**The core problem this prototype demonstrates:** today, a patient's medical history is siloed inside one hospital's own system. There is no portable, verifiable identity that lets a *second* hospital see the relevant parts of a patient's history without either (a) forcing every hospital to dump its clinical data into one giant shared central database — a data-privacy and adoption non-starter — or (b) making the patient repeat their entire history from scratch at every new facility. UHMS's answer is an **ABHA-anchored patient identity plus a consent-gated hospital-tuple model**: each hospital keeps 100% ownership of its own data on its own server; cross-hospital visibility only ever happens through an explicit, patient-approved link, and only for a deliberately narrow slice of the record (the Critical Clinical Summary), never a shared clinical database.

This is what the hackathon build proves out — a working, minimal vertical slice through the architecture, not the full production system. The rest of this document remains the complete project plan (M0–M13); the table below is what this specific submission actually implements and demos.

| | SIH Prototype (this submission) | Full Project (this PDR, post-hackathon) |
|---|---|---|
| **Milestone range covered** | M0–M7 (a thin slice, not every M0–M6 feature) | M0–M13, in full |
| **Patient identity** | Real ABHA sandbox linking (or a mocked stand-in if sandbox access isn't available in time) creates one `PatientIdentity` per patient | Same, at production ABDM scale |
| **Hospital data** | Two **simulated hospital instances** (Hospital A, Hospital B), each with its own local database — nothing is shared except through a tuple | Any number of real onboarded hospitals |
| **The core demo flow** | Patient registers via ABHA at Hospital A → a minimal visit/prescription record is created → patient visits Hospital B → patient approves a new hospital tuple → Hospital B can now see the patient's Critical Clinical Summary (not Hospital A's full internal records) | Same flow, at national scale, with full clinical workflows (lab, beds, referrals, billing, emergency) around it |
| **Identity/Consent service** | Runs as its own small **standalone service** from day one of the prototype (not buried inside a hospital's monolith) — a single-instance preview of the M7 extraction, proving the API contract and separation of concerns | Extracted onto a distributed, sharded datastore (CockroachDB/Citus) for national throughput and consistency |
| **NFC/QR** | QR-code flow only; physical NFC hardware is simulated/skipped for the demo | Physical NFC card + QR, both live |
| **ABDM/FHIR** | Not built for the demo — described in this PDR as M8–M9 work | Full HIP/HIU registration and FHIR R4 resource server |
| **Multi-region, Kafka, HSM, automated onboarding** | Not built for the demo — described in this PDR as M10–M13 work | Fully built |

**What is deliberately *not* simplified**, because it's the whole point of the demo: the hospital-tuple consent model itself, the logical separation of identity/consent data from hospital-local clinical data, and patient-side approval as the only way a tuple gets created. A judge should walk away having seen, concretely, that Hospital A's database never leaves Hospital A, and that Hospital B only ever sees what the patient explicitly consented to share — solved by identity, not by centralization.

## 1. Executive Summary

UHMS is a federated hospital management platform that gives every patient a single, portable digital medical identity — anchored to their government-issued **ABHA ID (Ayushman Bharat Health Account)** — while allowing every participating hospital to continue operating its own independent server, staff, and internal workflows. A patient's identity, critical health summary, prescriptions, lab reports, admissions, referrals, and billing history are unified into one longitudinal record, accessible through a web portal and a mobile app running on the same backend, and verifiable at any hospital touchpoint via a physical NFC access card or a mobile QR code.

This build takes UHMS all the way from a single pilot hospital to a genuinely national federated network, without treating either end as an afterthought. The early milestones deliver a complete, production-ready hospital management system for a single hospital or a small pilot group — solving three concrete, everyday problems: patients repeating their medical history at every new facility, slow and lossy paper-based referrals between hospitals, and fragmented records that make continuity of care difficult. The later milestones extract Identity & Consent into a horizontally-scalable national service, move the Critical Clinical Summary onto a low-latency multi-region store, wire in an event-streaming backbone so hospital-local deployments can operate autonomously and reconcile asynchronously, and complete formal registration as an ABDM **Health Information Provider (HIP)** and **Health Information User (HIU)**, with a full HL7 FHIR R4-compliant data layer so any ABDM-consent-mediated app can exchange records with UHMS through the official Gateway. Every architectural decision made in the early milestones — the modular monolith's clean domain boundaries, the logical separation of identity/consent data from hospital-local clinical data — exists specifically so the later, national-scale milestones don't require a rewrite, only an extraction and a redeployment. A hospital that goes live in M6 keeps running against the exact same API contract all the way through M13's national go-live.

## 2. Project Objectives

### Primary Objectives
- Give every patient a single identity anchored to their real ABHA ID, verified through ABDM's KYC flow, usable across any hospital that joins the network.
- Maintain a portable "critical health summary" (allergies, chronic conditions, active medications, major past diagnoses, blood group) that travels with the patient across hospitals, subject to explicit patient consent.
- Let each hospital keep full ownership of its detailed clinical records (consultation notes, itemized bills, internal remarks) while participating in a shared identity and summary layer.
- Digitize inter-hospital referrals end-to-end, including a defined fallback for hospitals with no digital system at all (referral slip and records delivered via email/WhatsApp).
- Provide a physical NFC card plus a mobile QR code as dual, interchangeable identity-verification methods at every hospital touchpoint.
- Support the full clinical workflow: OPD consultation, versioned prescription issuing, lab test ordering and report upload, and two categories of bed-based admission (short-stay observation and long-term/ICU/post-op) with real-time occupancy tracking.
- Enforce strict role-based access control across all identified staff roles (Section 11), with sensitive health categories (mental health, HIV/reproductive health, minors' records) held to a stricter consent tier than general records.
- Log an immutable, patient-visible audit trail for every access to and edit of a patient record, including emergency "break-glass" access.
- Record complete, itemized patient expenditure per hospital visit without the system itself custodying any patient funds.
- Build the identity, consent, and clinical schema in a way that is logically separable and horizontally extensible from day one, so the national-scale milestones below don't require an architectural rewrite.
- Onboard hospitals at national scale (hundreds to thousands) via a self-service, Terraform-automated onboarding pipeline rather than manual per-hospital setup.
- Extract Identity & Consent out of the per-hospital monolith into a standalone, horizontally-scalable national service, backed by a distributed SQL system (CockroachDB or Citus-sharded PostgreSQL) with strong consistency guarantees for consent state specifically.
- Migrate the Critical Clinical Summary to a wide-column store (Cassandra/ScyllaDB) for fast, multi-region, simple-key-lookup reads.
- Stand up an event-streaming backbone (Apache Kafka) so hospital-local deployments keep operating — including through outages — while reliably reconciling tuple changes, referral events, and summary updates with the national layer.
- Achieve formal ABDM **HIP** and **HIU** registration: Consent Manager callback handling, Linking/Token flows, and Data Flow via the ABDM Gateway.
- Achieve full **HL7 FHIR R4** compliance for the core clinical resources (Patient, Encounter, Condition, MedicationRequest, MedicationDispense, DiagnosticReport, Observation), exposed through a dedicated FHIR resource server.
- Deploy multi-region active-active infrastructure across at least two Indian data-center regions, with automated failover and no single-region point of failure for the national layer.
- Introduce Hardware Security Module (HSM)-backed key management for national-layer signing keys, and mutual TLS (mTLS) between every hospital-local node and the national layer.
- Introduce a **Platform Administrator** role — infrastructure and onboarding oversight only, with no clinical data access even in principle — as the top of a second permission tier above the existing per-hospital Hospital Admin.
- Migrate the audit log to an append-only, ledger-style store as national log volume grows, without weakening the audit guarantees already established for hospital-local activity.
- Preserve backward compatibility throughout: no hospital that goes live early is ever forced to change its integration to keep working as later milestones ship.
- **(M14, post-national-launch)** Publish population-level public health statistics from **aggregated, de-identified data only** — never individual ABHA-linked records — so government health-survey and surveillance use cases are served without any patient-identifiable data ever leaving hospital-local or national-layer systems for that purpose.

### Secondary Objectives (Deferred Beyond This Project)
- Insurance/TPA cashless claim integration.
- Tele-consultation and remote chronic-care monitoring.
- SMS-based notification delivery (in-app, web + mobile, remains the only channel).
- AI-based clinical decision support or diagnostic suggestions.
- An ongoing public bug-bounty program (a one-time formal third-party security audit *is* in scope as a go-live gate before national rollout; a continuous program is a later operational concern).
- Native Android/iOS rewrite (React Native is retained for the life of this project; a native evaluation remains a documented future option only).
- Cross-border interoperability (the FHIR/ABDM work in this project targets India-only data exchange).
- Permanent offline-first operation for hospitals with no internet connectivity at all (only intermittent-outage local caching is supported).

*Note: individual, patient-identifiable record relay to any central body "so they always have it" for survey or any other purpose is not a deferred feature — it is explicitly excluded from this project's design, now and in M14. Only the aggregated, de-identified statistics described above are ever produced for that use case; see Section 5.22.*

## 3. Scope of Work

### In-Scope
- ABHA-based patient identity: at first registration, the patient's existing ABHA ID is used/created via ABDM's sandbox/production API.
- Hospital-tuple access model: patient-consented linking of a patient's ABHA-anchored identity to a specific hospital, with defined scope (full / summary-only / referral-scoped), status (active/pending/revoked), and expiry/inactivity-based downgrade — later migrated to a distributed, sharded datastore without changing its external behavior.
- NFC physical access card issuance, loss/reissue flow, and mobile-app-generated QR as a secondary access method.
- Web portal and mobile app, served by a single shared backend per hospital deployment.
- Patient onboarding ("click to share") flow for creating a linked account at a new hospital using the patient's existing ABHA identity.
- Role-based dashboards and permissions for all staff role types identified in Section 11, later extended with a national Platform Admin tier.
- Appointment system: online request-based booking and in-person counter-based booking against one shared real-time slot pool, with superseding logic and criticality-prioritized rescheduling.
- Prescription management with Git-style version history — every correction creates a new timestamped version, later mapped to FHIR `MedicationRequest` resources with `priorPrescription` linking.
- Lab workflow: in-hospital order-and-upload with sign-off, plus two external paths, both tagged "unverified" to distinguish them from in-house "lab-verified" results.
- Two-tier bed management: short-stay observation beds and long-term beds, with real-time occupancy tracking and a doctor-input-based estimated-availability forecast.
- Full admission-to-discharge lifecycle, including nurse-level vitals/medicine-administration logging and an auto-generated discharge summary.
- Digital referral system with a non-digital-hospital fallback (referral slip and records via email and WhatsApp).
- Sensitive-data consent tier for mental health, HIV/reproductive health, and similar categories, stored in a logically separate schema.
- Emergency "break-glass" protocol covering all three real-world scenarios, every instance logged for mandatory post-event review.
- Fully itemized expenditure record per patient per visit — the system only records transactions; it never holds or processes patient funds.
- Offline resilience within a single hospital's local network, later extended with a Kafka-based local outbox pattern so hospital-local backends keep operating through national-layer outages too.
- Immutable audit logging across all record access and edits, later joined by a separate national append-only audit ledger for national-layer events.
- DPDP Act 2023-aligned consent capture, access logging, and data-retention handling throughout.
- **Distributed Identity & Consent Service**: extraction of the identity/consent logic into a standalone Go service, backed by CockroachDB or Citus-sharded PostgreSQL, exposed over the same REST contract so hospital-local backends need no client-side rewrite.
- **ABDM HIP/HIU Integration**: Consent Manager webhook handling, Linking/Token exchange, Data Flow push through the ABDM Gateway, HIP/HIU registry entries, and sandbox-to-production certification.
- **FHIR R4 Resource Server**: a dedicated service translating UHMS's internal schema into FHIR-compliant resources per ABDM's Data Flow spec.
- **Cross-Hospital Event Backbone**: Kafka cluster and topic design for tuple lifecycle events, referral status events, summary updates, and audit-forwarding.
- **Critical Clinical Summary at Scale**: migration of the summary read-path to Cassandra/ScyllaDB, multi-region replicated, with a dual-write cutover strategy.
- **Multi-Region Active-Active Deployment**: at least two Indian regions for the national layer, automated failover, region-aware routing.
- **HSM-Backed National Key Management** and **mTLS Everywhere** between every hospital-local node and the national layer.
- **Automated Hospital Onboarding** via a Terraform-driven pipeline.
- **Platform Admin Console**: onboarding approval queue, HIP/HIU credential lifecycle management, cross-region health dashboards — strictly infrastructure-facing, zero clinical data access.
- **National Audit Ledger** alongside the existing per-hospital audit tables.
- A one-time, mandatory third-party penetration test and security audit before any hospital beyond the original pilot group is onboarded onto the national layer.
- **(M14) Aggregated Public Health Analytics & Survey Reporting**: a separate, batch-computed pipeline that produces de-identified, k-anonymized population statistics (e.g., disease-category counts by region/age-bucket/time period) for government health-survey and surveillance use — built on aggregates only, with no ABHA ID, name, or other patient identifier ever present in its output, and no dependency on or modification to the Hospital-Tuple consent model.

### SIH Prototype Slice (What Ships in This Submission)
Of everything listed above, the hackathon build implements only this narrow vertical slice — enough to prove the core problem is solved, not the full hospital-operations suite:
- ABHA-based patient identity creation/linking (sandbox or mocked).
- A minimal visit/prescription record at Hospital A, just enough to have real "medical details" to share.
- The hospital-tuple consent model: patient-approved linking, scope, and status — exactly as designed for production, not a simplified stand-in.
- Cross-hospital Critical Clinical Summary sharing, demoed live across two simulated hospital instances (Hospital A and Hospital B).
- The Identity/Consent logic running as its own standalone service from the start (single-instance preview of the M7 extraction).
- Basic role-based dashboards for just the roles needed to run the demo: Patient, Doctor/Receptionist (combined for simplicity), and Hospital Admin.
- An audit log entry for every tuple creation/consent action, so the "nothing happens without patient consent" claim is visibly provable, not just asserted.

Everything else this PDR describes — full appointments/lab/bed/referral/billing/emergency workflows, sensitive-records handling, offline resilience, and all of M8–M13 (ABDM HIP/HIU, FHIR R4, Kafka, distributed database, multi-region, HSM, automated onboarding) — is real project scope, planned and specified in this document, but is **not** part of what's built for the hackathon demo itself.

### Out-of-Scope (Explicitly Deferred)
- In-app wallet or any custody of patient funds — payments happen directly between patient and hospital via existing channels; the system only records the transaction.
- Insurance and TPA cashless claim processing.
- Tele-consultation or video visits.
- SMS as a notification channel — in-app (web + mobile) remains the only delivery path.
- AI-based clinical decision support or diagnostic suggestions.
- A continuous, public bug-bounty program.
- Native mobile rewrite — React Native continues to serve both platforms.
- Cross-border interoperability beyond FHIR itself.
- Permanent offline-first operation for hospitals with no internet connectivity at all.
- Any form of individual, patient-identifiable record push to a central government (or any third-party) store for survey, research, or "always-available" purposes — permanently and by design, not just for now (Section 5.22 covers the aggregated, de-identified alternative).

## 4. User Personas

1. **Patient** — Wants a single portable medical identity (via ABHA), fast check-in via card/QR, visibility into their own prescriptions/reports/bills, and control over which hospitals can see their history.
2. **Consulting Doctor / Specialist / Surgeon** — Diagnoses, prescribes, orders tests, admits/discharges patients, initiates referrals. Wants fast access to relevant history and a reliable audit trail.
3. **Nurse (Ward/ICU)** — Manages day-to-day bedside care. Wants a simple interface to log vitals and medicine administration against the active care plan.
4. **Intern / Resident (Medical Student)** — Assists doctors under supervision; automatically excluded from sensitive-category records.
5. **Receptionist / Front-Desk Staff** — Registers patients, books appointments, edits non-clinical profile fields.
6. **Pharmacist** — Dispenses medicine against active prescriptions, marking items as dispensed to prevent duplicate fulfillment.
7. **Lab Technician / Pathologist / Radiologist** — Conducts tests and uploads or verifies results.
8. **Billing/Cashier Staff** — Records payments and generates itemized bills.
9. **Admission Desk / Ward Clerk** — Assigns beds, manages admission paperwork.
10. **Emergency/ER Staff** — Handles time-critical, often identity-ambiguous patients via a fast override path with mandatory audit trail.
11. **Medical Records Officer** — Handles external report uploads and outgoing referral paperwork for non-digital hospitals.
12. **Hospital Administrator (per-hospital super-user)** — Manages staff accounts, roles, and permissions within their own hospital; views their hospital's audit logs.
13. **Platform Administrator (Network Operations)** — Employed at the national/network level, not by any single hospital. Approves new hospital onboarding requests, manages HIP/HIU credential rotation, and monitors cross-region infrastructure health. Explicitly and permanently excluded from clinical data access — no path to it, not just a policy against using it.
14. **External HIU Consumer** — Not a UHMS user account at all, but a third-party health app or provider consuming UHMS data through the ABDM Gateway's consent-mediated Data Flow. Needs correctly-formed, spec-compliant FHIR bundles and strict enforcement of the patient's Consent Artefact scope.
15. **Public Health Analyst (Government Survey Consumer, M14)** — A government or research body consuming population-level health statistics. Never sees, requests, or has any technical path to an individual patient record — their access is scoped entirely to pre-aggregated, de-identified datasets.

## 5. Functional Requirements

### 5.1 Admin Control Panel (Two-Tier)
A **Hospital Admin** role manages staff accounts, role assignments, department/bed configuration, and views their own hospital's audit logs — this exists from the first hospital's go-live. As the network grows, a second, higher tier — **Platform Admin** — is introduced: onboarding approvals, HIP/HIU credential lifecycle, and national health dashboards. Platform Admin has zero clinical-data permissions in the RBAC matrix (Section 11) — not "restricted," but entirely absent as a grantable permission for that role.

### 5.2 Authentication & Role Access
Patients authenticate via NFC card tap, mobile QR (push-confirmation required only for new-hospital or unusual access requests), or username/password + OTP. Staff authenticate via hospital-issued credentials scoped to their role. Every login and every record access/edit is written to an immutable audit log, including reason codes for emergency/break-glass access. Once the national layer stands up, every hospital-local node additionally authenticates to it via mTLS client certificates issued by an internal PKI and rotated on a fixed schedule; every HIP/HIU-facing call is authenticated against ABDM Gateway certificates per ABDM's own auth spec, independent of UHMS's internal JWT scheme.

### 5.3 Patient Identity via ABHA & Hospital-Tuple Consent Service
At first registration, the patient's ABHA ID becomes the anchor identity within UHMS. Each hospital a patient interacts with is linked via an access "tuple" containing hospital ID, access scope (full / summary-only / referral-scoped), status, and an expiry/last-visit timestamp. Only the patient can grant a new hospital a tuple. This logic (`resolve_access()`) is designed once and never changes its inputs, steps, or edge cases — what changes over the life of the project is where it runs and against what storage: it starts as an in-monolith module reading a single-instance PostgreSQL table, then moves to a standalone Go service reading a distributed, sharded datastore addressed by `patient_id` as the shard key, so a given patient's tuple set stays single-shard with no cross-shard joins on the hot path. Consent-state writes use the datastore's native consensus protocol (e.g., Raft for CockroachDB) rather than eventual consistency — a revoked tuple must never be readable as active from any region, even for a few seconds.

### 5.4 Shared Clinical Summary vs. Hospital-Local Records
A "Critical Clinical Summary" is always shared across any hospital with an active tuple, and cached locally on the patient's card/phone for offline emergency access. Full consultation notes, itemized bills, and internal remarks remain hospital-local by default. At national scale, the summary's read path moves to a wide-column store (Cassandra/ScyllaDB), partitioned by `patient_id` and replicated across regions — writes still originate from the hospital-local system of record and flow through the event backbone (Section 5.17); the wide-column store is a read-optimized replica, never the write authority.

### 5.5 Prescription Management (Versioned)
Every prescription is issued with a timestamp and doctor ID. Corrections create a new version rather than overwriting — all prior versions remain visible with a "superseded" marker, git-history style. Once the FHIR facade (Section 5.16) is live, each version maps to its own `MedicationRequest` resource, with a `priorPrescription` link to the superseded one, preserving this same versioning semantics in FHIR-native form.

### 5.6 Lab & Diagnostic Workflow
In-hospital: staff scans the patient's ID, logs the ordered test, and the result is uploaded and tagged "lab-verified" after sign-off. External: either an integrated external lab pushes the result directly, or staff upload a physical report — both flagged "externally sourced / unverified."

### 5.7 Referral Management
A referring doctor initiates a referral, selecting the receiving hospital/department and attaching only the relevant portion of the record. This auto-creates a time-limited, referral-scoped access tuple. Status is tracked sent → viewed → accepted → patient arrived → completed. For hospitals without any digital system, referral details are additionally sent via email and WhatsApp. Unconscious/critical patients proceed on doctor-to-doctor authorization alone, flagged for retrospective consent confirmation.

### 5.8 Appointment Management
Online and counter-based booking write to the same real-time slot pool. A new request from the same patient supersedes an earlier pending one. Status is tracked booked → confirmed → completed / no-show / cancelled. Doctor unavailability triggers manual or automatic rescheduling, prioritized by clinical criticality for extended absences.

### 5.9 Bed & Ward Management
Two categories — Short-stay/Observation and Long-term (ICU/post-op/ward) — each with real-time occupancy tracking and a forecasted-availability view (explicitly presented as an estimate, not a guarantee). Nurses log vitals and medicine administration append-only. On discharge, a structured summary is auto-compiled from the admission's logged records.

### 5.10 Emergency / Break-Glass Access
Three defined pathways: conscious & identifiable; unconscious with a known attender; and unconscious/unidentified. All three bypass normal consent gating but generate a mandatory audit-log entry flagged for retrospective review.

### 5.11 Sensitive Records Handling
Mental health, HIV/reproductive health, substance-abuse, and minors' records are stored in a logically separate schema with a stricter consent tier: even a treating doctor must explicitly trigger and log a reason to access these, and interns/students are excluded by default.

### 5.12 Billing & Expenditure Record
All payments happen directly between patient and hospital via existing channels — the system never holds or processes funds. Every transaction is logged in itemized form, viewable and exportable by the patient.

### 5.13 Notifications
In-app notifications (web + mobile) cover appointment confirmations/reschedules, report-ready alerts, access-request approvals, and referral status updates. As the network scales, two more templates are added — hospital onboarding approval and HIP/HIU certification status — without introducing any new delivery channel; SMS remains explicitly out of scope.

### 5.14 Offline Resilience
If a hospital's server connection is interrupted, local devices continue operating against a locally cached dataset over the hospital's own LAN. New records are written as append-only, uniquely-timestamped entries and merged on reconnect — never overwriting existing data. Once the national event backbone (Section 5.17) is live, this same resilience pattern extends outward: hospital-local backends publish to their nearest regional broker and keep operating fully if that broker is briefly unreachable (a local outbox pattern), reconciling once reconnected.

### 5.15 ABDM HIP/HIU Integration & Consent Manager Data Flow
UHMS registers as both a Health Information Provider and a Health Information User. Flow: an external app requests data via a Consent Manager → the Consent Manager calls UHMS's `/consent/callback` webhook with a signed Consent Artefact → UHMS validates the artefact's scope (date range, HI types, purpose) → UHMS pushes the matching FHIR bundle to the Gateway's Data Flow endpoint. UHMS's own internal Hospital-Tuple consent (Section 5.3) remains the *primary* access-control layer for UHMS's own staff; ABDM Consent Artefacts govern external-app access and are enforced additively, never as a substitute.

### 5.16 HL7 FHIR R4 Resource Server
A dedicated facade maps UHMS's internal entities to FHIR R4 resources: `PatientIdentity` → `Patient`, an OPD visit → `Encounter`, prescriptions → `MedicationRequest`, test orders/results → `DiagnosticReport` + `Observation`, sensitive-record diagnoses → `Condition` with an access-restricted `Provenance` tag. Mapping fidelity is contract-tested against ABDM's own FHIR validator before every release touching a mapped resource.

### 5.17 Cross-Hospital Event Streaming (Kafka Backbone)
Topics: `tuple.lifecycle`, `referral.status`, `summary.updated`, `audit.forward`. Hospital-local backends publish to their nearest regional broker; consumers are idempotent and keyed so replays never double-apply a tuple state change.

### 5.18 Multi-Region Active-Active Deployment & Failover
The national layer runs active-active across two Indian regions. A region failure fails traffic over to the surviving region automatically; hospital-local stacks remain single-region by nature (on-premises) and are unaffected by which national region currently serves their requests.

### 5.19 HSM-Backed National Key Management
National-layer signing keys (Consent Artefact signatures, referral tokens used across hospital boundaries) are generated and held in an HSM, never exported in plaintext — additive to, not a replacement for, the per-hospital KMS/Vault-managed keys that continue protecting each hospital's own data at rest.

### 5.20 Automated Hospital Onboarding
A Terraform pipeline provisions a new hospital's Docker Compose stack, issues its mTLS certificate, and registers it with the national layer — a templated, self-service workflow gated by Platform Admin approval, replacing manual per-hospital infra setup.

### 5.21 National Audit Ledger
National-layer events (cross-hospital consent grants/revocations, HIP/HIU data-flow events, break-glass events forwarded for network-wide review) are written to an append-only ledger store, distinct from and in addition to each hospital's own local audit tables, which remain the system of record for that hospital's internal activity.

### 5.22 Aggregated Public Health Analytics & Survey Reporting (M14)
A separate, offline batch pipeline — architecturally isolated from the Identity/Consent, FHIR, and Hospital-Tuple paths — periodically computes population-level statistics (e.g., disease-category counts by region, age-bucket, and time period) from hospital-local and national-layer data. Aggregation happens before anything leaves hospital-local control: no `PatientIdentity`, ABHA number, name, or other direct/indirect identifier is ever included in the output, and every published bucket is enforced to meet a minimum group size (k-anonymity threshold, e.g. k≥20) so no statistic can be reverse-engineered to a single patient. The resulting dataset is what gets published to a government survey/reporting endpoint — comparable in spirit to India's existing HMIS aggregate reporting — never a per-patient record feed. This pipeline has no read access to the Hospital-Tuple consent engine and cannot be used, by design, as a backdoor to individual records regardless of who requests it.

### Ticketing / Support
Patients and staff can raise a support ticket (incorrect record, access-tuple dispute, technical issue), routed to the hospital admin, with one active ticket per issue. As the network scales, this extends to network-level tickets (a hospital reporting an onboarding or national-layer issue), routed to Platform Admin instead.

### Password Reset & Account Recovery
Standard OTP-based password reset. Card loss/theft triggers immediate deactivation and reissue of a new card linked to the same unaffected identity, without disrupting active tuples or pending appointments. Unchanged as the network scales.

## 6. Non-Functional Requirements

- **Security**: TLS 1.3 in transit; AES-256 at rest for all clinical data; per-hospital encryption keys; mTLS between every hospital-local node and the national layer; HSM-backed national signing keys; a one-time formal third-party penetration test and audit before any hospital beyond the original pilot group is onboarded.
- **Performance**: <300ms p95 API response time for same-region record reads (unchanged from the pilot); <500ms p95 for cross-region consent resolution or FHIR bundle assembly; <2s for report/document uploads under standard hospital network conditions.
- **Availability**: 99.5% uptime for a single pilot hospital's backend, rising to 99.9%+ for the national Identity/Consent and FHIR-facade layer once multi-region active-active deployment is live.
- **Consistency**: consent state (tuple status) must be strongly consistent across regions — no stale-read window on revocation, enforced via the distributed datastore's native consensus, not eventual consistency.
- **Scalability**: the schema and service boundaries must support onboarding from a handful of pilot hospitals to hundreds/thousands nationally without a schema rewrite at any point.
- **Accessibility**: WCAG 2.1 AA compliance for the web portal; mobile app support for screen readers and scalable text.
- **Data Residency**: all patient data, including multi-region replicas, stored and backed up within Indian data-center regions, per DPDP Act 2023 and ABDM's health-data localization requirements.
- **Auditability**: every record access, edit, and emergency override is immutably logged with actor ID, timestamp, and reason; national-layer events are additionally logged in an append-only ledger.
- **Interoperability**: full HL7 FHIR R4 conformance for the mapped resource set, validated against ABDM's certification test suite before national go-live.
- **Backward Compatibility**: every hospital's existing API contract remains valid throughout and after every later-milestone migration — no forced client-side changes.
- **Data Minimization (Analytics)**: the M14 aggregation pipeline is architecturally prevented from touching direct or indirect patient identifiers; k-anonymity (minimum group size) is enforced at publish time, not just at design time, and is contract-tested like any other release gate.

## 7. System Architecture (Overview)

Each hospital runs a **modular monolith** backend, cleanly separated into internal modules (Identity & ABHA Integration, Consent/Tuple Management, Appointments, Prescriptions, Lab, Billing, Bed Management, Audit Log) against its own PostgreSQL instance and Redis cache, in Docker Compose, on its own premises. This is deliberately chosen over microservices for the first hospitals: faster to build and deploy correctly at pilot scale, while the clean domain boundaries mean modules can be extracted into independent services later without a redesign. The web and mobile app consume the same REST API. Identity verification integrates with ABDM's ABHA sandbox/production APIs.

As the network grows, the Identity & Consent module is extracted into a standalone **Go-based national service** (chosen for throughput at national scale), backed by a distributed SQL cluster (CockroachDB or Citus-sharded PostgreSQL). A **FHIR resource server** (Medplum — open-source, TypeScript/Node.js, Postgres-backed, chosen specifically to avoid introducing a second language/runtime for this one component) handles ABDM Data Flow. A **Kafka cluster** handles cross-hospital event reconciliation. A **wide-column store** (Cassandra/ScyllaDB) serves the Critical Clinical Summary read path. A **national audit ledger** captures national-layer events. All of this runs on **Kubernetes** across two Indian regions, provisioned via **Terraform**, reached by every hospital-local node exclusively over **mTLS**. Each hospital's clinical data never leaves that hospital's own PostgreSQL instance at any point in this project — the national layer scales the shared identity/consent/summary/interoperability layer only, exactly as designed from the first milestone.

At M14, a fourth, deliberately siloed component is added: an **aggregation-and-reporting pipeline** that reads from hospital-local and national-layer stores on a scheduled batch basis, produces k-anonymized statistical aggregates, and writes only that output to a government-facing reporting store. It has no query path back to `PatientIdentity`, `HospitalTuple`, or any FHIR resource — architecturally, it can produce counts, not records.

## 8. Database Schema (Summary)

**Hospital-local (from the first milestone):** **PatientIdentity** (ABHA-anchored) has many **HospitalTuples** and one **CriticalClinicalSummary**. The **Hospital** has many **StaffAccounts** (each with a **Role**), many **Appointments**, many **Admissions**, and many **Beds**. An **Admission** belongs to a **PatientIdentity** and a **Bed**, and has many **VitalsLogs** and one **DischargeSummary**. A **Prescription** belongs to a **PatientIdentity**, an **Encounter**, and a prescribing **StaffAccount**, and has many **PrescriptionVersions**. A **TestOrder** has one **TestResult**. A **Referral** links a source and destination hospital/doctor. A **BillingRecord** has many **LineItems**. An **AuditLogEntry** references the actor, the affected patient, the action, and a timestamp/reason. **SensitiveRecord** entries live in a logically distinct table set.

**National layer (introduced at scale-out):** **PatientIdentity** and **HospitalTuple** move to the distributed cluster (CockroachDB/Citus), sharded by `patient_id`, joined by a new **ConsentArtefact** entity (ABDM-issued, references a `patient_id`, a requesting HIU, an HI-type scope, and a validity window). A **SummaryDocument** wide-column table (Cassandra/ScyllaDB), keyed by `patient_id`, holds the read-optimized replica of the Critical Clinical Summary. A **HospitalOnboardingRequest** entity tracks the Terraform pipeline (submitted → provisioning → certificate-issued → live). A **NationalAuditLedgerEntry** references the acting hospital/service, event type, and timestamp. The FHIR facade (Medplum) maintains its own internal FHIR-resource store, populated from the above via the Kafka backbone — a derived, re-buildable projection, never a second system of record.

**Analytics layer (M14):** an **AggregatedHealthStat** entity — keyed by `(region, age_bucket, disease_category, time_period)`, holding only a `count` and metadata about the minimum group-size check that passed — has no foreign key to `PatientIdentity` or any other identifiable entity, by design; it is generated, never joined against source tables at query time.

## 9. Technology Stack

- **Hospital-Local Backend**: Node.js with NestJS — REST API, modules cleanly bounded by domain (Identity, Appointments, Prescriptions, Lab, Billing, Beds, Audit) so they can later be extracted into independent services. Retained unchanged for the life of the project.
- **National Identity/Consent Service**: Go 1.22, REST (matching the existing wire contract so hospital-local NestJS clients need no changes), gRPC for internal service-to-service calls within the national layer only.
- **Database (Hospital-Local)**: PostgreSQL, single instance per hospital deployment, identity/consent tables logically separated from clinical tables from day one.
- **Database (National)**: CockroachDB (or Citus-sharded PostgreSQL) for Identity/Consent/ConsentArtefact data.
- **Wide-Column Store**: Cassandra or ScyllaDB for the Critical Clinical Summary read replica.
- **Caching**: Redis, for session tokens and hot-path lookups — unchanged across the whole project.
- **Event Streaming**: Apache Kafka, national topics plus per-hospital producer/consumer groups.
- **FHIR Platform**: Medplum (open-source, self-hosted) as the FHIR R4 resource server and ABDM Data Flow integration point.
- **Audit Ledger**: an append-only, ledger-style store (Amazon QLDB or a Merkle-tree-backed log) for national-layer events.
- **Frontend (Web)**: React with TypeScript, Tailwind CSS.
- **Mobile App**: React Native (single codebase for iOS + Android) for the life of the project; a native rewrite remains a documented future evaluation only.
- **Identity/KYC**: ABDM's ABHA sandbox/production API integration.
- **Notifications**: Firebase Cloud Messaging for in-app/push notifications.
- **NFC/QR**: Standard ISO/IEC 14443 NFC reader integration; QR generation/scanning within the mobile app and terminal-side hardware.
- **Orchestration**: Docker Compose for every hospital-local stack (unchanged); Kubernetes across two Indian regions for the national layer.
- **Infra-as-Code**: Terraform, driving the automated hospital-onboarding pipeline.
- **CI/CD**: GitHub Actions with mandatory security-scan gates (SAST/DAST) before production deploys.
- **Security**: TLS 1.3 in transit, AES-256 at rest; per-hospital keys via AWS KMS or HashiCorp Vault; AWS CloudHSM (or Azure Dedicated HSM, Indian region) for national signing keys; HashiCorp Vault PKI (or step-ca) issuing and rotating mTLS certificates.
- **Hosting**: AWS ap-south-1 (Mumbai) as primary, with a second Indian region (e.g., GCP Mumbai or an AWS Hyderabad edge/local zone) as the active-active pair once the national layer stands up.
- **Aggregation/Reporting Pipeline (M14)**: a scheduled batch job (e.g., Apache Spark or a simpler SQL-based aggregation job, sized to actual data volume) reading from hospital-local/national stores and writing only k-anonymized aggregates to a separate reporting datastore — deliberately no shared credentials or query surface with the Identity/Consent or FHIR services.

## 10. Development Phases & Timeline

*Milestones tagged 🏆 are the ones the SIH prototype actually touches (as the thin slice described in Section 3) — the prototype does not build every feature listed under M0–M6, only enough of M0, M2, and M7 to run the core demo flow. All fourteen milestones remain the plan for the full project.*

- 🏆 **M0 — Foundation**: Modular monolith backend setup, PostgreSQL schema (identity/consent tables logically separated from clinical tables), ABHA sandbox integration, basic authentication (card/QR/OTP).
- **M1 — Core Hospital Operations**: Patient registration/onboarding at the pilot hospital, receptionist profile management, appointment system, staff role/permission framework.
- 🏆 **M2 — Clinical Core**: Prescription management with versioning, doctor consultation workflow, pharmacy dispensing flow, critical clinical summary structure. *(Prototype builds only enough of this to create one shareable visit/prescription record — full pharmacy dispensing and consultation tooling is full-project scope.)*
- **M3 — Diagnostics & Billing**: Lab order/result workflow (in-house + external, verified/unverified tagging), itemized billing/expenditure records.
- **M4 — Bed & Ward Management**: Short-stay and long-term bed types, occupancy tracking and forecasting, admission-to-discharge lifecycle, nurse logging, auto-generated discharge summaries.
- **M5 — Referrals & Emergency Flows**: Doctor-initiated referral system with scoped tuples and status tracking, non-digital-hospital fallback, all three emergency break-glass pathways, sensitive-records consent tier.
- **M6 — Resilience, Compliance & Pilot Go-Live**: Offline-mode LAN caching and append-only sync, immutable audit logging, DPDP Act compliance review, security testing (SAST/DAST, penetration test), readiness review, and go-live at the first pilot hospital.
- 🏆 **M7 — National Foundation**: Identity/Consent extraction into the Go service, CockroachDB/Citus cluster stood up, mTLS PKI issued, and a backward-compatibility shim so every pilot hospital keeps working unmodified against the new service. *(Prototype builds a single-instance version of the extracted Identity/Consent service — proving the extraction and API contract, not the distributed cluster.)*
- **M8 — ABDM HIP/HIU Integration**: Consent Manager callback handling, Linking/Token flows, and sandbox HIP/HIU certification kicked off (run in parallel with later milestones, given ABDM's external review process).
- **M9 — FHIR Facade**: Medplum deployment, internal-schema-to-FHIR mapping for the core resource set, Data Flow push tested against the ABDM sandbox Gateway.
- **M10 — Event Backbone & Summary Store**: Kafka cluster and topic rollout, Critical Clinical Summary dual-write and backfill into Cassandra/ScyllaDB, cutover of the summary read path.
- **M11 — Multi-Region & HSM**: Second region stood up active-active, CloudHSM integration for national signing keys, mTLS rollout completed to every hospital-local node.
- **M12 — Automated Onboarding**: Terraform onboarding pipeline, Platform Admin console, national audit ledger migration.
- **M13 — Hardening & National Go-Live**: Mandatory third-party penetration test and security audit, DPDP/ABDM compliance sign-off, load testing at target national scale, and a phased rollout starting with a small next wave of hospitals beyond the original pilot group.
- **M14 — Aggregated Public Health Analytics & Survey Reporting**: batch aggregation pipeline design and build, k-anonymity threshold enforcement, contract-testing that the pipeline cannot resolve to individual records, and integration with a government survey/reporting endpoint. Scheduled after national go-live, once real multi-hospital data volume makes the aggregates statistically meaningful.

## 11. Admin & Permission Model

### Hospital-Local Clinical & Operational RBAC (all hospitals, from M0 onward)

| Role | Patient Search/ID | Full History (own hospital) | Cross-Hospital History (via tuple) | Prescriptions | Lab Orders/Results | Billing | Bed/Admission | Sensitive Records | Staff Management |
|---|---|---|---|---|---|---|---|---|---|
| Doctor/Specialist/Surgeon | ✅ | ✅ | ✅ (consented) | Write/Edit (versioned) | Order + View | View | Admit/Discharge | ✅ (explicit trigger) | ❌ |
| Intern/Resident | ✅ | ✅ (limited) | ✅ (consented, limited) | Write (co-signed) | Order + View | ❌ | View | ❌ (excluded by default) | ❌ |
| Nurse (Ward/ICU) | ✅ | View active care plan only | ❌ | View only | View | ❌ | Log vitals/meds | ❌ | ❌ |
| Pharmacist | ✅ | Active prescriptions only | ❌ | View + mark dispensed | ❌ | ❌ | ❌ | ❌ | ❌ |
| Lab Technician | ✅ (ID only) | ❌ | ❌ | ❌ | Order view + upload | ❌ | ❌ | ❌ | ❌ |
| Pathologist/Radiologist | ✅ | Relevant test data only | ❌ | ❌ | Verify/sign-off | ❌ | ❌ | ❌ | ❌ |
| Receptionist | ✅ | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ |
| Billing/Cashier | ✅ | ❌ | ❌ | ❌ | ❌ | View + itemize | ❌ | ❌ | ❌ |
| Admission Desk/Ward Clerk | ✅ | Admission reason only | ❌ | ❌ | ❌ | ❌ | Assign/free beds | ❌ | ❌ |
| Medical Records Officer | ✅ | ❌ | ❌ | ❌ | Upload external (flagged) | ❌ | ❌ | ❌ | ❌ |
| Emergency/ER Staff | ✅ (override) | ✅ (break-glass, logged) | ✅ (break-glass, logged) | Write | Order + View | ❌ | Admit | ❌ (unless triggered) | ❌ |
| Hospital Admin | ✅ (metadata only) | ❌ (no clinical data by default) | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ | ✅ (own hospital) |

### National Infrastructure RBAC (introduced from M7 onward)

| Role | Onboard/Approve Hospitals | HIP/HIU Credential Mgmt | National Infra Dashboards | Any Clinical Data | Consent Artefact Enforcement |
|---|---|---|---|---|---|
| Platform Admin | ✅ | ✅ | ✅ | ❌ (no path to it, by design) | View enforcement logs only |
| HIP/HIU Service Account (machine actor) | ❌ | ❌ | ❌ | Scoped strictly to the active Consent Artefact for a single request | Enforced against, not a manager of |
| Public Health Analyst (M14) | ❌ | ❌ | ❌ (analytics dashboards only, no infra access) | ❌ (no path to it, by design — aggregated statistics only) | Not applicable |

All twelve hospital-local roles keep exactly the permissions defined above for the entire project — the national tier adds three roles operating on completely separate resource dimensions (infrastructure, consent enforcement, and de-identified analytics); none of them ever gain a path to individual clinical data.

## 12. Risk Analysis & Mitigation

- **Identity fragmentation risk**: Incomplete or inconsistent ABHA linkage at registration could fragment a patient's record. *Mitigation*: mandatory ABHA verification at first registration, with the internal PatientIdentity always keyed to the verified ABHA number.
- **Unauthorized cross-hospital access**: A hospital could attempt to self-grant a tuple without consent. *Mitigation*: tuple creation always requires patient-side confirmation except in logged emergency overrides.
- **Sync conflicts during offline recovery**: Concurrent edits during a local outage could cause data loss on reconnect. *Mitigation*: append-only, uniquely-timestamped record merging — never silent overwrite.
- **External/unverified report fraud or error**: A patient could bring an altered report, or staff could mis-upload. *Mitigation*: mandatory source-and-verification tagging distinguishing "lab-verified" from "externally sourced/unverified."
- **Sensitive-data exposure**: Broad role-based access could inadvertently expose sensitive records. *Mitigation*: logically separate schema with an explicit access-trigger-and-reason requirement, excluded from default intern/student access.
- **Emergency break-glass misuse**: Emergency override access, by necessity, bypasses normal consent. *Mitigation*: every break-glass access is flagged and routed to mandatory post-event audit review.
- **Premature over-engineering risk**: Building national-scale infrastructure before the pilot proves out would waste effort and delay shipping. *Mitigation*: M0–M6 explicitly scoped to a single/few-hospital deployment on a right-sized stack, with national infrastructure only introduced from M7 once the pilot justifies it.
- **Under-engineering risk (the opposite failure)**: Building the pilot without any thought to future scale could force a costly rewrite later. *Mitigation*: identity/consent data is logically separated from hospital-local clinical data from M0, even while both live in the same database — this is what makes later extraction possible without a redesign.
- **Non-digitized referral destination**: A significant share of hospitals will have no software at all. *Mitigation*: dual-path referral — digital tuple-based, and a digital slip plus records via email/WhatsApp for non-network hospitals.
- **Bed-forecast inaccuracy**: Doctor-entered discharge-date forecasts may not reflect reality. *Mitigation*: forecast explicitly labeled as an estimate, not a guarantee, in the UI and this specification.
- **Team capacity risk (flagged explicitly)**: The same core team that builds and ships M0–M6 is also responsible for a Go microservice, a distributed database migration, Kafka, multi-region infrastructure, HSM key management, and ABDM certification from M7 onward — a materially larger scope on largely unchanged headcount. *Mitigation*: sequence M7/M10/M11 (the highest-risk infra milestones) so they don't overlap with feature-heavy work; bring in short-term specialist contractors specifically for ABDM certification and the HSM key ceremony; treat the M13 hardening gate as genuinely non-negotiable — no hospital beyond the original pilot group onboards until it passes, even if that pushes the timeline.
- **Distributed database cutover risk**: Migrating Identity/Consent from single-instance PostgreSQL to a sharded cluster mid-flight risks downtime or inconsistency. *Mitigation*: dual-write with shadow-read validation for a full billing cycle before cutover, with a feature-flagged rollback path.
- **ABDM certification timeline risk**: HIP/HIU registration depends on an external body's review process, historically slow and subject to spec changes. *Mitigation*: start certification in M8, in parallel with development, and budget schedule slack rather than treating it as fixed-duration.
- **FHIR mapping fidelity risk**: UHMS's internal schema doesn't map 1:1 onto FHIR resources everywhere (e.g., versioned prescriptions), risking lossy translation. *Mitigation*: the mapping layer is versioned and contract-tested against ABDM's own FHIR validator on every change touching a mapped resource.
- **Consent consistency risk**: A revoked tuple still readable as active in another region for even a few seconds is real harm. *Mitigation*: consent-state writes use the distributed datastore's native consensus protocol specifically for tuple status, even though other national-layer data can tolerate eventual consistency.
- **HSM operational risk**: Key-ceremony errors or vendor lock-in around HSM-held signing keys. *Mitigation*: a documented, dual-control key-ceremony runbook and quarterly key-rotation drills, treated as a standing operational requirement.
- **Backward-compatibility risk**: Any pilot hospital forced to change its integration due to a later migration would be a real regression. *Mitigation*: the national Identity/Consent service is required to expose the exact same REST contract pilot hospitals already call — a hard constraint on M7, verified by running the pilot hospital's existing integration tests unmodified against the new service before it's considered done.
- **Re-identification risk (M14 analytics)**: even aggregated statistics can sometimes be combined with outside information to identify an individual, especially in small or rural regions with low patient counts. *Mitigation*: a hard-enforced minimum group size (k-anonymity threshold) below which a bucket is suppressed rather than published, plus a pre-publication review step for any newly-added statistic category.

## 13. Success Metrics

### Technical KPIs
- 99.5% uptime for the pilot hospital backend (M0–M6), rising to 99.9%+ for the national Identity/Consent and FHIR-facade layer once M11 completes.
- <300ms p95 API response time for same-region record reads throughout; <500ms p95 for cross-region consent resolution and FHIR bundle assembly from M11 onward.
- Zero silent data loss incidents during offline-sync recovery, both intra-hospital (M6) and during the CockroachDB/Citus cutover (M7).
- >99% FHIR bundle validation pass rate against ABDM's certification validator (from M9).
- Zero re-identification incidents in published M14 analytics datasets, verified by periodic independent review.

### Business KPIs
- Successful go-live at the first pilot hospital by the end of M6.
- Reduction in average patient registration/history-intake time at the pilot hospital (target: >70% reduction vs. paper-based intake).
- Referral completion rate (sent → completed) compared to baseline paper-referral completion rates, once a second pilot hospital is onboarded.
- Formal ABDM HIP and HIU certification achieved on schedule (M8–M9).
- Third-party security audit passed with no critical findings before national go-live (M13).
- 100+ hospitals successfully onboarded via the self-service Terraform pipeline within the first 6 months post-M13.
- Average onboarding time under 2 weeks from signed agreement to a hospital going live on the national layer.
- At least one recurring government survey/reporting integration actively consuming M14 aggregated statistics within 6 months of M14 completion.

### User Adoption KPIs
- Percentage of registered patients who use their ABHA-linked card/QR for at least one full visit cycle within the pilot period.
- Average time-to-book an appointment (online request flow) versus counter-based baseline.
- Patient-reported satisfaction with not having to repeat medical history on repeat visits (survey-based, target >80% positive).
- Measurable improvement in cross-hospital referral completion rate as the network of participating hospitals grows post-M13.
- Percentage of patients with an active tuple at 2+ hospitals, tracked as a proxy for the "single portable identity" value proposition actually being used.
- Zero patient-reported cases of a revoked hospital still accessing their record post-revocation.

## 14. Appendices

### 14.1 API Endpoint Summary
- `POST /identity/register` — Create or link a PatientIdentity via ABHA verification.
- `POST /identity/tuples` — Create/update a hospital-access tuple (requires patient confirmation).
- `GET /identity/{id}/summary` — Retrieve the Critical Clinical Summary for a patient.
- `POST /appointments` — Create an appointment request (online or counter).
- `PATCH /appointments/{id}/status` — Update appointment status.
- `POST /prescriptions` — Issue a new prescription version.
- `GET /prescriptions/{patientId}/history` — Retrieve full versioned prescription history.
- `POST /lab/orders` — Create a lab test order.
- `POST /lab/results` — Upload/attach a lab result (lab-verified or external-flagged).
- `POST /admissions` — Create a bed admission record.
- `PATCH /admissions/{id}/discharge` — Trigger discharge and auto-generate discharge summary.
- `GET /beds/availability` — Retrieve real-time and forecasted bed occupancy.
- `POST /referrals` — Initiate a referral, creating a scoped access tuple.
- `PATCH /referrals/{id}/status` — Update referral status.
- `POST /billing/records` — Log an itemized billing entry against a patient.
- `POST /emergency/breakglass` — Trigger emergency override access (mandatory reason + audit flag).
- `GET /audit/{patientId}` — Retrieve patient-facing access-log summary.
- `POST /platform/hospitals` — Submit a new hospital onboarding request.
- `PATCH /platform/hospitals/{id}/approve` — Platform Admin approval, triggers the Terraform onboarding pipeline.
- `POST /consent/callback` — ABDM Consent Manager webhook (Consent Artefact created/updated/revoked).
- `GET /consent/artefacts/{id}` — Retrieve a Consent Artefact's current scope and status.
- `POST /fhir/Patient`, `GET /fhir/Patient/{id}` — FHIR-compliant Patient resource create/read (Medplum-backed).
- `POST /hip/data-flow` — Push a consent-authorized FHIR bundle to the ABDM Gateway.
- `GET /platform/audit-ledger` — Query the national append-only audit ledger (Platform Admin only).
- `GET /analytics/aggregated-stats` — Retrieve published k-anonymized statistics for a region/category/time-period (Public Health Analyst only; never accepts a patient or ABHA identifier as a parameter).

### 14.2 Notification Templates
- **Appointment Confirmed** — Triggered on successful booking; includes date, time, doctor, hospital.
- **Appointment Rescheduled** — Triggered when a doctor becomes unavailable; includes new proposed slot.
- **Report Ready** — Triggered when a lab result is uploaded and verified.
- **New Hospital Access Request** — Triggered when a hospital requests a tuple link; requires patient approval.
- **Referral Status Update** — Triggered at each referral status change.
- **Card Deactivated / Reissued** — Triggered on reported card loss and subsequent reissue.
- **Hospital Onboarding Approved** — Sent to the requesting hospital's designated contact once the Terraform pipeline completes.
- **HIP/HIU Certification Status Update** — Sent to Platform Admin on any change in ABDM certification status.
- **National Consent Artefact Created/Revoked** — Sent to the patient when an external HIU is granted or loses access via the ABDM Consent Manager.

### 14.3 Glossary
- **ABHA (Ayushman Bharat Health Account)**: India's government-issued digital health ID, used as the anchor identity for every patient.
- **Hospital Tuple**: A record defining a specific hospital's access scope, status, and expiry against a patient's identity.
- **Critical Clinical Summary**: The minimal, always-shareable subset of a patient's record.
- **Break-Glass Access**: Emergency access that bypasses normal consent gating, always logged for mandatory retrospective audit.
- **Lab-Verified vs. External-Unverified**: Tagging distinguishing in-house-verified results from externally sourced or transcribed ones.
- **ABDM (Ayushman Bharat Digital Mission)**: India's national digital health infrastructure initiative; UHMS is designed to integrate into it rather than duplicate it.
- **HIP (Health Information Provider)**: An ABDM-registered entity that holds and can supply a patient's health records — UHMS's role when its data is queried externally.
- **HIU (Health Information User)**: An ABDM-registered entity that requests a patient's health records under consent — UHMS's role when pulling in external records during a referral.
- **Consent Manager**: The ABDM-mandated intermediary that mediates and records patient consent for any HIP-to-HIU data exchange.
- **Consent Artefact**: The signed, scoped authorization object a Consent Manager issues.
- **FHIR R4**: The HL7 Fast Healthcare Interoperability Resources standard, version 4 — the wire format ABDM's Data Flow requires.
- **mTLS (mutual TLS)**: A TLS handshake in which both client and server present certificates, used between every hospital-local node and the national layer.
- **HSM (Hardware Security Module)**: A dedicated hardware device for generating and holding cryptographic keys such that key material never exists in plaintext outside the device.
- **Active-Active**: A multi-region deployment pattern where more than one region serves live traffic simultaneously.
- **M0–M13**: This report's milestone numbering — a single continuous sequence from the first pilot hospital's foundation (M0) through national hardening and go-live (M13), replacing the earlier two-report "Phase 1 / Phase 2" split.
- **k-Anonymity**: A statistical privacy guarantee requiring every published data group to contain at least *k* individuals, so no single person can be singled out from the aggregate.
- **AggregatedHealthStat**: The M14 entity holding only counts by region/age-bucket/disease-category/time-period — never a reference to an individual patient record.

### 14.4 SIH Demo Walkthrough (Judge-Facing Script)
1. **Register at Hospital A**: A new patient links their ABHA ID at Hospital A's reception. UHMS creates one `PatientIdentity`, anchored to that ABHA number, and an active hospital-tuple for Hospital A.
2. **Generate a real record**: The doctor at Hospital A logs a consultation and issues a prescription. This is stored *only* in Hospital A's own local database — visibly, so judges can see there's no shared table it's landing in.
3. **Patient travels to Hospital B**: The same patient shows up at an entirely separate, independently-running Hospital B instance, with its own separate database and no prior knowledge of this patient.
4. **Consent, not centralization**: The patient approves a new hospital-tuple for Hospital B (card/QR + confirmation). Only at this point — never before — does Hospital B gain any visibility into the patient.
5. **Scoped sharing, not a data dump**: Hospital B sees the patient's Critical Clinical Summary (e.g., allergies, active medications, the fact that a prescription exists) — not Hospital A's full internal consultation notes or billing history, which stay exactly where they were created.
6. **Prove the extraction**: Point out that the Identity/Consent decision in step 4 was served by a standalone service, separate from both Hospital A's and Hospital B's own backends — the same service, architecturally, that scales into the distributed M7+ national layer described in Sections 5.3 and 7.
7. **Audit trail**: Show the immutable log entry created the moment the Hospital B tuple was approved, timestamped and tied to the patient's own confirmation — the mechanism that makes "nothing shared without consent" a verifiable claim, not a slide.
