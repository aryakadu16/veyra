-- 202612120015_finance_analytics_and_currency_reset.sql
-- Stage 5: Idempotent Daily Metrics Recompute Engine, Permission-Aware Reporting RPCs,
--          and Stage 5 reset_unposted_workspace_currency()

CREATE OR REPLACE FUNCTION private.recompute_daily_metrics(p_business_id uuid, p_local_date date)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_tz text;
  v_orders int := 0;
  v_units int := 0;
  v_gross numeric(14,2) := 0;
  v_disc numeric(14,2) := 0;
  v_ref_rev numeric(14,2) := 0;
  v_net_rev numeric(14,2) := 0;
  v_tax numeric(14,2) := 0;
  v_cogs numeric(14,2) := 0;
  v_exp numeric(14,2) := 0;
  v_pay_col numeric(14,2) := 0;
  v_ref_paid numeric(14,2) := 0;
  v_sup_paid numeric(14,2) := 0;
  v_pur_rec numeric(14,2) := 0;
BEGIN
  SELECT timezone INTO v_tz FROM public.businesses WHERE id = p_business_id;
  IF NOT FOUND THEN
    RETURN;
  END IF;

  SELECT count(DISTINCT o.id),
         COALESCE(SUM(oi.fulfilled_qty), 0),
         COALESCE(SUM(oi.fulfilled_qty * oi.unit_price), 0),
         COALESCE(SUM(oi.discount_amount), 0),
         COALESCE(SUM(oi.estimated_tax_total), 0),
         COALESCE(SUM(oi.fulfilled_qty * COALESCE(oic.unit_cost, 0)), 0)
    INTO v_orders, v_units, v_gross, v_disc, v_tax, v_cogs
    FROM public.orders o
    JOIN public.order_items oi ON oi.business_id = o.business_id AND oi.order_id = o.id
    LEFT JOIN public.order_item_costs oic ON oic.business_id = oi.business_id AND oic.order_item_id = oi.id
   WHERE o.business_id = p_business_id
     AND o.status = 'fulfilled'
     AND (o.fulfilled_at AT TIME ZONE v_tz)::date = p_local_date;

  SELECT COALESCE(SUM(revenue_reversed), 0)
    INTO v_ref_rev
    FROM public.order_returns
   WHERE business_id = p_business_id
     AND (returned_at AT TIME ZONE v_tz)::date = p_local_date;

  SELECT COALESCE(SUM(amount), 0)
    INTO v_exp
    FROM public.expenses
   WHERE business_id = p_business_id
     AND deleted_at IS NULL
     AND expense_date = p_local_date;

  SELECT COALESCE(SUM(CASE WHEN kind = 'payment' THEN amount ELSE 0 END), 0),
         COALESCE(SUM(CASE WHEN kind = 'refund' THEN amount ELSE 0 END), 0)
    INTO v_pay_col, v_ref_paid
    FROM public.payments
   WHERE business_id = p_business_id
     AND (paid_at AT TIME ZONE v_tz)::date = p_local_date;

  SELECT COALESCE(SUM(amount), 0)
    INTO v_sup_paid
    FROM public.supplier_payments
   WHERE business_id = p_business_id
     AND (paid_at AT TIME ZONE v_tz)::date = p_local_date;

  SELECT COALESCE(SUM(gri.quantity * gri.unit_cost), 0)
    INTO v_pur_rec
    FROM public.goods_receipts gr
    JOIN public.goods_receipt_items gri ON gri.business_id = gr.business_id AND gri.receipt_id = gr.id
   WHERE gr.business_id = p_business_id
     AND (gr.received_at AT TIME ZONE v_tz)::date = p_local_date;

  v_net_rev := GREATEST(0, v_gross - v_disc - v_ref_rev);

  DELETE FROM public.daily_metrics WHERE business_id = p_business_id AND local_date = p_local_date;

  INSERT INTO public.daily_metrics (
    business_id, local_date, orders_fulfilled, units_sold, gross_sales, discounts,
    refunds_revenue, net_revenue, tax_collected, cogs, gross_profit, expenses_total,
    net_profit, payments_collected, refunds_paid, supplier_payments, purchases_received_value, computed_at
  ) VALUES (
    p_business_id, p_local_date, v_orders, v_units, v_gross, v_disc,
    v_ref_rev, v_net_rev, v_tax, v_cogs, (v_net_rev - v_cogs), v_exp,
    (v_net_rev - v_cogs - v_exp), v_pay_col, v_ref_paid, v_sup_paid, v_pur_rec, pg_catalog.now()
  );
END;
$$;
REVOKE ALL ON FUNCTION private.recompute_daily_metrics(uuid, date) FROM PUBLIC, anon, authenticated;

-- Permission-aware Dashboard Summary RPC (omits cost/profit/valuation for Staff)
CREATE OR REPLACE FUNCTION public.dashboard_summary(p_business_id uuid, p_days int DEFAULT 30)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_can_finance boolean := private.has_permission(p_business_id, 'finance.view');
  v_can_costs boolean := private.has_permission(p_business_id, 'costs.view');
  v_rev numeric(14,2) := 0;
  v_profit numeric(14,2) := 0;
  v_val numeric(14,4) := 0;
  v_orders int := 0;
  v_pending int := 0;
