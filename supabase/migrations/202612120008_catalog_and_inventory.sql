-- 202612120008_catalog_and_inventory.sql
-- Stage 2: Catalog (Categories, Products, Variants, Restricted Variant Costs, Product Images)
--          + Inventory (Warehouses, Stock Levels, Append-Only Stock Movements, Transfers)

CREATE TABLE public.categories (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  name text NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 80),
  sort_order int NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  created_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  updated_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  deleted_at timestamptz NULL,
  deleted_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  UNIQUE (business_id, id)
);
CREATE UNIQUE INDEX categories_biz_name_unique_idx ON public.categories (business_id, lower(name)) WHERE deleted_at IS NULL;

CREATE TABLE public.products (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  category_id uuid NULL,
  tax_profile_id uuid NULL,
  hsn_sac_code text NULL CHECK (hsn_sac_code ~ '^[0-9]{4}([0-9]{2}([0-9]{2})?)?$'),
  name text NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 160),
  description text NULL,
  material text NULL,
  brand text NULL,
  tags text[] NOT NULL DEFAULT '{}',
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'draft', 'archived')),
  reorder_threshold int NULL CHECK (reorder_threshold >= 0),
  image_path text NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  created_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  updated_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  deleted_at timestamptz NULL,
  deleted_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  UNIQUE (business_id, id),
  FOREIGN KEY (business_id, category_id) REFERENCES public.categories(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, tax_profile_id) REFERENCES public.tax_profiles(business_id, id) ON DELETE RESTRICT
);

CREATE TABLE public.product_variants (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  product_id uuid NOT NULL,
  sku text NOT NULL CHECK (length(trim(sku)) BETWEEN 1 AND 64),
  barcode text NULL,
  size text NULL,
  colour text NULL,
  selling_price numeric(14,2) NOT NULL CHECK (selling_price >= 0),
  compare_at_price numeric(14,2) NULL CHECK (compare_at_price >= 0),
  reorder_threshold int NULL CHECK (reorder_threshold >= 0),
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'archived')),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  created_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  updated_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  deleted_at timestamptz NULL,
  deleted_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  UNIQUE (business_id, id),
  FOREIGN KEY (business_id, product_id) REFERENCES public.products(business_id, id) ON DELETE RESTRICT
);
CREATE UNIQUE INDEX product_variants_biz_sku_idx ON public.product_variants (business_id, sku) WHERE deleted_at IS NULL;
CREATE UNIQUE INDEX product_variants_biz_barcode_idx ON public.product_variants (business_id, barcode) WHERE barcode IS NOT NULL AND deleted_at IS NULL;
CREATE UNIQUE INDEX product_variants_combo_idx ON public.product_variants (product_id, COALESCE(size, ''), COALESCE(colour, '')) WHERE deleted_at IS NULL;

-- Cost data isolated in separate table (gated by costs.view / costs.manage; zero Staff access)
CREATE TABLE public.variant_costs (
  variant_id uuid PRIMARY KEY,
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  cost_price numeric(14,4) NOT NULL DEFAULT 0 CHECK (cost_price >= 0),
  last_purchase_cost numeric(14,4) NULL CHECK (last_purchase_cost >= 0),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, variant_id) REFERENCES public.product_variants(business_id, id) ON DELETE RESTRICT
);

CREATE TABLE public.product_images (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  product_id uuid NOT NULL,
  variant_id uuid NULL,
  storage_path text NOT NULL,
  alt_text text NULL,
  sort_order int NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  created_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  updated_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  UNIQUE (business_id, id),
  FOREIGN KEY (business_id, product_id) REFERENCES public.products(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, variant_id) REFERENCES public.product_variants(business_id, id) ON DELETE RESTRICT
);

CREATE TABLE public.warehouses (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  name text NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 100),
  code text NOT NULL CHECK (code ~ '^[A-Z0-9_-]{2,20}$'),
  type text NOT NULL DEFAULT 'warehouse' CHECK (type IN ('retail_store', 'warehouse', 'online_fulfilment', 'other')),
  address text NULL,
  city text NULL,
  capacity_units int NULL CHECK (capacity_units > 0),
  is_default boolean NOT NULL DEFAULT false,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'archived')),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  created_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  updated_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  deleted_at timestamptz NULL,
  deleted_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  UNIQUE (business_id, id)
);
CREATE UNIQUE INDEX warehouses_biz_code_idx ON public.warehouses (business_id, code) WHERE deleted_at IS NULL;
CREATE UNIQUE INDEX warehouses_biz_default_idx ON public.warehouses (business_id) WHERE is_default AND deleted_at IS NULL;

