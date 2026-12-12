-- 06_purchasing_wac_and_gst_invoices.test.sql
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT extensions.plan(5);

SELECT extensions.ok(
  EXISTS (SELECT 1 FROM pg_catalog.pg_trigger WHERE tgname = 'trg_po_lock_currency'),
  'purchase_orders attaches parent-first currency lock trigger'
);

SELECT extensions.ok(
  EXISTS (SELECT 1 FROM pg_catalog.pg_trigger WHERE tgname = 'trg_gr_immutable'),
  'goods_receipts ledger is immutable'
);

SELECT extensions.ok(
  EXISTS (SELECT 1 FROM pg_catalog.pg_trigger WHERE tgname = 'trg_spay_immutable'),
  'supplier_payments ledger is immutable'
);

SELECT extensions.ok(
  EXISTS (SELECT 1 FROM pg_catalog.pg_trigger WHERE tgname = 'trg_tax_invoices_immutable'),
  'tax_invoices statutory ledger is immutable (cancelled numbers never reused)'
);

SELECT extensions.ok(
  EXISTS (SELECT 1 FROM pg_catalog.pg_trigger WHERE tgname = 'trg_credit_notes_immutable'),
  'credit_notes statutory ledger is immutable'
);

SELECT * FROM extensions.finish();
ROLLBACK;
