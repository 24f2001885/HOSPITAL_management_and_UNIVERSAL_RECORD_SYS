# PROJECT DEFINITION REPORT: UHMS v2
### Unified Hospital Management & Health Records System
**Multi-tenant hospital platform + one common patient mobile app + AI-assisted consultation + (future) doctor app**
*Clean greenfield specification · 24 December 2026 · No patient web portal*

## What Changed in This Upgrade

| Area | v1 | v2 (Greenfield) |
|---|---|---|
| Hospital system | One deployment and server per hospital | Multi-tenant platform, with a dedicated/on-premises option from the same codebase |
| Hospital features | Fixed module set | Modules switched on or off per hospital |
| Beds and theatres | Short-stay and long-term beds | General, private, HDU, ICU, NICU, PICU, isolation, emergency, recovery beds and Operation Theatre scheduling |
| Operations | Clinical, lab, billing | Adds pharmacy stock, equipment, OPD queue, housekeeping, staff rostering |
| Patient app | Card/QR, records, consent | One mobile app for every hospital: share and upload records, voice/text symptom intake, family/dependent profiles, reminders |
| AI | Excluded | Speech-to-text, text-to-speech, LLM history reading, doctor-only notes and possible-condition hints |
| Patient web | Web portal | **Removed.** No patient web or public results web page. Patients use the mobile app; non-app patients receive printed/counter PDF slips with an app-install QR |
| Hospital & platform web | Web portal | Internal staff hospital web (`web-hospital`) and platform admin console (`web-platform`) only |
| Non-UHMS referrals | Web link viewer | Password-protected, encrypted PDF packet via email or WhatsApp (passcode sent out-of-band) |
| Doctor app | Small staff companion | Future: full doctor app that works with or without a hospital using UHMS |
| Infrastructure stack | Redis, CockroachDB | Valkey (cache/queues) and YugabyteDB (distributed SQL from M7) |

**Unchanged core principle:** a hospital or doctor sees a patient's records from elsewhere only after that patient allows it. Sharing one platform does not mean sharing data.

**Build-from-scratch rule:** one-tap demo logins, tamper-attack toggles, fault-injection buttons, seeded patient directories, and laptop demo scripts are never part of the product build. Synthetic data is used only in local/test environments and for AI evaluation before regulatory clearance.

---

## 1. Executive Summary
UHMS is a health platform with three faces on one backend. **Hospitals** get internal web software to run their daily work: registration, OPD queue, consultations, prescriptions, lab and radiology reports, pharmacy stock, beds, ICU, operation theatres, billing and staff. **Patients** get one app that stays the same whichever hospital they visit: their records in one timeline, consent control over who sees what, and a voice or text assistant that records their problem before the visit. **Doctors** see an organised brief of the patient's symptoms and past history, so less of the consultation is spent re-asking it.

Identity is anchored to **ABHA**. Each hospital is an isolated tenant that owns its records; cross-hospital access happens only through patient consent. A later phase adds a doctor app that an independent practitioner can use without any hospital adopting UHMS.

## 2. Project Objectives
### Primary Objectives
- One portable patient identity and record timeline across all participating hospitals.
- A multi-tenant hospital system where each hospital enables only the modules it needs.
- Real-time visibility of every bed type and operation theatre.
- A single medical report pipeline: order, upload, verify, share, track trends.
- Symptom intake by voice or text in the patient's language, turned into a doctor-ready brief.
- Patient-controlled sharing with instant revocation and a visible access log.
- ABDM integration (ABHA, Scan and Share, HIP/HIU, FHIR R4) and DPDP-aligned data handling.

### Secondary Objectives (not required for the first build)
- Standalone doctor app (M15).
- Aggregated, de-identified public health statistics (M14).
- Insurance/TPA claims, tele-consultation, wearable data.

## 3. Scope of Work
### In-Scope
- Multi-tenant core, tenant onboarding, per-tenant feature management.
- Hospital internal web system (`web-hospital`) and platform admin console (`web-platform`).
- Patient mobile app (`mobile-patient` for Android and iOS) — the sole digital patient surface.
- Non-app patient delivery via printed/counter PDF slips with app-install QR; non-UHMS hospital referrals via password-protected, encrypted PDF sent by email or WhatsApp.
- AI intake, consultation scribe and clinical brief (5.10); possible-condition hints behind a regulatory gate.
- Consent, referrals, emergency access, sensitive records, audit.
- NFC card and QR, offline tolerance, external system adapters (OpenMRS first).
- Prescription safety checks, plain-language explainer, offline mode and device transfer (dedicated/edge deployments), nominee delegation and family/dependent profiles.
- National layer: identity/consent service, FHIR, event backbone, multi-region.

