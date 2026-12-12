-- 07_metrics_currency_reset_and_trash.test.sql
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT extensions.plan(6);

SELECT extensions.ok(
  EXISTS (SELECT 1 FROM pg_catalog.pg_trigger WHERE tgname = 'trg_exp_lock_currency'),
  'expenses attaches parent-first currency lock trigger'
);

SELECT extensions.is(
  (SELECT count(*)::int FROM information_schema.role_routine_grants
   WHERE grantee = 'authenticated' AND routine_schema = 'private' AND routine_name = 'recompute_daily_metrics'),
  0,
  'Clients cannot invoke private.recompute_daily_metrics directly'
);

SELECT extensions.is(
  (SELECT count(*)::int FROM information_schema.role_routine_grants
   WHERE grantee = 'authenticated' AND routine_schema = 'public' AND routine_name = 'reset_unposted_workspace_currency'),
  1,
  'Stage 5 reset_unposted_workspace_currency RPC is exposed to authenticated (guarded by settings.manage and runtime_environment)'
);

SELECT extensions.is(
  (SELECT count(*)::int FROM information_schema.role_routine_grants
   WHERE grantee = 'authenticated' AND routine_schema = 'public' AND routine_name = 'global_search'),
  1,
  'global_search RPC is exposed to authenticated'
);

SELECT extensions.ok(
  EXISTS (
    SELECT 1 FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relname = 'trash_items' AND c.relkind = 'v'
  ),
  'trash_items view exists'
);

SELECT extensions.is(
  (SELECT count(*)::int FROM storage.buckets
   WHERE id IN ('business-logos','avatars','product-images','expense-receipts','imports','exports','backups') AND public = false),
  7,
  'All 7 Storage buckets are private (public = false)'
);

SELECT * FROM extensions.finish();
ROLLBACK;
