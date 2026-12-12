-- 202612120010_sales_and_customers.sql
-- Stage 3: Customers, Staff Projection View, Orders, Commercial Tax Estimate Snapshots,
--          Restricted Order Item Costs, Append-Only Payments & Partial Returns

CREATE TABLE public.customers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  name text NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 120),
  email extensions.citext NULL,
  phone text NULL,
  address_line text NULL,
  city text NULL,
  region text NULL,
  postal_code text NULL,
  country_code char(2) NULL CHECK (country_code IS NULL OR country_code ~ '^[A-Z]{2}$'),
  state_code char(2) NULL CHECK (state_code IS NULL OR state_code ~ '^[0-9]{2}$'),
  gstin text NULL CHECK (gstin IS NULL OR gstin ~ '^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z]{1}[1-9A-Z]{1}Z[0-9A-Z]{1}$'),
  notes text NULL,
  marketing_consent boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  created_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  updated_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  deleted_at timestamptz NULL,
  deleted_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  UNIQUE (business_id, id)
);
CREATE UNIQUE INDEX customers_biz_email_unique_idx ON public.customers (business_id, email) WHERE email IS NOT NULL AND deleted_at IS NULL;

CREATE TABLE public.orders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  order_number text NOT NULL,
  customer_id uuid NULL,
  customer_name text NOT NULL CHECK (length(trim(customer_name)) BETWEEN 1 AND 120),
  customer_email extensions.citext NULL,
  place_of_supply_state_code char(2) NULL CHECK (place_of_supply_state_code IS NULL OR place_of_supply_state_code ~ '^[0-9]{2}$'),
  channel text NOT NULL DEFAULT 'in_store' CHECK (channel IN ('in_store', 'online', 'phone', 'other')),
  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'confirmed', 'fulfilled', 'cancelled')),
  payment_status text NOT NULL DEFAULT 'unpaid' CHECK (payment_status IN ('unpaid', 'partial', 'paid', 'partially_refunded', 'refunded')),
  return_status text NOT NULL DEFAULT 'none' CHECK (return_status IN ('none', 'partial', 'full')),
  placed_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  fulfilled_at timestamptz NULL,
  cancelled_at timestamptz NULL,
  cancel_reason text NULL,
  currency char(3) NOT NULL CHECK (currency IN ('INR', 'USD', 'GBP', 'EUR', 'CAD', 'AUD')),
  subtotal numeric(14,2) NOT NULL DEFAULT 0 CHECK (subtotal >= 0),
  discount_total numeric(14,2) NOT NULL DEFAULT 0 CHECK (discount_total >= 0),
  shipping_total numeric(14,2) NOT NULL DEFAULT 0 CHECK (shipping_total >= 0),
  estimated_tax_total numeric(14,2) NOT NULL DEFAULT 0 CHECK (estimated_tax_total >= 0),
  grand_total numeric(14,2) NOT NULL DEFAULT 0 CHECK (grand_total >= 0),
  amount_paid numeric(14,2) NOT NULL DEFAULT 0 CHECK (amount_paid >= 0),
  amount_refunded numeric(14,2) NOT NULL DEFAULT 0 CHECK (amount_refunded >= 0),
  notes text NULL,
  row_version int NOT NULL DEFAULT 1,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  created_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  updated_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  deleted_at timestamptz NULL,
  deleted_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  UNIQUE (business_id, id),
  UNIQUE (business_id, order_number),
  FOREIGN KEY (business_id, customer_id) REFERENCES public.customers(business_id, id) ON DELETE RESTRICT,
  CHECK (amount_refunded <= amount_paid AND amount_paid - amount_refunded <= grand_total)
);

