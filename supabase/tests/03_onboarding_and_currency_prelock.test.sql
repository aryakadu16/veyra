-- 03_onboarding_and_currency_prelock.test.sql
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT extensions.plan(4);

SELECT extensions.is(
  (SELECT value_int FROM public.platform_limits WHERE key = 'max_businesses_per_user'),
  5,
  'Default max_businesses_per_user is 5'
);

SELECT extensions.is(
  (SELECT value_int FROM public.platform_limits WHERE key = 'max_members_per_business'),
  25,
  'Default max_members_per_business is 25'
);

SELECT extensions.ok(
  EXISTS (SELECT 1 FROM pg_catalog.pg_trigger WHERE tgname = 'trg_businesses_currency_lock'),
  'businesses has currency lock enforcement trigger'
);

SELECT extensions.ok(
  EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p
    JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'private' AND p.proname = 'prepare_and_lock_business_currency'
  ),
  'Parent-first BEFORE trigger function private.prepare_and_lock_business_currency exists'
);

SELECT * FROM extensions.finish();
ROLLBACK;
