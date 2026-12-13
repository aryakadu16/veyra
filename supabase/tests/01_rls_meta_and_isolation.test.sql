-- 01_rls_meta_and_isolation.test.sql
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT extensions.plan(8);

SELECT extensions.lives_ok(
  $$SELECT private.verify_stage1_rls_coverage()$$,
  'Every table in public has RLS enabled'
);

SELECT extensions.cmp_ok(
  (SELECT count(*)::int FROM pg_catalog.pg_class c
   JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
   WHERE n.nspname = 'public' AND c.relkind = 'r' AND c.relrowsecurity),
  '>=', 15,
  'At least 15 Stage 1 public tables have RLS enabled'
);

SELECT extensions.is(
  (SELECT count(*)::int FROM information_schema.role_table_grants
   WHERE grantee = 'anon' AND table_schema IN ('public', 'private')),
  0,
  'anon role has zero table grants in public or private'
);

SELECT extensions.is(
  (SELECT count(*)::int FROM information_schema.role_routine_grants
   WHERE grantee = 'anon' AND routine_schema IN ('public', 'private')),
  0,
  'anon role has zero routine grants in public or private'
);

SELECT extensions.is(
  (SELECT count(*)::int FROM information_schema.role_table_grants
   WHERE grantee = 'authenticated' AND table_schema = 'private'),
  0,
  'authenticated role has zero direct table grants in private schema'
);

SELECT extensions.is(
  (SELECT count(*)::int FROM information_schema.role_routine_grants
   WHERE grantee = 'authenticated' AND routine_schema = 'private' AND routine_name = 'require_permission'),
  0,
  'authenticated cannot execute internal-only private.require_permission'
);

SELECT extensions.is(
  (SELECT count(*)::int FROM information_schema.role_routine_grants
   WHERE grantee = 'authenticated' AND routine_schema = 'private' AND routine_name = 'get_runtime_env'),
  0,
  'authenticated cannot execute private.get_runtime_env'
);

SELECT extensions.is(
  (SELECT count(*)::int FROM pg_catalog.pg_trigger
   WHERE tgname = 'trg_audit_logs_immutable'),
  1,
  'audit_logs has immutability trigger preventing UPDATE/DELETE'
);

SELECT * FROM extensions.finish();
ROLLBACK;
