-- 202612120013_statutory_india_gst.sql
-- Stage 4B: Statutory India GST Invoicing, Non-Reusable FY Sequences, Credit Notes & GSTR Summaries
-- Note: Statutory invoice layouts, HSN thresholds & IRN rules require CA/tax-professional review before production launch.

CREATE TABLE public.tax_invoice_sequences (
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  financial_year text NOT NULL CHECK (financial_year ~ '^[0-9]{2}-[0-9]{2}$'),
  series_code text NOT NULL CHECK (series_code IN ('INV', 'CN')),
  next_value bigint NOT NULL DEFAULT 1 CHECK (next_value >= 1),
  PRIMARY KEY (business_id, financial_year, series_code)
);

CREATE TABLE public.tax_invoices (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  order_id uuid NOT NULL,
  financial_year text NOT NULL CHECK (financial_year ~ '^[0-9]{2}-[0-9]{2}$'),
  invoice_number text NOT NULL,
  time_of_supply_at timestamptz NOT NULL,
  invoice_date date NOT NULL,
  supplier_gstin text NULL,
  supplier_state_code char(2) NULL,
  recipient_name text NOT NULL,
  recipient_gstin text NULL,
  place_of_supply_state_code char(2) NULL,
  supply_type text NOT NULL CHECK (supply_type IN ('none', 'intra_state', 'inter_state')),
  currency char(3) NOT NULL,
  taxable_total numeric(14,2) NOT NULL CHECK (taxable_total >= 0),
  cgst_total numeric(14,2) NOT NULL DEFAULT 0 CHECK (cgst_total >= 0),
  sgst_total numeric(14,2) NOT NULL DEFAULT 0 CHECK (sgst_total >= 0),
  igst_total numeric(14,2) NOT NULL DEFAULT 0 CHECK (igst_total >= 0),
  cess_total numeric(14,2) NOT NULL DEFAULT 0 CHECK (cess_total >= 0),
  invoice_total numeric(14,2) NOT NULL CHECK (invoice_total >= 0),
  status text NOT NULL DEFAULT 'issued' CHECK (status IN ('issued', 'cancelled')),
  created_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  UNIQUE (business_id, id),
  UNIQUE (business_id, financial_year, invoice_number),
  FOREIGN KEY (business_id, order_id) REFERENCES public.orders(business_id, id) ON DELETE RESTRICT
);

CREATE TABLE public.tax_invoice_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  tax_invoice_id uuid NOT NULL,
  order_item_id uuid NOT NULL,
  hsn_sac_code text NULL,
  description text NOT NULL,
  quantity int NOT NULL CHECK (quantity > 0),
  taxable_value numeric(14,2) NOT NULL CHECK (taxable_value >= 0),
  cgst_rate numeric(6,3) NOT NULL DEFAULT 0,
  cgst_amount numeric(14,2) NOT NULL DEFAULT 0,
  sgst_rate numeric(6,3) NOT NULL DEFAULT 0,
  sgst_amount numeric(14,2) NOT NULL DEFAULT 0,
  igst_rate numeric(6,3) NOT NULL DEFAULT 0,
  igst_amount numeric(14,2) NOT NULL DEFAULT 0,
  cess_amount numeric(14,2) NOT NULL DEFAULT 0,
  line_total numeric(14,2) NOT NULL CHECK (line_total >= 0),
  UNIQUE (business_id, id),
  FOREIGN KEY (business_id, tax_invoice_id) REFERENCES public.tax_invoices(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, order_item_id) REFERENCES public.order_items(business_id, id) ON DELETE RESTRICT
);

CREATE TABLE public.credit_notes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  tax_invoice_id uuid NOT NULL,
  order_return_id uuid NULL,
  financial_year text NOT NULL CHECK (financial_year ~ '^[0-9]{2}-[0-9]{2}$'),
  credit_note_number text NOT NULL,
  credit_note_date date NOT NULL,
  reason text NOT NULL,
  taxable_reversed numeric(14,2) NOT NULL CHECK (taxable_reversed >= 0),
  cgst_reversed numeric(14,2) NOT NULL DEFAULT 0,
  sgst_reversed numeric(14,2) NOT NULL DEFAULT 0,
  igst_reversed numeric(14,2) NOT NULL DEFAULT 0,
  cess_reversed numeric(14,2) NOT NULL DEFAULT 0,
  credit_note_total numeric(14,2) NOT NULL CHECK (credit_note_total >= 0),
  created_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  UNIQUE (business_id, id),
  UNIQUE (business_id, financial_year, credit_note_number),
  FOREIGN KEY (business_id, tax_invoice_id) REFERENCES public.tax_invoices(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, order_return_id) REFERENCES public.order_returns(business_id, id) ON DELETE RESTRICT
);

CREATE TABLE public.credit_note_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  credit_note_id uuid NOT NULL,
  tax_invoice_item_id uuid NOT NULL,
  quantity int NOT NULL CHECK (quantity > 0),
  taxable_reversed numeric(14,2) NOT NULL CHECK (taxable_reversed >= 0),
  cgst_reversed numeric(14,2) NOT NULL DEFAULT 0,
  sgst_reversed numeric(14,2) NOT NULL DEFAULT 0,
  igst_reversed numeric(14,2) NOT NULL DEFAULT 0,
  cess_reversed numeric(14,2) NOT NULL DEFAULT 0,
  line_total numeric(14,2) NOT NULL CHECK (line_total >= 0),
  UNIQUE (business_id, id),
  FOREIGN KEY (business_id, credit_note_id) REFERENCES public.credit_notes(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, tax_invoice_item_id) REFERENCES public.tax_invoice_items(business_id, id) ON DELETE RESTRICT
);

DO $$
DECLARE
  t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['tax_invoice_sequences','tax_invoices','tax_invoice_items','credit_notes','credit_note_items']
  LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON TABLE public.%I FROM PUBLIC, anon, authenticated', t);
  END LOOP;
END $$;

GRANT SELECT ON TABLE public.tax_invoices, public.tax_invoice_items, public.credit_notes, public.credit_note_items TO authenticated;

CREATE POLICY p_tinv_sel ON public.tax_invoices FOR SELECT TO authenticated USING ((SELECT private.has_permission(business_id, 'gst.reports_view')));
CREATE POLICY p_tinvi_sel ON public.tax_invoice_items FOR SELECT TO authenticated USING ((SELECT private.has_permission(business_id, 'gst.reports_view')));
CREATE POLICY p_cn_sel ON public.credit_notes FOR SELECT TO authenticated USING ((SELECT private.has_permission(business_id, 'gst.reports_view')));
CREATE POLICY p_cni_sel ON public.credit_note_items FOR SELECT TO authenticated USING ((SELECT private.has_permission(business_id, 'gst.reports_view')));

-- Statutory invoices and credit notes are immutable once issued (cancelled numbers are never decremented or reused)
CREATE TRIGGER trg_tax_invoices_immutable BEFORE UPDATE OR DELETE ON public.tax_invoices FOR EACH ROW EXECUTE FUNCTION private.block_ledger_mutation();
CREATE TRIGGER trg_credit_notes_immutable BEFORE UPDATE OR DELETE ON public.credit_notes FOR EACH ROW EXECUTE FUNCTION private.block_ledger_mutation();
