# VEYRA — Complete Full-Stack Project (`VEYRA_COMPLETE_PROJECT.zip`)

**Tagline:** From inventory to insight.  
**Architecture Baseline:** Phase 2.7 (Frozen) — Stages 0 through 8 Complete

## Repository Contents
- `index.html` — Single-file frontend with all UI modules, `VeyraApi` data layer, error mapping, URL sanitization, and CSV formula-injection guards.
- `veryaimg.png` & `assets/veryaimg.png` — Official VEYRA master logo symbol.
- `scripts/gen-config.mjs`, `vercel.json`, `config.example.js`, `config.js` — Build-time config & security headers.
- `supabase/migrations/202612120001` through `202612120017` — All 17 forward-only PostgreSQL migrations covering 53 tables (52 `public` + 1 `private`), 4 `public` views, 50 RBAC permissions, parent-first currency locking, atomic stock ledger, orders/payments/returns, WAC purchasing, statutory India GST invoicing, daily metrics rollup, notifications, global search, trash recovery, and 7 private Storage buckets.
- `supabase/functions/` — Deno Edge Functions (`invite-member`, `generate-export`, `create-backup`, `delete-account`, `send-digest`) + `_shared/supabase.ts`.
- `supabase/tests/01` through `07` — `pgTAP` security, RBAC, concurrency, cost-isolation, customer PII, and ledger immutability test suites.
- `docs/ARCHITECTURE_BASELINE_v2.7.md` & `docs/STAGE_8_PRODUCTION_RUNBOOK.md`.
- `MANUAL_SETUP.md`.
