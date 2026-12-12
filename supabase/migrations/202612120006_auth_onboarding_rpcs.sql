-- 202612120006_auth_onboarding_rpcs.sql
-- Stage 1 Foundation: Hardened Bootstrap, Onboarding, Currency Pre-Lock & Membership RPCs

CREATE OR REPLACE FUNCTION public.get_bootstrap()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := (SELECT auth.uid());
  v_email extensions.citext;
  v_profile jsonb;
  v_workspaces jsonb;
  v_invitations jsonb;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'UNAUTHENTICATED' USING ERRCODE = '42501';
  END IF;

  SELECT email INTO v_email FROM auth.users WHERE id = v_uid;

  SELECT to_jsonb(p.*) INTO v_profile FROM public.profiles p WHERE p.id = v_uid;

  SELECT COALESCE(jsonb_agg(
    jsonb_build_object(
      'business', to_jsonb(b.*),
      'settings', to_jsonb(bs.*),
      'role', bm.role,
      'permissions', (
        SELECT COALESCE(jsonb_agg(rp.permission_key ORDER BY rp.permission_key), '[]'::jsonb)
          FROM public.role_permissions rp
         WHERE rp.role = bm.role
      )
    ) ORDER BY b.created_at ASC
  ), '[]'::jsonb)
  INTO v_workspaces
  FROM public.business_members bm
  JOIN public.businesses b ON b.id = bm.business_id
  LEFT JOIN public.business_settings bs ON bs.business_id = b.id
  WHERE bm.user_id = v_uid
    AND bm.status = 'active'
    AND b.status = 'active'
    AND b.deleted_at IS NULL;

  SELECT COALESCE(jsonb_agg(
    jsonb_build_object(
      'id', i.id,
      'business_id', i.business_id,
      'business_name', b.name,
      'role', i.role,
      'expires_at', i.expires_at
    )
  ), '[]'::jsonb)
  INTO v_invitations
  FROM public.invitations i
  JOIN public.businesses b ON b.id = i.business_id
  WHERE i.email = v_email
    AND i.status = 'pending'
    AND i.expires_at > pg_catalog.now()
    AND b.status = 'active'
    AND b.deleted_at IS NULL;

  RETURN jsonb_build_object(
    'profile', v_profile,
    'workspaces', v_workspaces,
    'pending_invitations', v_invitations
  );
END;
$$;
REVOKE ALL ON FUNCTION public.get_bootstrap() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_bootstrap() TO authenticated;

