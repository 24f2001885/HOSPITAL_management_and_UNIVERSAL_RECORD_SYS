# P0 shared contract

Everyone builds against this file. Only Abhishek changes it (on p0/base).
Items marked (added) are not in the v2 TDR.

## Rules
- Base path `/api/v1`. JSON keys are snake_case. Lists: `?cursor&limit` -> `{items, next_cursor}`.
- Errors: `{"error":{"code","message","request_id"}}`. No stack traces or SQL.
- Creating POSTs require `Idempotency-Key`.
- Codes: VALIDATION_FAILED 422, UNAUTHENTICATED 401, ACCESS_DENIED 403, FEATURE_DISABLED 403,
  NOT_FOUND 404, RATE_LIMITED 429, FEATURE_APPROVAL_REQUIRED 409 (added),
  FEATURE_DEPENDENCY_MISSING 409 (added).
- JWT: RS256, 15 min, iss=uhms-identity, aud=uhms-api, claims sub, sub_type, tid, roles, sid, exp, jti.
- Refresh: rotated on use; reuse revokes the family. Staff 7 days, patient 30 days.
- Web refresh token is an HttpOnly, Secure, SameSite=Strict cookie plus CSRF header X-CSRF-Token.
- OTP: 6 digits, 5 min, 5 attempts, 3 sends per 15 min. Never reveal whether an account exists.
- No patient web portal (`web-public` removed). `otp_challenges.subject_type` is `patient|staff|nominee`
  and `purpose` is `login|password_reset|consent|nominee|referral_pdf_passcode` (no `public_viewer`/`public_result`).
  Non-app printed slips (`GET /patients/{id}/slip-pdf`) arrive in P3; encrypted PDF referral dispatches
  (`POST /referrals/{id}/dispatches`) arrive in P5.

## Who serves what
Gateway service name `gateway`, port 80. API `api:3000`, identity `identity:8443`, AI `ai:8000`.
Every service answers `GET /health` -> `{"status":"ok"}`.
Gateway paths `/health/api`, `/health/identity`, `/health/ai` proxy to them (added).

### identity (Harshlata)
- POST /auth/otp-challenges, POST /auth/otp-challenges/{id}/verifications  (patient)
- POST /auth/tokens, DELETE /auth/sessions/current
- GET /me/consents, POST /me/consents/{id}/approvals, DELETE /me/consents/{id}, POST /consents
- GET /.well-known/jwks.json (added; not under /api/v1)

### api (Tripti)
- POST /auth/staff-sessions {email,password,device_id} -> {access_token,expires_in} | {otp_challenge_id}
- POST /auth/staff-sessions/{otp_challenge_id}/verifications {code,device_id} -> tokens (added)
- POST /auth/platform-sessions {email,password} -> tokens (added)
- POST /auth/password-resets {email} -> 202; PUT /auth/password-resets/{token} {new_password} -> 204
- GET,POST /platform/tenants; GET (added), PATCH /platform/tenants/{id}
  item {tenant_id,name,tenant_type,deployment_model,plan,status,region,is_synthetic}
  POST also takes contact_email and creates the first hospital_admin (added)
  GET by id adds features[{feature_key,enabled,min_plan,depends_on,requires_regulatory_approval}]
- PUT /platform/tenants/{id}/features/{feature_key} {enabled}
- GET,POST /platform/regulatory-approvals {feature_key,reference_no,valid_from,valid_to} (added)
- GET /features -> {items:[feature_key]}
- GET,POST /facilities {id,name,hfr_id,address,region}
- GET,POST /departments {id,facility_id,name}; /wards {id,facility_id,department_id,name}
- GET,POST,PATCH /report-templates {id,kind,name,test_code,schema,body_template,is_active}
- GET,POST /staff-accounts, GET,PATCH /staff-accounts/{id}
  {staff_account_id,full_name,email,role_ids,facility_id,is_intern,hpr_id,is_active}
- GET /roles {id,name,permissions:[{resource,action,scope}]} (added)
- GET /audit-log?patient_id&actor_id&from&to
  item {id,actor_type,actor_id,patient_id,action,resource_type,resource_id,is_break_glass,reason,created_at}

## Internal (never exposed by the gateway)
mTLS per TDR 6.5. In local/test with MTLS_* unset, plain HTTP on the Docker network is allowed;
both services must refuse to start without mTLS when APP_ENV=production.
- POST /internal/access-decisions            resolve_access()
- POST /internal/tokens                      {subject_type,subject_id,tenant_id,roles,device_id} (added)
- POST /internal/otp-challenges              {subject_type,subject_id,purpose,destination} (added)
- POST /internal/otp-challenges/{id}/verify  {code} -> {subject_id,purpose} (added)
- POST /internal/subjects/{type}/{id}/revoke-sessions (added)
- PUT  /internal/tenants/{tenant_id}         {name,status} (added)
- POST /internal/patients                    {abha_number?,full_name,date_of_birth,gender,phone}
                                             -> {patient_id,abha_status} (added)

## Seeds
Roles: hospital_admin, doctor, intern, nurse, receptionist, bed_manager, lab_staff, pharmacist,
billing, emergency_staff, anaesthetist.
Features by plan: t1 registration queue consultation prescription billing;
t2 lab pharmacy beds nursing referrals; t3 icu ot radiology emergency inventory equipment rostering.
Flags: scribe, qr_scan, advanced_analytics, rx_safety_check*, ai_hints*  (* needs approval).
Dependencies (added): icu->beds, ot->beds, nursing->beds.

## resolve_access()
Request {patient_id, requester{subject_type,subject_id,tenant_id,roles}, resource_types[],
purpose, emergency_access_id?, sensitive_unlock_id?}
Response {granted, effective_scope, grant_id, grant_version,
allowed{resource_types,item_ids,source_tenant_ids}, denial_code, audit_entry_id, decision_token}
- granted=true if at least one requested type is allowed; `allowed` lists only those.
- decision_token: signed, 30 s, audience = source deployment.
- Test cases: services/identity-consent-go/testdata/resolve_access.conformance.json
- Open question (not tested): may a patient read their own sensitive records without an unlock?
  PDR section 11 says yes; TDR 3.2 step 7 does not say. Ask before implementing.
