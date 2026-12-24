# UHMS v2 — UI/UX Design Plan and Master Project Blueprint

Based on the refined UHMS v2 PDR and TDR · 24 December 2026 · Clean greenfield specification · No patient web (`web-public` removed)

This plan covers PDR milestones M0–M6 (up to pilot go-live) as phases P0–P6. M7–M15 are listed as later work. Items marked **Proposed** are design choices not found in either report. Remaining clinical/legal decisions are collected at the end.

# Part 1 — UI/UX Design Plan: UHMS v2

## 1. Design Principles

1. **Consent is always visible.** Staff can see whose records they are viewing, under which grant and until when. Patients can revoke in one tap. A revoke clears open screens.
2. **Never imply certainty.** A clean safety check reads “No alerts from the rules checked”. Missing data reads “Check incomplete”. Missing sources are named. Bed forecasts are labelled estimates.
3. **Label the origin of everything.** Lab-verified, external-unverified, patient-uploaded, AI draft and received-offline data never look the same.
4. **AI and network are optional.** Typing and manual entry always work. Offline screens show what is queued and what needs a connection.
5. **Density by role.** Staff screens are compact and keyboard-friendly. Patient screens use large targets, plain language and read-aloud.

## 2. Wireframe Reference

| Surface | Users | Layout pattern |
| --- | --- | --- |
| web-hospital | Staff, Hospital Admin | Left sidebar by module, top bar (facility, patient search, alerts, sync state), main work area, right context drawer |
| Doctor workspace | Doctors, residents | Three panes: queue, note and prescription, brief and history |
| Boards | Bed, queue, theatre | Full-width grid or timeline with filters and a detail drawer |
| web-platform | Platform Admin | Sidebar with tables and detail pages; no clinical screens |
| mobile-patient | Patients, nominees | Bottom tabs: Home, Timeline, Share, Intake, Profile (sole digital patient surface) |

There is no patient web portal (`web-public` removed). Patients without the app receive printed or counter PDF slips carrying an app-install QR. Non-UHMS hospitals receive password-protected, encrypted PDF referral packets via email or WhatsApp.

The sidebar shows only modules that are enabled for the tenant and permitted for the role. The API refuses the rest as well.

## 3. Information Architecture (Sitemap)

### 3.1 Shared / Entry (Staff & Platform)

- Sign in, OTP (new device), password reset, idle lock
- Hospital onboarding request (M12)
- Notifications, support, access denied, feature disabled, not found

### 3.2 Admin

- **Platform console:** Tenants (list, create, detail, plan, features, regulatory approvals), Operations, Onboarding requests, Audit ledger (M7+), Platform tickets
- **Hospital Admin:** Facilities, Departments, Wards, Bed types and beds, Theatres, Staff and roles, Tariffs, Report templates, Modules, Duty roster, Audit log, Hospital tickets

### 3.3 Staff / Employee

| Role | Home screen | Sections |
| --- | --- | --- |
| Receptionist | Queue | Registration, appointments, queue, QR scan |
| Doctor / Surgeon | My queue | Consultation, patients, orders, admissions, referrals |
| Intern / Resident | Assigned patients | Drafts for co-sign, reports |
| Nurse | Ward list | Vitals, medicine record, care plan, handover |
| Bed Manager | Bed board | Admissions, transfers, reservations, housekeeping |
| Anaesthetist / OT Coordinator | Theatre calendar | Bookings, checklists, notes |
| Lab / Radiology | Worklist | Upload, confirm values, verify, release |
| Pharmacist / Store | Dispense queue | Stock, batches, alerts, purchases |
| Billing | Open bills | Itemised bill, payment record |
| Emergency staff | Emergency intake | Break-glass, temporary identity, merge |

### 3.4 User / Customer

- **Home:** next visit, live token, reminders, emergency and referral banners, pending sync count
- **Timeline:** visits, prescriptions, reports, admissions, bills, uploads, explanations
- **Share:** QR or card, access requests, active grants, access log
- **Intake:** language, voice or text, follow-ups, review, send
- **Profile:** appointments, referrals, family profiles, nominees, emergency card, devices, offline transfer, language and accessibility, support

## 4. Key User Flows

### 4.1 Registration, Login and Password Reset