### Out-of-Scope
- **Patient web portal or public results web page** (patients use the mobile app only; non-app patients get printed/counter PDF copies).
- **Web viewer for external referral links** (non-UHMS referrals use password-protected, encrypted PDFs delivered by email or WhatsApp).
- AI diagnosis or treatment advice shown to patients.
- AI that prescribes, orders or changes a record without a doctor's sign-off.
- Holding patient money or an in-app wallet.
- Insurance claims, video consultation, wearables, cross-border exchange.
- Sharing identifiable patient data with government or third parties for surveys.

## 4. User Personas

| Persona | Surface | Primary need |
|---|---|---|
| Patient | Mobile app only (printed/counter PDF slips if not installed) | One history, easy sharing, control over access |
| Caregiver / Nominee | Mobile app | Manage a child's or elder's care with verified permission |
| Doctor / Surgeon | Hospital web, later app | Fast history, clear brief, quick prescribing |
| Intern / Resident | Hospital web | Supervised, limited access |
| Nurse (Ward/ICU/OT) | Hospital web, tablet | Vitals, medicine rounds, handover |
| Anaesthetist / OT Coordinator | Hospital web | Theatre schedule, pre-op readiness |
| Receptionist | Hospital web | Register, queue, book |
| Admission / Bed Manager | Hospital web | See and allot beds |
| Lab / Radiology staff | Hospital web | Orders, uploads, verification |
| Pharmacist / Store Manager | Hospital web | Dispense, stock, expiry |
| Billing staff | Hospital web | Itemised bills |
| Emergency staff | Hospital web | Fast intake and logged override |
| Hospital Admin | Hospital web | Staff, roles, wards, enabled modules |
| Platform Admin | Platform console | Onboard tenants, run infrastructure; no clinical access |
| Independent Doctor (future) | Doctor app | Write and view prescriptions without hospital software |

## 5. Functional Requirements

### 5.1 Admin Control Panel (Foundational)
**Platform console:** approve and suspend tenants, assign a plan, switch modules, view infrastructure health and integration status. It shows no patient data.

**Hospital Admin:** branches, departments, wards, beds, theatres, staff accounts, roles, tariffs, report templates, enabled modules (within the plan) and the hospital's audit log.

**Feature management**

| Preset | Typical user | Modules |
|---|---|---|
| T1 Clinic | Small clinic | Registration, queue, consultation, prescription, billing |
| T2 Hospital | Mid-size | T1 + lab, pharmacy, beds, nursing, referrals |
| T3 Multi-speciality | Large | T2 + ICU, OT, radiology, emergency, inventory, equipment, rostering |

A disabled module is hidden in the UI **and** refused by the API. Disabling a module never deletes its data.

Individual flags (for example scribe, referrals, QR scan, advanced analytics) switch per tenant, and screens adapt at once. The platform console also has an **operations view** (service health, retry queue, active grant counts) behind admin login.

### 5.2 Authentication & Role Access
- Patients: ABHA linking, mobile OTP, app PIN or biometrics, NFC card or time-limited QR.
- Staff: email and password plus OTP for new devices; each account belongs to a tenant.
- Every request carries a tenant context taken from the login token, never from user input.
- Role permissions are checked on the server. Record access and edits are audited.

### 5.3 Patient App (One App for Every Hospital)
- **My health timeline:** visits, prescriptions, reports, admissions and bills from all hospitals. A patient needs no consent to see their own records.
- **Share:** QR or card at any hospital. Choose *this visit only* (session) or *ongoing* (standing), and the scope: summary, selected records, referral, or full.
- **Revoke** any grant in one tap; see the log of who accessed what and why.
- **Upload** old reports and prescriptions by photo or PDF. They are tagged *patient-uploaded, unverified*.
- **Before a visit:** symptom intake by voice or text (5.10).
- **Hospital use:** appointments, live queue token, admission status, bills, referrals.
- **Explain in plain language:** on each timeline item and medicine: what it is, what to watch for, a daily tip, with read-aloud. It explains only the signed record using reviewed drug information, never changes a dose, and says when it has no information instead of guessing.
- **Medicine reminders:** created from signed prescriptions; a new version or a stop replaces the old reminders.
- **Nominee:** added by name and phone, OTP-verified (pending → verified); can manage consent and receive emergency alerts; removable at any time.
- **Offline mode:** encrypted local records and emergency card; symptom reports queue and sync later, with a visible pending count (5.16).
- **Live status:** referral progress with reserved bed, and emergency access banner.
- **Care:** doctor-scheduled follow-up reminders, explicit family/dependent profiles (linked to a guardian account, separate from adult nominees), emergency card.
- **Access for all:** Indian languages, large text, screen reader, read-aloud.