-- Wire foreign key from business_settings.default_warehouse_id now that warehouses exists
ALTER TABLE public.business_settings
  ADD CONSTRAINT business_settings_default_wh_fk
  FOREIGN KEY (business_id, default_warehouse_id)
  REFERENCES public.warehouses(business_id, id) ON DELETE RESTRICT;

-- Inventory balance table (quantities only; zero cost columns; mutated solely by private.apply_stock_change)
CREATE TABLE public.stock_levels (
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  variant_id uuid NOT NULL,
  warehouse_id uuid NOT NULL,
  on_hand int NOT NULL DEFAULT 0 CHECK (on_hand >= 0),
  reserved int NOT NULL DEFAULT 0 CHECK (reserved >= 0),
  available int GENERATED ALWAYS AS (on_hand - reserved) STORED,
  last_received_at timestamptz NULL,
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  PRIMARY KEY (variant_id, warehouse_id),
  CHECK (reserved <= on_hand),
  FOREIGN KEY (business_id, variant_id) REFERENCES public.product_variants(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, warehouse_id) REFERENCES public.warehouses(business_id, id) ON DELETE RESTRICT
);

-- Append-only stock movement ledger (quantities only; zero cost columns; gated by inventory.ledger_view)
CREATE TABLE public.stock_movements (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  variant_id uuid NOT NULL,
  warehouse_id uuid NOT NULL,
  movement_type text NOT NULL CHECK (movement_type IN ('opening', 'purchase_receipt', 'sale', 'sale_return', 'adjustment', 'damage', 'transfer_out', 'transfer_in', 'correction')),
  quantity_delta int NOT NULL CHECK (quantity_delta <> 0),
  on_hand_after int NOT NULL CHECK (on_hand_after >= 0),
  reason_code text NULL,
  note text NULL,
  reference_type text NULL,
  reference_id uuid NULL,
  actor_id uuid NULL REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  UNIQUE (business_id, id),
  FOREIGN KEY (business_id, variant_id) REFERENCES public.product_variants(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, warehouse_id) REFERENCES public.warehouses(business_id, id) ON DELETE RESTRICT
);
CREATE INDEX stock_movements_biz_created_idx ON public.stock_movements (business_id, created_at DESC);

CREATE TABLE public.stock_transfers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  transfer_number text NOT NULL,
  from_warehouse_id uuid NOT NULL,
  to_warehouse_id uuid NOT NULL,
  status text NOT NULL DEFAULT 'completed' CHECK (status IN ('completed', 'cancelled')),
  note text NULL,
  transferred_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  created_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  UNIQUE (business_id, id),
  UNIQUE (business_id, transfer_number),
  CHECK (from_warehouse_id <> to_warehouse_id),
  FOREIGN KEY (business_id, from_warehouse_id) REFERENCES public.warehouses(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, to_warehouse_id) REFERENCES public.warehouses(business_id, id) ON DELETE RESTRICT
);

CREATE TABLE public.stock_transfer_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  transfer_id uuid NOT NULL,
  variant_id uuid NOT NULL,
  quantity int NOT NULL CHECK (quantity > 0),
  UNIQUE (business_id, id),
  FOREIGN KEY (business_id, transfer_id) REFERENCES public.stock_transfers(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, variant_id) REFERENCES public.product_variants(business_id, id) ON DELETE RESTRICT
);

-- Enable RLS & explicit privilege precedence on all 10 Stage 2 tables
DO $$
DECLARE
  t text;
BEGIN
  FOREACH t IN ARRAY ARRAY[
    'categories','products','product_variants','variant_costs','product_images',
    'warehouses','stock_levels','stock_movements','stock_transfers','stock_transfer_items'
  ]
  LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON TABLE public.%I FROM PUBLIC, anon, authenticated', t);
  END LOOP;
END $$;