**Patient**

1. Choose language, enter phone, verify the OTP.
2. Link or create ABHA. If ABDM is unavailable, show the pending state.
3. Set an app PIN or biometrics, which unlocks the device key.
4. For a lost phone or forgotten PIN, verify by OTP again and set up the device anew.

**Staff**

1. Admin creates the account with role, facility and intern flag.
2. Sign in with email and password; a new device also needs an OTP.
3. Forgot password: request by email, open the reset link, set a new password.
4. Shared workstations lock after 10 idle minutes.

OTP screens show the 5-minute expiry, a resend limit of 3 per 15 minutes, and a locked state after 5 wrong attempts. Error text does not reveal whether an account exists.

### 4.2 Core Transaction Flow: intake to signed care

1. The patient books an appointment and completes intake by voice or text. Red-flag answers show fixed advice to call 112.
2. The patient checks the transcript and report, then chooses the hospital to send it to.
3. Reception registers or finds the patient, checks for duplicates and issues a token.
4. The patient shows a share QR (single use, 5 minutes). Reception scans it or types the backup code.
5. The doctor opens the queue and sees the brief with source links. If the brief fails, the raw intake is shown.
6. The doctor writes or dictates the note and prescription draft, then reviews every field.
7. The safety check runs. A critical alert blocks signing until a reason of at least 10 characters is entered.
8. The doctor signs. The patient gets the prescription and a notification; reminders follow from P3.

**Branches:** an intern’s prescription needs co-signing. If a source is unreachable, name it and queue a retry. If the grant is revoked, clear foreign records from the screen.

### 4.3 Ticket Handling / Support

1. The patient or staff member picks a category and describes the problem.
2. The system routes it to Hospital Admin or Platform Admin and shows which.
3. The handler moves it from open to in progress to resolved.
4. The person who raised it is notified in the app. No clinical details appear on the lock screen.

### 4.4 Consent, Revoke and Access Log

1. A hospital requests access, or the patient shows a QR.
2. The patient picks this visit only or ongoing, then the scope: summary, selected records, referral or full.
3. Sensitive categories are a separate, explicit choice.
4. The grant shows as active. One tap with a confirmation revokes it.
5. The access log shows who, where, when and whether it was break-glass.

### 4.5 Emergency Break-Glass

1. Staff choose the pathway: conscious, unconscious with attender, or unidentified.
2. They enter a reason and confirm.
3. A 60-minute grant opens with a countdown. Sensitive records stay hidden.
4. The patient sees a banner and the verified nominee gets an SMS. Either can dispute.
5. The hospital reviews the access afterwards. A temporary identity is merged once verified.

### 4.6 Referral

1. The doctor selects the destination, reason and attachments.
2. A UHMS hospital receives it in the incoming queue; non-UHMS hospitals receive a password-protected, encrypted PDF packet by email or WhatsApp (passcode sent out-of-band; no web viewer).
3. The destination accepts or declines and may reserve a bed or slot.
4. Status moves sent → viewed → accepted → patient arrived → completed. The reservation expires if the patient does not arrive.

## 5. Screen Inventory