### 5.4 Registration, Appointments & OPD Queue
- Register by ABHA, Scan and Share, card or manual entry; detect duplicate records.
- Online and counter booking use one slot pool with no double booking.
- Token queue with triage priority, live wait status in the app, rescheduling when a doctor is unavailable.

### 5.5 Doctor Consultation Workspace
- Today's queue and admitted patients.
- One patient view: AI brief, allergies, active medicines, past visits, report trends.
- Consultation note, diagnosis, lab and radiology orders, admission, referral, follow-up.
- E-prescription with templates and **version history**: a correction creates a new version.
- Prescription safety check before signing (below).
- Nothing enters the medical record until the doctor signs it.

**Dictate to prescription:** the doctor speaks or types a note, and a draft fills diagnosis, medicines, dose, frequency, duration and advice. The doctor reviews every field and signs. The screen says so when the basic offline parser produced the draft.

**Prescription safety check**
- Fixed rules, not the LLM, check the draft against allergies, conditions, kidney function and current medicines from every source the consent covers (for example metformin in severe kidney disease, NSAIDs in kidney disease, penicillin or sulfa allergy).
- A critical alert blocks signing **on the server**. An override needs a typed reason and is audited.
- A clean result reads *"No alerts from the rules checked"*, never "safe". An unreachable source or missing data reads *"Check incomplete"*.
- Rules come from a maintained, clinically reviewed drug database and are never tied to particular patients.
- The feature falls under the regulatory gate in 5.10.

### 5.6 Medical Report Handling (Lab, Radiology, Documents)
- Flow: ordered → sample collected → in progress → uploaded → verified → released.
- Source tag on every report: *lab-verified*, *external-unverified* or *patient-uploaded*.
- Text is read from scans (OCR). Extracted values stay marked unverified until a person confirms them.
- Trend graphs for repeated tests; radiology images in DICOM format.
- Corrections create a new version. Critical values alert the ordering doctor immediately.
- Release notifies the patient in the app; for patients without the app, an SMS informs them that the report is ready to open in the UHMS app or collect as a printed copy at the hospital (no web results link).

### 5.7 Beds, ICU, Operation Theatre & Nursing
**Bed types:** general, semi-private, private, emergency, day-care, HDU, ICU, NICU, PICU, isolation, post-operative recovery. Hospitals may add their own.

**Bed states:** available → reserved → occupied → cleaning → available, plus maintenance and blocked. Two patients can never hold one bed.

- Live bed board by ward and type; allot, transfer, discharge; estimated (not guaranteed) availability.
- Housekeeping task created when a bed is vacated.
- **ICU:** higher-frequency vitals charting, ventilator and monitor assignment, escalation alerts. Automatic device feeds are a later addition.
- **Operation Theatre:** theatre calendar, surgery booking, team and anaesthetist assignment, conflict detection, pre-op checklist and consent form, surgical safety checklist, operation and anaesthesia notes, transfer to recovery or ICU, emergency override of the schedule.
- **Nursing:** care plan, medicine administration record, append-only vitals, shift handover.
- **Discharge:** summary compiled from recorded data, reviewed and signed by a doctor.

### 5.8 Medical Management (Pharmacy, Inventory, Equipment, Staff)
- Dispense against the current prescription version only; no double dispensing.
- Stock by batch and expiry, earliest-expiry-first issue, low-stock and expiry alerts, purchase entries.
- Consumables used in ward and OT, linked to billing.
- Equipment register with location, status and maintenance dates.
- Duty roster and on-call list.
- Optional later modules: blood bank, ambulance, diet.

