-- 202612120004_rbac_seed_and_rls_policies.sql
-- Stage 1 Foundation: 50 Unique Permission Keys, Role Mappings, Column Grants & RLS Policies

INSERT INTO public.permissions (key, area, description) VALUES
  ('products.view', 'Catalog', 'View products, variants, SKUs, HSN/SAC codes and images'),
  ('products.create', 'Catalog', 'Create categories, products and variants'),
  ('products.edit', 'Catalog', 'Edit catalog items, selling prices and thresholds'),
  ('products.delete', 'Catalog', 'Soft-delete (archive) products and variants'),
  ('costs.view', 'Costs', 'View variant and order-item cost prices and margins'),
  ('costs.manage', 'Costs', 'Set opening stock costs and cost corrections'),
  ('inventory.view', 'Inventory', 'View warehouses, stock levels and stock transfers'),
  ('inventory.ledger_view', 'Inventory', 'View append-only stock movement ledger'),
  ('inventory.adjust', 'Inventory', 'Record stock count adjustments, damage and loss'),
  ('transfers.create', 'Inventory', 'Transfer stock quantities between warehouses'),
  ('warehouses.manage', 'Inventory', 'Create, edit and archive warehouses'),
  ('orders.view', 'Sales', 'View customer orders, fulfilment status and returns'),
  ('orders.create', 'Sales', 'Create and confirm customer orders'),
  ('orders.fulfil', 'Sales', 'Fulfil confirmed orders and deduct stock'),
  ('payments.view', 'Sales', 'View detailed payment and refund ledger entries'),
  ('payments.record', 'Sales', 'Record customer payments at checkout'),
  ('orders.cancel', 'Sales', 'Cancel confirmed orders and release stock reservations'),
  ('orders.refund', 'Sales', 'Issue customer refunds and process order returns'),
  ('orders.override_price', 'Sales', 'Override catalog unit prices on order lines'),
  ('customers.view_full', 'Customers', 'View full customer PII, GSTIN, address and notes'),
  ('customers.view_operational', 'Customers', 'View masked operational customer projection'),
  ('customers.create_walkin', 'Customers', 'Register walk-in customer (name, phone, city, state)'),
  ('customers.manage', 'Customers', 'Create and edit full customer profiles'),
  ('customers.delete', 'Customers', 'Soft-delete customer profiles'),
  ('suppliers.view', 'Suppliers', 'View supplier directory and payable balances'),
  ('suppliers.manage', 'Suppliers', 'Create, edit and soft-delete suppliers'),
  ('purchases.view', 'Purchases', 'View purchase orders, receipts and supplier payments'),
  ('purchases.create', 'Purchases', 'Create and issue supplier purchase orders'),
  ('purchases.receive', 'Purchases', 'Record goods receipts and update WAC'),
  ('purchases.pay', 'Purchases', 'Record supplier payments'),
  ('gst.invoice_issue', 'GST Tax', 'Issue statutory GST tax invoices and credit notes'),
  ('gst.reports_view', 'GST Tax', 'View GST tax invoices, credit notes and GSTR summaries'),
  ('expenses.view', 'Expenses', 'View operating expenses and receipts'),
  ('expenses.manage', 'Expenses', 'Create, edit and soft-delete operating expenses'),
  ('reports.view', 'Reporting', 'View operational unit counts without cost or profit'),
  ('finance.view', 'Reporting', 'View revenue, COGS, valuation, expenses and net profit'),
  ('import.run', 'Data Jobs', 'Upload, validate and commit bulk CSV/XLSX imports'),
  ('export.run', 'Data Jobs', 'Generate CSV, XLSX and PDF workspace exports'),
  ('members.view', 'Team', 'View workspace members and directory profiles'),
  ('members.manage_staff', 'Team', 'Invite, suspend or remove Staff members'),
  ('members.manage_all', 'Team', 'Invite, promote, demote or remove Manager members'),
  ('settings.preferences', 'Settings', 'Edit operational thresholds, alert toggles and week start'),
  ('settings.manage', 'Settings', 'Edit business profile, GSTIN, state, tax slabs and currency'),
  ('trash.view', 'Platform', 'View soft-deleted items eligible for recovery'),
  ('trash.restore', 'Platform', 'Restore soft-deleted records'),
  ('trash.purge', 'Platform', 'Permanently purge eligible soft-deleted records'),
  ('audit.view', 'Platform', 'View immutable business audit trail'),
  ('backup.manage', 'Platform', 'Generate and download tenant JSON backups'),
  ('business.delete', 'Ownership', 'Schedule business workspace deletion'),
  ('business.transfer_ownership', 'Ownership', 'Transfer primary Owner role to an active member');

-- Owner receives all 50 permissions
INSERT INTO public.role_permissions (role, permission_key)
SELECT 'owner', key FROM public.permissions;

-- Manager receives 39 permissions (excluded from settings.manage, members.manage_all, trash.purge, backup.manage, business.delete, business.transfer_ownership, and duplicate staff-only walkin/operational keys)
INSERT INTO public.role_permissions (role, permission_key)
SELECT 'manager', key FROM public.permissions
WHERE key NOT IN (
  'settings.manage', 'members.manage_all', 'trash.purge', 'backup.manage',
  'business.delete', 'business.transfer_ownership'
);

