-- 202612120012_purchasing_and_transfers.sql
-- Stage 4A: Suppliers, Multi-Line Purchase Orders, Partial Goods Receipts (Weighted-Average Cost),
--           Supplier Payments & Inter-Warehouse Stock Transfers

CREATE TABLE public.suppliers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  name text NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 120),
  contact_name text NULL,
  email extensions.citext NULL,
  phone text NULL,
  category text NULL,
  address text NULL,
  state_code char(2) NULL CHECK (state_code IS NULL OR state_code ~ '^[0-9]{2}$'),
  gstin text NULL CHECK (gstin IS NULL OR gstin ~ '^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z]{1}[1-9A-Z]{1}Z[0-9A-Z]{1}$'),
  payment_terms_days int NULL CHECK (payment_terms_days >= 0),
  notes text NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  created_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  updated_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  deleted_at timestamptz NULL,
  deleted_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  UNIQUE (business_id, id)
);
CREATE UNIQUE INDEX suppliers_biz_name_unique_idx ON public.suppliers (business_id, lower(name)) WHERE deleted_at IS NULL;

CREATE TABLE public.purchase_orders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  po_number text NOT NULL,
  supplier_id uuid NOT NULL,
  status text NOT NULL DEFAULT 'ordered' CHECK (status IN ('draft', 'ordered', 'partially_received', 'received', 'cancelled')),
  ordered_on date NOT NULL DEFAULT CURRENT_DATE,
  expected_on date NULL,
  received_at timestamptz NULL,
  currency char(3) NOT NULL CHECK (currency IN ('INR', 'USD', 'GBP', 'EUR', 'CAD', 'AUD')),
  subtotal numeric(14,2) NOT NULL DEFAULT 0 CHECK (subtotal >= 0),
  tax_total numeric(14,2) NOT NULL DEFAULT 0 CHECK (tax_total >= 0),
  shipping_total numeric(14,2) NOT NULL DEFAULT 0 CHECK (shipping_total >= 0),
  grand_total numeric(14,2) NOT NULL DEFAULT 0 CHECK (grand_total >= 0),
  amount_paid numeric(14,2) NOT NULL DEFAULT 0 CHECK (amount_paid >= 0 AND amount_paid <= grand_total),
  notes text NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  created_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  updated_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  deleted_at timestamptz NULL,
  deleted_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  UNIQUE (business_id, id),
  UNIQUE (business_id, po_number),
  FOREIGN KEY (business_id, supplier_id) REFERENCES public.suppliers(business_id, id) ON DELETE RESTRICT
);

CREATE TABLE public.purchase_order_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  po_id uuid NOT NULL,
  variant_id uuid NOT NULL,
  warehouse_id uuid NOT NULL,
  ordered_qty int NOT NULL CHECK (ordered_qty > 0),
  received_qty int NOT NULL DEFAULT 0 CHECK (received_qty >= 0 AND received_qty <= ordered_qty),
  unit_cost numeric(14,4) NOT NULL CHECK (unit_cost >= 0),
  line_total numeric(14,2) NOT NULL CHECK (line_total >= 0),
  UNIQUE (business_id, id),
  FOREIGN KEY (business_id, po_id) REFERENCES public.purchase_orders(business_id, id) ON DELETE CASCADE,
  FOREIGN KEY (business_id, variant_id) REFERENCES public.product_variants(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, warehouse_id) REFERENCES public.warehouses(business_id, id) ON DELETE RESTRICT
);

CREATE TABLE public.goods_receipts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  receipt_number text NOT NULL,
  po_id uuid NOT NULL,
  warehouse_id uuid NOT NULL,
  received_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  supplier_ref text NULL,
  note text NULL,
  client_request_id uuid NOT NULL,
  created_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  UNIQUE (business_id, id),
  UNIQUE (business_id, receipt_number),
  UNIQUE (business_id, client_request_id),
  FOREIGN KEY (business_id, po_id) REFERENCES public.purchase_orders(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, warehouse_id) REFERENCES public.warehouses(business_id, id) ON DELETE RESTRICT
);

CREATE TABLE public.goods_receipt_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  receipt_id uuid NOT NULL,
  po_item_id uuid NOT NULL,
  variant_id uuid NOT NULL,
  quantity int NOT NULL CHECK (quantity > 0),
  unit_cost numeric(14,4) NOT NULL CHECK (unit_cost >= 0),
  UNIQUE (business_id, id),
  FOREIGN KEY (business_id, receipt_id) REFERENCES public.goods_receipts(business_id, id) ON DELETE CASCADE,
  FOREIGN KEY (business_id, po_item_id) REFERENCES public.purchase_order_items(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, variant_id) REFERENCES public.product_variants(business_id, id) ON DELETE RESTRICT
);