### 5.9 Billing & Expenditure
- Itemised bills from consultation, tests, bed days, OT and pharmacy; configurable tariffs.
- Payments happen through the hospital's own channels; UHMS only records them.

### 5.10 AI Intake, Consultation Scribe & Clinical Brief
**A. Before the visit (patient app)**
1. The patient speaks or types the problem.
2. Speech-to-text produces a transcript the patient can correct.
3. The LLM asks short follow-up questions (duration, severity, triggers), read aloud if wanted.
4. The patient confirms what they reported and chooses to send it to the hospital or doctor.

The report holds chief complaint, duration, severity, associated symptoms and triage notes (doctor-only). Quick-tap symptom chips are offered, and reports made offline sync later.

**B. During the visit (optional)**
With the patient's consent for that visit, the scribe transcribes the conversation and drafts symptoms, history, observations and plan. The doctor edits and signs. Audio is deleted after signing (default, to be confirmed legally).

**C. Doctor-only brief**
- Chief complaint, symptom timeline, changes since the last visit.
- Relevant past records, each statement linked to its source.
- Red flags, allergies, current medicines.
- **Possible conditions to consider**, with supporting and opposing findings. The doctor accepts, rejects or ignores each.

**Rules**
- The patient sees their own reported symptoms and the doctor's signed diagnosis, never the AI's guesses.
- AI text is labelled as a draft and stored apart from the confirmed record.
- The AI reads only records the current consent covers. Sensitive categories are excluded unless unlocked under 5.12.
- Emergency warning signs are detected by fixed rules, not the LLM, and tell the patient to seek care immediately without naming a diagnosis.
- Typing always works if voice or the model fails; the visit never depends on AI.

**Regulatory gate:** CDSCO's Medical Device Software guidance (CDSCO/MD/GD/MDSW/01/2026, July 2026) covers software with a medical purpose, classed A to D. Possible-condition hints are very likely in scope. They ship behind a feature flag, run only on synthetic data during development and evaluation, and are not enabled for real patients until classification and any licence are confirmed by a regulatory expert.

### 5.11 Consent, Cross-Hospital Sharing & Referrals
- A **consent grant** (hospital tuple) records patient, grantee tenant, scope, grant type, status and expiry.
- Status: pending → active → revoked or expired. Only the patient activates it, except logged emergencies.
- Session grants expire after the visit; standing grants reduce to summary-only after inactivity.
- A referral creates a limited grant and tracks sent → viewed → accepted → arrived → completed. Non-UHMS hospitals receive a **password-protected, encrypted PDF referral packet** by email or WhatsApp, with the opening passcode sent out-of-band (no web viewer).
- Hospital web has **incoming** and **outgoing** referral queues. Accepting can reserve a bed or slot (ICU, trauma bay, HDU, ward, priority OPD) from the live bed board; the reservation expires if the patient does not arrive. The patient file opens straight from the queue.
- **Share QR:** signed, single-use, valid for 5 minutes, with a copyable code as backup; hospital web scans it by webcam. Revoking takes effect at once on open screens.
- External systems (OpenMRS first) connect through adapters that convert to one common schema. If one is unreachable, show the available data, name the missing source, queue a retry and update when it returns.

### 5.12 Emergency Access & Sensitive Records
- Break-glass covers: conscious and identifiable; unconscious with attender; unidentified. A reason is mandatory, access is logged and reviewed afterwards, and the patient is told.
- An unidentified patient gets a temporary identity, merged after verification.
- Break-glass opens a 60-minute emergency grant. The patient app shows an alert banner and a verified nominee gets an SMS. The patient or nominee can dispute it at any time; it is not switched off from the phone mid-treatment and expires on its own.
- Mental health, HIV/reproductive health, substance use and minors' records need an explicit, reasoned unlock. Interns are excluded.

### 5.13 Non-App Patient Delivery & Printed Slips
- There is **no patient web portal** or public results web page. Patients access digital records exclusively through the UHMS mobile app (`mobile-patient`).
- For patients who do not have the app installed, staff generate and hand over **printed or counter PDF slips** for released lab results, consultation summaries, prescriptions and itemised bills.
- Each slip carries an **Install the UHMS app** QR linking directly to the Android/iOS app store listing, explaining what the app adds: all hospitals in one timeline, sharing, voice intake, and reminders.
- Internal hospital web (`web-hospital`) and the platform console (`web-platform`) remain strictly separated and are never exposed to patients (VPN or allow-listed access for hospital web).

