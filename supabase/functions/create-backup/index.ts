import { getUserSupabaseClient, getAdminSupabaseClient } from '../_shared/supabase.ts';

Deno.serve(async (req) => {
  if (req.method !== 'POST') return new Response('Method Not Allowed', { status: 405 });
  const userClient = getUserSupabaseClient(req);
  const { data: { user } } = await userClient.auth.getUser();
  if (!user) return Response.json({ error: 'UNAUTHENTICATED' }, { status: 401 });

  const { business_id } = await req.json();
  const { data: boot } = await userClient.rpc('get_bootstrap');
  const ws = (boot?.workspaces ?? []).find((w: any) => w.business?.id === business_id);
  if (!ws || !(ws.permissions ?? []).includes('backup.manage')) {
    return Response.json({ error: 'PERMISSION_DENIED' }, { status: 403 });
  }

  const admin = getAdminSupabaseClient();
  const tables = ['businesses', 'business_settings', 'categories', 'products', 'product_variants', 'warehouses', 'stock_levels', 'customers', 'orders', 'order_items', 'suppliers', 'purchase_orders', 'expenses'];
  const snapshot: Record<string, unknown> = { exported_at: new Date().toISOString(), business_id };
  const counts: Record<string, number> = {};

  for (const t of tables) {
    const col = t === 'businesses' ? 'id' : 'business_id';
    const { data } = await admin.from(t).select('*').eq(col, business_id);
    snapshot[t] = data ?? [];
    counts[t] = (data ?? []).length;
  }

  const payload = JSON.stringify(snapshot);
  const path = `${business_id}/${crypto.randomUUID()}.json`;
  await admin.storage.from('backups').upload(path, new Blob([payload], { type: 'application/json' }), { contentType: 'application/json' });
  const { data: signed } = await admin.storage.from('backups').createSignedUrl(path, 60);

  return Response.json({ signed_url: signed?.signedUrl ?? null, table_counts: counts });
});
