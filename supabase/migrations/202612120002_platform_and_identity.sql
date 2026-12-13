-- 202612120002_platform_and_identity.sql
-- Stage 1 Foundation: 15 Core Identity, Multi-Tenancy, Tax Profile & Sequence Tables

CREATE TABLE public.platform_limits (
  key text PRIMARY KEY,
  value_int int NOT NULL CHECK (value_int > 0),
  description text NOT NULL
);

INSERT INTO public.platform_limits (key, value_int, description) VALUES
  ('max_businesses_per_user', 5, 'Maximum active workspaces owned or joined per user in v1'),
  ('max_members_per_business', 25, 'Default maximum active members per business workspace'),
  ('max_import_rows_per_job', 10000, 'Maximum rows accepted in a single bulk import job'),
  ('max_export_rows_per_job', 50000, 'Maximum rows exported in a single export job');

CREATE TABLE public.businesses (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 120),
  business_type text NOT NULL CHECK (business_type IN ('small_boutique', 'independent_store', 'online_seller', 'multi_location_brand')),
  country_code char(2) NOT NULL CHECK (country_code ~ '^[A-Z]{2}$'),
  currency char(3) NOT NULL CHECK (currency IN ('INR', 'USD', 'GBP', 'EUR', 'CAD', 'AUD')),
  timezone text NOT NULL,
  address text NULL,
  state_code char(2) NULL CHECK (state_code ~ '^[0-9]{2}$'),
  gstin text NULL CHECK (gstin ~ '^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z]{1}[1-9A-Z]{1}Z[0-9A-Z]{1}$'),
  logo_path text NULL,
  sku_prefix text NOT NULL CHECK (sku_prefix ~ '^[A-Z0-9]{2,6}$'),
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'suspended', 'pending_deletion')),
  plan text NOT NULL DEFAULT 'free',
  max_members_override int NULL CHECK (max_members_override > 0),
  currency_locked_at timestamptz NULL,
  created_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  deleted_at timestamptz NULL,
  deleted_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT
);

CREATE TABLE public.profiles (
  id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  full_name text NOT NULL CHECK (length(trim(full_name)) BETWEEN 1 AND 120),
  email extensions.citext NULL,
  phone text NULL,
  avatar_path text NULL,
  theme text NOT NULL DEFAULT 'light' CHECK (theme IN ('light', 'dark', 'system')),
  locale text NOT NULL DEFAULT 'en',
  last_business_id uuid NULL REFERENCES public.businesses(id) ON DELETE SET NULL,
  terms_accepted_at timestamptz NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);

CREATE TABLE public.tax_profiles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  name text NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 100),
  code text NOT NULL CHECK (code ~ '^[A-Z0-9_-]{2,24}$'),
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  created_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  updated_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  deleted_at timestamptz NULL,
  deleted_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  UNIQUE (business_id, id),
  UNIQUE (business_id, code)
);

CREATE TABLE public.tax_profile_rates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  tax_profile_id uuid NOT NULL,
  effective_from date NOT NULL,
  effective_to date NULL,
  total_rate numeric(6,3) NOT NULL CHECK (total_rate BETWEEN 0 AND 100),
  cgst_rate numeric(6,3) NOT NULL DEFAULT 0 CHECK (cgst_rate >= 0),
  sgst_rate numeric(6,3) NOT NULL DEFAULT 0 CHECK (sgst_rate >= 0),
  igst_rate numeric(6,3) NOT NULL DEFAULT 0 CHECK (igst_rate >= 0),
  cess_rate numeric(6,3) NOT NULL DEFAULT 0 CHECK (cess_rate >= 0),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  created_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  UNIQUE (business_id, id),
  FOREIGN KEY (business_id, tax_profile_id) REFERENCES public.tax_profiles(business_id, id) ON DELETE RESTRICT,
  CHECK (effective_to IS NULL OR effective_to > effective_from),
  CHECK (
    (cgst_rate + sgst_rate + cess_rate = total_rate AND igst_rate = 0)
    OR (igst_rate + cess_rate = total_rate AND cgst_rate = 0 AND sgst_rate = 0)
    OR total_rate = 0
  ),
  EXCLUDE USING gist (
    business_id WITH =,
    tax_profile_id WITH =,
    daterange(effective_from, COALESCE(effective_to, 'infinity'::date), '[)') WITH &&
  )
);