-- Commercial tax estimate snapshotted per line at order confirmation
CREATE TABLE public.order_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  order_id uuid NOT NULL,
  variant_id uuid NOT NULL,
  warehouse_id uuid NOT NULL,
  tax_profile_id uuid NULL,
  hsn_sac_code text NULL,
  product_name text NOT NULL,
  sku text NOT NULL,
  size text NULL,
  colour text NULL,
  quantity int NOT NULL CHECK (quantity > 0),
  unit_price numeric(14,2) NOT NULL CHECK (unit_price >= 0),
  discount_amount numeric(14,2) NOT NULL DEFAULT 0 CHECK (discount_amount >= 0),
  taxable_amount numeric(14,2) NOT NULL DEFAULT 0 CHECK (taxable_amount >= 0),
  estimated_supply_type text NOT NULL DEFAULT 'none' CHECK (estimated_supply_type IN ('none', 'intra_state', 'inter_state')),
  estimated_cgst numeric(14,2) NOT NULL DEFAULT 0 CHECK (estimated_cgst >= 0),
  estimated_sgst numeric(14,2) NOT NULL DEFAULT 0 CHECK (estimated_sgst >= 0),
  estimated_igst numeric(14,2) NOT NULL DEFAULT 0 CHECK (estimated_igst >= 0),
  estimated_cess numeric(14,2) NOT NULL DEFAULT 0 CHECK (estimated_cess >= 0),
  estimated_tax_total numeric(14,2) NOT NULL DEFAULT 0 CHECK (estimated_tax_total >= 0),
  line_total numeric(14,2) NOT NULL DEFAULT 0 CHECK (line_total >= 0),
  fulfilled_qty int NOT NULL DEFAULT 0 CHECK (fulfilled_qty >= 0 AND fulfilled_qty <= quantity),
  returned_qty int NOT NULL DEFAULT 0 CHECK (returned_qty >= 0 AND returned_qty <= fulfilled_qty),
  UNIQUE (business_id, id),
  FOREIGN KEY (business_id, order_id) REFERENCES public.orders(business_id, id) ON DELETE CASCADE,
  FOREIGN KEY (business_id, variant_id) REFERENCES public.product_variants(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, warehouse_id) REFERENCES public.warehouses(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, tax_profile_id) REFERENCES public.tax_profiles(business_id, id) ON DELETE RESTRICT,
  CHECK (discount_amount <= quantity * unit_price)
);

-- COGS snapshot table isolated from Staff (gated by costs.view)
CREATE TABLE public.order_item_costs (
  order_item_id uuid PRIMARY KEY,
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  unit_cost numeric(14,4) NOT NULL CHECK (unit_cost >= 0),
  FOREIGN KEY (business_id, order_item_id) REFERENCES public.order_items(business_id, id) ON DELETE CASCADE
);

-- Append-only cash ledger
CREATE TABLE public.payments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  order_id uuid NOT NULL,
  kind text NOT NULL CHECK (kind IN ('payment', 'refund')),
  method text NOT NULL CHECK (method IN ('cash', 'card', 'bank_transfer', 'upi_wallet', 'other')),
  amount numeric(14,2) NOT NULL CHECK (amount > 0),
  paid_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  reference text NULL,
  note text NULL,
  client_request_id uuid NOT NULL,
  created_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  UNIQUE (business_id, id),
  UNIQUE (business_id, client_request_id),
  FOREIGN KEY (business_id, order_id) REFERENCES public.orders(business_id, id) ON DELETE RESTRICT
);

CREATE TABLE public.order_returns (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  order_id uuid NOT NULL,
  return_number text NOT NULL,
  reason text NULL,
  returned_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  revenue_reversed numeric(14,2) NOT NULL DEFAULT 0 CHECK (revenue_reversed >= 0),
  tax_reversed numeric(14,2) NOT NULL DEFAULT 0 CHECK (tax_reversed >= 0),
  created_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  UNIQUE (business_id, id),
  UNIQUE (business_id, return_number),
  FOREIGN KEY (business_id, order_id) REFERENCES public.orders(business_id, id) ON DELETE RESTRICT
);

CREATE TABLE public.order_return_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  return_id uuid NOT NULL,
  order_item_id uuid NOT NULL,
  quantity int NOT NULL CHECK (quantity > 0),
  restock boolean NOT NULL DEFAULT true,
  restock_warehouse_id uuid NULL,
  UNIQUE (business_id, id),
  FOREIGN KEY (business_id, return_id) REFERENCES public.order_returns(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, order_item_id) REFERENCES public.order_items(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, restock_warehouse_id) REFERENCES public.warehouses(business_id, id) ON DELETE RESTRICT,
  CHECK (NOT restock OR restock_warehouse_id IS NOT NULL)
);

-- Enable RLS & revoke broad defaults on all 7 Stage 3 tables
DO $$
DECLARE
  t text;
BEGIN
  FOREACH t IN ARRAY ARRAY[
    'customers','orders','order_items','order_item_costs','payments','order_returns','order_return_items'
  ]
  LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON TABLE public.%I FROM PUBLIC, anon, authenticated', t);
  END LOOP;
END $$;

-- Explicit Table & Column Grants (Phase 2.6/2.7 Precedence)
-- Staff gets INSERT ONLY on (business_id, name, phone, city, state_code); zero direct SELECT/UPDATE on customers
GRANT SELECT,
      INSERT (business_id, name, phone, city, state_code, email, address_line, region, postal_code, country_code, gstin, notes, marketing_consent, created_by, updated_by),
      UPDATE (name, email, phone, address_line, city, region, postal_code, country_code, state_code, gstin, notes, marketing_consent, updated_by, deleted_at, deleted_by)
  ON TABLE public.customers TO authenticated;