CREATE OR REPLACE FUNCTION public.create_business(p_payload jsonb, p_idempotency_key uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := (SELECT auth.uid());
  v_max_biz int;
  v_cur_biz int;
  v_biz_id uuid;
  v_name text := trim(COALESCE(p_payload ->> 'name', ''));
  v_full_name text := trim(COALESCE(p_payload ->> 'full_name', ''));
  v_type text := COALESCE(p_payload ->> 'business_type', 'small_boutique');
  v_country char(2) := upper(COALESCE(p_payload ->> 'country_code', 'IN'));
  v_currency char(3) := upper(COALESCE(p_payload ->> 'currency', 'INR'));
  v_tz text := COALESCE(p_payload ->> 'timezone', 'Asia/Kolkata');
  v_prefix text := upper(regexp_replace(COALESCE(p_payload ->> 'sku_prefix', left(v_name, 3)), '[^A-Z0-9]', '', 'g'));
  v_tax_mode text := COALESCE(p_payload ->> 'tax_mode', 'india_gst');
  v_address text := NULLIF(trim(COALESCE(p_payload ->> 'address', '')), '');
  v_state char(2) := NULLIF(trim(COALESCE(p_payload ->> 'state_code', '')), '');
  v_gstin text := NULLIF(upper(trim(COALESCE(p_payload ->> 'gstin', ''))), '');
  v_doc text;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'UNAUTHENTICATED' USING ERRCODE = '42501';
  END IF;

  IF length(v_name) < 1 OR length(v_name) > 120 THEN
    RAISE EXCEPTION 'INVALID_BUSINESS_NAME' USING ERRCODE = 'P0001';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_timezone_names WHERE name = v_tz) THEN
    RAISE EXCEPTION 'INVALID_TIMEZONE' USING ERRCODE = 'P0001';
  END IF;

  IF length(v_prefix) < 2 THEN
    v_prefix := 'VYR';
  END IF;

  -- Check existing workspace created with this idempotency key by caller
  SELECT (response ->> 'business_id')::uuid INTO v_biz_id
    FROM public.idempotency_keys
   WHERE user_id = v_uid AND key = p_idempotency_key AND operation = 'create_business' AND status = 'completed'
   LIMIT 1;
  IF v_biz_id IS NOT NULL THEN
    RETURN jsonb_build_object('business_id', v_biz_id, 'replayed', true);
  END IF;

  SELECT value_int INTO v_max_biz FROM public.platform_limits WHERE key = 'max_businesses_per_user';
  SELECT count(*) INTO v_cur_biz
    FROM public.business_members bm
    JOIN public.businesses b ON b.id = bm.business_id
   WHERE bm.user_id = v_uid AND bm.status = 'active' AND b.deleted_at IS NULL;

  IF v_cur_biz >= COALESCE(v_max_biz, 5) THEN
    RAISE EXCEPTION 'BUSINESS_LIMIT_REACHED' USING ERRCODE = 'P0001';
  END IF;

  IF length(v_full_name) > 0 THEN
    UPDATE public.profiles SET full_name = left(v_full_name, 120) WHERE id = v_uid;
  END IF;

  INSERT INTO public.businesses (name, business_type, country_code, currency, timezone, address, state_code, gstin, sku_prefix, created_by)
  VALUES (v_name, v_type, v_country, v_currency, v_tz, v_address, v_state, v_gstin, left(v_prefix, 6), v_uid)
  RETURNING id INTO v_biz_id;

  INSERT INTO public.business_settings (business_id, tax_mode, updated_by)
  VALUES (v_biz_id, v_tax_mode, v_uid);

  INSERT INTO public.business_members (business_id, user_id, role, status, created_by, updated_by)
  VALUES (v_biz_id, v_uid, 'owner', 'active', v_uid, v_uid);

  FOREACH v_doc IN ARRAY ARRAY['order', 'purchase_order', 'transfer', 'receipt', 'return']
  LOOP
    INSERT INTO public.document_sequences (business_id, doc_type, next_value)
    VALUES (v_biz_id, v_doc, 1);
  END LOOP;

  UPDATE public.profiles SET last_business_id = v_biz_id WHERE id = v_uid;

  INSERT INTO public.idempotency_keys (business_id, key, user_id, operation, request_hash, status, response)
  VALUES (v_biz_id, p_idempotency_key, v_uid, 'create_business', encode(extensions.digest(p_payload::text, 'sha256'), 'hex'), 'completed', jsonb_build_object('business_id', v_biz_id));

  PERFORM private.write_audit_log(v_biz_id, 'Onboarding', 'create_business', 'Created workspace ' || v_name, 'business', v_biz_id, jsonb_build_object('currency', v_currency, 'timezone', v_tz));

  RETURN jsonb_build_object('business_id', v_biz_id, 'replayed', false);
