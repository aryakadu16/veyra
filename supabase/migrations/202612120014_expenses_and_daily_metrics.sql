-- 202612120014_expenses_and_daily_metrics.sql
-- Stage 5: Operating Expenses, Categories & Idempotent Daily Metrics Rollup Table

CREATE TABLE public.expense_categories (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  name text NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 80),
  is_system boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  created_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  updated_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  deleted_at timestamptz NULL,
  deleted_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  UNIQUE (business_id, id)
);
CREATE UNIQUE INDEX expense_categories_biz_name_idx ON public.expense_categories (business_id, lower(name)) WHERE deleted_at IS NULL;

CREATE TABLE public.expenses (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  category_id uuid NOT NULL,
  expense_date date NOT NULL,
  amount numeric(14,2) NOT NULL CHECK (amount > 0),
  vendor text NULL,
  payment_method text NULL,
  description text NULL,
  receipt_path text NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  created_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  updated_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  deleted_at timestamptz NULL,
  deleted_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  UNIQUE (business_id, id),
  FOREIGN KEY (business_id, category_id) REFERENCES public.expense_categories(business_id, id) ON DELETE RESTRICT
);

-- Daily financial & operational rollup (restricted by finance.view; recomputed idempotently per local_date)
CREATE TABLE public.daily_metrics (
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  local_date date NOT NULL,
  orders_fulfilled int NOT NULL DEFAULT 0,
  units_sold int NOT NULL DEFAULT 0,
  gross_sales numeric(14,2) NOT NULL DEFAULT 0,
  discounts numeric(14,2) NOT NULL DEFAULT 0,
  refunds_revenue numeric(14,2) NOT NULL DEFAULT 0,
  net_revenue numeric(14,2) NOT NULL DEFAULT 0,
  tax_collected numeric(14,2) NOT NULL DEFAULT 0,
  cogs numeric(14,2) NOT NULL DEFAULT 0,
  gross_profit numeric(14,2) NOT NULL DEFAULT 0,
  expenses_total numeric(14,2) NOT NULL DEFAULT 0,
  net_profit numeric(14,2) NOT NULL DEFAULT 0,
  payments_collected numeric(14,2) NOT NULL DEFAULT 0,
  refunds_paid numeric(14,2) NOT NULL DEFAULT 0,
  supplier_payments numeric(14,2) NOT NULL DEFAULT 0,
  purchases_received_value numeric(14,2) NOT NULL DEFAULT 0,
  computed_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  PRIMARY KEY (business_id, local_date)
);

DO $$
DECLARE
  t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['expense_categories','expenses','daily_metrics']
  LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON TABLE public.%I FROM PUBLIC, anon, authenticated', t);
  END LOOP;
END $$;

GRANT SELECT, INSERT (business_id, name, is_system, created_by, updated_by), UPDATE (name, updated_by, deleted_at, deleted_by)
  ON TABLE public.expense_categories TO authenticated;

GRANT SELECT, INSERT (business_id, category_id, expense_date, amount, vendor, payment_method, description, receipt_path, created_by, updated_by),
       UPDATE (category_id, expense_date, amount, vendor, payment_method, description, receipt_path, updated_by, deleted_at, deleted_by)
  ON TABLE public.expenses TO authenticated;

GRANT SELECT ON TABLE public.daily_metrics TO authenticated;

CREATE POLICY p_expcat_sel ON public.expense_categories FOR SELECT TO authenticated USING ((SELECT private.has_permission(business_id, 'expenses.view')));
CREATE POLICY p_expcat_ins ON public.expense_categories FOR INSERT TO authenticated WITH CHECK ((SELECT private.has_permission(business_id, 'expenses.manage')));
CREATE POLICY p_expcat_upd ON public.expense_categories FOR UPDATE TO authenticated USING ((SELECT private.has_permission(business_id, 'expenses.manage'))) WITH CHECK ((SELECT private.has_permission(business_id, 'expenses.manage')));

CREATE POLICY p_exp_sel ON public.expenses FOR SELECT TO authenticated USING ((SELECT private.has_permission(business_id, 'expenses.view')));
CREATE POLICY p_exp_ins ON public.expenses FOR INSERT TO authenticated WITH CHECK ((SELECT private.has_permission(business_id, 'expenses.manage')));
CREATE POLICY p_exp_upd ON public.expenses FOR UPDATE TO authenticated USING ((SELECT private.has_permission(business_id, 'expenses.manage'))) WITH CHECK ((SELECT private.has_permission(business_id, 'expenses.manage')));

CREATE POLICY p_dm_sel ON public.daily_metrics FOR SELECT TO authenticated USING ((SELECT private.has_permission(business_id, 'finance.view')));

CREATE TRIGGER trg_expcat_updated_at BEFORE UPDATE ON public.expense_categories FOR EACH ROW EXECUTE FUNCTION private.set_updated_at();
CREATE TRIGGER trg_exp_updated_at BEFORE UPDATE ON public.expenses FOR EACH ROW EXECUTE FUNCTION private.set_updated_at();
CREATE TRIGGER trg_exp_tenant_imm BEFORE UPDATE ON public.expenses FOR EACH ROW EXECUTE FUNCTION private.enforce_business_id_immutable();
CREATE TRIGGER trg_exp_lock_currency BEFORE INSERT ON public.expenses FOR EACH ROW EXECUTE FUNCTION private.prepare_and_lock_business_currency();
