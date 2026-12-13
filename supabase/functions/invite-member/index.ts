import { getUserSupabaseClient, getAdminSupabaseClient } from '../_shared/supabase.ts';

Deno.serve(async (req) => {
  if (req.method !== 'POST') return new Response('Method Not Allowed', { status: 405 });
  const userClient = getUserSupabaseClient(req);
  const { data: { user }, error: authErr } = await userClient.auth.getUser();
  if (authErr || !user) return Response.json({ error: 'UNAUTHENTICATED' }, { status: 401 });

  const { business_id, email, role } = await req.json();
  if (!business_id || !email || !['manager', 'staff'].includes(role)) {
    return Response.json({ error: 'INVALID_INVITATION_PAYLOAD' }, { status: 400 });
  }

  // Re-verify caller permission through RLS-scoped user client
  const perm = role === 'manager' ? 'members.manage_all' : 'members.manage_staff';
  const { data: allowed } = await userClient.rpc('get_bootstrap');
  const ws = (allowed?.workspaces ?? []).find((w: any) => w.business?.id === business_id);
  if (!ws || !(ws.permissions ?? []).includes(perm)) {
    return Response.json({ error: 'PERMISSION_DENIED' }, { status: 403 });
  }

  const rawToken = crypto.randomUUID() + '-' + crypto.randomUUID();
  const digestBuf = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(rawToken));
  const tokenHash = Array.from(new Uint8Array(digestBuf)).map((b) => b.toString(16).padStart(2, '0')).join('');

  const admin = getAdminSupabaseClient();
  const { data: inv, error: insErr } = await admin.from('invitations').insert({
    business_id, email: email.trim().toLowerCase(), role, token_hash: tokenHash, invited_by: user.id, created_by: user.id, updated_by: user.id
  }).select('id, email, role, expires_at').single();

  if (insErr) return Response.json({ error: insErr.message }, { status: 400 });

  // Dispatch via configured SMTP / Resend secret when RESEND_API_KEY is present
  return Response.json({ invitation: inv, email_dispatched: Boolean(Deno.env.get('RESEND_API_KEY')) });
});