END;
$$;
REVOKE ALL ON FUNCTION public.create_business(jsonb, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_business(jsonb, uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.update_business_currency(p_business_id uuid, p_new_currency char(3), p_reason text DEFAULT 'Pre-transaction currency update')
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_old_currency char(3);
  v_locked_at timestamptz;
BEGIN
  PERFORM private.require_permission(p_business_id, 'settings.manage');

  -- Parent-first row lock so concurrent commercial commitments serialize cleanly
  SELECT currency, currency_locked_at
    INTO v_old_currency, v_locked_at
    FROM public.businesses
   WHERE id = p_business_id
   FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  IF v_locked_at IS NOT NULL THEN
    RAISE EXCEPTION 'CURRENCY_LOCKED' USING ERRCODE = 'P0001';
  END IF;

  UPDATE public.businesses
     SET currency = upper(p_new_currency),
         updated_at = pg_catalog.now()
   WHERE id = p_business_id;

  PERFORM private.write_audit_log(p_business_id, 'Settings', 'update_currency', COALESCE(p_reason, 'Updated workspace currency'), 'business', p_business_id, jsonb_build_object('from', v_old_currency, 'to', upper(p_new_currency)));

  RETURN jsonb_build_object('business_id', p_business_id, 'currency', upper(p_new_currency));
END;
$$;
REVOKE ALL ON FUNCTION public.update_business_currency(uuid, char, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.update_business_currency(uuid, char, text) TO authenticated;

CREATE OR REPLACE FUNCTION public.accept_invitation(p_token text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := (SELECT auth.uid());
  v_email extensions.citext;
  v_hash text := encode(extensions.digest(COALESCE(p_token, ''), 'sha256'), 'hex');
  v_inv public.invitations%ROWTYPE;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'UNAUTHENTICATED' USING ERRCODE = '42501';
  END IF;

  SELECT email INTO v_email FROM auth.users WHERE id = v_uid AND email_confirmed_at IS NOT NULL;
  IF v_email IS NULL THEN
    RAISE EXCEPTION 'EMAIL_NOT_VERIFIED' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_inv
    FROM public.invitations
   WHERE token_hash = v_hash
     AND status = 'pending'
     AND expires_at > pg_catalog.now()
   FOR UPDATE;

  IF NOT FOUND OR v_inv.email <> v_email THEN
    RAISE EXCEPTION 'INVALID_OR_EXPIRED_INVITATION' USING ERRCODE = 'P0001';
  END IF;

  INSERT INTO public.business_members (business_id, user_id, role, status, invited_by, created_by, updated_by)
  VALUES (v_inv.business_id, v_uid, v_inv.role, 'active', v_inv.invited_by, v_uid, v_uid)
  ON CONFLICT (business_id, user_id) DO UPDATE
    SET role = EXCLUDED.role, status = 'active', updated_by = v_uid;

  UPDATE public.invitations
     SET status = 'accepted', accepted_by = v_uid, accepted_at = pg_catalog.now(), updated_by = v_uid
   WHERE id = v_inv.id;

  PERFORM private.write_audit_log(v_inv.business_id, 'Team', 'accept_invitation', 'Accepted workspace invitation as ' || v_inv.role, 'invitation', v_inv.id, NULL);

  RETURN jsonb_build_object('business_id', v_inv.business_id, 'role', v_inv.role);
END;
$$;
REVOKE ALL ON FUNCTION public.accept_invitation(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.accept_invitation(text) TO authenticated;

CREATE OR REPLACE FUNCTION public.change_member_role(p_business_id uuid, p_target_user_id uuid, p_new_role text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := (SELECT auth.uid());
  v_target_role text;
BEGIN
  IF p_new_role NOT IN ('manager', 'staff') THEN
    RAISE EXCEPTION 'INVALID_TARGET_ROLE' USING ERRCODE = 'P0001';
  END IF;

  IF p_target_user_id = v_uid THEN
    RAISE EXCEPTION 'SELF_ROLE_CHANGE_FORBIDDEN' USING ERRCODE = '42501';
  END IF;

  SELECT role INTO v_target_role
    FROM public.business_members
   WHERE business_id = p_business_id AND user_id = p_target_user_id AND status = 'active'
   FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  IF v_target_role = 'owner' THEN
    RAISE EXCEPTION 'USE_TRANSFER_OWNERSHIP' USING ERRCODE = '42501';
  END IF;

  PERFORM private.require_permission(p_business_id, 'members.manage_all');

  UPDATE public.business_members
     SET role = p_new_role, updated_by = v_uid
   WHERE business_id = p_business_id AND user_id = p_target_user_id;

  PERFORM private.write_audit_log(p_business_id, 'Team', 'change_member_role', 'Changed member role to ' || p_new_role, 'business_member', p_target_user_id, jsonb_build_object('from', v_target_role, 'to', p_new_role));
END;
$$;
REVOKE ALL ON FUNCTION public.change_member_role(uuid, uuid, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.change_member_role(uuid, uuid, text) TO authenticated;

CREATE OR REPLACE FUNCTION public.remove_member(p_business_id uuid, p_target_user_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := (SELECT auth.uid());
  v_target_role text;
BEGIN
  IF p_target_user_id = v_uid THEN
    RAISE EXCEPTION 'SELF_REMOVAL_FORBIDDEN' USING ERRCODE = '42501';
  END IF;

  SELECT role INTO v_target_role
    FROM public.business_members
   WHERE business_id = p_business_id AND user_id = p_target_user_id AND status = 'active'
   FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  IF v_target_role = 'staff' THEN
    PERFORM private.require_permission(p_business_id, 'members.manage_staff');
  ELSE
    PERFORM private.require_permission(p_business_id, 'members.manage_all');
  END IF;

  UPDATE public.business_members
     SET status = 'removed', updated_by = v_uid
   WHERE business_id = p_business_id AND user_id = p_target_user_id;

  PERFORM private.write_audit_log(p_business_id, 'Team', 'remove_member', 'Removed ' || v_target_role || ' member from workspace', 'business_member', p_target_user_id, NULL);
END;
$$;
REVOKE ALL ON FUNCTION public.remove_member(uuid, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.remove_member(uuid, uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.transfer_ownership(p_business_id uuid, p_new_owner_user_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := (SELECT auth.uid());
BEGIN
  PERFORM private.require_permission(p_business_id, 'business.transfer_ownership');

  IF p_new_owner_user_id = v_uid THEN
    RAISE EXCEPTION 'ALREADY_OWNER' USING ERRCODE = 'P0001';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.business_members
     WHERE business_id = p_business_id AND user_id = p_new_owner_user_id AND status = 'active'
     FOR UPDATE
  ) THEN
    RAISE EXCEPTION 'TARGET_NOT_ACTIVE_MEMBER' USING ERRCODE = 'P0001';
  END IF;

  UPDATE public.business_members
     SET role = 'owner', updated_by = v_uid
   WHERE business_id = p_business_id AND user_id = p_new_owner_user_id;

  UPDATE public.business_members
     SET role = 'manager', updated_by = v_uid
   WHERE business_id = p_business_id AND user_id = v_uid;

  PERFORM private.write_audit_log(p_business_id, 'Ownership', 'transfer_ownership', 'Transferred primary workspace ownership', 'business', p_business_id, jsonb_build_object('new_owner', p_new_owner_user_id));
END;
$$;
REVOKE ALL ON FUNCTION public.transfer_ownership(uuid, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.transfer_ownership(uuid, uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.schedule_business_deletion(p_business_id uuid, p_confirm_name text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := (SELECT auth.uid());
  v_name text;
  v_other_members int;
BEGIN
  PERFORM private.require_permission(p_business_id, 'business.delete');

  SELECT name INTO v_name FROM public.businesses WHERE id = p_business_id FOR UPDATE;
  IF NOT FOUND OR v_name <> trim(COALESCE(p_confirm_name, '')) THEN
    RAISE EXCEPTION 'CONFIRMATION_NAME_MISMATCH' USING ERRCODE = 'P0001';
  END IF;

  SELECT count(*) INTO v_other_members
    FROM public.business_members
   WHERE business_id = p_business_id AND user_id <> v_uid AND status = 'active';

  IF v_other_members > 0 THEN
    RAISE EXCEPTION 'ACTIVE_MEMBERS_REMAIN' USING ERRCODE = 'P0001';
  END IF;

  UPDATE public.businesses
     SET status = 'pending_deletion', deleted_at = pg_catalog.now(), deleted_by = v_uid
   WHERE id = p_business_id;

  PERFORM private.write_audit_log(p_business_id, 'Ownership', 'schedule_business_deletion', 'Scheduled workspace deletion', 'business', p_business_id, NULL);
END;
$$;
REVOKE ALL ON FUNCTION public.schedule_business_deletion(uuid, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.schedule_business_deletion(uuid, text) TO authenticated;

CREATE OR REPLACE FUNCTION public.record_login_event(p_event text, p_method text, p_success boolean)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := (SELECT auth.uid());
BEGIN
  IF v_uid IS NULL THEN
    RETURN;
  END IF;
  INSERT INTO public.login_events (user_id, event, method, success)
  VALUES (v_uid, p_event, p_method, COALESCE(p_success, true));
END;
$$;
REVOKE ALL ON FUNCTION public.record_login_event(text, text, boolean) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.record_login_event(text, text, boolean) TO authenticated;