| Audience | Screens | Phase |
| --- | --- | --- |
| Shared | Staff sign in, OTP, forgot password, set password, idle lock, notifications, access denied, feature disabled, not found | P0 |
| Platform | Tenant list, create tenant, tenant detail, feature toggles, regulatory approvals | P0 |
| Platform | Operations view | P5 |
| Hospital Admin | Facilities, departments, wards, staff list, staff form, roles, modules, report templates, audit log | P0 |
| Patient app | Language, phone, OTP, ABHA link, PIN and biometrics, home, profile | P0–P1 |
| Patient app | Hospital directory, doctor picker, appointments, booking, live token, share QR, access requests, grant list, grant detail, access log | P1 |
| Reception | Patient search, registration, duplicate review, Scan and Share, appointment calendar, queue board, QR scan | P1 |
| Doctor | Queue, patient view, consultation, prescription editor, prescription templates, follow-up scheduling, safety alerts, version history, dictation review, brief and hints | P2 |
| Patient app | Timeline, record detail, follow-ups, intake chat, transcript review, send intake | P2 |
| Lab / Radiology | Order worklist, upload, value confirmation, verify and release, trend graph, image viewer, report templates | P3 |
| Pharmacy | Dispense queue, dispense, items, batches, purchase entry, stock alerts | P3 |
| Billing / Delivery | Tariffs, open bills, bill detail, record payment, printed/PDF slip generator (with app-install QR) | P3 |
| Patient app | Document upload, explainer, reminders, bills | P3 |
| Beds | Bed types and beds, bed board, reservation, admission, transfer, discharge summary, housekeeping | P4 |
| Nursing | Ward list, vitals chart, ICU charting, medicine record, care plan, handover | P4 |
| Theatre | Theatre setup, calendar, booking, team, checklists, operation and anaesthesia notes | P4 |
| Operations | Equipment register, maintenance, duty roster | P4 |
| Referrals | Create, incoming queue, outgoing queue, detail, encrypted PDF dispatch & delivery status | P5 |
| Safety | Break-glass, emergency review, temporary identity merge, sensitive unlock, sensitive record view | P5 |
| Patient app | Nominees, family/dependent profiles, emergency banner, dispute, referral progress, emergency card | P5 |
| Support | Raise ticket, my tickets, ticket queue, ticket detail | P5 |
| Offline | Sync queue, conflict or failure detail, send bundle (hospital, dedicated/edge sites only), accept bundle (patient), scribe consent and review | P6 |

## 6. Status Badge Convention

Every badge has text and an icon as well as colour.

| Colour | Meaning | States |
| --- | --- | --- |
| Green | Good, final | active, verified, released, signed, available, done, resolved, completed, lab-verified |
| Yellow / amber | Waiting or caution | pending, waiting, reserved, cleaning, draft, in progress, check incomplete, unverified, patient-uploaded |
| Red | Stop or act now | critical alert, critical value, failed, revoked, suspended, emergency triage, dead retry job |
| Blue | In motion or information | booked, confirmed, called, ordered, sent, viewed, occupied, scheduled, received offline |
| Grey | Inactive | expired, cancelled, superseded, stopped, maintenance, blocked, closed, retired |
| Purple | Exceptional access | break-glass, sensitive unlock |
| Dashed outline | AI output | AI draft, suggested hint |

## 7. Style Guide Basics

The TDR specifies **Tailwind CSS**, so this replaces the usual Bootstrap default. All colours and fonts below are **Proposed** and belong in `packages/ui-tokens`.

| Token | Value |
| --- | --- |
| Primary | #0B5C8E |
| Secondary | #0F766E |
| Success | #15803D |
| Warning | #B45309 |
| Error | #B91C1C |
| Info | #1D4ED8 |
| Neutral | #475569 |
| Exceptional | #7E22CE |
| Surface / text | #F8FAFC / #0F172A |

**Type:** Noto Sans with the Noto fonts for each Indian script; Noto Sans Mono for record numbers and codes. Base size is 14 px on staff web and 16 px on patient surfaces. Spacing follows a 4 px grid.

## 8. Accessibility and Responsiveness

- Target WCAG 2.1 AA, as set by both reports.
- Support keyboard use, visible focus, screen-reader labels, text scaling to 200% and Indian-language strings of varying length.
- Voice features always have a text alternative.
- **Below 768 px:** single column; tables become cards (compact fallback for smaller staff tablets; patient workflows run natively in `mobile-patient`).
- **768–1279 px:** collapsible sidebar; nurse screens use touch targets of at least 44 px.
- **1280 px and above:** full sidebar and three-pane consultation.

# Part 2 — Master Project Blueprint (Docker + Git Milestone Workflow)

## 1. Unified Directory Structure