CREATE TABLE public.business_settings (
  business_id uuid PRIMARY KEY REFERENCES public.businesses(id) ON DELETE RESTRICT,
  default_reorder_threshold int NOT NULL DEFAULT 10 CHECK (default_reorder_threshold >= 0),
  tax_mode text NOT NULL DEFAULT 'none' CHECK (tax_mode IN ('none', 'single_rate', 'india_gst')),
  prices_include_tax boolean NOT NULL DEFAULT false,
  default_tax_profile_id uuid NULL,
  costing_method text NOT NULL DEFAULT 'weighted_average' CHECK (costing_method = 'weighted_average'),
  order_prefix text NOT NULL DEFAULT 'ORD' CHECK (order_prefix ~ '^[A-Z0-9]{2,8}$'),
  po_prefix text NOT NULL DEFAULT 'PO' CHECK (po_prefix ~ '^[A-Z0-9]{2,8}$'),
  default_warehouse_id uuid NULL,
  low_stock_alerts boolean NOT NULL DEFAULT true,
  trash_retention_days int NOT NULL DEFAULT 30 CHECK (trash_retention_days BETWEEN 7 AND 365),
  week_starts_on smallint NOT NULL DEFAULT 1 CHECK (week_starts_on BETWEEN 0 AND 6),
  row_version int NOT NULL DEFAULT 1,
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, default_tax_profile_id) REFERENCES public.tax_profiles(business_id, id) ON DELETE RESTRICT
);

CREATE TABLE public.business_members (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  role text NOT NULL CHECK (role IN ('owner', 'manager', 'staff')),
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'suspended', 'removed')),
  invited_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  joined_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  created_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  updated_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  UNIQUE (business_id, id),
  UNIQUE (business_id, user_id)
);

CREATE TABLE public.permissions (
  key text PRIMARY KEY,
  area text NOT NULL,
  description text NOT NULL
);

CREATE TABLE public.role_permissions (
  role text NOT NULL CHECK (role IN ('owner', 'manager', 'staff')),
  permission_key text NOT NULL REFERENCES public.permissions(key) ON DELETE RESTRICT,
  PRIMARY KEY (role, permission_key)
);

CREATE TABLE public.invitations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  email extensions.citext NOT NULL,
  role text NOT NULL CHECK (role IN ('manager', 'staff')),
  token_hash text NOT NULL UNIQUE,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'accepted', 'revoked', 'expired')),
  expires_at timestamptz NOT NULL DEFAULT (pg_catalog.now() + interval '7 days'),
  invited_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  accepted_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  accepted_at timestamptz NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  created_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  updated_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  UNIQUE (business_id, id)
);

CREATE UNIQUE INDEX invitations_pending_unique_idx
  ON public.invitations (business_id, email)
  WHERE status = 'pending';

CREATE TABLE public.login_events (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  event text NOT NULL CHECK (event IN ('sign_in', 'sign_out', 'sign_in_failed', 'password_changed', 'mfa_enrolled', 'sessions_revoked')),
  method text NULL,
  success boolean NOT NULL,
  ip inet NULL,
  user_agent text NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);

CREATE TABLE public.user_devices (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  device_label text NULL,
  ip inet NULL,
  first_seen_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  last_seen_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  revoked_at timestamptz NULL
);

CREATE TABLE public.document_sequences (
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  doc_type text NOT NULL CHECK (doc_type IN ('order', 'purchase_order', 'transfer', 'receipt', 'return')),
  next_value bigint NOT NULL DEFAULT 1 CHECK (next_value >= 1),
  PRIMARY KEY (business_id, doc_type)
);

-- Enable RLS and revoke default grants on all Stage 1 tables
DO $$
DECLARE
  t text;
BEGIN
  FOREACH t IN ARRAY ARRAY[
    'platform_limits','businesses','profiles','tax_profiles','tax_profile_rates',
    'business_settings','business_members','permissions','role_permissions',
    'invitations','login_events','user_devices','document_sequences'
  ]
  LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON TABLE public.%I FROM PUBLIC, anon, authenticated', t);
  END LOOP;
END $$;
