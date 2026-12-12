-- 02_rbac_and_escalation.test.sql
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT extensions.plan(6);

SELECT extensions.is(
  (SELECT count(*)::int FROM public.permissions),
  50,
  'Exactly 50 unique permissions seeded'
);

SELECT extensions.is(
  (SELECT count(*)::int FROM public.role_permissions WHERE role = 'owner'),
  50,
  'Owner role holds all 50 permissions'
);

SELECT extensions.is(
  (SELECT count(*)::int FROM public.role_permissions WHERE role = 'manager'
   AND permission_key IN ('settings.manage','members.manage_all','trash.purge','backup.manage','business.delete','business.transfer_ownership')),
  0,
  'Manager role is excluded from Owner-only escalation and destructive keys'
);

SELECT extensions.is(
  (SELECT count(*)::int FROM public.role_permissions WHERE role = 'staff'
   AND permission_key IN ('costs.view','costs.manage','finance.view','inventory.ledger_view','payments.view','customers.view_full','suppliers.view','purchases.view','expenses.view')),
  0,
  'Staff role has zero cost, profit, ledger, supplier, purchase, expense or full customer PII permissions'
);

SELECT extensions.ok(
  EXISTS (SELECT 1 FROM public.permissions WHERE key = 'business.delete')
  AND EXISTS (SELECT 1 FROM public.permissions WHERE key = 'business.transfer_ownership'),
  'business.delete and business.transfer_ownership are distinct seeded permissions'
);

SELECT extensions.is(
  (SELECT count(*)::int FROM pg_catalog.pg_proc p
   JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname IN ('public', 'private') AND p.prosecdef AND p.proconfig IS NULL),
  0,
  'All SECURITY DEFINER functions configure explicit search_path'
);

SELECT * FROM extensions.finish();
ROLLBACK;
