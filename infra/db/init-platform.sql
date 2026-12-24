-- LOCAL AND TEST ONLY. Production roles and passwords come from Terraform.
CREATE ROLE uhms_app      NOLOGIN NOBYPASSRLS;
CREATE ROLE uhms_exchange NOLOGIN NOBYPASSRLS;
CREATE ROLE uhms_patient  NOLOGIN NOBYPASSRLS;
CREATE ROLE uhms_auth     NOLOGIN NOBYPASSRLS;
CREATE ROLE uhms_platform NOLOGIN NOBYPASSRLS;
CREATE ROLE uhms_app_login      LOGIN PASSWORD 'test' IN ROLE uhms_app;
CREATE ROLE uhms_exchange_login LOGIN PASSWORD 'test' IN ROLE uhms_exchange;
CREATE ROLE uhms_patient_login  LOGIN PASSWORD 'test' IN ROLE uhms_patient;
CREATE ROLE uhms_auth_login     LOGIN PASSWORD 'test' IN ROLE uhms_auth;
CREATE ROLE uhms_platform_login LOGIN PASSWORD 'test' IN ROLE uhms_platform;