```text
uhms/
├── apps/
│   ├── hospital-api/
│   │   ├── src/
│   │   │   ├── modules/
│   │   │   │   ├── tenancy/  auth/  patients/  audit/  notifications/
│   │   │   │   ├── appointments/  queue/  encounters/
│   │   │   │   ├── prescriptions/  safety/  intake/  briefs/
│   │   │   │   ├── reports/  pharmacy/  billing/
│   │   │   │   ├── beds/  nursing/  theatre/  equipment/  rostering/
│   │   │   │   ├── referrals/  emergency/  sensitive/  record_exchange/
│   │   │   │   └── support/  sync/
│   │   │   ├── adapters/        # openmrs, dedicated_uhms
│   │   │   ├── integrations/    # sms, email, whatsapp, fcm, abdm, storage
│   │   │   ├── common/          # guards, errors, logging, idempotency
│   │   │   ├── worker/
│   │   │   └── main.ts
│   │   ├── prisma/              # schema.prisma, migrations (RLS SQL), seed
│   │   ├── test/                # unit, integration, isolation, e2e
│   │   └── Dockerfile
│   ├── web-hospital/
│   │   ├── src/                 # app, features, components, offline, i18n
│   │   ├── tests/
│   │   └── Dockerfile
│   ├── web-platform/            # src, tests, Dockerfile
│   ├── mobile-patient/          # src, android, ios, e2e (sole digital patient surface)
│   └── mobile-doctor/           # M15 placeholder
├── services/
│   ├── identity-consent-go/
│   │   ├── cmd/identity/
│   │   ├── internal/            # identity, consent, access, tokens, audit, abdm
│   │   ├── migrations/
│   │   ├── testdata/            # resolve_access.conformance.json
│   │   └── Dockerfile
│   └── ai/
│       ├── app/                 # routers, providers, schemas, prompts
│       ├── evaluation/
│       ├── tests/
│       └── Dockerfile
├── packages/
│   ├── api-client/  schemas/  ui-tokens/
├── tests/                       # contract, load, fhir
├── infra/
│   ├── nginx/  terraform/  helm/  argocd/
├── scripts/                     # P0.sh–P6.sh, test runners
├── docs/                        # PDR, TDR, this plan, TESTING_GUIDE.md
├── .github/workflows/
├── docker-compose.yml
├── docker-compose.test.yml
├── .env.example
├── package.json
└── README.md
```

`rostering/` is now aligned with TDR §2.1. `web-public/` is removed (no patient web portal). Secrets are mounted files and are never committed. National services for M7–M14 go under `services/` and `infra/`.

## 2. Git + Docker Workflow

**Branches (Proposed)**

- `main` is protected and always passes tests.
- One branch per phase, such as `phase/p0-foundation`, created from updated `main`.
- Feature branches, such as `feat/p0-tenancy`, merge into the phase branch.

**Each phase**

1. Create the branch and run the phase script to seed the files.
2. Implement one feature with its tests.
3. Run the tests offline in Docker.
4. Commit only when they pass, using messages such as `feat(tenancy): add row-level security`.
5. At phase end, run the full suite, merge by reviewed pull request and tag `p0`, `p1` and so on.

**Offline Docker testing**

- Build images and fetch locked dependencies and test models while online.
- Run `docker-compose.test.yml` on an internal network with no outside access.
- Use real PostgreSQL and Valkey containers, synthetic data, and stubs for SMS, email, FCM, ABDM and AI.
- Run Jest, `go test` and pytest. Run two-tenant isolation tests on every phase.
- Testcontainers needs Docker socket access; decide in P0 whether to use it or the compose databases.
- Detox needs an emulator or device, so it runs outside the standard containers.

## 3. Milestone → Feature → Commit Map

| Phase | Features | Target goal | Closing commit |
| --- | --- | --- | --- |
| **P0 (M0)** Foundation | Repo and Compose, tenancy, row-level security, feature flags, staff and patient auth, roles, ABHA, consent service and `resolve_access()`, audit, SMS and email stubs, platform console, Hospital Admin basics, UI tokens | Tenants are isolated; users can sign in; access decisions pass conformance tests | `feat: p0 foundation` |
| **P1 (M1)** Front desk and app v1 | Registration, duplicate check, Scan and Share, appointments, queue, live events, patient app login, share QR, consent, revoke, access log | A patient can book, check in, share and revoke | `feat: p1 front desk and patient app` |
| **P2 (M2)** Clinical core and AI intake | Encounters, summary entries, prescriptions, versions and templates, follow-up reminders, safety check, timeline, record exchange, text then voice intake, red flags, brief, dictation, hints behind the flag | Intake to signed prescription works on synthetic data | `feat: p2 clinical core` |
| **P3 (M3)** Reports and management | Lab, radiology, report templates, uploads, OCR, trend graphs, pharmacy, stock, billing, printed/counter PDF slips with app-install QR, explainer, reminders | Order to released report, dispense, bill and slip PDF | `feat: p3 reports and management` |
| **P4 (M4)** Beds, ICU, theatre | Bed board, admissions, transfers, nursing, discharge, housekeeping, theatre scheduling, equipment, roster, bed and theatre charges | No double booking; admission to discharge works | `feat: p4 inpatient and theatre` |
| **P5 (M5)** Referrals and safety | Referrals, encrypted PDF referral dispatch (email/WhatsApp), OpenMRS adapter, retry queue, operations view, break-glass, sensitive records, nominees, family/dependent profiles, support tickets | Cross-hospital care works, with every access audited | `feat: p5 referrals and safety` |
| **P6 (M6)** Pilot go-live | Offline sync, device transfer (dedicated/edge sites only), consented scribe, audit hardening, DPDP review, load, restore and security tests, demo-code exclusion | First pilot hospital is ready | `release: p6 pilot` |

