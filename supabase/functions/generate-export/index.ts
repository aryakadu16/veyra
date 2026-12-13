import { getUserSupabaseClient, getAdminSupabaseClient, escapeFormulaCell } from '../_shared/supabase.ts';

Deno.serve(async (req) => {
  if (req.method !== 'POST') return new Response('Method Not Allowed', { status: 405 });
  const userClient = getUserSupabaseClient(req);
  const { data: { user } } = await userClient.auth.getUser();
  if (!user) return Response.json({ error: 'UNAUTHENTICATED' }, { status: 401 });

  const { business_id, module = 'products' } = await req.json();
  const { data: rows, error } = await userClient.from(module === 'orders' ? 'orders' : 'products').select('*').eq('business_id', business_id).limit(50000);
  if (error) return Response.json({ error: error.message }, { status: 403 });

  const headers = rows && rows.length ? Object.keys(rows[0]) : ['id'];
  const csv = [headers.join(','), ...(rows ?? []).map((r: Record<string, unknown>) =>
    headers.map((h) => `"${escapeFormulaCell(r[h]).replace(/"/g, '""')}"`).join(',')
  )].join('\n');

  const admin = getAdminSupabaseClient();
  const path = `${business_id}/${crypto.randomUUID()}/${module}.csv`;
  await admin.storage.from('exports').upload(path, new Blob([csv], { type: 'text/csv' }), { contentType: 'text/csv' });
  const { data: signed } = await admin.storage.from('exports').createSignedUrl(path, 60);

  return Response.json({ signed_url: signed?.signedUrl ?? null, row_count: (rows ?? []).length });
});
