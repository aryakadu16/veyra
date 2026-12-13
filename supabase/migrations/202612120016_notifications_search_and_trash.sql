-- 202612120016_notifications_search_and_trash.sql
-- Stage 6: Deduplicated Notifications, Global Search RPC (pg_trgm) & Trash / Recovery View + RPCs

CREATE TABLE public.notifications (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  type text NOT NULL CHECK (type IN ('low_stock', 'out_of_stock', 'order', 'purchase', 'transfer', 'import_export', 'system')),
  severity text NOT NULL DEFAULT 'info' CHECK (severity IN ('info', 'warning', 'critical')),
  title text NOT NULL,
  body text NULL,
  entity_type text NULL,
  entity_id uuid NULL,
  dedupe_key text NULL,
  read_at timestamptz NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  UNIQUE (business_id, id)
);

CREATE UNIQUE INDEX notifications_user_unread_dedupe_idx
  ON public.notifications (user_id, dedupe_key)
  WHERE read_at IS NULL AND dedupe_key IS NOT NULL;

CREATE TABLE public.notification_preferences (
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  in_app_low_stock boolean NOT NULL DEFAULT true,
  in_app_orders boolean NOT NULL DEFAULT true,
  in_app_purchases boolean NOT NULL DEFAULT true,
  email_digest boolean NOT NULL DEFAULT false,
  digest_frequency text NOT NULL DEFAULT 'daily' CHECK (digest_frequency IN ('daily', 'weekly')),
  sms_alerts boolean NOT NULL DEFAULT false,
  PRIMARY KEY (business_id, user_id)
);

ALTER TABLE public.notifications ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.notification_preferences ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.notifications, public.notification_preferences FROM PUBLIC, anon, authenticated;

GRANT SELECT, UPDATE (read_at) ON TABLE public.notifications TO authenticated;
GRANT SELECT, INSERT (business_id, user_id, in_app_low_stock, in_app_orders, in_app_purchases, email_digest, digest_frequency, sms_alerts),
      UPDATE (in_app_low_stock, in_app_orders, in_app_purchases, email_digest, digest_frequency, sms_alerts)
  ON TABLE public.notification_preferences TO authenticated;

CREATE POLICY p_notif_sel ON public.notifications FOR SELECT TO authenticated USING (user_id = (SELECT auth.uid()) AND (SELECT private.is_member(business_id)));
CREATE POLICY p_notif_upd ON public.notifications FOR UPDATE TO authenticated USING (user_id = (SELECT auth.uid())) WITH CHECK (user_id = (SELECT auth.uid()));

CREATE POLICY p_npref_sel ON public.notification_preferences FOR SELECT TO authenticated USING (user_id = (SELECT auth.uid()) AND (SELECT private.is_member(business_id)));
CREATE POLICY p_npref_ins ON public.notification_preferences FOR INSERT TO authenticated WITH CHECK (user_id = (SELECT auth.uid()) AND (SELECT private.is_member(business_id)));
CREATE POLICY p_npref_upd ON public.notification_preferences FOR UPDATE TO authenticated USING (user_id = (SELECT auth.uid())) WITH CHECK (user_id = (SELECT auth.uid()));

-- Trigram search indexes for fast tenant-scoped global search
CREATE INDEX products_name_trgm_idx ON public.products USING gin (name extensions.gin_trgm_ops);
CREATE INDEX variants_sku_trgm_idx ON public.product_variants USING gin (sku extensions.gin_trgm_ops);
CREATE INDEX orders_num_trgm_idx ON public.orders USING gin (order_number extensions.gin_trgm_ops);
CREATE INDEX customers_name_trgm_idx ON public.customers USING gin (name extensions.gin_trgm_ops);

-- Permission-aware Global Search RPC (respects Staff PII & supplier boundaries)
CREATE OR REPLACE FUNCTION public.global_search(p_business_id uuid, p_query text)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_q text := trim(COALESCE(p_query, ''));
  v_products jsonb := '[]'::jsonb;
  v_orders jsonb := '[]'::jsonb;
  v_customers jsonb := '[]'::jsonb;
  v_suppliers jsonb := '[]'::jsonb;
