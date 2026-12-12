# VEYRA — Manual Setup & Local Verification Checklist (Stage 0)

Because the cloud build environment does not have access to your local filesystem, Supabase credentials, or Docker daemon, perform these steps locally after extracting `VEYRA_Stage_0.zip`:

1. **Vendor Pinned Supabase JS v2 Client:**
   ```bash
   curl -fsSL https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2.49.1/dist/umd/supabase.min.js -o assets/vendor/supabase.min.js
   ```
2. **Link Your Development/Testing Supabase Project (Never Production):**
   ```bash
   supabase link --project-ref <YOUR_DEV_PROJECT_REF>
   ```
3. **Generate Local `config.js` (Never Commit `config.js` or `.env`):**
   ```bash
   SUPABASE_URL="https://<YOUR_DEV_PROJECT_REF>.supabase.co" \
   SUPABASE_PUBLISHABLE_KEY="<YOUR_DEV_PUBLISHABLE_KEY>" \
   APP_ENV="local" \
   SITE_URL="http://localhost:3000" \
   node scripts/gen-config.mjs
   ```
4. **Verify Transitional CSP in Browser:**
   Serve `VEYRA/` locally (`npx serve .` or `python3 -m http.server 3000`), open `http://localhost:3000` in Chrome/Firefox DevTools, and verify zero CSP or script errors in the Console.