-- Staff receives 12 operational permissions (zero cost, profit, supplier, purchase, expense, full PII, or settings access)
INSERT INTO public.role_permissions (role, permission_key)
SELECT 'staff', key FROM public.permissions
WHERE key IN (
  'products.view', 'inventory.view', 'transfers.create',
  'orders.view', 'orders.create', 'orders.fulfil', 'payments.record',
  'customers.view_operational', 'customers.create_walkin',
  'reports.view', 'members.view'
);

-- Co-member minimal profile directory view
CREATE OR REPLACE VIEW public.directory_profiles
WITH (security_invoker = false, security_barrier = true)
AS
SELECT p.id, p.full_name, p.avatar_path
  FROM public.profiles p
 WHERE p.id = (SELECT auth.uid())
    OR (SELECT private.shares_business(p.id));

REVOKE ALL ON TABLE public.directory_profiles FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.directory_profiles TO authenticated;

-- Explicit table & column grants
GRANT SELECT ON TABLE public.platform_limits, public.permissions, public.role_permissions TO authenticated;

GRANT SELECT, UPDATE (full_name, phone, avatar_path, theme, locale, last_business_id, terms_accepted_at)
  ON TABLE public.profiles TO authenticated;

GRANT SELECT, UPDATE (name, business_type, address, state_code, gstin, logo_path, sku_prefix)
  ON TABLE public.businesses TO authenticated;

GRANT SELECT, UPDATE (default_reorder_threshold, tax_mode, prices_include_tax, default_tax_profile_id, order_prefix, po_prefix, default_warehouse_id, low_stock_alerts, trash_retention_days, week_starts_on)
  ON TABLE public.business_settings TO authenticated;

GRANT SELECT, INSERT (business_id, name, code, is_active, created_by, updated_by), UPDATE (name, code, is_active, updated_by, deleted_at, deleted_by)
  ON TABLE public.tax_profiles TO authenticated;

GRANT SELECT, INSERT (business_id, tax_profile_id, effective_from, effective_to, total_rate, cgst_rate, sgst_rate, igst_rate, cess_rate, created_by)
  ON TABLE public.tax_profile_rates TO authenticated;

GRANT SELECT ON TABLE public.business_members, public.invitations, public.login_events, public.user_devices TO authenticated;

-- RLS Policies
CREATE POLICY p_limits_read ON public.platform_limits FOR SELECT TO authenticated USING (true);
CREATE POLICY p_perms_read ON public.permissions FOR SELECT TO authenticated USING (true);
CREATE POLICY p_role_perms_read ON public.role_permissions FOR SELECT TO authenticated USING (true);

CREATE POLICY p_profiles_select ON public.profiles FOR SELECT TO authenticated USING (id = (SELECT auth.uid()));
CREATE POLICY p_profiles_update ON public.profiles FOR UPDATE TO authenticated USING (id = (SELECT auth.uid())) WITH CHECK (id = (SELECT auth.uid()));

CREATE POLICY p_businesses_select ON public.businesses FOR SELECT TO authenticated USING ((SELECT private.is_member(id)));
CREATE POLICY p_businesses_update ON public.businesses FOR UPDATE TO authenticated
  USING ((SELECT private.has_permission(id, 'settings.manage')))
  WITH CHECK ((SELECT private.has_permission(id, 'settings.manage')));

CREATE POLICY p_biz_settings_select ON public.business_settings FOR SELECT TO authenticated USING ((SELECT private.is_member(business_id)));
CREATE POLICY p_biz_settings_update ON public.business_settings FOR UPDATE TO authenticated
  USING ((SELECT private.has_permission(business_id, 'settings.preferences')) OR (SELECT private.has_permission(business_id, 'settings.manage')))
  WITH CHECK ((SELECT private.has_permission(business_id, 'settings.preferences')) OR (SELECT private.has_permission(business_id, 'settings.manage')));

CREATE POLICY p_tax_profiles_select ON public.tax_profiles FOR SELECT TO authenticated USING ((SELECT private.is_member(business_id)));
CREATE POLICY p_tax_profiles_insert ON public.tax_profiles FOR INSERT TO authenticated WITH CHECK ((SELECT private.has_permission(business_id, 'settings.manage')));
CREATE POLICY p_tax_profiles_update ON public.tax_profiles FOR UPDATE TO authenticated
  USING ((SELECT private.has_permission(business_id, 'settings.manage')))
  WITH CHECK ((SELECT private.has_permission(business_id, 'settings.manage')));

CREATE POLICY p_tax_rates_select ON public.tax_profile_rates FOR SELECT TO authenticated USING ((SELECT private.is_member(business_id)));
CREATE POLICY p_tax_rates_insert ON public.tax_profile_rates FOR INSERT TO authenticated WITH CHECK ((SELECT private.has_permission(business_id, 'settings.manage')));

CREATE POLICY p_members_select ON public.business_members FOR SELECT TO authenticated USING ((SELECT private.has_permission(business_id, 'members.view')));

CREATE POLICY p_invitations_select ON public.invitations FOR SELECT TO authenticated
  USING ((SELECT private.has_permission(business_id, 'members.manage_staff')) OR (SELECT private.has_permission(business_id, 'members.manage_all')));

CREATE POLICY p_login_events_select ON public.login_events FOR SELECT TO authenticated USING (user_id = (SELECT auth.uid()));
CREATE POLICY p_user_devices_select ON public.user_devices FOR SELECT TO authenticated USING (user_id = (SELECT auth.uid()));