-- Explicit Table & Column Grants (Phase 2.6/2.7 Precedence)
GRANT SELECT, INSERT (business_id, name, sort_order, created_by, updated_by), UPDATE (name, sort_order, updated_by, deleted_at, deleted_by)
  ON TABLE public.categories TO authenticated;

GRANT SELECT, INSERT (business_id, category_id, tax_profile_id, hsn_sac_code, name, description, material, brand, tags, status, reorder_threshold, image_path, created_by, updated_by),
       UPDATE (category_id, tax_profile_id, hsn_sac_code, name, description, material, brand, tags, status, reorder_threshold, image_path, updated_by, deleted_at, deleted_by)
  ON TABLE public.products TO authenticated;

GRANT SELECT, INSERT (business_id, product_id, sku, barcode, size, colour, selling_price, compare_at_price, reorder_threshold, status, created_by, updated_by),
       UPDATE (sku, barcode, size, colour, selling_price, compare_at_price, reorder_threshold, status, updated_by, deleted_at, deleted_by)
  ON TABLE public.product_variants TO authenticated;

GRANT SELECT, INSERT (variant_id, business_id, cost_price, last_purchase_cost, updated_by), UPDATE (cost_price, last_purchase_cost, updated_by)
  ON TABLE public.variant_costs TO authenticated;

GRANT SELECT, INSERT (business_id, product_id, variant_id, storage_path, alt_text, sort_order, created_by, updated_by), UPDATE (alt_text, sort_order, updated_by)
  ON TABLE public.product_images TO authenticated;

GRANT SELECT, INSERT (business_id, name, code, type, address, city, capacity_units, is_default, status, created_by, updated_by),
       UPDATE (name, code, type, address, city, capacity_units, is_default, status, updated_by, deleted_at, deleted_by)
  ON TABLE public.warehouses TO authenticated;

-- Explicit column-level SELECT on stock_levels, stock_transfers, stock_transfer_items (quantities only; zero write grants)
GRANT SELECT (business_id, variant_id, warehouse_id, on_hand, reserved, available, last_received_at, updated_at)
  ON TABLE public.stock_levels TO authenticated;

GRANT SELECT (id, business_id, transfer_number, from_warehouse_id, to_warehouse_id, status, note, transferred_at, created_by, created_at)
  ON TABLE public.stock_transfers TO authenticated;

GRANT SELECT (id, business_id, transfer_id, variant_id, quantity)
  ON TABLE public.stock_transfer_items TO authenticated;

GRANT SELECT ON TABLE public.stock_movements TO authenticated;

-- Staff operational stock summary view (quantities only, zero cost fields)
CREATE OR REPLACE VIEW public.stock_summary_staff_view
WITH (security_invoker = true, security_barrier = true)
AS
SELECT
  pv.business_id,
  pv.id AS variant_id,
  p.id AS product_id,
  p.name AS product_name,
  pv.sku,
  pv.size,
  pv.colour,
  pv.selling_price,
  COALESCE(SUM(sl.on_hand), 0)::int AS total_on_hand,
  COALESCE(SUM(sl.reserved), 0)::int AS total_reserved,
  COALESCE(SUM(sl.available), 0)::int AS total_available
FROM public.product_variants pv
JOIN public.products p ON p.business_id = pv.business_id AND p.id = pv.product_id
LEFT JOIN public.stock_levels sl ON sl.business_id = pv.business_id AND sl.variant_id = pv.id
WHERE pv.deleted_at IS NULL AND p.deleted_at IS NULL
GROUP BY pv.business_id, pv.id, p.id, p.name, pv.sku, pv.size, pv.colour, pv.selling_price;

REVOKE ALL ON TABLE public.stock_summary_staff_view FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.stock_summary_staff_view TO authenticated;

-- Stage 2 RLS Policies
CREATE POLICY p_cat_sel ON public.categories FOR SELECT TO authenticated USING ((SELECT private.has_permission(business_id, 'products.view')));
CREATE POLICY p_cat_ins ON public.categories FOR INSERT TO authenticated WITH CHECK ((SELECT private.has_permission(business_id, 'products.create')));
CREATE POLICY p_cat_upd ON public.categories FOR UPDATE TO authenticated USING ((SELECT private.has_permission(business_id, 'products.edit'))) WITH CHECK ((SELECT private.has_permission(business_id, 'products.edit')));