BEGIN
  IF NOT v_can_finance THEN
    PERFORM private.require_permission(p_business_id, 'reports.view');
  END IF;

  SELECT count(*) FILTER (WHERE status = 'fulfilled'),
         count(*) FILTER (WHERE status = 'confirmed')
    INTO v_orders, v_pending
    FROM public.orders
   WHERE business_id = p_business_id;

  IF v_can_finance THEN
    SELECT COALESCE(SUM(net_revenue), 0), COALESCE(SUM(net_profit), 0)
      INTO v_rev, v_profit
      FROM public.daily_metrics
     WHERE business_id = p_business_id
       AND local_date >= (CURRENT_DATE - GREATEST(1, p_days));
  END IF;

  IF v_can_costs THEN
    SELECT COALESCE(SUM(sl.on_hand * vc.cost_price), 0)
      INTO v_val
      FROM public.stock_levels sl
      JOIN public.variant_costs vc ON vc.business_id = sl.business_id AND vc.variant_id = sl.variant_id
     WHERE sl.business_id = p_business_id;
  END IF;

  RETURN jsonb_build_object(
    'orders_fulfilled', v_orders,
    'orders_pending', v_pending,
    'net_revenue', CASE WHEN v_can_finance THEN v_rev ELSE NULL END,
    'net_profit', CASE WHEN v_can_finance THEN v_profit ELSE NULL END,
    'inventory_valuation', CASE WHEN v_can_costs THEN round(v_val, 2) ELSE NULL END
  );
END;
$$;
REVOKE ALL ON FUNCTION public.dashboard_summary(uuid, int) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.dashboard_summary(uuid, int) TO authenticated;

-- Stage 5 Currency Reset RPC (Phase 2.6/2.7: Owner-only, local/staging fail-closed, parent-first FOR UPDATE,
-- voids uncommitted drafts, blocks if any committed/posted records exist)
CREATE OR REPLACE FUNCTION public.reset_unposted_workspace_currency(
  p_business_id uuid,
  p_new_currency char(3),
  p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := (SELECT auth.uid());
  v_env text := private.get_runtime_env();
  v_old_currency char(3);
BEGIN
  PERFORM private.require_permission(p_business_id, 'settings.manage');

  IF v_env NOT IN ('local', 'staging') THEN
    RAISE EXCEPTION 'CURRENCY_RESET_FORBIDDEN_IN_PRODUCTION' USING ERRCODE = '42501';
  END IF;

  -- Parent-first lock on businesses row
  SELECT currency INTO v_old_currency
    FROM public.businesses
   WHERE id = p_business_id
   FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  -- Block if any committed or posted financial/inventory record exists
  IF EXISTS (SELECT 1 FROM public.orders WHERE business_id = p_business_id AND status IN ('confirmed', 'fulfilled', 'cancelled'))
     OR EXISTS (SELECT 1 FROM public.purchase_orders WHERE business_id = p_business_id AND status IN ('ordered', 'partially_received', 'received', 'cancelled'))
     OR EXISTS (SELECT 1 FROM public.payments WHERE business_id = p_business_id)
     OR EXISTS (SELECT 1 FROM public.order_returns WHERE business_id = p_business_id)
     OR EXISTS (SELECT 1 FROM public.goods_receipts WHERE business_id = p_business_id)
     OR EXISTS (SELECT 1 FROM public.supplier_payments WHERE business_id = p_business_id)
     OR EXISTS (SELECT 1 FROM public.expenses WHERE business_id = p_business_id)
     OR EXISTS (SELECT 1 FROM public.stock_movements WHERE business_id = p_business_id)
  THEN
    RAISE EXCEPTION 'CURRENCY_LOCKED_COMMITTED_RECORDS' USING ERRCODE = 'P0001';
  END IF;

  -- Explicitly void any uncommitted draft orders or draft POs so stale draft currency prices cannot persist
  UPDATE public.orders
     SET status = 'cancelled', cancelled_at = pg_catalog.now(), cancel_reason = 'Voided during non-prod currency reset', updated_by = v_uid
   WHERE business_id = p_business_id AND status = 'draft';

  UPDATE public.purchase_orders
     SET status = 'cancelled', updated_by = v_uid
   WHERE business_id = p_business_id AND status = 'draft';

  UPDATE public.businesses
     SET currency = upper(p_new_currency),
         currency_locked_at = NULL,
         updated_at = pg_catalog.now()
   WHERE id = p_business_id;

  PERFORM private.write_audit_log(
    p_business_id, 'Settings', 'reset_unposted_workspace_currency',
    COALESCE(p_reason, 'Reset unposted workspace currency in ' || v_env),
    'business', p_business_id,
    jsonb_build_object('from', v_old_currency, 'to', upper(p_new_currency), 'env', v_env)
  );

  RETURN jsonb_build_object('business_id', p_business_id, 'currency', upper(p_new_currency), 'currency_locked_at', NULL);
END;
$$;
REVOKE ALL ON FUNCTION public.reset_unposted_workspace_currency(uuid, char, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.reset_unposted_workspace_currency(uuid, char, text) TO authenticated;