**Order dependencies**

- P2 needs the OpenMRS decision: record exchange starts in P2 with platform sources, while the external adapter follows in P5.
- Billing starts in P3; bed-day and theatre charges are added in P4.
- Referral bed reservation in P5 depends on the P4 bed board.
- Drug-rule licensing and regulatory review must start early. Passing P6 does not by itself allow safety checks or AI hints for real patients.

**After P6:** M7 national foundation, M8 ABDM HIP/HIU, M9 FHIR, M10 events, M11 multi-region and HSM, M12 self-service onboarding, M13 national go-live, M14 analytics, M15 doctor app.

# Decisions & Resolved Gaps

## Resolved in This Refinement (24 December 2026)

- **No patient web (`web-public` removed):** Patients use `mobile-patient` exclusively. Non-app patients receive printed/counter PDF slips (`GET /patients/{id}/slip-pdf`) carrying an app-install QR. Non-UHMS hospital referrals are dispatched as password-protected, encrypted PDFs via email or WhatsApp (`external_referral_dispatches` + `POST /referrals/{id}/dispatches`).
- **Previously missing TDR §5 read endpoints added:** `GET /staff-accounts`, `GET /staff-accounts/{id}`, `GET /hospitals`, `GET /hospitals/{id}/doctors`, `GET /me/appointments`, `GET /lab-orders`, `GET /lab-orders/{id}`, `GET /lab-results/{id}`, `GET /lab-results/trends`, `GET /dispense-queue`, `GET /billing-records`, `GET /billing-records/{id}`, `GET /admissions`, `GET /admissions/{id}`, `GET /admissions/{id}/vitals`, `GET /admissions/{id}/medication-administrations`, `GET /admissions/{id}/discharge-summary`, `GET /me/referrals`, `GET /me/emergency-accesses`.
- **Previously missing data models added to TDR §4 & §5:** `report_templates`, `prescription_templates`, `follow_up_reminders`, and `dependent_profiles` (explicit family/dependent profiles separate from adult `nominees`).
- **`rostering/` module** added to TDR §2.1 to match this blueprint.
- **Stack alignment:** **YugabyteDB** (M7+ distributed SQL) and **Valkey** (cache/queues) are now standardized across PDR, TDR, and this blueprint.
- **Offline device transfer scope:** PDR §5.16 and TDR §11.4 now both state that local signing requires an on-site key (dedicated, on-premises, or edge-node deployments only).
- **Greenfield cleanup:** Stale SIH prototype sections and markers removed from PDR and TDR; production hygiene rules retained.

## Remaining External Decisions (Pre-Pilot / Pre-Launch)

- **Ticketing, equipment and rostering placement** confirmed in P5, P4 and P4 (no explicit PDR milestone tag).
- **Drug knowledge base:** A licensed, clinically reviewed database with Indian brand mapping is required before live safety checks.
- **CDSCO regulatory class** for prescription safety checks and AI hints under `CDSCO/MD/GD/MDSW/01/2026`.
- **Clinical / legal sign-offs:** Break-glass dispute instead of instant revoke, sensitive records across tenants, doctor-only notes vs patient access rights, and exact statutory retention periods.
- **M10+ spikes:** Whether Cassandra is required for `summary_documents`, push residency, and HSM availability in `ap-south-2`.