CREATE POLICY p_prd_sel ON public.products FOR SELECT TO authenticated USING ((SELECT private.has_permission(business_id, 'products.view')));
CREATE POLICY p_prd_ins ON public.products FOR INSERT TO authenticated WITH CHECK ((SELECT private.has_permission(business_id, 'products.create')));
CREATE POLICY p_prd_upd ON public.products FOR UPDATE TO authenticated USING ((SELECT private.has_permission(business_id, 'products.edit'))) WITH CHECK ((SELECT private.has_permission(business_id, 'products.edit')));

CREATE POLICY p_var_sel ON public.product_variants FOR SELECT TO authenticated USING ((SELECT private.has_permission(business_id, 'products.view')));
CREATE POLICY p_var_ins ON public.product_variants FOR INSERT TO authenticated WITH CHECK ((SELECT private.has_permission(business_id, 'products.create')));
CREATE POLICY p_var_upd ON public.product_variants FOR UPDATE TO authenticated USING ((SELECT private.has_permission(business_id, 'products.edit'))) WITH CHECK ((SELECT private.has_permission(business_id, 'products.edit')));

CREATE POLICY p_vcost_sel ON public.variant_costs FOR SELECT TO authenticated USING ((SELECT private.has_permission(business_id, 'costs.view')));
CREATE POLICY p_vcost_ins ON public.variant_costs FOR INSERT TO authenticated WITH CHECK ((SELECT private.has_permission(business_id, 'costs.manage')));
CREATE POLICY p_vcost_upd ON public.variant_costs FOR UPDATE TO authenticated USING ((SELECT private.has_permission(business_id, 'costs.manage'))) WITH CHECK ((SELECT private.has_permission(business_id, 'costs.manage')));

CREATE POLICY p_pimg_sel ON public.product_images FOR SELECT TO authenticated USING ((SELECT private.has_permission(business_id, 'products.view')));
CREATE POLICY p_pimg_ins ON public.product_images FOR INSERT TO authenticated WITH CHECK ((SELECT private.has_permission(business_id, 'products.edit')));
CREATE POLICY p_pimg_upd ON public.product_images FOR UPDATE TO authenticated USING ((SELECT private.has_permission(business_id, 'products.edit'))) WITH CHECK ((SELECT private.has_permission(business_id, 'products.edit')));

CREATE POLICY p_wh_sel ON public.warehouses FOR SELECT TO authenticated USING ((SELECT private.has_permission(business_id, 'inventory.view')));
CREATE POLICY p_wh_ins ON public.warehouses FOR INSERT TO authenticated WITH CHECK ((SELECT private.has_permission(business_id, 'warehouses.manage')));
CREATE POLICY p_wh_upd ON public.warehouses FOR UPDATE TO authenticated USING ((SELECT private.has_permission(business_id, 'warehouses.manage'))) WITH CHECK ((SELECT private.has_permission(business_id, 'warehouses.manage')));

CREATE POLICY p_sl_sel ON public.stock_levels FOR SELECT TO authenticated USING ((SELECT private.has_permission(business_id, 'inventory.view')));
CREATE POLICY p_sm_sel ON public.stock_movements FOR SELECT TO authenticated USING ((SELECT private.has_permission(business_id, 'inventory.ledger_view')));
CREATE POLICY p_st_sel ON public.stock_transfers FOR SELECT TO authenticated USING ((SELECT private.has_permission(business_id, 'inventory.view')));
CREATE POLICY p_sti_sel ON public.stock_transfer_items FOR SELECT TO authenticated USING ((SELECT private.has_permission(business_id, 'inventory.view')));

-- Immutability & Currency-Lock Triggers for Stage 2
CREATE TRIGGER trg_stock_movements_immutable BEFORE UPDATE OR DELETE ON public.stock_movements FOR EACH ROW EXECUTE FUNCTION private.block_ledger_mutation();
CREATE TRIGGER trg_stock_movements_lock_currency BEFORE INSERT ON public.stock_movements FOR EACH ROW
  WHEN (NEW.movement_type IN ('opening', 'purchase_receipt', 'sale', 'sale_return', 'adjustment', 'damage', 'correction'))
  EXECUTE FUNCTION private.prepare_and_lock_business_currency();
