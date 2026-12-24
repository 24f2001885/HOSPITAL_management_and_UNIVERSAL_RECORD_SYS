# UI/UX DESIGN PLAN: Unified Hospital Management & Health Records System (UHMS)

## 1. Design Principles

- **Trust-first, identity-anchored.** Every screen that touches a patient's record leads with *whose* identity and *which consent* is in effect (ABHA ID, active hospital-tuple scope) before showing any clinical detail — the product's entire pitch is "nothing shared without visible consent," and the UI has to make that legible, not just enforce it server-side.
- **Role-dense, not feature-dense.** UHMS has 13+ distinct roles with materially different permissions (§11 of the TDR). Rather than one configurable screen per feature, each role gets a purpose-built view showing only what its `role_permissions` rows allow — a Receptionist never sees a "Prescriptions" nav item at all, not a greyed-out one.
- **Mobile-first for Patients, desktop-first for Staff.** Patients check in via phone (NFC tap or QR) and mostly glance at their own record; staff run full clinical/administrative workflows on hospital workstations for entire shifts. The web portal and mobile app share a backend and a design-token set, but are optimized for opposite primary devices.
- **Data-dense but status-legible.** Clinical and administrative screens (bed occupancy, referral queues, onboarding pipelines) show a lot of tabular data at once; every row of that data carries a color-coded status badge (§6) so density never comes at the cost of scannability.
- **Accessible by default, not as a pass.** WCAG 2.1 AA (per the TDR's NFR) is a baseline for every screen designed, not a final audit step — this matters concretely here, since Nurses, ER Staff, and Lab Technicians are often working one-handed, in bright light, or during high-stress moments.

## 2. Wireframe Reference

| Role group | Layout | Why |
|---|---|---|
| Patient (Web) | Top-nav, card-based dashboard | Lightweight, task-focused — "see my summary," "approve this hospital," not a management console |
| Patient (Mobile) | Bottom-tab nav (Home, Card/QR, Records, Notifications, Profile) | Thumb-reachable primary actions; the NFC/QR tab is one tap from anywhere in the app since it's used at every physical hospital touchpoint |
| Clinical Staff, Nursing/Ward, Diagnostics/Pharmacy, Front-Desk/Billing, Hospital Admin (Web) | Persistent left sidebar nav, grouped by module (Patients, Appointments, Lab, Billing, Beds, Staff, Audit) | Data-heavy, many sections, used continuously through a shift — a sidebar keeps every module one click away without re-navigating |
| Emergency/ER Staff (Web, high-urgency variant) | Sidebar collapsed by default to a single large "New Emergency Intake" action + a compact recent-cases list | Break-glass and rapid intake are time-critical; the layout minimizes clicks to the one action that matters most in the moment |
| Platform Admin, Public Health Analyst (Web, national tier) | Sidebar nav, dashboard-first (cross-region health tiles, onboarding queue counts, aggregate-stat charts) | Same sidebar pattern as hospital staff for consistency, but the landing view is a monitoring dashboard, not a task list — this tier manages infrastructure and statistics, never a specific patient |
| Doctor/Nurse "Staff Companion" (Mobile, optional lightweight mode) | Bottom-tab nav (Today's Patients, Quick Vitals, Quick Lookup) | A narrow subset of the web sidebar's functionality for bedside/ward-round use; full administrative work still happens on the web portal |

## 3. Information Architecture (Sitemap)

### 3.1 Public / Shared (No Auth)
- Landing / About UHMS (network explainer — what ABHA-anchored identity means for a first-time visitor)
- Participating Hospitals Directory (non-sensitive — which hospitals are onboarded, by region)
- Login (role-aware: a Patient tab and a Staff/Hospital tab)
- OTP Verification
- Password Reset Request → Reset Confirmation

### 3.2 Patient (Web + Mobile)
- Home / Dashboard (ABHA identity card, active-tuple count, quick actions)
- ABHA Registration / Linking
- My Critical Clinical Summary
- My Hospital Tuples (active / pending / revoked list)
- New Hospital Access Request (approve or decline a pending tuple)
- My Prescriptions (versioned history, "superseded" chain visible)
- My Lab Reports (lab-verified vs. externally-sourced/unverified, clearly tagged)
- My Appointments (book, reschedule, view status)
- My Admissions & Discharge Summaries (history)
- My Billing / Itemized Expenditure
- My NFC Card (status, report lost, request reissue)
- My QR Code (display for scan-in at a hospital)
- My Access Log (who viewed my record, when, why)
- My External Consent Artefacts (ABDM-mediated third-party app access — view/revoke, national tier)
- Referral Status (track a referral made about me)
- Notifications
- Support Ticket (raise / track)
- Profile & Account Settings

### 3.3 Clinical Staff — Doctor / Specialist / Surgeon, Intern / Resident (Web; Mobile companion for rounds)
- Clinical Dashboard (today's appointments, currently admitted patients)
- Patient Search / Lookup
- Patient Record View — Own Hospital (full history) / Cross-Hospital Summary View (via active tuple, scope-limited)
- New Consultation / Encounter Entry
- Prescription Issue & Version History (new version; view superseded chain; *Intern: co-signed write only*)
- Lab Order Creation
- Lab Result Review
- Admission Initiation / Discharge Trigger
- Referral Initiation
- Sensitive Record Access (explicit reason-code modal — *not shown to Intern/Resident at all, per default exclusion*)
- Break-Glass Access Trigger
- My Access History (self-review of own audit trail)

### 3.4 Nursing & Ward Staff — Nurse (Ward/ICU), Admission Desk / Ward Clerk
- Ward Dashboard (assigned beds/patients)
- Vitals & Medicine Administration Log (append-only entry — *Nurse*)
- Active Care Plan View (read-only — *Nurse*)
- Bed Assignment & Availability Board (*Ward Clerk*)
- Admission Intake Form (*Ward Clerk*)
- Discharge Summary View (auto-generated, read-only)

### 3.5 Diagnostics & Pharmacy — Pharmacist, Lab Technician, Pathologist / Radiologist
- Pharmacy Dispensing Queue (active prescriptions; mark dispensed — *Pharmacist*)
- Lab Order Queue (*Lab Technician*)
- Lab Result Upload — In-House (*Lab Technician*)
- External Result Upload — flagged unverified (*Lab Technician / Medical Records Officer*)
- Result Verification & Sign-Off (*Pathologist / Radiologist*)

### 3.6 Front-Desk & Billing — Receptionist, Billing/Cashier, Medical Records Officer
- Patient Registration / Check-In (*Receptionist*)
- Counter-Based Appointment Booking (*Receptionist*)
- Patient Profile Edit — non-clinical fields only (*Receptionist*)
- Itemized Billing Entry (*Billing/Cashier*)
- Billing History Lookup (*Billing/Cashier*)
- Outgoing Referral Paperwork — non-digital-hospital fallback (*Medical Records Officer*)

### 3.7 Emergency / ER Staff
- ER Rapid Intake (three pathways: conscious & identifiable / unconscious with attender / unconscious & unidentified)
- Break-Glass Access Trigger (mandatory reason)
- Emergency Admission
- Retrospective Consent Confirmation Queue

### 3.8 Hospital Admin
- Hospital Admin Dashboard
- Staff Account Management (create, assign role, deactivate)
- Department & Bed Configuration
- Hospital Audit Log Viewer (own hospital only)
- Hospital-Level Support Ticket Queue

### 3.9 Platform Admin (National, from M7)
- Platform Admin Dashboard (cross-region infra health tiles)
- Hospital Onboarding Queue (approve / reject; Terraform pipeline status)
- HIP/HIU Credential Lifecycle Management
- National Audit Ledger Viewer
- mTLS Certificate Status Board
- National-Level Support Ticket Queue
- *(No screen anywhere in this section reads a patient record — this is enforced identically in the UI and in `role_permissions`, so there is no clinical-data screen to accidentally expose.)*

### 3.10 Public Health Analyst (National, M14)
- Aggregated Statistics Dashboard (filter by region / age bucket / disease category / time period)
- Export / Download Report (k-anonymized aggregates only — no patient/ABHA field exists anywhere in this section's data model)

## 4. Key User Flows

### 4.1 Registration, Login & Password Reset
1. **Patient:** links existing ABHA ID or creates one via ABDM sandbox/production KYC → `PatientIdentity` created → default login thereafter is NFC tap, QR scan, or username/password + OTP.
2. **Staff:** hospital-issued email + password → OTP step-up for first login or unusual device.
3. **Password Reset (either):** request → OTP delivered via email (per TDR §8.1) → new password set → all existing refresh tokens for that account revoked.

### 4.2 Cross-Hospital Consent & Critical Summary Access *(the product's core transaction)*
1. **Hospital B staff** (Receptionist or Doctor) searches for the patient by ABHA ID/card/QR.
2. System finds no active tuple for Hospital B → a `pending` tuple is created automatically and a "New Hospital Access Request" notification fires to the **Patient's** device.
3. **Patient** approves via card tap, QR confirm, or push confirmation on the New Hospital Access Request screen (§3.2).
4. Tuple flips to `active` → **Hospital B staff** can now open the Cross-Hospital Summary View, scoped to exactly what the tuple allows (never the full record unless scope = `full`).
5. An audit entry is created and visible to the **Patient** on My Access Log within seconds.

### 4.3 Referral (Digital & Non-Digital Fallback)
1. **Referring Doctor** initiates a referral, selecting a destination hospital (or marking it non-digital).
2. If digital: a `referral_scoped` tuple is auto-created; **Receiving Doctor** sees it appear in their queue, status `sent → viewed → accepted`.
3. If non-digital: **Medical Records Officer** generates the referral slip; system sends the record via email/WhatsApp instead of creating a tuple.
4. Patient arrives at the destination → status moves to `patient_arrived → completed`.
5. Unconscious/critical case: doctor-to-doctor authorization proceeds without patient confirmation, flagged for retrospective consent review.

### 4.4 Emergency / Break-Glass Access
1. **ER Staff** or a **Doctor** opens Break-Glass Access Trigger, selects the intake pathway (conscious/unconscious-with-attender/unconscious-unidentified).
2. A mandatory reason is entered — the UI will not submit the form without it.
3. Access is granted immediately, full scope, bypassing normal tuple gating.
4. The event lands, already flagged, in the Retrospective Consent Confirmation Queue for mandatory post-event review.

### 4.5 Prescription Versioning & Dispensing
1. **Doctor** issues a prescription; every correction creates a new version rather than editing the old one.
2. **Patient** sees the full git-style version chain on My Prescriptions, each superseded entry clearly marked.
3. **Pharmacist** sees only the current, non-superseded version on the Dispensing Queue and marks it dispensed to prevent duplicate fulfillment.

### 4.6 Lab Order to Verified Result
1. **Doctor** creates a lab order.
2. **Lab Technician** logs the result — in-house results are tagged `lab_verified` after sign-off by a **Pathologist/Radiologist**; externally-sourced uploads are tagged `external_unverified` and cannot be re-tagged by lab staff.
3. **Patient** and ordering **Doctor** both see the result with its verification tag visible, not just its value.

### 4.7 Admission to Discharge
1. **Ward Clerk** assigns a bed from the Bed Assignment & Availability Board.
2. **Nurse** logs vitals/medicine administration throughout the stay (append-only — no edit/delete affordance exists in the UI for past entries).
3. **Doctor** triggers discharge → a structured discharge summary is auto-compiled from the logged vitals/prescriptions/lab data and shown for review, not free-typed from scratch.

### 4.8 National Hospital Onboarding (from M12)
1. A new hospital submits an onboarding request (name, contact, region) via a public onboarding form.
2. **Platform Admin** reviews and approves from the Hospital Onboarding Queue.
3. Approval triggers the Terraform pipeline; the queue shows live status (`submitted → provisioning → certificate_issued → live`).
4. The hospital's designated contact receives a "Hospital Onboarding Approved" notification once live.

### 4.9 External HIU Consent (ABDM Gateway, from M8–M9)
1. An external health app requests the patient's data through the ABDM Consent Manager.
2. **Patient** sees the resulting Consent Artefact appear on My External Consent Artefacts, with its scope and validity window.
3. Patient can revoke it at any time — revocation is enforced independently of, and in addition to, the patient's UHMS Hospital Tuples (§2.4 of the TDR).

### 4.10 Support Ticket
1. **Patient or Staff** raises a ticket (record dispute, tuple dispute, technical issue) from anywhere via a persistent "Support" entry point.
2. Hospital-scoped tickets route to **Hospital Admin**; national-scope tickets (an onboarding or infra issue) route to **Platform Admin**.
3. Requester tracks status (`open → in_progress → resolved`) on their own ticket list.

## 5. Screen Inventory

**Public** — Landing/About · Participating Hospitals Directory · Login · OTP Verification · Password Reset Request · Password Reset Confirmation

**Patient** — Home Dashboard · ABHA Registration/Linking · Critical Clinical Summary · Hospital Tuples List · New Hospital Access Request · Prescriptions History · Lab Reports · Appointments · Admissions & Discharge History · Billing/Expenditure · NFC Card Management · QR Code Display · Access Log · External Consent Artefacts · Referral Status · Notifications · Support Ticket · Profile & Settings

**Clinical Staff (Doctor/Specialist/Surgeon, Intern/Resident)** — Clinical Dashboard · Patient Search · Patient Record View (own-hospital) · Cross-Hospital Summary View · New Consultation/Encounter · Prescription Issue & History · Lab Order Creation · Lab Result Review · Admission Initiation · Discharge Trigger · Referral Initiation · Sensitive Record Access Modal · Break-Glass Trigger · My Access History

**Nursing & Ward Staff (Nurse, Admission Desk/Ward Clerk)** — Ward Dashboard · Vitals & Medicine Log · Active Care Plan View · Bed Assignment Board · Admission Intake Form · Discharge Summary View

**Diagnostics & Pharmacy (Pharmacist, Lab Technician, Pathologist/Radiologist)** — Dispensing Queue · Lab Order Queue · Lab Result Upload (In-House) · External Result Upload · Result Verification/Sign-Off

**Front-Desk & Billing (Receptionist, Billing/Cashier, Medical Records Officer)** — Patient Check-In · Counter Appointment Booking · Profile Edit (non-clinical) · Itemized Billing Entry · Billing History Lookup · Outgoing Referral Paperwork

**Emergency/ER Staff** — ER Rapid Intake · Break-Glass Trigger · Emergency Admission · Retrospective Consent Queue

**Hospital Admin** — Admin Dashboard · Staff Account Management · Department & Bed Configuration · Hospital Audit Log · Hospital Support Ticket Queue

**Platform Admin (National)** — Platform Dashboard · Hospital Onboarding Queue · HIP/HIU Credential Management · National Audit Ledger Viewer · mTLS Certificate Board · National Support Ticket Queue

**Public Health Analyst (National, M14)** — Aggregated Statistics Dashboard · Export/Download Report

## 6. Status Badge Convention

Pulled directly from the TDR's actual enum values (§4), not a generic set:

| Entity.field | Value | Badge Color |
|---|---|---|
| `hospital_tuples.status` | `pending` | Yellow |
| | `active` | Green |
| | `revoked` | Red |
| | `expired` | Gray |
| `appointments.status` | `booked` | Blue |
| | `confirmed` | Green |
| | `completed` | Teal |
| | `no_show` / `cancelled` | Red |
| `referrals.status` | `sent` | Blue |
| | `viewed` | Indigo |
| | `accepted` | Teal |
| | `patient_arrived` | Purple |
| | `completed` | Green |
| `lab_test_orders.status` | `ordered` | Yellow |
| | `in_progress` | Blue |
| | `completed` | Green |
| `lab_test_results.source` | `lab_verified` | Green ("Verified") |
| | `external_unverified` | Amber ("Unverified") |
| `prescription_versions.is_superseded` | `false` (current) | Green ("Active") |
| | `true` | Gray ("Superseded") |
| `beds.status` | `available` | Green |
| | `occupied` | Red |
| | `maintenance` | Gray |
| `hospital_onboarding_requests.status` | `submitted` | Gray |
| | `provisioning` | Blue |
| | `certificate_issued` | Indigo |
| | `live` | Green |
| | `rejected` | Red |
| `consent_artefacts.status` | `active` | Green |
| | `revoked` | Red |
| | `expired` | Gray |
| `support_tickets.status` | `open` | Yellow |
| | `in_progress` | Blue |
| | `resolved` | Green |
| `staff_accounts.is_active` | `true` | Green |
| | `false` | Gray |
| `mtls_certificates.status` | `active` | Green |
| | `revoked` | Red |
| | `expired` | Gray |
| Audit entry | `is_break_glass = true` | Always paired with a red "Break-Glass" tag, regardless of outcome, so it's never visually confused with a routine access |

## 7. Style Guide Basics

*The PDR/TDR specify no brand assets — the palette and type choices below are a placeholder, clearly labeled as such, built for the Tailwind CSS framework the TDR already names.*

- **Primary:** `#1D4ED8` (clinical blue — trust, calm, government-health association) — Tailwind `blue-700`.
- **Secondary/Accent:** `#0F9D8C` (teal — used for "verified"/"active"/positive states, distinct from the pure-green success color so verification status and generic success are never visually identical).
- **Success:** `#16A34A` (green-600) · **Warning:** `#D97706` (amber-600) · **Danger:** `#DC2626` (red-600) · **Neutral/Archived:** `#6B7280` (gray-500).
- **Typography:** Inter for all UI text (clean at both dashboard-density and mobile sizes). *Recommendation, not a stated requirement:* given UHMS's national scope across India's linguistic diversity, evaluate pairing Inter with Noto Sans (Devanagari and other Indic scripts) before national rollout — this is a forward-looking suggestion, not something the PDR specifies, and should be validated against the actual national accessibility/localization requirements once set.
- **Tailwind config:** standard spacing/radius scale; a `role` design-token layer (`--role-accent`) lets each staff-role dashboard tint its sidebar header slightly differently (e.g., ER Staff's sidebar carries a subtle red-tinted header) purely as an orientation cue for staff who move between wards.

## 8. Accessibility & Responsiveness

- **Target:** WCAG 2.1 AA across the web portal, per the TDR's non-functional requirement — this covers color contrast (every status badge in §6 is paired with a text label, never color alone), keyboard navigability of every sidebar and form, and screen-reader labeling on icon-only controls (NFC/QR icons, break-glass trigger).
- **Mobile app:** screen-reader support (VoiceOver/TalkBack) and scalable text, per the PDR's explicit requirement.
- **Breakpoints (Tailwind defaults):** `sm` 640px, `md` 768px, `lg` 1024px, `xl` 1280px.
- **Layout collapse behavior:** the persistent left sidebar (staff/admin roles, §2) collapses to a hamburger-triggered drawer below `md`; the patient web top-nav collapses its secondary links into a menu below `sm`, keeping the primary "My Summary"/"My Tuples" actions visible at all widths. The mobile app's bottom-tab nav is the single, unchanging navigation pattern across all supported device sizes — there is no tablet-specific layout in scope for this project.
