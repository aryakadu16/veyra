-- supabase/seed.sql (DEVELOPMENT & STAGING ONLY — NEVER RUN IN PRODUCTION)
-- Populates reference platform limits & sample tax profile definitions once a dev user completes onboarding.
SELECT private.verify_stage1_rls_coverage();