### 5.14 Doctor App (Future, M15)
- For any registered doctor, verified through ABDM's Healthcare Professionals Registry (HPR).
- **With a UHMS hospital:** queue, rounds, records, prescribing under the hospital tenant.
- **Without one:** the doctor gets a *solo practice* tenant: register patients, write and view prescriptions, see medicine history, record visits.
- The patient grants consent to a solo practice exactly as to a hospital, so no new consent design is needed.
- Prescriptions reach the patient app directly, or print as PDF with QR for patients without it.
- Any remote consultation must follow the Telemedicine Practice Guidelines.

### 5.15 National Interoperability & Analytics
- ABDM V3 APIs: ABHA, Scan and Share, HIP/HIU consent flows; FHIR R4 resources. Each facility has its own HFR ID.
- ABDM consent artefacts (external apps) and UHMS grants (UHMS tenants) are enforced separately; neither implies the other.
- Analytics publishes only grouped counts with a minimum group size (for example k ≥ 20).

### 5.16 Offline Mode & Device Transfer
- **Hospital:** works from local cache with append-only sync.
- **Patient app:** encrypted vault plus an outbox that syncs when the connection returns.
- **Transfer without internet:** the hospital sends a compact bundle (demographics, allergies, conditions, active medicines, prescriptions) by Bluetooth, with QR or copy/paste as fallback.
- Each bundle is encrypted and signed with the hospital's private key. The app rejects altered or expired bundles. **Deployment constraint:** local signing requires an on-site signing key, so offline device transfer is supported only on dedicated, on-premises, or edge-node hospital deployments—not on pure-cloud shared-platform hospitals with no internet connection.
- The patient must accept it. Imported items are tagged *received offline* and reconciled with the server later.
- Any relay endpoint requires authentication.

### Ticketing / Support
Patients and staff raise tickets for wrong records, consent disputes or technical faults. Hospital issues go to Hospital Admin, platform issues to Platform Admin. Status: open → in progress → resolved.

### Password Reset & Notifications
- OTP reset; a lost card is deactivated and reissued without affecting consent grants.
- App push and in-app messages are primary. SMS is used only for OTP, "report ready" alerts (prompting patients to open the app or collect a printed copy), referral PDF passcodes, and emergency alerts to nominees.
- Lock-screen notifications never contain clinical details.

## 6. Non-Functional Requirements
| Area | Target |
|---|---|
| Tenant isolation | Zero cross-tenant reads without a valid grant; tested on every release |
| API speed | p95 < 300 ms for record reads; < 500 ms for cross-region consent or FHIR bundle |
| Bed board | Updates visible within 2 s |
| AI | Partial transcript < 2 s; clinical brief < 20 s; never blocks the consultation |
| Uptime | 99.5% at pilot, 99.9% national |
| Recovery | RPO ≤ 5 min, RTO ≤ 1 h; restore drills each quarter |
| Offline | Essential hospital functions continue on local cache; append-only sync |
| Security | TLS 1.3, AES-256, per-tenant keys, mTLS to the national layer, penetration test before wider rollout |
| Device data | Patient app cache encrypted; offline bundles signed and verified |
| Production hygiene | No demo logins, test toggles or fault injection; operations view requires login |
| Privacy | DPDP Act 2023 and Rules 2025; main obligations apply from 13 May 2027, including breach reporting |
| AI data | Processed in India; identifiers removed before model calls; no training on patient data without separate consent |
| Accessibility | WCAG 2.1 AA; screen reader, scalable text, voice support |
| Residency | All data and backups in Indian regions |

## 7. System Architecture (Overview)
**Approach:** a modular monolith for the hospital platform, with separate services only where isolation or load requires it.

```
 Patient App     Hospital Web (internal)     Platform Console     Doctor App (M15)
      \                     |                       |                    /
                           API Gateway (auth, tenant context)
       ------------------------------------------------------------------
       Hospital Platform          Identity & Consent      AI Service
       (multi-tenant modules)     Service                 STT · LLM · TTS · OCR
       ------------------------------------------------------------------
       PostgreSQL (row-level security) · Valkey · Object Storage · Audit log
                                    |
       National layer: FHIR facade · ABDM Gateway · Kafka · External adapters
```

**Tenancy models (same codebase)**