CREATE TABLE public.supplier_payments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  supplier_id uuid NOT NULL,
  po_id uuid NULL,
  amount numeric(14,2) NOT NULL CHECK (amount > 0),
  method text NOT NULL CHECK (method IN ('cash', 'card', 'bank_transfer', 'upi_wallet', 'other')),
  paid_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  reference text NULL,
  note text NULL,
  client_request_id uuid NOT NULL,
  created_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  UNIQUE (business_id, id),
  UNIQUE (business_id, client_request_id),
  FOREIGN KEY (business_id, supplier_id) REFERENCES public.suppliers(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, po_id) REFERENCES public.purchase_orders(business_id, id) ON DELETE RESTRICT
);

DO $$
DECLARE
  t text;
BEGIN
  FOREACH t IN ARRAY ARRAY[
    'suppliers','purchase_orders','purchase_order_items','goods_receipts','goods_receipt_items','supplier_payments'
  ]
  LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON TABLE public.%I FROM PUBLIC, anon, authenticated', t);
  END LOOP;
END $$;

GRANT SELECT,
      INSERT (business_id, name, contact_name, email, phone, category, address, state_code, gstin, payment_terms_days, notes, created_by, updated_by),
      UPDATE (name, contact_name, email, phone, category, address, state_code, gstin, payment_terms_days, notes, updated_by, deleted_at, deleted_by)
  ON TABLE public.suppliers TO authenticated;

GRANT SELECT ON TABLE public.purchase_orders, public.purchase_order_items, public.goods_receipts, public.goods_receipt_items, public.supplier_payments TO authenticated;

CREATE POLICY p_sup_sel ON public.suppliers FOR SELECT TO authenticated USING ((SELECT private.has_permission(business_id, 'suppliers.view')));
CREATE POLICY p_sup_ins ON public.suppliers FOR INSERT TO authenticated WITH CHECK ((SELECT private.has_permission(business_id, 'suppliers.manage')));
CREATE POLICY p_sup_upd ON public.suppliers FOR UPDATE TO authenticated USING ((SELECT private.has_permission(business_id, 'suppliers.manage'))) WITH CHECK ((SELECT private.has_permission(business_id, 'suppliers.manage')));

CREATE POLICY p_po_sel ON public.purchase_orders FOR SELECT TO authenticated USING ((SELECT private.has_permission(business_id, 'purchases.view')));
CREATE POLICY p_poi_sel ON public.purchase_order_items FOR SELECT TO authenticated USING ((SELECT private.has_permission(business_id, 'purchases.view')));
CREATE POLICY p_gr_sel ON public.goods_receipts FOR SELECT TO authenticated USING ((SELECT private.has_permission(business_id, 'purchases.view')));
CREATE POLICY p_gri_sel ON public.goods_receipt_items FOR SELECT TO authenticated USING ((SELECT private.has_permission(business_id, 'purchases.view')));
CREATE POLICY p_spay_sel ON public.supplier_payments FOR SELECT TO authenticated USING ((SELECT private.has_permission(business_id, 'purchases.view')));

-- Triggers: Immutability & Parent-First Currency Lock
CREATE TRIGGER trg_suppliers_updated_at BEFORE UPDATE ON public.suppliers FOR EACH ROW EXECUTE FUNCTION private.set_updated_at();
CREATE TRIGGER trg_suppliers_tenant_imm BEFORE UPDATE ON public.suppliers FOR EACH ROW EXECUTE FUNCTION private.enforce_business_id_immutable();

CREATE TRIGGER trg_po_updated_at BEFORE UPDATE ON public.purchase_orders FOR EACH ROW EXECUTE FUNCTION private.set_updated_at();
CREATE TRIGGER trg_po_tenant_imm BEFORE UPDATE ON public.purchase_orders FOR EACH ROW EXECUTE FUNCTION private.enforce_business_id_immutable();
CREATE TRIGGER trg_po_lock_currency BEFORE INSERT OR UPDATE ON public.purchase_orders FOR EACH ROW
  WHEN (NEW.status IN ('ordered', 'partially_received', 'received'))
  EXECUTE FUNCTION private.prepare_and_lock_business_currency();

CREATE TRIGGER trg_gr_immutable BEFORE UPDATE OR DELETE ON public.goods_receipts FOR EACH ROW EXECUTE FUNCTION private.block_ledger_mutation();
CREATE TRIGGER trg_gr_lock_currency BEFORE INSERT ON public.goods_receipts FOR EACH ROW EXECUTE FUNCTION private.prepare_and_lock_business_currency();

