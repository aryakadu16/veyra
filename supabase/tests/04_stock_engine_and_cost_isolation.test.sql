-- 04_stock_engine_and_cost_isolation.test.sql
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT extensions.plan(5);

SELECT extensions.is(
  (SELECT count(*)::int FROM information_schema.columns
   WHERE table_schema = 'public' AND table_name IN ('stock_levels', 'stock_movements')
     AND column_name ILIKE '%cost%'),
  0,
  'stock_levels and stock_movements contain zero cost columns'
);

SELECT extensions.is(
  (SELECT count(*)::int FROM information_schema.role_table_grants
   WHERE grantee = 'authenticated' AND table_schema = 'public'
     AND table_name IN ('stock_levels', 'stock_movements')
     AND privilege_type IN ('INSERT', 'UPDATE', 'DELETE')),
  0,
  'Clients have zero direct write grants on stock_levels or stock_movements'
);

SELECT extensions.is(
  (SELECT count(*)::int FROM information_schema.role_routine_grants
   WHERE grantee = 'authenticated' AND routine_schema = 'private' AND routine_name = 'apply_stock_change'),
  0,
  'Clients cannot call private.apply_stock_change directly'
);

SELECT extensions.ok(
  EXISTS (SELECT 1 FROM pg_catalog.pg_trigger WHERE tgname = 'trg_stock_movements_immutable'),
  'stock_movements ledger has immutability trigger'
);

SELECT extensions.ok(
  EXISTS (SELECT 1 FROM pg_catalog.pg_trigger WHERE tgname = 'trg_stock_movements_lock_currency'),
  'stock_movements attaches parent-first currency lock trigger'
);

SELECT * FROM extensions.finish();
ROLLBACK;
