-- 202612120011_sales_and_orders_rpcs.sql
-- Stage 3: Transactional Order Creation, Confirmation (Stock Reservation), Fulfilment,
--          Cancellation, Payment Recording, Refunds & Partial Returns

CREATE OR REPLACE FUNCTION public.create_order(p_payload jsonb, p_idempotency_key uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := (SELECT auth.uid());
  v_biz_id uuid := (p_payload ->> 'business_id')::uuid;
  v_biz public.businesses%ROWTYPE;
  v_settings public.business_settings%ROWTYPE;
  v_cust_id uuid := NULLIF(p_payload ->> 'customer_id', '')::uuid;
  v_cust_name text := trim(COALESCE(p_payload ->> 'customer_name', 'Walk-in Customer'));
  v_cust_email extensions.citext := NULLIF(trim(COALESCE(p_payload ->> 'customer_email', '')), '');
  v_pos_state char(2) := NULLIF(trim(COALESCE(p_payload ->> 'place_of_supply_state_code', '')), '');
  v_channel text := COALESCE(p_payload ->> 'channel', 'in_store');
  v_confirm_now boolean := COALESCE((p_payload ->> 'confirm_now')::boolean, true);
  v_fulfil_now boolean := COALESCE((p_payload ->> 'fulfil_now')::boolean, false);
  v_discount_total numeric(14,2) := GREATEST(0, COALESCE((p_payload ->> 'discount_total')::numeric, 0));
  v_shipping_total numeric(14,2) := GREATEST(0, COALESCE((p_payload ->> 'shipping_total')::numeric, 0));
  v_seq bigint;
  v_order_num text;
  v_order_id uuid;
  v_line jsonb;
  v_var public.product_variants%ROWTYPE;
  v_prod public.products%ROWTYPE;
  v_rate public.tax_profile_rates%ROWTYPE;
  v_tax_prof_id uuid;
  v_qty int;
  v_wh_id uuid;
  v_unit_price numeric(14,2);
  v_line_disc numeric(14,2);
  v_taxable numeric(14,2);
  v_supply_type text;
  v_cgst numeric(14,2);
  v_sgst numeric(14,2);
  v_igst numeric(14,2);
  v_cess numeric(14,2);
  v_line_tax numeric(14,2);
  v_sub_acc numeric(14,2) := 0;
  v_tax_acc numeric(14,2) := 0;
  v_cost_now numeric(14,4);
  v_item_id uuid;
  v_resp jsonb;
BEGIN
  PERFORM private.require_permission(v_biz_id, 'orders.create');

  -- Idempotency replay guard
  SELECT response INTO v_resp
    FROM public.idempotency_keys
   WHERE business_id = v_biz_id AND key = p_idempotency_key AND operation = 'create_order' AND status = 'completed';
  IF v_resp IS NOT NULL THEN
    RETURN v_resp;
  END IF;

  -- Parent-first lock on businesses row (Lock Order Step 1)
  SELECT * INTO v_biz FROM public.businesses WHERE id = v_biz_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_settings FROM public.business_settings WHERE business_id = v_biz_id;

  IF v_cust_id IS NOT NULL THEN
    SELECT name, email, COALESCE(v_pos_state, state_code)
      INTO v_cust_name, v_cust_email, v_pos_state
      FROM public.customers
     WHERE business_id = v_biz_id AND id = v_cust_id AND deleted_at IS NULL;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'CUSTOMER_NOT_FOUND' USING ERRCODE = 'P0001';
    END IF;
  END IF;

  -- Sequence allocation (Lock Order Step 2)
  UPDATE public.document_sequences
     SET next_value = next_value + 1
   WHERE business_id = v_biz_id AND doc_type = 'order'
  RETURNING next_value - 1 INTO v_seq;

  v_order_num := v_settings.order_prefix || '-' || lpad(v_seq::text, 5, '0');

  INSERT INTO public.orders (
    business_id, order_number, customer_id, customer_name, customer_email,
    place_of_supply_state_code, channel, status, currency, discount_total, shipping_total,
    notes, created_by, updated_by
  ) VALUES (
    v_biz_id, v_order_num, v_cust_id, v_cust_name, v_cust_email,
    COALESCE(v_pos_state, v_biz.state_code), v_channel, 'draft', v_biz.currency,
    v_discount_total, v_shipping_total, NULLIF(trim(COALESCE(p_payload ->> 'notes', '')), ''), v_uid, v_uid
  ) RETURNING id INTO v_order_id;

  -- Process sorted lines to prevent stock_levels deadlocks (Lock Order Step 3)
  FOR v_line IN
    SELECT value FROM jsonb_array_elements(COALESCE(p_payload -> 'items', '[]'::jsonb))
    ORDER BY (value ->> 'variant_id'), (value ->> 'warehouse_id')
  LOOP
    v_qty := (v_line ->> 'quantity')::int;
    v_wh_id := (v_line ->> 'warehouse_id')::uuid;
    IF v_qty IS NULL OR v_qty <= 0 THEN
      RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE = 'P0001';
    END IF;

    SELECT * INTO v_var FROM public.product_variants
     WHERE business_id = v_biz_id AND id = (v_line ->> 'variant_id')::uuid AND deleted_at IS NULL;
    IF NOT FOUND OR v_var.status <> 'active' THEN
      RAISE EXCEPTION 'VARIANT_INACTIVE' USING ERRCODE = 'P0001';
    END IF;

    SELECT * INTO v_prod FROM public.products WHERE business_id = v_biz_id AND id = v_var.product_id;

    v_unit_price := v_var.selling_price;
    IF (v_line ? 'unit_price') AND (v_line ->> 'unit_price')::numeric <> v_var.selling_price THEN
      PERFORM private.require_permission(v_biz_id, 'orders.override_price');
      v_unit_price := (v_line ->> 'unit_price')::numeric;
    END IF;

    v_line_disc := GREATEST(0, COALESCE((v_line ->> 'discount_amount')::numeric, 0));
    v_taxable := round((v_qty * v_unit_price) - v_line_disc, 2);

    -- Commercial tax estimate resolved against effective-dated tax_profile_rates
    v_tax_prof_id := COALESCE(v_prod.tax_profile_id, v_settings.default_tax_profile_id);
    v_cgst := 0; v_sgst := 0; v_igst := 0; v_cess := 0; v_supply_type := 'none';

    IF v_settings.tax_mode <> 'none' AND v_tax_prof_id IS NOT NULL THEN
      SELECT * INTO v_rate
        FROM public.tax_profile_rates
       WHERE business_id = v_biz_id
         AND tax_profile_id = v_tax_prof_id
         AND (pg_catalog.now() AT TIME ZONE v_biz.timezone)::date >= effective_from
         AND (effective_to IS NULL OR (pg_catalog.now() AT TIME ZONE v_biz.timezone)::date < effective_to)
       LIMIT 1;

      IF FOUND THEN
        IF v_settings.tax_mode = 'india_gst' AND v_biz.state_code IS NOT NULL AND COALESCE(v_pos_state, v_biz.state_code) <> v_biz.state_code THEN
          v_supply_type := 'inter_state';
          v_igst := round(v_taxable * (v_rate.total_rate / 100.0), 2);
        ELSE
          v_supply_type := 'intra_state';
          v_cgst := round(v_taxable * (v_rate.cgst_rate / 100.0), 2);
          v_sgst := round(v_taxable * (v_rate.sgst_rate / 100.0), 2);
        END IF;
        v_cess := round(v_taxable * (v_rate.cess_rate / 100.0), 2);
      END IF;
    END IF;

    v_line_tax := v_cgst + v_sgst + v_igst + v_cess;

    INSERT INTO public.order_items (
      business_id, order_id, variant_id, warehouse_id, tax_profile_id, hsn_sac_code,
      product_name, sku, size, colour, quantity, unit_price, discount_amount,
      taxable_amount, estimated_supply_type, estimated_cgst, estimated_sgst, estimated_igst, estimated_cess, estimated_tax_total,
      line_total, fulfilled_qty
    ) VALUES (
      v_biz_id, v_order_id, v_var.id, v_wh_id, v_tax_prof_id, v_prod.hsn_sac_code,
      v_prod.name, v_var.sku, v_var.size, v_var.colour, v_qty, v_unit_price, v_line_disc,
      v_taxable, v_supply_type, v_cgst, v_sgst, v_igst, v_cess, v_line_tax,
      v_taxable + v_line_tax, CASE WHEN v_fulfil_now THEN v_qty ELSE 0 END
    ) RETURNING id INTO v_item_id;

    v_sub_acc := v_sub_acc + v_taxable;
    v_tax_acc := v_tax_acc + v_line_tax;

    IF v_fulfil_now THEN
      PERFORM private.require_permission(v_biz_id, 'orders.fulfil');
      SELECT COALESCE(cost_price, 0) INTO v_cost_now FROM public.variant_costs WHERE business_id = v_biz_id AND variant_id = v_var.id;
      INSERT INTO public.order_item_costs (order_item_id, business_id, unit_cost) VALUES (v_item_id, v_biz_id, COALESCE(v_cost_now, 0));
      PERFORM private.apply_stock_change(v_biz_id, v_var.id, v_wh_id, -v_qty, 0, 'sale', 'order', v_order_id, NULL, v_order_num);
    ELSIF v_confirm_now THEN
      PERFORM private.apply_stock_change(v_biz_id, v_var.id, v_wh_id, 0, v_qty, 'sale', 'order', v_order_id, NULL, 'Reservation ' || v_order_num);
    END IF;
  END LOOP;

  UPDATE public.orders
     SET subtotal = v_sub_acc,
         estimated_tax_total = v_tax_acc,
         grand_total = GREATEST(0, v_sub_acc - v_discount_total + v_shipping_total + v_tax_acc),
         status = CASE WHEN v_fulfil_now THEN 'fulfilled' WHEN v_confirm_now THEN 'confirmed' ELSE 'draft' END,
         fulfilled_at = CASE WHEN v_fulfil_now THEN pg_catalog.now() ELSE NULL END
   WHERE id = v_order_id;

  v_resp := jsonb_build_object('order_id', v_order_id, 'order_number', v_order_num, 'status', CASE WHEN v_fulfil_now THEN 'fulfilled' WHEN v_confirm_now THEN 'confirmed' ELSE 'draft' END);

  INSERT INTO public.idempotency_keys (business_id, key, user_id, operation, request_hash, status, response)
  VALUES (v_biz_id, p_idempotency_key, v_uid, 'create_order', encode(extensions.digest(p_payload::text, 'sha256'), 'hex'), 'completed', v_resp);

  PERFORM private.write_audit_log(v_biz_id, 'Orders', 'create_order', 'Created order ' || v_order_num, 'order', v_order_id, v_resp);

  RETURN v_resp;
END;
$$;
REVOKE ALL ON FUNCTION public.create_order(jsonb, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_order(jsonb, uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.fulfil_order(p_business_id uuid, p_order_id uuid, p_idempotency_key uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_ord public.orders%ROWTYPE;
  v_item public.order_items%ROWTYPE;
  v_cost numeric(14,4);
BEGIN
  PERFORM private.require_permission(p_business_id, 'orders.fulfil');

  SELECT * INTO v_ord FROM public.orders WHERE business_id = p_business_id AND id = p_order_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_ord.status <> 'confirmed' THEN
    RAISE EXCEPTION 'ORDER_STATE_INVALID' USING ERRCODE = 'P0001';
  END IF;

  FOR v_item IN
    SELECT * FROM public.order_items WHERE business_id = p_business_id AND order_id = p_order_id ORDER BY variant_id, warehouse_id
  LOOP
    SELECT COALESCE(cost_price, 0) INTO v_cost FROM public.variant_costs WHERE business_id = p_business_id AND variant_id = v_item.variant_id;
    INSERT INTO public.order_item_costs (order_item_id, business_id, unit_cost)
    VALUES (v_item.id, p_business_id, COALESCE(v_cost, 0))
    ON CONFLICT (order_item_id) DO NOTHING;

    PERFORM private.apply_stock_change(p_business_id, v_item.variant_id, v_item.warehouse_id, -v_item.quantity, -v_item.quantity, 'sale', 'order', p_order_id, NULL, v_ord.order_number);

    UPDATE public.order_items SET fulfilled_qty = v_item.quantity WHERE id = v_item.id;
  END LOOP;

  UPDATE public.orders
     SET status = 'fulfilled', fulfilled_at = pg_catalog.now(), updated_by = (SELECT auth.uid())
   WHERE id = p_order_id;

  PERFORM private.write_audit_log(p_business_id, 'Orders', 'fulfil_order', 'Fulfilled order ' || v_ord.order_number, 'order', p_order_id, NULL);

  RETURN jsonb_build_object('order_id', p_order_id, 'status', 'fulfilled');
END;
$$;
REVOKE ALL ON FUNCTION public.fulfil_order(uuid, uuid, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.fulfil_order(uuid, uuid, uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.cancel_order(p_business_id uuid, p_order_id uuid, p_reason text, p_idempotency_key uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_ord public.orders%ROWTYPE;
  v_item public.order_items%ROWTYPE;
BEGIN
  PERFORM private.require_permission(p_business_id, 'orders.cancel');

  SELECT * INTO v_ord FROM public.orders WHERE business_id = p_business_id AND id = p_order_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_ord.status NOT IN ('draft', 'confirmed') THEN
    RAISE EXCEPTION 'ORDER_STATE_INVALID' USING ERRCODE = 'P0001';
  END IF;
  IF v_ord.amount_paid - v_ord.amount_refunded > 0 THEN
    RAISE EXCEPTION 'REFUND_REQUIRED' USING ERRCODE = 'P0001';
  END IF;

  IF v_ord.status = 'confirmed' THEN
    FOR v_item IN
      SELECT * FROM public.order_items WHERE business_id = p_business_id AND order_id = p_order_id ORDER BY variant_id, warehouse_id
    LOOP
      PERFORM private.apply_stock_change(p_business_id, v_item.variant_id, v_item.warehouse_id, 0, -v_item.quantity, 'sale', 'order', p_order_id, NULL, 'Cancelled ' || v_ord.order_number);
    END LOOP;
  END IF;

  UPDATE public.orders
     SET status = 'cancelled', cancelled_at = pg_catalog.now(), cancel_reason = p_reason, updated_by = (SELECT auth.uid())
   WHERE id = p_order_id;

  PERFORM private.write_audit_log(p_business_id, 'Orders', 'cancel_order', 'Cancelled order ' || v_ord.order_number, 'order', p_order_id, NULL);

  RETURN jsonb_build_object('order_id', p_order_id, 'status', 'cancelled');
END;
$$;
REVOKE ALL ON FUNCTION public.cancel_order(uuid, uuid, text, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.cancel_order(uuid, uuid, text, uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.record_payment(
  p_business_id uuid,
  p_order_id uuid,
  p_kind text,
  p_method text,
  p_amount numeric,
  p_reference text,
  p_client_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_ord public.orders%ROWTYPE;
  v_new_paid numeric(14,2);
  v_new_ref numeric(14,2);
  v_pay_status text;
BEGIN
  IF p_kind = 'refund' THEN
    PERFORM private.require_permission(p_business_id, 'orders.refund');
  ELSE
    PERFORM private.require_permission(p_business_id, 'payments.record');
  END IF;

  SELECT * INTO v_ord FROM public.orders WHERE business_id = p_business_id AND id = p_order_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  IF p_kind = 'payment' THEN
    IF v_ord.amount_paid - v_ord.amount_refunded + p_amount > v_ord.grand_total THEN
      RAISE EXCEPTION 'OVERPAYMENT' USING ERRCODE = 'P0001';
    END IF;
    v_new_paid := v_ord.amount_paid + p_amount;
    v_new_ref := v_ord.amount_refunded;
  ELSIF p_kind = 'refund' THEN
    IF p_amount > v_ord.amount_paid - v_ord.amount_refunded THEN
      RAISE EXCEPTION 'OVER_REFUND' USING ERRCODE = 'P0001';
    END IF;
    v_new_paid := v_ord.amount_paid;
    v_new_ref := v_ord.amount_refunded + p_amount;
  ELSE
    RAISE EXCEPTION 'INVALID_PAYMENT_KIND' USING ERRCODE = 'P0001';
  END IF;

  INSERT INTO public.payments (business_id, order_id, kind, method, amount, reference, client_request_id, created_by)
  VALUES (p_business_id, p_order_id, p_kind, p_method, p_amount, p_reference, p_client_request_id, (SELECT auth.uid()));

  v_pay_status := CASE
    WHEN v_new_ref > 0 AND v_new_ref >= v_new_paid THEN 'refunded'
    WHEN v_new_ref > 0 THEN 'partially_refunded'
    WHEN v_new_paid >= v_ord.grand_total THEN 'paid'
    WHEN v_new_paid > 0 THEN 'partial'
    ELSE 'unpaid'
  END;

  UPDATE public.orders
     SET amount_paid = v_new_paid, amount_refunded = v_new_ref, payment_status = v_pay_status
   WHERE id = p_order_id;

  PERFORM private.write_audit_log(p_business_id, 'Payments', 'record_' || p_kind, 'Recorded ' || p_kind || ' of ' || p_amount || ' on ' || v_ord.order_number, 'order', p_order_id, NULL);

  RETURN jsonb_build_object('order_id', p_order_id, 'payment_status', v_pay_status);
END;
$$;
REVOKE ALL ON FUNCTION public.record_payment(uuid, uuid, text, text, numeric, text, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.record_payment(uuid, uuid, text, text, numeric, text, uuid) TO authenticated;
