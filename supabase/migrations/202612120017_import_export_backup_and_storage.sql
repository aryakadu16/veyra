-- 202612120017_import_export_backup_and_storage.sql
-- Stage 7: Bulk Import/Export/Backup Job Tables, Private Storage Buckets & RLS Policies

CREATE TABLE public.import_jobs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  entity text NOT NULL CHECK (entity IN ('products', 'customers', 'suppliers', 'opening_stock')),
  original_filename text NOT NULL,
  file_format text NOT NULL CHECK (file_format IN ('csv', 'xlsx')),
  source_path text NULL,
  mapping jsonb NOT NULL DEFAULT '{}'::jsonb,
  status text NOT NULL DEFAULT 'uploaded' CHECK (status IN ('uploaded', 'validating', 'validated', 'importing', 'completed', 'failed', 'cancelled')),
  total_rows int NOT NULL DEFAULT 0,
  valid_rows int NOT NULL DEFAULT 0,
  error_rows int NOT NULL DEFAULT 0,
  created_count int NOT NULL DEFAULT 0,
  updated_count int NOT NULL DEFAULT 0,
  error_report_path text NULL,
  created_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  UNIQUE (business_id, id)
);

CREATE TABLE public.import_rows (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  job_id uuid NOT NULL,
  row_number int NOT NULL,
  raw jsonb NOT NULL,
  normalized jsonb NULL,
  errors jsonb NULL,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'valid', 'invalid', 'applied', 'skipped')),
  FOREIGN KEY (business_id, job_id) REFERENCES public.import_jobs(business_id, id) ON DELETE CASCADE
);

CREATE TABLE public.export_jobs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  export_type text NOT NULL,
  format text NOT NULL CHECK (format IN ('csv', 'xlsx', 'pdf')),
  filters jsonb NULL,
  status text NOT NULL DEFAULT 'queued' CHECK (status IN ('queued', 'running', 'completed', 'failed', 'expired')),
  file_path text NULL,
  row_count int NULL,
  size_bytes bigint NULL,
  error text NULL,
  requested_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  completed_at timestamptz NULL,
  expires_at timestamptz NULL,
  UNIQUE (business_id, id)
);

CREATE TABLE public.backup_jobs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
  kind text NOT NULL DEFAULT 'tenant_json' CHECK (kind = 'tenant_json'),
  status text NOT NULL DEFAULT 'queued' CHECK (status IN ('queued', 'running', 'completed', 'failed', 'expired')),
  file_path text NULL,
  size_bytes bigint NULL,
  checksum_sha256 text NULL,
  table_counts jsonb NULL,
  requested_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  completed_at timestamptz NULL,
  expires_at timestamptz NULL,
  UNIQUE (business_id, id)
);

DO $$
DECLARE
  t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['import_jobs','import_rows','export_jobs','backup_jobs']
  LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON TABLE public.%I FROM PUBLIC, anon, authenticated', t);
  END LOOP;
END $$;

GRANT SELECT ON TABLE public.import_jobs, public.export_jobs, public.backup_jobs TO authenticated;

CREATE POLICY p_imp_sel ON public.import_jobs FOR SELECT TO authenticated
  USING (created_by = (SELECT auth.uid()) OR (SELECT private.has_permission(business_id, 'import.run')));

CREATE POLICY p_exp_sel ON public.export_jobs FOR SELECT TO authenticated
  USING (requested_by = (SELECT auth.uid()) OR (SELECT private.has_permission(business_id, 'export.run')));

CREATE POLICY p_bkp_sel ON public.backup_jobs FOR SELECT TO authenticated
  USING ((SELECT private.has_permission(business_id, 'backup.manage')));

-- Private Storage Buckets (SVG strictly excluded; short-lived signed URLs only)
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES
  ('business-logos', 'business-logos', false, 1048576, ARRAY['image/png','image/jpeg','image/webp']),
  ('avatars', 'avatars', false, 1048576, ARRAY['image/png','image/jpeg','image/webp']),
  ('product-images', 'product-images', false, 5242880, ARRAY['image/png','image/jpeg','image/webp']),
  ('expense-receipts', 'expense-receipts', false, 5242880, ARRAY['image/png','image/jpeg','image/webp','application/pdf']),
  ('imports', 'imports', false, 10485760, ARRAY['text/csv','application/vnd.openxmlformats-officedocument.spreadsheetml.sheet']),
  ('exports', 'exports', false, 52428800, ARRAY['text/csv','application/vnd.openxmlformats-officedocument.spreadsheetml.sheet','application/pdf']),
  ('backups', 'backups', false, 104857600, ARRAY['application/gzip','application/json'])
ON CONFLICT (id) DO NOTHING;

-- Tenant-scoped Storage RLS policies using safe private.try_uuid() cast
CREATE POLICY p_storage_logos_read ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'business-logos' AND (SELECT private.is_member(private.try_uuid((storage.foldername(name))[1]))));

CREATE POLICY p_storage_logos_write ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'business-logos' AND (SELECT private.has_permission(private.try_uuid((storage.foldername(name))[1]), 'settings.manage')));

CREATE POLICY p_storage_avatars_rw ON storage.objects FOR ALL TO authenticated
  USING (bucket_id = 'avatars' AND (storage.foldername(name))[1] = (SELECT auth.uid())::text)
  WITH CHECK (bucket_id = 'avatars' AND (storage.foldername(name))[1] = (SELECT auth.uid())::text);

CREATE POLICY p_storage_prod_img_read ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'product-images' AND (SELECT private.has_permission(private.try_uuid((storage.foldername(name))[1]), 'products.view')));

CREATE POLICY p_storage_prod_img_write ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'product-images' AND (SELECT private.has_permission(private.try_uuid((storage.foldername(name))[1]), 'products.edit')));

CREATE POLICY p_storage_exp_read ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'exports' AND (SELECT private.has_permission(private.try_uuid((storage.foldername(name))[1]), 'export.run')));

CREATE POLICY p_storage_bkp_read ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'backups' AND (SELECT private.has_permission(private.try_uuid((storage.foldername(name))[1]), 'backup.manage')));
