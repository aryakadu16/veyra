-- 202612120003_security_helpers_and_triggers.sql
-- Stage 1 Foundation: Hardened SECURITY DEFINER Helpers (SET search_path = '') & Integrity Triggers

CREATE OR REPLACE FUNCTION private.get_runtime_env()
RETURNS text
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_env text;
BEGIN
  SELECT env_name INTO v_env FROM private.runtime_environment WHERE id = true;
  RETURN COALESCE(v_env, 'production');
END;
$$;
REVOKE ALL ON FUNCTION private.get_runtime_env() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.is_member(p_business_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1
      FROM public.business_members bm
      JOIN public.businesses b ON b.id = bm.business_id
     WHERE bm.business_id = p_business_id
       AND bm.user_id = (SELECT auth.uid())
       AND bm.status = 'active'
       AND b.status = 'active'
       AND b.deleted_at IS NULL
  );
$$;
REVOKE ALL ON FUNCTION private.is_member(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.is_member(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION private.role_in(p_business_id uuid)
RETURNS text
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT bm.role
    FROM public.business_members bm
    JOIN public.businesses b ON b.id = bm.business_id
   WHERE bm.business_id = p_business_id
     AND bm.user_id = (SELECT auth.uid())
     AND bm.status = 'active'
     AND b.status = 'active'
     AND b.deleted_at IS NULL
   LIMIT 1;
$$;
REVOKE ALL ON FUNCTION private.role_in(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.role_in(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION private.has_permission(p_business_id uuid, p_permission text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1
      FROM public.business_members bm
      JOIN public.businesses b ON b.id = bm.business_id
      JOIN public.role_permissions rp ON rp.role = bm.role
     WHERE bm.business_id = p_business_id
       AND bm.user_id = (SELECT auth.uid())
       AND bm.status = 'active'
       AND b.status = 'active'
       AND b.deleted_at IS NULL
       AND rp.permission_key = p_permission
  );
$$;
REVOKE ALL ON FUNCTION private.has_permission(uuid, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.has_permission(uuid, text) TO authenticated;

CREATE OR REPLACE FUNCTION private.require_permission(p_business_id uuid, p_permission text)
RETURNS void
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF p_business_id IS NULL OR NOT private.has_permission(p_business_id, p_permission) THEN
    RAISE EXCEPTION 'Permission denied: %', p_permission USING ERRCODE = '42501';
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION private.require_permission(uuid, text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.shares_business(p_other_user_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1
      FROM public.business_members m1
      JOIN public.business_members m2 ON m2.business_id = m1.business_id
      JOIN public.businesses b ON b.id = m1.business_id
     WHERE m1.user_id = (SELECT auth.uid())
       AND m2.user_id = p_other_user_id
       AND m1.status = 'active'
       AND m2.status = 'active'
       AND b.status = 'active'
       AND b.deleted_at IS NULL
  );
$$;
REVOKE ALL ON FUNCTION private.shares_business(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.shares_business(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION private.try_uuid(p_val text)
RETURNS uuid
LANGUAGE plpgsql
IMMUTABLE
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  RETURN p_val::uuid;
EXCEPTION WHEN OTHERS THEN
  RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION private.try_uuid(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.try_uuid(text) TO authenticated;

CREATE OR REPLACE FUNCTION private.block_ledger_mutation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  RAISE EXCEPTION 'LEDGER_IMMUTABLE: % does not allow %', TG_TABLE_NAME, TG_OP USING ERRCODE = 'P0001';
END;
$$;
REVOKE ALL ON FUNCTION private.block_ledger_mutation() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.set_updated_at()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  NEW.updated_at := pg_catalog.now();
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION private.set_updated_at() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.enforce_business_id_immutable()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NEW.business_id IS DISTINCT FROM OLD.business_id THEN
    RAISE EXCEPTION 'TENANT_IMMUTABLE: business_id cannot be modified' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION private.enforce_business_id_immutable() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.enforce_last_owner()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_remaining int;
BEGIN
  IF OLD.role = 'owner' AND OLD.status = 'active' THEN
    IF TG_OP = 'DELETE' OR NEW.role <> 'owner' OR NEW.status <> 'active' THEN
      SELECT count(*) INTO v_remaining
        FROM public.business_members
       WHERE business_id = OLD.business_id
         AND id <> OLD.id
         AND role = 'owner'
         AND status = 'active';
      IF v_remaining < 1 THEN
        RAISE EXCEPTION 'LAST_OWNER_REQUIRED' USING ERRCODE = 'P0001';
      END IF;
    END IF;
  END IF;
  RETURN COALESCE(NEW, OLD);
END;
$$;
REVOKE ALL ON FUNCTION private.enforce_last_owner() FROM PUBLIC, anon, authenticated;

-- Parent-first BEFORE trigger function for currency locking & derivation (Phase 2.7)
CREATE OR REPLACE FUNCTION private.prepare_and_lock_business_currency()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_biz_currency char(3);
  v_locked_at timestamptz;
BEGIN
  SELECT currency, currency_locked_at
    INTO v_biz_currency, v_locked_at
    FROM public.businesses
   WHERE id = NEW.business_id
   FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'NOT_FOUND: Business workspace not found' USING ERRCODE = 'P0001';
  END IF;

  -- Validate or stamp currency column if present on the target table
  IF to_jsonb(NEW) ? 'currency' THEN
    IF (to_jsonb(NEW) ->> 'currency') IS NOT NULL AND (to_jsonb(NEW) ->> 'currency') <> v_biz_currency THEN
      RAISE EXCEPTION 'CURRENCY_MISMATCH: Expected %, got %', v_biz_currency, (to_jsonb(NEW) ->> 'currency') USING ERRCODE = 'P0001';
    END IF;
  END IF;

  IF v_locked_at IS NULL THEN
    UPDATE public.businesses
       SET currency_locked_at = pg_catalog.now(),
           updated_at = pg_catalog.now()
     WHERE id = NEW.business_id;
  END IF;

  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION private.prepare_and_lock_business_currency() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.enforce_currency_lock()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NEW.currency IS DISTINCT FROM OLD.currency AND OLD.currency_locked_at IS NOT NULL THEN
    RAISE EXCEPTION 'CURRENCY_LOCKED' USING ERRCODE = 'P0001';
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION private.enforce_currency_lock() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.enforce_member_limit()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_limit int;
  v_count int;
BEGIN
  IF NEW.status = 'active' THEN
    SELECT COALESCE(b.max_members_override, pl.value_int)
      INTO v_limit
      FROM public.businesses b
      CROSS JOIN public.platform_limits pl
     WHERE b.id = NEW.business_id
       AND pl.key = 'max_members_per_business';

    SELECT count(*) INTO v_count
      FROM public.business_members
     WHERE business_id = NEW.business_id
       AND status = 'active'
       AND id <> COALESCE(NEW.id, '00000000-0000-0000-0000-000000000000'::uuid);

    IF v_count >= COALESCE(v_limit, 25) THEN
      RAISE EXCEPTION 'MEMBER_LIMIT_REACHED' USING ERRCODE = 'P0001';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION private.enforce_member_limit() FROM PUBLIC, anon, authenticated;

-- Auth user profile bootstrap trigger (ignores client metadata role/permissions)
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_name text;
BEGIN
  v_name := left(trim(COALESCE(NEW.raw_user_meta_data ->> 'full_name', split_part(COALESCE(NEW.email, 'Merchant'), '@', 1))), 120);
  IF length(v_name) = 0 THEN
    v_name := 'Merchant';
  END IF;

  INSERT INTO public.profiles (id, full_name, email)
  VALUES (NEW.id, v_name, NEW.email)
  ON CONFLICT (id) DO NOTHING;

  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.handle_new_user() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW EXECUTE FUNCTION public.handle_new_user();

-- Stage 1 Table Triggers
CREATE TRIGGER trg_businesses_updated_at BEFORE UPDATE ON public.businesses FOR EACH ROW EXECUTE FUNCTION private.set_updated_at();
CREATE TRIGGER trg_businesses_currency_lock BEFORE UPDATE ON public.businesses FOR EACH ROW EXECUTE FUNCTION private.enforce_currency_lock();
CREATE TRIGGER trg_profiles_updated_at BEFORE UPDATE ON public.profiles FOR EACH ROW EXECUTE FUNCTION private.set_updated_at();
CREATE TRIGGER trg_tax_profiles_updated_at BEFORE UPDATE ON public.tax_profiles FOR EACH ROW EXECUTE FUNCTION private.set_updated_at();
CREATE TRIGGER trg_tax_profiles_tenant_imm BEFORE UPDATE ON public.tax_profiles FOR EACH ROW EXECUTE FUNCTION private.enforce_business_id_immutable();
CREATE TRIGGER trg_tax_rates_tenant_imm BEFORE UPDATE ON public.tax_profile_rates FOR EACH ROW EXECUTE FUNCTION private.enforce_business_id_immutable();
CREATE TRIGGER trg_biz_settings_updated_at BEFORE UPDATE ON public.business_settings FOR EACH ROW EXECUTE FUNCTION private.set_updated_at();
CREATE TRIGGER trg_biz_members_updated_at BEFORE UPDATE ON public.business_members FOR EACH ROW EXECUTE FUNCTION private.set_updated_at();
CREATE TRIGGER trg_biz_members_tenant_imm BEFORE UPDATE ON public.business_members FOR EACH ROW EXECUTE FUNCTION private.enforce_business_id_immutable();
CREATE TRIGGER trg_biz_members_last_owner BEFORE UPDATE OR DELETE ON public.business_members FOR EACH ROW EXECUTE FUNCTION private.enforce_last_owner();
CREATE TRIGGER trg_biz_members_limit BEFORE INSERT OR UPDATE ON public.business_members FOR EACH ROW EXECUTE FUNCTION private.enforce_member_limit();
CREATE TRIGGER trg_invitations_updated_at BEFORE UPDATE ON public.invitations FOR EACH ROW EXECUTE FUNCTION private.set_updated_at();
CREATE TRIGGER trg_invitations_tenant_imm BEFORE UPDATE ON public.invitations FOR EACH ROW EXECUTE FUNCTION private.enforce_business_id_immutable();