BEGIN
  IF NOT private.is_member(p_business_id) THEN
    RAISE EXCEPTION 'Permission denied' USING ERRCODE = '42501';
  END IF;

  IF length(v_q) < 2 THEN
    RETURN jsonb_build_object('products', v_products, 'orders', v_orders, 'customers', v_customers, 'suppliers', v_suppliers);
  END IF;

  IF private.has_permission(p_business_id, 'products.view') THEN
    SELECT COALESCE(jsonb_agg(jsonb_build_object('id', p.id, 'variant_id', pv.id, 'name', p.name, 'sku', pv.sku, 'selling_price', pv.selling_price)), '[]'::jsonb)
      INTO v_products
      FROM public.product_variants pv
      JOIN public.products p ON p.business_id = pv.business_id AND p.id = pv.product_id
     WHERE pv.business_id = p_business_id AND pv.deleted_at IS NULL AND p.deleted_at IS NULL
       AND (p.name ILIKE '%' || v_q || '%' OR pv.sku ILIKE '%' || v_q || '%')
     LIMIT 8;
  END IF;

  IF private.has_permission(p_business_id, 'orders.view') THEN
    SELECT COALESCE(jsonb_agg(jsonb_build_object('id', o.id, 'order_number', o.order_number, 'customer_name', o.customer_name, 'status', o.status, 'grand_total', o.grand_total)), '[]'::jsonb)
      INTO v_orders
      FROM public.orders o
     WHERE o.business_id = p_business_id AND o.deleted_at IS NULL
       AND (o.order_number ILIKE '%' || v_q || '%' OR o.customer_name ILIKE '%' || v_q || '%')
     LIMIT 8;
  END IF;

  IF private.has_permission(p_business_id, 'customers.view_full') THEN
    SELECT COALESCE(jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'city', c.city, 'email', c.email)), '[]'::jsonb)
      INTO v_customers
      FROM public.customers c
     WHERE c.business_id = p_business_id AND c.deleted_at IS NULL
       AND (c.name ILIKE '%' || v_q || '%' OR COALESCE(c.email::text, '') ILIKE '%' || v_q || '%')
     LIMIT 6;
  ELSIF private.has_permission(p_business_id, 'customers.view_operational') THEN
    SELECT COALESCE(jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'city', c.city)), '[]'::jsonb)
      INTO v_customers
      FROM public.customers c
     WHERE c.business_id = p_business_id AND c.deleted_at IS NULL
       AND c.name ILIKE '%' || v_q || '%'
     LIMIT 6;
  END IF;

  IF private.has_permission(p_business_id, 'suppliers.view') THEN
    SELECT COALESCE(jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'category', s.category)), '[]'::jsonb)
      INTO v_suppliers
      FROM public.suppliers s
     WHERE s.business_id = p_business_id AND s.deleted_at IS NULL
       AND s.name ILIKE '%' || v_q || '%'
     LIMIT 6;
  END IF;

  RETURN jsonb_build_object('products', v_products, 'orders', v_orders, 'customers', v_customers, 'suppliers', v_suppliers);
END;
$$;
REVOKE ALL ON FUNCTION public.global_search(uuid, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.global_search(uuid, text) TO authenticated;

-- Unified Trash / Archive View (security_invoker = true, filtered by underlying RLS)
CREATE OR REPLACE VIEW public.trash_items
WITH (security_invoker = true, security_barrier = true)
AS
SELECT business_id, id, 'product'::text AS entity_type, name AS display_name, deleted_at, true AS recoverable
  FROM public.products WHERE deleted_at IS NOT NULL
UNION ALL
SELECT business_id, id, 'customer'::text AS entity_type, name AS display_name, deleted_at, true AS recoverable
  FROM public.customers WHERE deleted_at IS NOT NULL
UNION ALL
SELECT business_id, id, 'supplier'::text AS entity_type, name AS display_name, deleted_at, true AS recoverable
  FROM public.suppliers WHERE deleted_at IS NOT NULL
UNION ALL
SELECT business_id, id, 'warehouse'::text AS entity_type, name AS display_name, deleted_at, true AS recoverable
  FROM public.warehouses WHERE deleted_at IS NOT NULL
UNION ALL
SELECT business_id, id, 'expense'::text AS entity_type, COALESCE(description, vendor, 'Expense') AS display_name, deleted_at, true AS recoverable
  FROM public.expenses WHERE deleted_at IS NOT NULL;

REVOKE ALL ON TABLE public.trash_items FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.trash_items TO authenticated;

CREATE OR REPLACE FUNCTION public.restore_item(p_business_id uuid, p_entity_type text, p_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  PERFORM private.require_permission(p_business_id, 'trash.restore');

  IF p_entity_type = 'product' THEN
    UPDATE public.products SET deleted_at = NULL, deleted_by = NULL WHERE business_id = p_business_id AND id = p_id;
  ELSIF p_entity_type = 'customer' THEN
    UPDATE public.customers SET deleted_at = NULL, deleted_by = NULL WHERE business_id = p_business_id AND id = p_id;
  ELSIF p_entity_type = 'supplier' THEN
    UPDATE public.suppliers SET deleted_at = NULL, deleted_by = NULL WHERE business_id = p_business_id AND id = p_id;
  ELSIF p_entity_type = 'warehouse' THEN
    UPDATE public.warehouses SET deleted_at = NULL, deleted_by = NULL WHERE business_id = p_business_id AND id = p_id;
  ELSIF p_entity_type = 'expense' THEN
    UPDATE public.expenses SET deleted_at = NULL, deleted_by = NULL WHERE business_id = p_business_id AND id = p_id;
  ELSE
    RAISE EXCEPTION 'UNSUPPORTED_TRASH_ENTITY' USING ERRCODE = 'P0001';
  END IF;

  PERFORM private.write_audit_log(p_business_id, 'Trash', 'restore_item', 'Restored ' || p_entity_type || ' from archive', p_entity_type, p_id, NULL);
END;
$$;
REVOKE ALL ON FUNCTION public.restore_item(uuid, text, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.restore_item(uuid, text, uuid) TO authenticated;
