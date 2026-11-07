import { createClient, type User } from 'npm:@supabase/supabase-js@2.117.2';

const jsonHeaders = { 'Content-Type': 'application/json; charset=utf-8' };

export class HttpError extends Error {
  constructor(public readonly status: number, message: string, public readonly code: string) {
    super(message);
    this.name = 'HttpError';
  }
}

export function requestId(request: Request): string {
  return request.headers.get('x-request-id')?.slice(0, 128) || crypto.randomUUID();
}

export function corsHeaders(request: Request): HeadersInit {
  const origin = request.headers.get('origin');
  const configured = (Deno.env.get('ALLOWED_ORIGINS') || '')
    .split(',')
    .map((value) => value.trim())
    .filter(Boolean);

  if (origin && configured.length > 0 && !configured.includes(origin)) {
    throw new HttpError(403, 'Origin is not allowed', 'origin_not_allowed');
  }

  return {
    ...jsonHeaders,
    'Access-Control-Allow-Origin': origin && configured.includes(origin) ? origin : '*',
    'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-request-id',
    'Access-Control-Allow-Methods': 'POST, OPTIONS',
    Vary: 'Origin',
  };
}

export function json(request: Request, body: Record<string, unknown>, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: corsHeaders(request) });
}

export function log(event: string, correlationId: string, details: Record<string, unknown> = {}): void {
  console.info(JSON.stringify({ event, request_id: correlationId, ...details }));
}

export function requirePost(request: Request): void {
  if (request.method !== 'POST') {
    throw new HttpError(405, 'Method not allowed', 'method_not_allowed');
  }
}

export function isPreflight(request: Request): boolean {
  return request.method === 'OPTIONS';
}

export async function readJson(request: Request): Promise<Record<string, unknown>> {
  const contentLength = Number(request.headers.get('content-length') || '0');
  if (Number.isFinite(contentLength) && contentLength > 16_384) {
    throw new HttpError(413, 'Request body is too large', 'payload_too_large');
  }

  try {
    const value = await request.json();
    if (!value || typeof value !== 'object' || Array.isArray(value)) {
      throw new HttpError(400, 'Request must be a JSON object', 'invalid_payload');
    }
    return value as Record<string, unknown>;
  } catch (error) {
    if (error instanceof HttpError) throw error;
    throw new HttpError(400, 'Invalid JSON body', 'invalid_json');
  }
}

function requiredEnvironment(name: string): string {
  const value = Deno.env.get(name);
  if (!value) throw new HttpError(500, `Missing ${name}`, 'configuration_error');
  return value;
}

function publicKey(): string {
  return Deno.env.get('SUPABASE_PUBLISHABLE_KEY')
    || Deno.env.get('SUPABASE_ANON_KEY')
    || requiredEnvironment('SUPABASE_PUBLISHABLE_KEY');
}

function adminKey(): string {
  return Deno.env.get('SUPABASE_SECRET_KEY')
    || Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')
    || requiredEnvironment('SUPABASE_SECRET_KEY');
}

export function createAdminClient() {
  return createClient(requiredEnvironment('SUPABASE_URL'), adminKey(), {
    auth: { autoRefreshToken: false, persistSession: false },
  });
}

export async function requireUser(request: Request): Promise<User> {
  const authorization = request.headers.get('authorization');
  const match = authorization?.match(/^Bearer\s+(.+)$/i);
  const token = match?.[1]?.trim();
  if (!token) throw new HttpError(401, 'Authentication required', 'authentication_missing');

  const client = createClient(requiredEnvironment('SUPABASE_URL'), publicKey(), {
    auth: { autoRefreshToken: false, persistSession: false },
  });
  const { data, error } = await client.auth.getUser(token);
  if (error || !data.user) throw new HttpError(401, 'Invalid authentication', 'authentication_invalid');
  return data.user;
}

/**
 * Deliberately non-enforcing until a shared durable rate-limit store is wired in.
 * The return contract is stable so Redis/Upstash or a database-backed limiter can
 * replace this placeholder without altering each function's response shape.
 */
export function rateLimitPlaceholder(subject: string) {
  return { subject, enforced: false, limit: null, remaining: null, reset_at: null };
}

export function errorResponse(request: Request, error: unknown, correlationId: string): Response {
  if (error instanceof HttpError) {
    log('request.rejected', correlationId, { code: error.code, status: error.status });
    return json(request, { error: error.message, code: error.code, request_id: correlationId }, error.status);
  }

  log('request.failed', correlationId, {
    error_name: error instanceof Error ? error.name : 'unknown_error',
  });
  return json(request, { error: 'Internal server error', code: 'internal_error', request_id: correlationId }, 500);
}