GRANT SELECT ON TABLE public.orders, public.order_items, public.order_item_costs, public.payments, public.order_returns, public.order_return_items TO authenticated;

-- Staff Operational Customer Projection View (owner-executed, security_barrier = true, masked PII)
CREATE OR REPLACE VIEW public.customers_staff_view
WITH (security_invoker = false, security_barrier = true)
AS
SELECT
  c.id,
  c.business_id,
  c.name,
  c.city,
  c.state_code,
  (c.email IS NOT NULL) AS has_email,
  CASE WHEN c.phone IS NULL OR length(trim(c.phone)) < 4 THEN NULL ELSE '••••••' || right(trim(c.phone), 4) END AS masked_phone
FROM public.customers c
WHERE c.deleted_at IS NULL
  AND (SELECT private.has_permission(c.business_id, 'customers.view_operational'));

REVOKE ALL ON TABLE public.customers_staff_view FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.customers_staff_view TO authenticated;

-- RLS Policies
CREATE POLICY p_cust_sel_full ON public.customers FOR SELECT TO authenticated
  USING ((SELECT private.has_permission(business_id, 'customers.view_full')));

CREATE POLICY p_cust_ins_walkin_or_manage ON public.customers FOR INSERT TO authenticated
  WITH CHECK (
    (SELECT private.has_permission(business_id, 'customers.create_walkin'))
    OR (SELECT private.has_permission(business_id, 'customers.manage'))
  );

CREATE POLICY p_cust_upd ON public.customers FOR UPDATE TO authenticated
  USING ((SELECT private.has_permission(business_id, 'customers.manage')))
  WITH CHECK ((SELECT private.has_permission(business_id, 'customers.manage')));

CREATE POLICY p_orders_sel ON public.orders FOR SELECT TO authenticated USING ((SELECT private.has_permission(business_id, 'orders.view')));
CREATE POLICY p_oitems_sel ON public.order_items FOR SELECT TO authenticated USING ((SELECT private.has_permission(business_id, 'orders.view')));
CREATE POLICY p_oicost_sel ON public.order_item_costs FOR SELECT TO authenticated USING ((SELECT private.has_permission(business_id, 'costs.view')));
CREATE POLICY p_payments_sel ON public.payments FOR SELECT TO authenticated USING ((SELECT private.has_permission(business_id, 'payments.view')));
CREATE POLICY p_returns_sel ON public.order_returns FOR SELECT TO authenticated USING ((SELECT private.has_permission(business_id, 'orders.view')));
CREATE POLICY p_ritems_sel ON public.order_return_items FOR SELECT TO authenticated USING ((SELECT private.has_permission(business_id, 'orders.view')));

-- Triggers: Immutability, Parent-First Currency Lock & Updated_at
CREATE TRIGGER trg_customers_updated_at BEFORE UPDATE ON public.customers FOR EACH ROW EXECUTE FUNCTION private.set_updated_at();
CREATE TRIGGER trg_customers_tenant_imm BEFORE UPDATE ON public.customers FOR EACH ROW EXECUTE FUNCTION private.enforce_business_id_immutable();

CREATE TRIGGER trg_orders_updated_at BEFORE UPDATE ON public.orders FOR EACH ROW EXECUTE FUNCTION private.set_updated_at();
CREATE TRIGGER trg_orders_tenant_imm BEFORE UPDATE ON public.orders FOR EACH ROW EXECUTE FUNCTION private.enforce_business_id_immutable();
CREATE TRIGGER trg_orders_lock_currency BEFORE INSERT OR UPDATE ON public.orders FOR EACH ROW
  WHEN (NEW.status IN ('confirmed', 'fulfilled'))
  EXECUTE FUNCTION private.prepare_and_lock_business_currency();

CREATE TRIGGER trg_payments_immutable BEFORE UPDATE OR DELETE ON public.payments FOR EACH ROW EXECUTE FUNCTION private.block_ledger_mutation();
CREATE TRIGGER trg_payments_lock_currency BEFORE INSERT ON public.payments FOR EACH ROW EXECUTE FUNCTION private.prepare_and_lock_business_currency();

CREATE TRIGGER trg_order_returns_immutable BEFORE UPDATE OR DELETE ON public.order_returns FOR EACH ROW EXECUTE FUNCTION private.block_ledger_mutation();
