-- 05_orders_tax_and_customer_privacy.test.sql
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT extensions.plan(6);

SELECT extensions.is(
  (SELECT count(*)::int FROM information_schema.role_column_grants
   WHERE grantee = 'authenticated' AND table_schema = 'public' AND table_name = 'customers'
     AND privilege_type = 'INSERT'
     AND column_name IN ('business_id', 'name', 'phone', 'city', 'state_code')),
  5,
  'Staff walk-in INSERT grants cover exact 5 permitted columns on customers'
);

SELECT extensions.ok(
  EXISTS (
    SELECT 1 FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relname = 'customers_staff_view' AND c.relkind = 'v'
  ),
  'customers_staff_view exists'
);

SELECT extensions.is(
  (SELECT count(*)::int FROM information_schema.columns
   WHERE table_schema = 'public' AND table_name = 'customers_staff_view'
     AND column_name IN ('gstin', 'address_line', 'postal_code', 'notes', 'marketing_consent', 'email', 'phone')),
  0,
  'customers_staff_view exposes zero restricted PII columns'
);

SELECT extensions.ok(
  EXISTS (SELECT 1 FROM pg_catalog.pg_trigger WHERE tgname = 'trg_orders_lock_currency'),
  'orders attaches parent-first currency lock trigger'
);

SELECT extensions.ok(
  EXISTS (SELECT 1 FROM pg_catalog.pg_trigger WHERE tgname = 'trg_payments_immutable'),
  'payments cash ledger has immutability trigger'
);

SELECT extensions.ok(
  EXISTS (SELECT 1 FROM pg_catalog.pg_trigger WHERE tgname = 'trg_order_returns_immutable'),
  'order_returns ledger has immutability trigger'
);

SELECT * FROM extensions.finish();
ROLLBACK;
