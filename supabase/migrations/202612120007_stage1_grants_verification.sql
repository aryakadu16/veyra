-- 202612120007_stage1_grants_verification.sql
-- Stage 1 Foundation: RLS Coverage Meta-Check Function

CREATE OR REPLACE FUNCTION private.verify_stage1_rls_coverage()
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_unprotected text;
BEGIN
  SELECT string_agg(c.relname, ', ')
    INTO v_unprotected
    FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
   WHERE n.nspname = 'public'
     AND c.relkind = 'r'
     AND NOT c.relrowsecurity;

  IF v_unprotected IS NOT NULL THEN
    RAISE EXCEPTION 'TABLES_WITHOUT_RLS: %', v_unprotected;
  END IF;

  RETURN true;
END;
$$;
REVOKE ALL ON FUNCTION private.verify_stage1_rls_coverage() FROM PUBLIC, anon, authenticated;
