import { getUserSupabaseClient, getAdminSupabaseClient } from '../_shared/supabase.ts';

Deno.serve(async (req) => {
  if (req.method !== 'POST') return new Response('Method Not Allowed', { status: 405 });
  const userClient = getUserSupabaseClient(req);
  const { data: { user } } = await userClient.auth.getUser();
  if (!user) return Response.json({ error: 'UNAUTHENTICATED' }, { status: 401 });

  const admin = getAdminSupabaseClient();
  const { data: memberships } = await admin.from('business_members').select('business_id, role').eq('user_id', user.id).eq('status', 'active');

  for (const m of memberships ?? []) {
    if (m.role === 'owner') {
      const { count } = await admin.from('business_members').select('id', { count: 'exact', head: true }).eq('business_id', m.business_id).eq('status', 'active').neq('user_id', user.id);
      if ((count ?? 0) > 0) {
        return Response.json({ error: 'SOLE_OWNER_WITH_ACTIVE_MEMBERS: Transfer ownership before deleting account.' }, { status: 409 });
      }
    }
  }

  const { error } = await admin.auth.admin.deleteUser(user.id);
  if (error) return Response.json({ error: error.message }, { status: 400 });
  return Response.json({ deleted: true });
});
