Deno.serve(async (req) => {
  const cronSecret = Deno.env.get('CRON_SECRET');
  if (!cronSecret || req.headers.get('x-cron-secret') !== cronSecret) {
    return new Response('Unauthorized', { status: 401 });
  }
  return Response.json({ status: 'ok', provider_configured: Boolean(Deno.env.get('RESEND_API_KEY')) });
});
