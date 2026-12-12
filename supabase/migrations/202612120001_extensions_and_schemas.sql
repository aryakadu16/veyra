-- 202612120001_extensions_and_schemas.sql
-- Stage 1 Foundation: Extensions, Private Schema, Trusted Runtime Environment & Privilege Lockdown

CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;
CREATE EXTENSION IF NOT EXISTS citext WITH SCHEMA extensions;
CREATE EXTENSION IF NOT EXISTS pg_trgm WITH SCHEMA extensions;
CREATE EXTENSION IF NOT EXISTS unaccent WITH SCHEMA extensions;
CREATE EXTENSION IF NOT EXISTS btree_gist WITH SCHEMA extensions;

CREATE SCHEMA IF NOT EXISTS private;

-- Lock down default privileges across public and private schemas
REVOKE ALL ON SCHEMA public, private FROM PUBLIC, anon, authenticated;
GRANT USAGE ON SCHEMA public, private TO authenticated;

ALTER DEFAULT PRIVILEGES IN SCHEMA public, private REVOKE ALL ON TABLES FROM PUBLIC, anon, authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA public, private REVOKE ALL ON FUNCTIONS FROM PUBLIC, anon, authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA public, private REVOKE ALL ON SEQUENCES FROM PUBLIC, anon, authenticated;

-- Trusted deployment-controlled environment table (never writable by clients; fails closed to 'production')
CREATE TABLE IF NOT EXISTS private.runtime_environment (
  id boolean PRIMARY KEY DEFAULT true CHECK (id),
  env_name text NOT NULL CHECK (env_name IN ('local', 'staging', 'production')),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);

INSERT INTO private.runtime_environment (id, env_name)
VALUES (true, 'local')
ON CONFLICT (id) DO NOTHING;

REVOKE ALL ON TABLE private.runtime_environment FROM PUBLIC, anon, authenticated;