| Model | For | Isolation |
|---|---|---|
| Shared (default) | Clinics, small and mid hospitals, solo doctors | `tenant_id` on every clinical row, PostgreSQL row-level security, per-tenant encryption keys |
| Dedicated / on-premises | Large or government hospitals | Own database and server; joins the network through the same consent APIs |

- Patient identity and consent are **platform-wide**. Clinical records are **tenant-owned**.
- The patient app assembles a patient's own timeline through one service that filters by the authenticated patient.
- The AI service is separate so it can fail, scale, be disabled or be licensed independently.
- Platform staff have no application path to clinical data. In shared hosting, infrastructure access is also controlled by encryption, time-limited approval and audit.

## 8. Database Schema (Summary)
| Group | Entities and relationships |
|---|---|
| Tenancy | Tenant has many Facilities, StaffAccounts, TenantFeatures; Role has many Permissions |
| Identity | PatientIdentity (platform-wide) has many ConsentGrants, Nominees, DependentProfiles, Devices, one CriticalClinicalSummary |
| Visits | Appointment → Encounter → Prescription → PrescriptionVersions; PrescriptionTemplate, FollowUpReminder |
| AI | IntakeSession has Transcript and ClinicalBrief; ClinicalBrief has AIHints (suggested, accepted, rejected) |
| Reports | LabOrder → LabResult versions; ReportTemplate; MedicalDocument (file, source tag) |
| Beds | Ward has many Beds; Bed has BedStateEvents; Admission has BedAllocations, VitalsLogs, one DischargeSummary |
| Safety and resilience | PrescriptionVersion has SafetyAlerts and SafetyOverrides; ReminderSchedule, QRToken, RetryJob, Nominee |
| Theatre | OperationTheatre has SurgeryBookings; each has TeamMembers, Checklist, OperationNote |
| Management | PharmacyItem → StockBatches → DispenseRecords; Equipment → MaintenanceLogs; Bill → LineItems |
| Cross-cutting | Referral, ExternalReferralDispatch (encrypted PDF), Notification, SupportTicket, SensitiveRecord (separate schema), AuditLogEntry (insert-only) |

Every clinical table carries `tenant_id` and `patient_id`. Exclusion or unique constraints prevent overlapping bed and theatre bookings.

## 9. Technology Stack
| Layer | Choice |
|---|---|
| Hospital backend | NestJS, TypeScript, Prisma |
| Identity & Consent | Go (separate from the start) |
| AI service | Python, FastAPI |
| Speech | Bhashini or AI4Bharat models for Indian languages, chosen by testing |
| LLM | Self-hosted open-weight model in an Indian region, chosen by clinical evaluation; swappable |
| OCR | PaddleOCR |
| Hospital and platform web | React, TypeScript, Tailwind CSS (no patient web) |
| Patient and doctor apps | React Native |
| Data | PostgreSQL, Valkey, S3-compatible storage; pgvector for record retrieval |
| Imaging | Orthanc (DICOM) |
| National layer | YugabyteDB, Kafka, Cassandra (pending M10 spike), Medplum (FHIR R4), Kubernetes |
| Security & DevOps | Docker, Terraform, GitHub Actions, Vault/KMS, HSM |
| Notifications | Firebase Cloud Messaging, SMS gateway, email, WhatsApp Business API (referral PDFs) |

## 10. Development Phases & Timeline
Clean build from scratch (M0–M6 pilot go-live, M7–M15 national layer and doctor app).

| Milestone | Goal | Delivers |
|---|---|---|
| **M0** | Foundation | Multi-tenant core, row-level security, feature flags, auth, ABHA, consent service |
| **M1** | Front desk and patient app v1 | Registration, Scan and Share, appointments, queue, app login, QR, consent, revoke |
| **M2** | Clinical core and AI intake | Consultation, prescriptions with safety check, templates, follow-ups, dictation, summary, timeline, text then voice intake, doctor brief (synthetic data) |
| **M3** | Reports and medical management | Lab, radiology, report templates, OCR uploads, pharmacy, inventory, billing, printed/PDF slips, explainer, reminders |
| **M4** | Beds, ICU, OT | Bed board, admissions, nursing, theatre scheduling, discharge, equipment, rostering |
| **M5** | Referrals and safety | Referrals, encrypted PDF dispatch, adapters, retry queue, emergency access, sensitive records, nominees, family/dependent profiles, support tickets |
| **M6** | Pilot go-live | Offline sync and device transfer (dedicated/edge sites), audit hardening, DPDP review, security test, consented scribe pilot |
| **M7** | National foundation | Scale the consent service on YugabyteDB, mTLS |
| **M8** | ABDM HIP/HIU | Consent callbacks, linking, certification |
| **M9** | FHIR facade | FHIR R4 mapping and validation |
| **M10** | Event backbone | Kafka and replicated summary store |
| **M11** | Multi-region and HSM | Active-active in two Indian regions |
| **M12** | Self-service onboarding | Automated tenant and dedicated-deployment setup |
| **M13** | National go-live | Audit, load test, phased rollout |
| **M14** | Public health analytics | De-identified grouped statistics |
| **M15** | Doctor app | Solo practice, HPR verification, mobile prescribing |

