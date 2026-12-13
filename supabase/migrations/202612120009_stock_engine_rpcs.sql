-- 202612120009_stock_engine_rpcs.sql
-- Stage 2: Atomic Stock Change Engine & Opening Stock / Stock Adjustment RPCs

CREATE OR REPLACE FUNCTION private.apply_stock_change(
  p_business_id uuid,
  p_variant_id uuid,
  p_warehouse_id uuid,
  p_on_hand_delta int,
  p_reserved_delta int,
  p_movement_type text,
  p_reference_type text DEFAULT NULL,
  p_reference_id uuid DEFAULT NULL,
  p_reason_code text DEFAULT NULL,
  p_note text DEFAULT NULL
)
RETURNS int
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := (SELECT auth.uid());
  v_new_on_hand int;
BEGIN
  IF p_on_hand_delta > 0 OR p_reserved_delta > 0 THEN
    INSERT INTO public.stock_levels (business_id, variant_id, warehouse_id, on_hand, reserved, last_received_at)
    VALUES (
      p_business_id, p_variant_id, p_warehouse_id, 0, 0,
      CASE WHEN p_movement_type IN ('opening', 'purchase_receipt') THEN pg_catalog.now() ELSE NULL END
    )
    ON CONFLICT (variant_id, warehouse_id) DO NOTHING;
  END IF;

  UPDATE public.stock_levels
     SET on_hand = on_hand + p_on_hand_delta,
         reserved = reserved + p_reserved_delta,
         last_received_at = CASE WHEN p_movement_type IN ('opening', 'purchase_receipt') THEN pg_catalog.now() ELSE last_received_at END,
         updated_at = pg_catalog.now()
   WHERE business_id = p_business_id
     AND variant_id = p_variant_id
     AND warehouse_id = p_warehouse_id
     AND on_hand + p_on_hand_delta >= 0
     AND reserved + p_reserved_delta >= 0
     AND (on_hand + p_on_hand_delta) - (reserved + p_reserved_delta) >= 0
  RETURNING on_hand INTO v_new_on_hand;

  IF NOT FOUND THEN
    IF p_on_hand_delta < 0 THEN
      RAISE EXCEPTION 'RESERVED_STOCK_CONFLICT_OR_INSUFFICIENT_STOCK' USING ERRCODE = 'P0001';
    ELSE
      RAISE EXCEPTION 'INSUFFICIENT_STOCK' USING ERRCODE = 'P0001';
    END IF;
  END IF;

  IF p_on_hand_delta <> 0 THEN
    INSERT INTO public.stock_movements (
      business_id, variant_id, warehouse_id, movement_type, quantity_delta, on_hand_after,
      reason_code, note, reference_type, reference_id, actor_id
    ) VALUES (
      p_business_id, p_variant_id, p_warehouse_id, p_movement_type, p_on_hand_delta, v_new_on_hand,
      p_reason_code, p_note, p_reference_type, p_reference_id, v_uid
    );
  END IF;

  RETURN v_new_on_hand;
END;
$$;
REVOKE ALL ON FUNCTION private.apply_stock_change(uuid, uuid, uuid, int, int, text, text, uuid, text, text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.set_opening_stock(
  p_business_id uuid,
  p_variant_id uuid,
  p_warehouse_id uuid,
  p_quantity int,
  p_unit_cost numeric,
  p_idempotency_key uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := (SELECT auth.uid());
  v_new_on_hand int;
BEGIN
  PERFORM private.require_permission(p_business_id, 'costs.manage');

  IF p_quantity <= 0 OR p_unit_cost < 0 THEN
    RAISE EXCEPTION 'INVALID_OPENING_STOCK_PARAMETERS' USING ERRCODE = 'P0001';
  END IF;

  IF EXISTS (SELECT 1 FROM public.stock_levels WHERE business_id = p_business_id AND variant_id = p_variant_id AND warehouse_id = p_warehouse_id) THEN
    RAISE EXCEPTION 'OPENING_STOCK_ALREADY_EXISTS' USING ERRCODE = 'P0001';
  END IF;

  v_new_on_hand := private.apply_stock_change(p_business_id, p_variant_id, p_warehouse_id, p_quantity, 0, 'opening', 'opening_stock', p_variant_id, 'opening', 'Initial opening stock');

  INSERT INTO public.variant_costs (variant_id, business_id, cost_price, last_purchase_cost, updated_by)
  VALUES (p_variant_id, p_business_id, p_unit_cost, p_unit_cost, v_uid)
  ON CONFLICT (variant_id) DO UPDATE
    SET cost_price = EXCLUDED.cost_price, last_purchase_cost = EXCLUDED.last_purchase_cost, updated_at = pg_catalog.now(), updated_by = v_uid;

  PERFORM private.write_audit_log(p_business_id, 'Inventory', 'set_opening_stock', 'Recorded opening stock (' || p_quantity || ' units)', 'product_variant', p_variant_id, NULL);

  RETURN jsonb_build_object('variant_id', p_variant_id, 'warehouse_id', p_warehouse_id, 'on_hand', v_new_on_hand);
END;
$$;
REVOKE ALL ON FUNCTION public.set_opening_stock(uuid, uuid, uuid, int, numeric, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.set_opening_stock(uuid, uuid, uuid, int, numeric, uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.adjust_stock(
  p_business_id uuid,
  p_variant_id uuid,
  p_warehouse_id uuid,
  p_quantity_delta int,
  p_reason_code text,
  p_note text,
  p_idempotency_key uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_new_on_hand int;
  v_mov_type text;
BEGIN
  PERFORM private.require_permission(p_business_id, 'inventory.adjust');

  IF p_quantity_delta = 0 OR p_reason_code NOT IN ('count_correction', 'damage', 'loss_theft', 'found', 'other') THEN
    RAISE EXCEPTION 'INVALID_ADJUSTMENT_PARAMETERS' USING ERRCODE = 'P0001';
  END IF;

  IF p_reason_code = 'other' AND length(trim(COALESCE(p_note, ''))) = 0 THEN
    RAISE EXCEPTION 'NOTE_REQUIRED_FOR_OTHER_REASON' USING ERRCODE = 'P0001';
  END IF;

  v_mov_type := CASE WHEN p_reason_code = 'damage' THEN 'damage' WHEN p_reason_code = 'count_correction' THEN 'correction' ELSE 'adjustment' END;
  v_new_on_hand := private.apply_stock_change(p_business_id, p_variant_id, p_warehouse_id, p_quantity_delta, 0, v_mov_type, 'manual_adjustment', p_variant_id, p_reason_code, p_note);

  PERFORM private.write_audit_log(p_business_id, 'Inventory', 'adjust_stock', 'Adjusted stock by ' || p_quantity_delta || ' (' || p_reason_code || ')', 'product_variant', p_variant_id, NULL);

  RETURN jsonb_build_object('variant_id', p_variant_id, 'warehouse_id', p_warehouse_id, 'on_hand', v_new_on_hand);
END;
$$;
REVOKE ALL ON FUNCTION public.adjust_stock(uuid, uuid, uuid, int, text, text, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.adjust_stock(uuid, uuid, uuid, int, text, text, uuid) TO authenticated;
