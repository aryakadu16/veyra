-- 202612120005_audit_and_idempotency_foundation.sql
-- Stage 1 Foundation: Append-Only Audit Logs & Per-Business Idempotency Keys

CREATE TABLE public.audit_logs (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  actor_id uuid NULL REFERENCES auth.users(id) ON DELETE SET NULL,
  actor_name text NOT NULL,
  module text NOT NULL,
  action text NOT NULL,
  summary text NOT NULL,
  entity_type text NULL,
  entity_id uuid NULL,
  changes jsonb NULL,
  request_id text NULL,
  ip inet NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  UNIQUE (business_id, id)
);

CREATE INDEX audit_logs_biz_created_idx ON public.audit_logs (business_id, created_at DESC);

ALTER TABLE public.audit_logs ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.audit_logs FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.audit_logs TO authenticated;

CREATE POLICY p_audit_logs_select ON public.audit_logs FOR SELECT TO authenticated
  USING ((SELECT private.has_permission(business_id, 'audit.view')));

CREATE TRIGGER trg_audit_logs_immutable
  BEFORE UPDATE OR DELETE ON public.audit_logs
  FOR EACH ROW EXECUTE FUNCTION private.block_ledger_mutation();

CREATE TABLE public.idempotency_keys (
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  key uuid NOT NULL,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  operation text NOT NULL,
  request_hash text NOT NULL,
  status text NOT NULL CHECK (status IN ('in_progress', 'completed')),
  response jsonb NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  PRIMARY KEY (business_id, key)
);

ALTER TABLE public.idempotency_keys ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.idempotency_keys FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.write_audit_log(
  p_business_id uuid,
  p_module text,
  p_action text,
  p_summary text,
  p_entity_type text DEFAULT NULL,
  p_entity_id uuid DEFAULT NULL,
  p_changes jsonb DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := (SELECT auth.uid());
  v_actor text;
BEGIN
  SELECT full_name INTO v_actor FROM public.profiles WHERE id = v_uid;
  INSERT INTO public.audit_logs (business_id, actor_id, actor_name, module, action, summary, entity_type, entity_id, changes)
  VALUES (p_business_id, v_uid, COALESCE(v_actor, 'System'), p_module, p_action, p_summary, p_entity_type, p_entity_id, p_changes);
END;
$$;
REVOKE ALL ON FUNCTION private.write_audit_log(uuid, text, text, text, text, uuid, jsonb) FROM PUBLIC, anon, authenticated;
