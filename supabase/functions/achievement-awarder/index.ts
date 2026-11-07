import {
  createAdminClient,
  errorResponse,
  isPreflight,
  json,
  log,
  rateLimitPlaceholder,
  requestId,
  requirePost,
  requireUser,
} from '../_shared/http.ts';

Deno.serve(async (request) => {
  const correlationId = requestId(request);
  try {
    if (isPreflight(request)) return new Response(null, { status: 204, headers: { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-request-id', 'Access-Control-Allow-Methods': 'POST, OPTIONS' } });
    requirePost(request);
    const user = await requireUser(request);
    const rateLimit = rateLimitPlaceholder(user.id);
    const admin = createAdminClient();

    const { error: evaluationError } = await admin.rpc('evaluate_achievements', { p_user_id: user.id });
    if (evaluationError) throw evaluationError;

    const { data, error } = await admin
      .from('user_achievements')
      .select('awarded_at, achievements(code, title, description)')
      .eq('user_id', user.id)
      .order('awarded_at', { ascending: false });
    if (error) throw error;

    log('achievement_awarder.completed', correlationId, { user_id: user.id, awards_returned: data?.length ?? 0, rate_limit: rateLimit.enforced });
    return json(request, { data: data ?? [], request_id: correlationId, rate_limit: rateLimit }, 200);
  } catch (error) {
    return errorResponse(request, error, correlationId);
  }
});
