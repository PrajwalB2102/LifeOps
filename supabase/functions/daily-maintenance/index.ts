import { createAdminClient, errorResponse, HttpError, isPreflight, json, log, requestId, requirePost } from '../_shared/http.ts';

function timingSafeEqual(left: string, right: string): boolean {
  const encoder = new TextEncoder();
  const leftBytes = encoder.encode(left);
  const rightBytes = encoder.encode(right);
  if (leftBytes.length !== rightBytes.length) return false;
  let difference = 0;
  for (let index = 0; index < leftBytes.length; index += 1) difference |= leftBytes[index] ^ rightBytes[index];
  return difference === 0;
}

Deno.serve(async (request) => {
  const correlationId = requestId(request);
  try {
    if (isPreflight(request)) return new Response(null, { status: 204, headers: { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': 'content-type, x-internal-cron-secret, x-request-id', 'Access-Control-Allow-Methods': 'POST, OPTIONS' } });
    requirePost(request);

    const expectedSecret = Deno.env.get('INTERNAL_CRON_SECRET');
    const suppliedSecret = request.headers.get('x-internal-cron-secret');
    if (!expectedSecret || !suppliedSecret || !timingSafeEqual(suppliedSecret, expectedSecret)) {
      throw new HttpError(401, 'Internal authentication required', 'authentication_invalid');
    }

    // This is intentionally a safe, observable heartbeat in Phase 1. Durable
    // notification/report retention jobs are introduced with their queues later.
    const admin = createAdminClient();
    const { count, error } = await admin
      .from('achievements')
      .select('id', { count: 'exact', head: true })
      .eq('is_active', true);
    if (error) throw error;

    log('daily_maintenance.completed', correlationId, { active_achievement_definitions: count ?? 0, maintenance_actions: 0 });
    return json(request, { ok: true, active_achievement_definitions: count ?? 0, maintenance_actions: 0, request_id: correlationId }, 200);
  } catch (error) {
    return errorResponse(request, error, correlationId);
  }
});