**Separate AI-hints track:** clinical evaluation dataset → offline accuracy and bias testing → ethics review → regulatory classification and licence → supervised pilot → release.

## 11. Admin & Permission Model
F = full within own tenant, V = view, A = assigned or limited, – = none

| Role | Records | Prescribe | Reports | Beds/OT | Pharmacy | Billing | AI brief | Sensitive | Admin |
|---|---|---|---|---|---|---|---|---|---|
| Doctor / Surgeon | F | F | F | F | V | V | F | unlock | – |
| Intern / Resident | A | co-sign | V | V | – | – | A | – | – |
| Nurse | A | V | V | A | V | – | – | – | – |
| Anaesthetist / OT Coordinator | A | A | V | F (OT) | V | – | A | – | – |
| Receptionist | demographics | – | – | V | – | V | – | – | – |
| Bed Manager | admission only | – | – | F | – | – | – | – | – |
| Lab / Radiology | order only | – | F | – | – | – | – | – | – |
| Pharmacist / Store | medicines only | V + dispense | – | – | F | V | – | – | – |
| Billing | – | – | – | V | V | F | – | – | – |
| Emergency staff | logged override | F | F | A | V | – | A | unlock | – |
| Hospital Admin | – | – | – | configure | V stock | V | – | – | F |
| Platform Admin | – | – | – | – | – | – | – | – | tenants only |
| Patient | own | V | V + upload | V own status | V own | V own | own intake only | own | own consent |
| Nominee | as granted | V | V | V | – | V | – | – | – |
| Solo Doctor (M15) | own patients + grants | F | F | – | – | F | F | unlock | own practice |

Outside their tenant, staff see only what a patient's consent grant allows.

## 12. Risk Analysis & Mitigation
| Risk | Mitigation |
|---|---|
| Cross-tenant data leak | Row-level security, no bypass role for the app, automated isolation tests |
| Wrong patient matched | ABHA verification, duplicate checks, confirm name and age, reversible merge |
| AI invents or misses a symptom | Patient confirms transcript, doctor signs, source links, evaluation per language |
| Doctor over-trusts AI hints | Show evidence against, no auto-fill of diagnosis, record accept or reject, regulatory gate |
| Harm from delayed care | Rule-based red-flag message; app states it is not a diagnosis |
| Speech errors with accents and noise | Editable transcript, text option, quiet-consent mode off by default |
| Prompt injection from uploaded files | Treat document text as data; AI has no write or sharing tools |
| "Doctor-only" notes conflict with patient access rights | Legal review; keep unconfirmed AI output separate; define a formal record-request process |
| Encrypted referral PDF intercepted or misdirected | Password-protected PDF, out-of-band passcode, expiry/revocation log, recipient confirmation |
| "No alerts" read as "safe" | Careful wording, incomplete-check state, list of rules checked |
| Forged offline bundle | Signature verification and expiry |
| Lost or shared phone exposes records | Encrypted cache, app lock, remote sign-out |
| Explainer gives wrong medicine information | Reviewed sources, no-answer fallback, no dose advice |
| Outdated reminder after a prescription change | Reminders tied to the current version |
| Demo shortcuts reach production | Separate build flags and a release check |
| Double bed or theatre booking | Database constraints and transactional allocation |
| Stale consent after revoke | Strong consistency for grants; purge cached summaries; fail closed |
| Children and caregivers | Verified guardian consent; review access when a child turns 18 |
| Scope too large for the team | Phased build (M0–M6 pilot first), feature flags, doctor app and analytics deferred |
| ABDM or licensing delays | Start early; the core product works without them |