CREATE TRIGGER trg_spay_immutable BEFORE UPDATE OR DELETE ON public.supplier_payments FOR EACH ROW EXECUTE FUNCTION private.block_ledger_mutation();
CREATE TRIGGER trg_spay_lock_currency BEFORE INSERT ON public.supplier_payments FOR EACH ROW EXECUTE FUNCTION private.prepare_and_lock_business_currency();

-- Atomic Partial Goods Receipt + Weighted-Average Cost (WAC) RPC
CREATE OR REPLACE FUNCTION public.receive_goods(
  p_business_id uuid,
  p_po_id uuid,
  p_warehouse_id uuid,
  p_lines jsonb,
  p_supplier_ref text,
  p_client_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := (SELECT auth.uid());
  v_po public.purchase_orders%ROWTYPE;
  v_poi public.purchase_order_items%ROWTYPE;
  v_line jsonb;
  v_qty int;
  v_seq bigint;
  v_rcp_num text;
  v_rcp_id uuid;
  v_old_stock int;
  v_old_cost numeric(14,4);
  v_new_cost numeric(14,4);
  v_all_received boolean;
BEGIN
  PERFORM private.require_permission(p_business_id, 'purchases.receive');

  SELECT * INTO v_po FROM public.purchase_orders WHERE business_id = p_business_id AND id = p_po_id FOR UPDATE;
  IF NOT FOUND OR v_po.status NOT IN ('ordered', 'partially_received') THEN
    RAISE EXCEPTION 'ORDER_STATE_INVALID' USING ERRCODE = 'P0001';
  END IF;

  UPDATE public.document_sequences
     SET next_value = next_value + 1
   WHERE business_id = p_business_id AND doc_type = 'receipt'
  RETURNING next_value - 1 INTO v_seq;
  v_rcp_num := 'RCP-' || lpad(v_seq::text, 5, '0');

  INSERT INTO public.goods_receipts (business_id, receipt_number, po_id, warehouse_id, supplier_ref, client_request_id, created_by)
  VALUES (p_business_id, v_rcp_num, p_po_id, p_warehouse_id, p_supplier_ref, p_client_request_id, v_uid)
  RETURNING id INTO v_rcp_id;

  FOR v_line IN
    SELECT value FROM jsonb_array_elements(p_lines) ORDER BY (value ->> 'po_item_id')
  LOOP
    v_qty := (v_line ->> 'quantity')::int;
    SELECT * INTO v_poi FROM public.purchase_order_items WHERE business_id = p_business_id AND id = (v_line ->> 'po_item_id')::uuid AND po_id = p_po_id FOR UPDATE;
    IF NOT FOUND OR v_qty <= 0 OR v_poi.received_qty + v_qty > v_poi.ordered_qty THEN
      RAISE EXCEPTION 'OVER_RECEIPT' USING ERRCODE = 'P0001';
    END IF;

    -- Lock variant_costs row and compute Weighted-Average Cost (D1)
    SELECT COALESCE(SUM(on_hand), 0) INTO v_old_stock FROM public.stock_levels WHERE business_id = p_business_id AND variant_id = v_poi.variant_id;
    SELECT COALESCE(cost_price, 0) INTO v_old_cost FROM public.variant_costs WHERE business_id = p_business_id AND variant_id = v_poi.variant_id FOR UPDATE;

    IF COALESCE(v_old_stock, 0) <= 0 THEN
      v_new_cost := v_poi.unit_cost;
    ELSE
      v_new_cost := round(((v_old_stock * COALESCE(v_old_cost, 0)) + (v_qty * v_poi.unit_cost)) / (v_old_stock + v_qty), 4);
    END IF;

    INSERT INTO public.variant_costs (variant_id, business_id, cost_price, last_purchase_cost, updated_by)
    VALUES (v_poi.variant_id, p_business_id, v_new_cost, v_poi.unit_cost, v_uid)
    ON CONFLICT (variant_id) DO UPDATE
      SET cost_price = EXCLUDED.cost_price, last_purchase_cost = EXCLUDED.last_purchase_cost, updated_at = pg_catalog.now(), updated_by = v_uid;

    PERFORM private.apply_stock_change(p_business_id, v_poi.variant_id, p_warehouse_id, v_qty, 0, 'purchase_receipt', 'goods_receipt', v_rcp_id, NULL, v_rcp_num);

    INSERT INTO public.goods_receipt_items (business_id, receipt_id, po_item_id, variant_id, quantity, unit_cost)
    VALUES (p_business_id, v_rcp_id, v_poi.id, v_poi.variant_id, v_qty, v_poi.unit_cost);

    UPDATE public.purchase_order_items SET received_qty = received_qty + v_qty WHERE id = v_poi.id;
  END LOOP;

  SELECT bool_and(received_qty = ordered_qty) INTO v_all_received FROM public.purchase_order_items WHERE po_id = p_po_id;
  UPDATE public.purchase_orders
     SET status = CASE WHEN v_all_received THEN 'received' ELSE 'partially_received' END,
         received_at = CASE WHEN v_all_received THEN pg_catalog.now() ELSE received_at END
   WHERE id = p_po_id;

  PERFORM private.write_audit_log(p_business_id, 'Purchases', 'receive_goods', 'Logged receipt ' || v_rcp_num || ' on ' || v_po.po_number, 'goods_receipt', v_rcp_id, NULL);

  RETURN jsonb_build_object('receipt_id', v_rcp_id, 'receipt_number', v_rcp_num);
END;
$$;
REVOKE ALL ON FUNCTION public.receive_goods(uuid, uuid, uuid, jsonb, text, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.receive_goods(uuid, uuid, uuid, jsonb, text, uuid) TO authenticated;

-- Inter-Warehouse Stock Transfer RPC (Deadlock-Free Sorted Lock Order)
CREATE OR REPLACE FUNCTION public.transfer_stock(
  p_business_id uuid,
  p_from_warehouse_id uuid,
  p_to_warehouse_id uuid,
  p_items jsonb,
  p_note text,
  p_idempotency_key uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := (SELECT auth.uid());
  v_seq bigint;
  v_trf_num text;
  v_trf_id uuid;
  v_line jsonb;
  v_var_id uuid;
  v_qty int;
BEGIN
  PERFORM private.require_permission(p_business_id, 'transfers.create');

  IF p_from_warehouse_id = p_to_warehouse_id THEN
    RAISE EXCEPTION 'INVALID_TRANSFER_WAREHOUSES' USING ERRCODE = 'P0001';
  END IF;

  UPDATE public.document_sequences
     SET next_value = next_value + 1
   WHERE business_id = p_business_id AND doc_type = 'transfer'
  RETURNING next_value - 1 INTO v_seq;
  v_trf_num := 'TRF-' || lpad(v_seq::text, 5, '0');

  INSERT INTO public.stock_transfers (business_id, transfer_number, from_warehouse_id, to_warehouse_id, note, created_by)
  VALUES (p_business_id, v_trf_num, p_from_warehouse_id, p_to_warehouse_id, p_note, v_uid)
  RETURNING id INTO v_trf_id;

  FOR v_line IN
    SELECT value FROM jsonb_array_elements(p_items) ORDER BY (value ->> 'variant_id')
  LOOP
    v_var_id := (v_line ->> 'variant_id')::uuid;
    v_qty := (v_line ->> 'quantity')::int;
    IF v_qty <= 0 THEN
      RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE = 'P0001';
    END IF;

    -- Lock in deterministic warehouse UUID order to eliminate opposite-direction transfer deadlocks
    IF p_from_warehouse_id::text < p_to_warehouse_id::text THEN
      PERFORM private.apply_stock_change(p_business_id, v_var_id, p_from_warehouse_id, -v_qty, 0, 'transfer_out', 'stock_transfer', v_trf_id, NULL, v_trf_num);
      PERFORM private.apply_stock_change(p_business_id, v_var_id, p_to_warehouse_id, v_qty, 0, 'transfer_in', 'stock_transfer', v_trf_id, NULL, v_trf_num);
    ELSE
      PERFORM private.apply_stock_change(p_business_id, v_var_id, p_to_warehouse_id, v_qty, 0, 'transfer_in', 'stock_transfer', v_trf_id, NULL, v_trf_num);
      PERFORM private.apply_stock_change(p_business_id, v_var_id, p_from_warehouse_id, -v_qty, 0, 'transfer_out', 'stock_transfer', v_trf_id, NULL, v_trf_num);
    END IF;

    INSERT INTO public.stock_transfer_items (business_id, transfer_id, variant_id, quantity)
    VALUES (p_business_id, v_trf_id, v_var_id, v_qty);
  END LOOP;

  PERFORM private.write_audit_log(p_business_id, 'Warehouses', 'transfer_stock', 'Completed transfer ' || v_trf_num, 'stock_transfer', v_trf_id, NULL);

  RETURN jsonb_build_object('transfer_id', v_trf_id, 'transfer_number', v_trf_num);
END;
$$;
REVOKE ALL ON FUNCTION public.transfer_stock(uuid, uuid, uuid, jsonb, text, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.transfer_stock(uuid, uuid, uuid, jsonb, text, uuid) TO authenticated;
