import {
  createAdminClient,
  errorResponse,
  HttpError,
  isPreflight,
  json,
  log,
  rateLimitPlaceholder,
  readJson,
  requestId,
  requirePost,
  requireUser,
} from '../_shared/http.ts';

const actions = new Set(['TASK_COMPLETED', 'HABIT_COMPLETED', 'GOAL_COMPLETED']);
const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

function requiredUuid(value: unknown, field: string): string {
  if (typeof value !== 'string' || !uuidPattern.test(value)) {
    throw new HttpError(400, `${field} must be a UUID`, 'invalid_payload');
  }
  return value;
}

Deno.serve(async (request) => {
  const correlationId = requestId(request);
  try {
    if (isPreflight(request)) return new Response(null, { status: 204, headers: { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-request-id', 'Access-Control-Allow-Methods': 'POST, OPTIONS' } });
    requirePost(request);
    const user = await requireUser(request);
    const rateLimit = rateLimitPlaceholder(user.id);
    const body = await readJson(request);
    const action = body.action;
    const entityId = requiredUuid(body.entity_id, 'entity_id');

    if (typeof action !== 'string' || !actions.has(action)) {
      throw new HttpError(400, 'Unsupported XP action', 'invalid_action');
    }

    const admin = createAdminClient();
    let entityType: 'task' | 'habit' | 'goal';

    if (action === 'TASK_COMPLETED') {
      const { data, error } = await admin
        .from('tasks')
        .select('id, user_id, completed, deleted_at')
        .eq('id', entityId)
        .eq('user_id', user.id)
        .maybeSingle();
      if (error || !data || !data.completed || data.deleted_at) {
        throw new HttpError(409, 'Task is not an active completed task', 'invalid_state');
      }
      entityType = 'task';
    } else if (action === 'GOAL_COMPLETED') {
      const { data, error } = await admin
        .from('goals')
        .select('id, user_id, progress, target, completed_at, deleted_at')
        .eq('id', entityId)
        .eq('user_id', user.id)
        .maybeSingle();
      if (error || !data || data.deleted_at || (!data.completed_at && Number(data.progress) < Number(data.target))) {
        throw new HttpError(409, 'Goal is not completed', 'invalid_state');
      }
      entityType = 'goal';
    } else {
      if (typeof body.completed_on !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(body.completed_on)) {
        throw new HttpError(400, 'completed_on must be an ISO date', 'invalid_payload');
      }
      const { data: habit, error: habitError } = await admin
        .from('habits')
        .select('id, user_id, deleted_at')
        .eq('id', entityId)
        .eq('user_id', user.id)
        .maybeSingle();
      if (habitError || !habit || habit.deleted_at) {
        throw new HttpError(409, 'Habit is not active', 'invalid_state');
      }
      const { data: completion, error: completionError } = await admin
        .from('habit_completions')
        .select('habit_id, completed_on')
        .eq('habit_id', entityId)
        .eq('completed_on', body.completed_on)
        .maybeSingle();
      if (completionError || !completion) {
        throw new HttpError(409, 'Habit completion was not found', 'invalid_state');
      }
      entityType = 'habit';
    }

    const rpcResult = action === 'TASK_COMPLETED'
      ? await admin.rpc('award_task_xp', { p_user_id: user.id, p_task_id: entityId })
      : action === 'GOAL_COMPLETED'
        ? await admin.rpc('award_goal_xp', { p_user_id: user.id, p_goal_id: entityId })
        : await admin.rpc('award_habit_xp', {
          p_user_id: user.id,
          p_habit_id: entityId,
          p_completed_on: body.completed_on,
        });
    const { data, error } = rpcResult;
    if (error) throw error;

    const award = Array.isArray(data) ? data[0] : data;
    log('xp_awarder.completed', correlationId, { user_id: user.id, action, entity_type: entityType, awarded: award?.awarded ?? false, rate_limit: rateLimit.enforced });
    return json(request, { data: award ?? null, request_id: correlationId, rate_limit: rateLimit }, 200);
  } catch (error) {
    return errorResponse(request, error, correlationId);
  }
});