## 13. Success Metrics
### Technical KPIs
- Zero cross-tenant or post-revocation access incidents.
- Uptime and latency targets in section 6 met.
- Intake brief: measured omission and error rate per language; red-flag sensitivity reported before pilot.

### Business KPIs
- First pilot hospital live at M6; five tenants within six months after.
- Hospital onboarding for shared hosting in under 2 days.
- Registration time cut by 70% against the paper baseline.
- Bed board matches physical census at least 98% of the time.

### User Adoption KPIs
- 50% of pilot patients install the app; 30% of those use intake before a visit.
- Over 60% of briefs marked useful by doctors.
- Over 80% of surveyed patients say they repeated less history.

## 14. Appendices
### 14.1 API Endpoint Summary
| Method and path | Purpose |
|---|---|
| POST /platform/tenants | Onboard a hospital or practice |
| PATCH /platform/tenants/{id}/features | Switch modules on or off |
| POST /identity/register | Create or link a patient via ABHA |
| POST /consents · PATCH /consents/{id} | Request, approve, revoke a grant |
| POST /share/qr | Create a time-limited share QR |
| GET /me/timeline | Patient's own records |
| GET /patients/{id}/summary | Consent-checked summary |
| POST /intake/sessions · /{id}/messages | Voice or text intake |
| POST /encounters/{id}/scribe | Consented consultation draft |
| GET /encounters/{id}/brief | Doctor-only brief |
| PATCH /briefs/{id}/hints/{hintId} | Accept or reject a hint |
| POST /prescriptions | New prescription version |
| POST /prescriptions/draft · /safety-check | Draft from dictation; check before signing |
| POST /speech/transcribe | Speech to text |
| POST /explain | Plain-language explanation |
| POST /nominees · /nominees/{id}/verify | Add and verify a nominee |
| POST /offline/sync-outbox · /offline/transfer | Sync queued reports; send a signed bundle |
| POST /lab/orders · /lab/results | Order and upload reports |
| GET /beds/board · POST /admissions | Bed status and admission |
| PATCH /admissions/{id}/transfer · /discharge | Move or discharge |
| POST /ot/bookings | Schedule surgery |
| POST /pharmacy/dispense | Dispense medicines |
| POST /referrals · /{id}/dispatch | Refer with limited access; send encrypted PDF packet to non-UHMS hospital |
| POST /emergency/breakglass | Logged override |
| GET /me/appointments · /hospitals | Patient appointments and booking directory |
| GET /me/referrals · /me/follow-ups · /me/dependents | Patient referrals, follow-up reminders, family/dependent profiles |
| GET /audit/me | Who accessed my record |

### 14.2 Notification Templates
| Name | Trigger |
|---|---|
| Access Request | A hospital asks for consent |
| Access Used / Break-Glass | Records opened, especially in emergencies |
| Appointment Confirmed / Rescheduled | Booking changes |
| Your Turn Soon | Queue position is near |
| Report Ready | Report released (in-app alert; SMS prompt to open app or collect printed copy for non-app users) |
| Prescription Added / Medicine Reminder | New prescription or dose time |
| Intake Reminder | Appointment approaching |
| Admission / Transfer / Discharge | Status changes, to patient or nominee |
| Referral Update | Referral status changes |
| Referral PDF Passcode | Out-of-band passcode for encrypted PDF referral packet sent to a non-UHMS hospital |
| Nominee Emergency Alert | Break-glass access; no clinical details |

### 14.3 Glossary
- **ABHA:** Ayushman Bharat Health Account, the patient's national health ID.
- **ABDM:** Ayushman Bharat Digital Mission. **HIP/HIU:** provider and user of health information.
- **HFR / HPR:** national registries of health facilities and healthcare professionals.
- **Tenant:** one hospital group, clinic or solo practice with isolated data.
- **Consent grant / tuple:** permission linking a patient to a tenant with scope and expiry.
- **Clinical brief:** the doctor-only AI draft prepared for a visit.
- **Scribe:** software that turns a consented conversation into a draft note.
- **Break-glass:** logged emergency access without prior consent.
- **STT / TTS / LLM / OCR:** speech to text, text to speech, large language model, text recognition.
- **DICOM:** the standard format for medical images.
