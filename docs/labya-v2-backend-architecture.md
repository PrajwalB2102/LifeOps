# LABYA V2 — production backend architecture

**Status:** implementation blueprint  
**Primary stack:** Flutter · Supabase Auth/Postgres/Storage/Realtime/Edge Functions · Razorpay · FCM · PostHog · Sentry  
**Design horizon:** 100 to 1,000,000 registered users; independently deployable products that share identity and platform services.

## 0. Architecture decisions

1. **Supabase Auth is the canonical account store.** `auth.users` is never duplicated with email or password fields. `shared.users` is the application principal keyed by the same UUID; `shared.profiles` holds display data.
2. **Use one Supabase project per environment, not one project per app.** `shared` owns cross-product data; `labya`, `lifeops`, and `money` own product data. Production, staging, and local are separate projects.
3. **Flutter performs only user-owned CRUD through the Data API under RLS.** Billing, AI, notifications, reporting, admin work, provider integrations, and multi-row state transitions go through Edge Functions or scheduled workers.
4. **The database is the operational source of truth.** Razorpay webhooks are idempotently persisted before state is changed; PostHog is the product-analytics source of truth; Sentry is the error-tracking source of truth.
5. **Every externally visible resource has a UUID owner, app key, timestamps, and an index matching its read path.** Monetary values are integer minor units (paise), all timestamps are UTC `timestamptz`, and local scheduling stores an explicit IANA timezone.
6. **Design for replay.** Webhooks, notification jobs, analytics exports, report generation, and AI work carry an idempotency key / provider event id and are safe to retry.
7. **No client, including Flutter, receives a Supabase secret key, Razorpay secret, FCM service credential, PostHog personal key, or Sentry auth token.**

---

## 1. System architecture

```mermaid
flowchart TB
  subgraph Client[Flutter clients]
    A[Labya iOS / Android]
    B[LifeOps iOS / Android]
    C[Money Autopilot iOS / Android]
    SDK[Supabase Flutter SDK\nPostHog SDK · Sentry SDK · FCM SDK]
  end

  subgraph Edge[API & business boundary]
    G[Supabase API gateway\nJWT, schema exposure, rate/WAF rules]
    EF[Edge Functions\nTypeScript / Deno]
    RPC[Transactional RPCs\nsmall, set-based DB operations]
  end

  subgraph Platform[Shared platform services]
    AUTH[Supabase Auth\nEmail + Google OAuth]
    RT[Realtime\nnotifications + task deltas]
    ST[Storage\nprivate buckets + signed URLs]
    Q[Postgres outbox / jobs\npg_cron dispatcher]
  end

  subgraph Data[PostgreSQL]
    SH[shared schema\nidentity, billing, notifications, audit]
    LA[labya schema\ngoals, tasks, habits, reports]
    RP[reporting schema\nmaterialized views]
    PR[app_private schema\nfunctions, worker-only helpers]
  end

  subgraph Providers[External providers]
    RZ[Razorpay]
    FCM[Firebase Cloud Messaging]
    EM[Resend or SES\ntransactional email + SMTP]
    PH[PostHog]
    SE[Sentry]
    AI[AI provider gateway]
  end

  A & B & C --> SDK
  SDK --> G
  G --> AUTH
  G --> RT
  G --> ST
  G --> SH & LA
  G --> EF
  EF --> RPC
  EF --> SH & LA & Q & ST
  Q --> EF
  EF <--> RZ
  EF --> FCM & EM & PH & AI
  SDK --> PH & SE
  EF --> SE
  SH & LA --> RP
```

| Layer | Final responsibility | Non-negotiable boundary |
|---|---|---|
| Flutter | Offline cache, presentation, local validation, device token registration, explicit product events | Never decides entitlement, ownership, price, notification eligibility, or payment success. |
| API gateway / Data API | JWT validation, explicit schema/table exposure, RLS-enforced user CRUD | Only `shared` and `labya` client tables are exposed; `app_private` and `reporting` are never exposed. |
| Edge Functions | Authentication context, orchestration, third-party calls, idempotency, request validation, rate limits | Use caller-scoped database access for user endpoints. Use a secret/service client only in server-only flows. |
| Database RPC / triggers | Atomic state transitions, timestamps, auth-user bootstrap, constraints | No HTTP calls in triggers; no business logic that requires an external provider response. |
| Jobs / outbox | Retries and delayed delivery for notifications, analytics export, report generation, billing reconciliation | A job is claimed with `FOR UPDATE SKIP LOCKED`; a failed job is never silently dropped. |
| Providers | Payment collection, push/email transport, analytics, error monitoring, LLM inference | Providers are adapters. Their IDs and payload receipts are stored, but their dashboards do not become the system of record. |

### Request classes

- **Direct RLS CRUD:** settings, profile edits, personal goals, tasks, activities, habits, and read/acknowledge notifications.
- **Authenticated Edge Function:** create/update/complete task when the action affects several rows; habit check-in; AI; report creation; device registration; analytics ingestion.
- **Provider webhook:** Razorpay only. It uses a raw-body HMAC verification, has `verify_jwt = false`, and never trusts a client callback as proof of payment.
- **Scheduled worker:** notification dispatch, stale-job retry, materialized-view refresh, monthly partition creation, retention purge, daily billing reconciliation.

---

## 2. PostgreSQL physical design

### 2.1 Schema ownership and normalization

| Schema | Purpose | Exposed through Data API? |
|---|---|---|
| `shared` | Identity projection, profiles, settings, devices, notification inbox, billing, common analytics and AI metadata | Only carefully granted client tables; every table has RLS. |
| `labya` | Labya work-management domain | Yes, user-owned tables only, all with RLS. |
| `reporting` | Materialized views and admin-only aggregates | No. |
| `app_private` | Worker queues, secure helpers, idempotency, provider internals | No. |

The design is in 3NF: account identity, profile attributes, settings, billing plans/prices, payments, subscriptions, task assignments, goal memberships, habit schedules, and achievement grants are separate facts. Repeating schedules are represented as rows rather than comma-separated fields; many-to-many relationships use join tables. `jsonb` is limited to extensible, opaque provider metadata and event properties, never a replacement for an indexed relationship. This delivers 1NF (atomic fields), 2NF (all non-key attributes depend on their whole key), and 3NF (no transitive dependencies such as price data on a subscription or provider data on a payment).

### 2.2 Canonical DDL

This is the target declarative state. Generate migrations from it; do not paste it directly into a production project without a migration review and RLS tests.

```sql
-- Extensions: enable through Supabase's Database > Extensions / migration.
create extension if not exists pgcrypto;

create schema if not exists shared;
create schema if not exists labya;
create schema if not exists reporting;
create schema if not exists app_private;

create type shared.app_key as enum ('lifeops', 'money_autopilot', 'labya');
create type shared.user_status as enum ('active', 'suspended', 'deleted');
create type shared.delivery_channel as enum ('push', 'email', 'in_app');
create type shared.job_status as enum ('queued', 'processing', 'sent', 'failed', 'cancelled');
create type shared.subscription_status as enum ('trialing', 'active', 'past_due', 'paused', 'cancelled', 'expired');
create type shared.payment_status as enum ('created', 'authorized', 'captured', 'failed', 'refunded', 'partially_refunded');
create type labya.goal_status as enum ('active', 'paused', 'completed', 'archived');
create type labya.task_status as enum ('todo', 'in_progress', 'completed', 'cancelled', 'archived');
create type labya.task_priority as enum ('low', 'medium', 'high', 'urgent');
create type labya.member_role as enum ('owner', 'editor', 'viewer');
create type labya.activity_kind as enum ('focus', 'study', 'exercise', 'task', 'manual');

create table shared.apps (
  key shared.app_key primary key,
  name text not null unique,
  is_active boolean not null default true,
  created_at timestamptz not null default now()
);
insert into shared.apps (key, name) values
  ('lifeops', 'LifeOps'), ('money_autopilot', 'Money Autopilot'), ('labya', 'Labya')
on conflict do nothing;

-- auth.users remains the canonical auth record. This is the app-level principal.
create table shared.users (
  id uuid primary key references auth.users(id) on delete cascade,
  status shared.user_status not null default 'active',
  accepted_terms_at timestamptz,
  accepted_privacy_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table shared.profiles (
  user_id uuid primary key references shared.users(id) on delete cascade,
  display_name text check (char_length(display_name) between 1 and 80),
  avatar_path text check (avatar_path is null or avatar_path ~ '^[0-9a-f-]{36}/'),
  locale text not null default 'en-IN' check (char_length(locale) <= 20),
  timezone text not null default 'Asia/Kolkata' check (char_length(timezone) between 1 and 64),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table shared.user_app_memberships (
  user_id uuid not null references shared.users(id) on delete cascade,
  app_key shared.app_key not null references shared.apps(key),
  onboarding_completed_at timestamptz,
  joined_at timestamptz not null default now(),
  primary key (user_id, app_key)
);
create index user_app_memberships_app_user_idx on shared.user_app_memberships (app_key, user_id);

create table shared.settings (
  user_id uuid not null references shared.users(id) on delete cascade,
  app_key shared.app_key not null references shared.apps(key),
  theme text not null default 'system' check (theme in ('light', 'dark', 'system')),
  notification_preferences jsonb not null default '{}'::jsonb check (jsonb_typeof(notification_preferences) = 'object'),
  preferences jsonb not null default '{}'::jsonb check (jsonb_typeof(preferences) = 'object'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (user_id, app_key)
);

create table shared.device_installations (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references shared.users(id) on delete cascade,
  app_key shared.app_key not null references shared.apps(key),
  platform text not null check (platform in ('android', 'ios', 'web')),
  installation_id uuid not null,
  push_token text not null,
  push_token_updated_at timestamptz not null default now(),
  disabled_at timestamptz,
  last_seen_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (app_key, installation_id),
  unique (push_token)
);
create index device_installations_active_user_idx
  on shared.device_installations (user_id, app_key, last_seen_at desc)
  where disabled_at is null;

create table shared.notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references shared.users(id) on delete cascade,
  app_key shared.app_key not null references shared.apps(key),
  type text not null check (char_length(type) <= 80),
  title text not null check (char_length(title) between 1 and 180),
  body text not null check (char_length(body) <= 2000),
  data jsonb not null default '{}'::jsonb check (jsonb_typeof(data) = 'object'),
  priority smallint not null default 5 check (priority between 1 and 10),
  dedupe_key text,
  read_at timestamptz,
  expires_at timestamptz,
  created_at timestamptz not null default now()
);
create index notifications_inbox_idx on shared.notifications (user_id, app_key, created_at desc);
create unique index notifications_active_dedupe_idx on shared.notifications (user_id, app_key, dedupe_key)
  where dedupe_key is not null and read_at is null;

create table app_private.notification_jobs (
  id uuid primary key default gen_random_uuid(),
  notification_id uuid not null references shared.notifications(id) on delete cascade,
  channel shared.delivery_channel not null,
  status shared.job_status not null default 'queued',
  scheduled_at timestamptz not null default now(),
  locked_at timestamptz,
  locked_by text,
  attempt_count integer not null default 0 check (attempt_count >= 0),
  next_attempt_at timestamptz,
  provider_message_id text,
  last_error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (notification_id, channel)
);
create index notification_jobs_claim_idx on app_private.notification_jobs (scheduled_at, id)
  where status = 'queued';

create table shared.notification_deliveries (
  id uuid primary key default gen_random_uuid(),
  notification_id uuid not null references shared.notifications(id) on delete cascade,
  channel shared.delivery_channel not null,
  device_installation_id uuid references shared.device_installations(id) on delete set null,
  provider_message_id text,
  status shared.job_status not null,
  attempted_at timestamptz not null default now(),
  delivered_at timestamptz,
  error_code text,
  error_message text
);
create index notification_deliveries_notification_idx on shared.notification_deliveries (notification_id, attempted_at desc);

create table shared.billing_plans (
  id uuid primary key default gen_random_uuid(),
  app_key shared.app_key not null references shared.apps(key),
  code text not null check (code in ('free', 'premium', 'pro')),
  name text not null,
  entitlements jsonb not null default '{}'::jsonb check (jsonb_typeof(entitlements) = 'object'),
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  unique (app_key, code)
);

create table shared.billing_prices (
  id uuid primary key default gen_random_uuid(),
  plan_id uuid not null references shared.billing_plans(id) on delete restrict,
  provider text not null check (provider = 'razorpay'),
  provider_plan_id text not null,
  currency char(3) not null default 'INR',
  amount_minor bigint not null check (amount_minor >= 0),
  interval_unit text not null check (interval_unit in ('month', 'year')),
  interval_count smallint not null default 1 check (interval_count between 1 and 12),
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  unique (provider, provider_plan_id)
);

create table shared.subscriptions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references shared.users(id) on delete restrict,
  app_key shared.app_key not null references shared.apps(key),
  plan_id uuid not null references shared.billing_plans(id) on delete restrict,
  price_id uuid references shared.billing_prices(id) on delete restrict,
  provider text not null default 'razorpay' check (provider = 'razorpay'),
  provider_customer_id text,
  provider_subscription_id text unique,
  status shared.subscription_status not null,
  cancel_at_period_end boolean not null default false,
  current_period_start timestamptz,
  current_period_end timestamptz,
  trial_ends_at timestamptz,
  cancelled_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index subscriptions_entitlement_idx on shared.subscriptions (user_id, app_key, current_period_end desc);
create unique index subscriptions_one_live_idx on shared.subscriptions (user_id, app_key)
  where status in ('trialing', 'active', 'past_due', 'paused');

create table shared.payments (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references shared.users(id) on delete restrict,
  subscription_id uuid references shared.subscriptions(id) on delete set null,
  app_key shared.app_key not null references shared.apps(key),
  provider text not null default 'razorpay' check (provider = 'razorpay'),
  provider_payment_id text not null unique,
  provider_order_id text,
  amount_minor bigint not null check (amount_minor >= 0),
  amount_refunded_minor bigint not null default 0 check (amount_refunded_minor between 0 and amount_minor),
  currency char(3) not null default 'INR',
  status shared.payment_status not null,
  paid_at timestamptz,
  failure_code text,
  failure_reason text,
  provider_payload jsonb not null default '{}'::jsonb check (jsonb_typeof(provider_payload) = 'object'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index payments_user_created_idx on shared.payments (user_id, app_key, created_at desc);
create index payments_subscription_created_idx on shared.payments (subscription_id, created_at desc);

create table app_private.billing_webhook_events (
  provider text not null check (provider = 'razorpay'),
  provider_event_id text not null,
  event_type text not null,
  payload jsonb not null,
  signature_verified_at timestamptz not null,
  processed_at timestamptz,
  processing_error text,
  received_at timestamptz not null default now(),
  primary key (provider, provider_event_id)
);

create table shared.ai_interactions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references shared.users(id) on delete cascade,
  app_key shared.app_key not null references shared.apps(key),
  feature text not null,
  provider text not null,
  model text not null,
  request_id uuid not null unique,
  input_redacted jsonb not null default '{}'::jsonb,
  output_redacted jsonb not null default '{}'::jsonb,
  input_tokens integer check (input_tokens >= 0),
  output_tokens integer check (output_tokens >= 0),
  latency_ms integer check (latency_ms >= 0),
  status text not null check (status in ('succeeded', 'failed', 'blocked')),
  created_at timestamptz not null default now()
);
create index ai_interactions_user_created_idx on shared.ai_interactions (user_id, app_key, created_at desc);

-- High-volume append-only tables are monthly partitioned from day one.
create table shared.analytics_events (
  occurred_at timestamptz not null,
  event_id uuid not null default gen_random_uuid(),
  user_id uuid references shared.users(id) on delete set null,
  app_key shared.app_key not null references shared.apps(key),
  event_name text not null,
  installation_id uuid,
  request_id uuid,
  properties jsonb not null default '{}'::jsonb check (jsonb_typeof(properties) = 'object'),
  ingested_at timestamptz not null default now(),
  primary key (occurred_at, event_id)
) partition by range (occurred_at);
create index analytics_events_user_name_time_idx on shared.analytics_events (user_id, event_name, occurred_at desc);
create index analytics_events_app_name_time_idx on shared.analytics_events (app_key, event_name, occurred_at desc);

create table shared.audit_logs (
  occurred_at timestamptz not null default now(),
  id uuid not null default gen_random_uuid(),
  actor_user_id uuid references shared.users(id) on delete set null,
  app_key shared.app_key references shared.apps(key),
  action text not null,
  entity_type text not null,
  entity_id uuid,
  request_id uuid,
  ip_hash text,
  metadata jsonb not null default '{}'::jsonb,
  primary key (occurred_at, id)
) partition by range (occurred_at);
create index audit_logs_entity_idx on shared.audit_logs (entity_type, entity_id, occurred_at desc);
create index audit_logs_actor_idx on shared.audit_logs (actor_user_id, occurred_at desc);

create table shared.api_logs (
  occurred_at timestamptz not null default now(),
  id uuid not null default gen_random_uuid(),
  request_id uuid not null,
  user_id uuid references shared.users(id) on delete set null,
  app_key shared.app_key references shared.apps(key),
  endpoint text not null,
  method text not null,
  status_code smallint not null check (status_code between 100 and 599),
  latency_ms integer not null check (latency_ms >= 0),
  error_code text,
  primary key (occurred_at, id)
) partition by range (occurred_at);
create index api_logs_request_idx on shared.api_logs (request_id, occurred_at desc);
create index api_logs_endpoint_time_idx on shared.api_logs (endpoint, occurred_at desc);

-- LABYA product tables
create table labya.goals (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references shared.users(id) on delete cascade,
  title text not null check (char_length(title) between 1 and 240),
  description text,
  status labya.goal_status not null default 'active',
  target_value numeric(14,2),
  current_value numeric(14,2) not null default 0,
  unit text,
  due_on date,
  completed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (target_value is null or target_value >= 0),
  check (current_value >= 0)
);
create index goals_owner_status_due_idx on labya.goals (user_id, status, due_on nulls last);

create table labya.goal_members (
  goal_id uuid not null references labya.goals(id) on delete cascade,
  user_id uuid not null references shared.users(id) on delete cascade,
  role labya.member_role not null default 'viewer',
  created_at timestamptz not null default now(),
  primary key (goal_id, user_id)
);
create index goal_members_user_idx on labya.goal_members (user_id, goal_id);

create table labya.tasks (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references shared.users(id) on delete cascade,
  goal_id uuid references labya.goals(id) on delete set null,
  parent_task_id uuid references labya.tasks(id) on delete set null,
  title text not null check (char_length(title) between 1 and 500),
  notes text,
  status labya.task_status not null default 'todo',
  priority labya.task_priority not null default 'medium',
  start_at timestamptz,
  due_at timestamptz,
  completed_at timestamptz,
  estimated_minutes integer check (estimated_minutes between 1 and 10080),
  sort_order numeric(20,8) not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (due_at is null or start_at is null or due_at >= start_at)
);
create index tasks_owner_status_due_idx on labya.tasks (user_id, status, due_at nulls last, created_at desc);
create index tasks_goal_status_idx on labya.tasks (goal_id, status, sort_order) where goal_id is not null;
create index tasks_parent_idx on labya.tasks (parent_task_id, sort_order) where parent_task_id is not null;

create table labya.task_assignees (
  task_id uuid not null references labya.tasks(id) on delete cascade,
  user_id uuid not null references shared.users(id) on delete cascade,
  assigned_at timestamptz not null default now(),
  primary key (task_id, user_id)
);
create index task_assignees_user_idx on labya.task_assignees (user_id, task_id);

create table labya.activities (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references shared.users(id) on delete cascade,
  task_id uuid references labya.tasks(id) on delete set null,
  goal_id uuid references labya.goals(id) on delete set null,
  kind labya.activity_kind not null,
  started_at timestamptz not null,
  ended_at timestamptz,
  duration_seconds integer generated always as
    (case when ended_at is null then null else extract(epoch from ended_at - started_at)::integer end) stored,
  note text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (ended_at is null or ended_at >= started_at)
);
create index activities_owner_started_idx on labya.activities (user_id, started_at desc);
create index activities_task_started_idx on labya.activities (task_id, started_at desc) where task_id is not null;

create table labya.habits (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references shared.users(id) on delete cascade,
  title text not null check (char_length(title) between 1 and 160),
  description text,
  timezone text not null check (char_length(timezone) between 1 and 64),
  target_count smallint not null default 1 check (target_count between 1 and 100),
  is_active boolean not null default true,
  archived_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index habits_owner_active_idx on labya.habits (user_id, is_active, created_at desc);

create table labya.habit_schedules (
  id uuid primary key default gen_random_uuid(),
  habit_id uuid not null references labya.habits(id) on delete cascade,
  frequency text not null check (frequency in ('daily', 'weekly', 'interval')),
  interval_days smallint check (interval_days between 1 and 365),
  local_time time,
  starts_on date not null default current_date,
  ends_on date,
  created_at timestamptz not null default now(),
  check ((frequency = 'interval' and interval_days is not null) or (frequency <> 'interval' and interval_days is null)),
  check (ends_on is null or ends_on >= starts_on)
);
create index habit_schedules_habit_idx on labya.habit_schedules (habit_id);

create table labya.habit_schedule_days (
  schedule_id uuid not null references labya.habit_schedules(id) on delete cascade,
  weekday smallint not null check (weekday between 0 and 6),
  primary key (schedule_id, weekday)
);

create table labya.habit_checkins (
  id uuid primary key default gen_random_uuid(),
  habit_id uuid not null references labya.habits(id) on delete cascade,
  user_id uuid not null references shared.users(id) on delete cascade,
  completed_on date not null,
  count smallint not null default 1 check (count between 1 and 100),
  note text,
  recorded_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (habit_id, user_id, completed_on)
);
create index habit_checkins_user_day_idx on labya.habit_checkins (user_id, completed_on desc);
create index habit_checkins_habit_day_idx on labya.habit_checkins (habit_id, completed_on desc);

-- Cache only: check-ins are authoritative; an RPC updates this atomically.
create table labya.streaks (
  habit_id uuid primary key references labya.habits(id) on delete cascade,
  user_id uuid not null references shared.users(id) on delete cascade,
  current_count integer not null default 0 check (current_count >= 0),
  longest_count integer not null default 0 check (longest_count >= 0),
  last_completed_on date,
  updated_at timestamptz not null default now()
);
create index streaks_user_idx on labya.streaks (user_id, current_count desc);

create table labya.achievements (
  id uuid primary key default gen_random_uuid(),
  code text not null unique check (code ~ '^[a-z0-9_]{3,80}$'),
  title text not null,
  description text not null,
  criteria jsonb not null check (jsonb_typeof(criteria) = 'object'),
  icon_path text,
  is_active boolean not null default true,
  created_at timestamptz not null default now()
);

create table labya.user_achievements (
  user_id uuid not null references shared.users(id) on delete cascade,
  achievement_id uuid not null references labya.achievements(id) on delete restrict,
  awarded_at timestamptz not null default now(),
  source text not null default 'system',
  primary key (user_id, achievement_id)
);
create index user_achievements_recent_idx on labya.user_achievements (user_id, awarded_at desc);

create table labya.reports (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references shared.users(id) on delete cascade,
  kind text not null check (kind in ('weekly', 'monthly', 'custom')),
  range_start date not null,
  range_end date not null,
  status text not null check (status in ('queued', 'generating', 'ready', 'failed', 'expired')),
  storage_path text,
  expires_at timestamptz,
  requested_at timestamptz not null default now(),
  generated_at timestamptz,
  error_message text,
  check (range_end >= range_start)
);
create index reports_owner_requested_idx on labya.reports (user_id, requested_at desc);

-- Tight helper functions. A migration must include explicit function ownership/grants.
create function shared.set_updated_at() returns trigger
language plpgsql as $$ begin new.updated_at = now(); return new; end; $$;

create function shared.handle_auth_user() returns trigger
language plpgsql security definer set search_path = pg_catalog, shared as $$
begin
  insert into shared.users (id) values (new.id) on conflict do nothing;
  insert into shared.profiles (user_id, display_name)
    values (new.id, nullif(left(coalesce(new.raw_user_meta_data ->> 'full_name', ''), 80), ''))
    on conflict do nothing;
  return new;
end; $$;

create trigger on_auth_user_created after insert on auth.users
for each row execute procedure shared.handle_auth_user();

create trigger users_updated before update on shared.users for each row execute procedure shared.set_updated_at();
create trigger profiles_updated before update on shared.profiles for each row execute procedure shared.set_updated_at();
create trigger settings_updated before update on shared.settings for each row execute procedure shared.set_updated_at();
create trigger device_installations_updated before update on shared.device_installations for each row execute procedure shared.set_updated_at();
create trigger subscriptions_updated before update on shared.subscriptions for each row execute procedure shared.set_updated_at();
create trigger payments_updated before update on shared.payments for each row execute procedure shared.set_updated_at();
create trigger notification_jobs_updated before update on app_private.notification_jobs for each row execute procedure shared.set_updated_at();
create trigger goals_updated before update on labya.goals for each row execute procedure shared.set_updated_at();
create trigger tasks_updated before update on labya.tasks for each row execute procedure shared.set_updated_at();
create trigger activities_updated before update on labya.activities for each row execute procedure shared.set_updated_at();
create trigger habits_updated before update on labya.habits for each row execute procedure shared.set_updated_at();
create trigger habit_checkins_updated before update on labya.habit_checkins for each row execute procedure shared.set_updated_at();
```

### 2.3 Database invariants that belong in RPCs / triggers

- `labya.record_habit_checkin(habit_id, completed_on, count, note)` validates habit ownership, upserts the check-in, obtains a transaction-scoped advisory lock on `habit_id`, and recomputes that habit's streak. Do **not** recompute a streak in Flutter.
- A `BEFORE INSERT/UPDATE` task guard confirms the creator owns or is an editor of the referenced goal. It prevents a user attaching a task to an inaccessible goal merely by guessing its UUID.
- A task can only be assigned to an owner or a `goal_members` row for the task's goal. Changes are made by `labya.set_task_assignees`, not raw client writes.
- `shared.process_razorpay_event` locks the affected subscription/payment row, writes an audit record, and only then marks the webhook event processed. It is idempotent on `(provider, provider_event_id)`.
- Create current and next three months' partitions for append-only tables. Retention jobs delete or archive whole expired partitions, never row-by-row cleanup at scale.

### 2.4 Partition procedure and reporting views

Create a controlled migration helper that creates each month's `shared.analytics_events_YYYY_MM`, `shared.audit_logs_YYYY_MM`, and `shared.api_logs_YYYY_MM` partitions. Schedule it on the 20th of each month through `pg_cron`; create the first six partitions at launch. Retain API logs 30 days, audit logs 24 months (or legal requirement), and raw operational analytics 13 months before aggregate/archive.

```sql
create materialized view reporting.labya_daily_user_metrics as
select user_id,
       date_trunc('day', started_at at time zone 'UTC')::date as metric_date,
       count(*) filter (where kind = 'focus') as focus_sessions,
       coalesce(sum(duration_seconds) filter (where kind = 'focus'), 0) as focus_seconds,
       count(distinct task_id) filter (where task_id is not null) as tasks_touched
from labya.activities
where started_at >= now() - interval '400 days'
group by 1, 2
with no data;

create unique index labya_daily_user_metrics_pk
  on reporting.labya_daily_user_metrics (user_id, metric_date);
```

Refresh concurrently in an off-peak job after the unique index exists. Keep this schema private; use an Edge Function to serve an individual user's report.

---

## 3. ER diagram

```mermaid
erDiagram
  AUTH_USERS ||--|| USERS : "canonical identity projection"
  USERS ||--|| PROFILES : has
  USERS ||--o{ SETTINGS : configures
  USERS ||--o{ USER_APP_MEMBERSHIPS : joins
  APPS ||--o{ USER_APP_MEMBERSHIPS : contains
  USERS ||--o{ DEVICE_INSTALLATIONS : registers
  USERS ||--o{ NOTIFICATIONS : receives
  NOTIFICATIONS ||--o{ NOTIFICATION_DELIVERIES : produces
  USERS ||--o{ SUBSCRIPTIONS : owns
  BILLING_PLANS ||--o{ BILLING_PRICES : offers
  BILLING_PLANS ||--o{ SUBSCRIPTIONS : grants
  SUBSCRIPTIONS ||--o{ PAYMENTS : creates
  USERS ||--o{ AI_INTERACTIONS : requests

  USERS ||--o{ GOALS : owns
  GOALS ||--o{ GOAL_MEMBERS : shares
  USERS ||--o{ GOAL_MEMBERS : collaborates
  GOALS ||--o{ TASKS : groups
  TASKS ||--o{ TASK_ASSIGNEES : has
  USERS ||--o{ TASK_ASSIGNEES : receives
  USERS ||--o{ ACTIVITIES : logs
  TASKS ||--o{ ACTIVITIES : informs
  GOALS ||--o{ ACTIVITIES : informs
  USERS ||--o{ HABITS : owns
  HABITS ||--o{ HABIT_SCHEDULES : follows
  HABIT_SCHEDULES ||--o{ HABIT_SCHEDULE_DAYS : includes
  HABITS ||--o{ HABIT_CHECKINS : records
  HABITS ||--|| STREAKS : caches
  USERS ||--o{ USER_ACHIEVEMENTS : earns
  ACHIEVEMENTS ||--o{ USER_ACHIEVEMENTS : awards
  USERS ||--o{ REPORTS : requests
```

Relationships: `users → profiles` and `habits → streaks` are one-to-one; `users → goals/tasks/activities/habits/reports` are one-to-many; `goals ↔ users` uses `goal_members`, `tasks ↔ users` uses `task_assignees`, and `users ↔ achievements` uses `user_achievements`.

---

## 4. Supabase implementation map

### Authentication

- Enable email/password with verified email; use a production SMTP provider (Resend or SES) from launch. Enable Google OAuth for Android/iOS with platform-specific redirect URIs and exact package/bundle IDs.
- Use PKCE in Flutter. Persist secure-session tokens only in OS secure storage.
- Keep access tokens short-lived; use refresh rotation. On suspension/deletion, revoke sessions before or with the status update.
- Bootstrap `shared.users` and `shared.profiles` with the `auth.users` trigger. An authenticated `complete-onboarding` function creates app membership and settings only after the user selects a product.
- Store staff role only in `auth.users.raw_app_meta_data.platform_role`, managed by a server-only admin operation. Never use editable `raw_user_meta_data` for authorization.

### Database functions, triggers, cron, and Realtime

| Component | Required use |
|---|---|
| RPCs | `record_habit_checkin`, `mark_notification_read`, `claim_notification_jobs`, `process_razorpay_event`, `complete_task` when an achievement/activity must also be written. |
| Triggers | Auth user bootstrap, `updated_at`, append-only audit capture for privileged paths. No outbound network call or hidden entitlement logic. |
| `pg_cron` | Precreate partitions; dispatch notification jobs every minute; retry jobs; refresh views; retention cleanup; billing reconciliation daily. |
| `pg_net` or scheduled Edge invocation | Calls the protected internal worker endpoint; jobs remain in Postgres so a failed call is retryable. |
| Realtime | `shared.notifications` (user's unread inbox) and `labya.tasks` only. Filter by RLS; subscribe after the initial paginated query. Do not broadcast analytics, billing, or audit logs. |
| Materialized views | Private `reporting` schema only. Refresh concurrently. Use them for report generation/admin KPIs, not an individual user's live task list. |

### Edge Function inventory

| Function | Caller / input | Output | Security and idempotency | Target runtime |
|---|---|---|---|---|
| `complete-onboarding` | Authenticated; app key, profile fields, consent versions | Membership + settings | Caller-scoped client; only allow valid `app_key`; request id unique | <300 ms |
| `create-task` | Authenticated; task fields | Canonical task | Validate lengths/dates, membership and goal relation; `Idempotency-Key` required for offline retry | <400 ms |
| `update-task` | Authenticated; task id + patch | Updated task | Whitelist mutable fields; ownership/editor check; optimistic `updated_at` precondition | <400 ms |
| `complete-task` | Authenticated; task id | Task + derived activity/achievement result | Transactional RPC, no client supplied `user_id`; idempotent completed state | <500 ms |
| `record-habit-checkin` | Authenticated; habit id, local date, count, note | Check-in + streak | Caller-scoped RPC, time-zone validation, advisory lock per habit | <500 ms |
| `generate-report` | Authenticated; report range/type | Report job id | Range/entitlement check; unique request key; worker renders later | <300 ms |
| `report-worker` | Cron/internal only | Stored PDF/CSV + report state | Secret key; claim queue row; signed private upload; retry-safe | request <2 s, async bounded |
| `register-device` | Authenticated; installation id, FCM token, platform | Installation record | Upsert only caller's installation; token never returned to client | <300 ms |
| `send-notification-worker` | Cron/internal only | Delivery outcomes | Claim with `SKIP LOCKED`; FCM/Email adapter; dedupe + exponential backoff | <2 s/batch |
| `track-event` | Authenticated; allowlisted name/properties | `202 Accepted`, event id | Strip PII; schema validation; rate limit; DB outbox before PostHog export | <250 ms |
| `analytics-export-worker` | Cron/internal only | Export results | Batch unsent events; provider retry and event-id dedupe | <2 s/batch |
| `ai-orchestrator` | Authenticated; feature-specific input | Safe model response | Entitlement/quota; prompt injection boundary; redaction; provider key server-only | streaming; <2 s first byte |
| `create-checkout` | Authenticated; price id | Razorpay subscription/order checkout payload | Resolve price server-side; never accept amount/plan from Flutter; idempotency key | <700 ms |
| `razorpay-webhook` | Razorpay raw POST | 2xx only after durable receipt | `verify_jwt=false`; verify HMAC on **raw** body before parse; provider event id unique | <1 s |
| `billing-reconcile` | Cron/internal only | Repaired billing states | Compare live Razorpay state for recent/failed events; audit every mutation | <5 s/page |
| `admin-support` | Staff JWT | Narrow support result/action | `platform_role=platform_admin`, audit action + target; no broad client-table bypass | <800 ms |

Edge Functions currently have a 256 MB memory ceiling and paid-plan wall-clock ceiling of 400 seconds, but the design deliberately keeps synchronous endpoints under two seconds and sends long work to durable jobs. Background work must still be bounded and failure-handled. [Supabase Edge Function limits](https://supabase.com/docs/guides/functions/limits) and [background tasks](https://supabase.com/docs/guides/functions/background-tasks) describe those execution limits.

---

## 5. Complete RLS plan

### Rules that apply before policies

1. Explicitly expose only `shared` and `labya` in the Data API. Explicitly grant only the tables Flutter needs. New public tables are not automatically exposed on current Supabase projects, so exposure and grants are an intentional release step.
2. `anon` has no table access. `authenticated` gets only the listed client permissions. `service_role` is limited to Edge Functions, cron workers, CI migrations, and never leaves trusted infrastructure.
3. Enable RLS on **every** table in exposed schemas. Use `TO authenticated` plus an ownership predicate; never use an authentication-only policy.
4. Every UPDATE policy has both `USING` and `WITH CHECK`. Policies use `(select auth.uid())` so PostgreSQL can evaluate the stable auth function once per statement rather than once per row.
5. Staff claims are read from `raw_app_meta_data`, never user-editable metadata. App role changes force a session refresh before taking effect.

### Access matrix

| Table(s) | User access | Admin access | Service role / worker access |
|---|---|---|---|
| `shared.users` | No direct access | Read by audited support function only | Bootstrap, lifecycle changes |
| `shared.profiles` | Select/insert/update own row; no delete | Audited support read | Full |
| `shared.user_app_memberships` | Select own only | Support read | Create/maintain |
| `shared.settings` | Full CRUD where `user_id = auth.uid()` | Support read | Full |
| `shared.device_installations` | CRUD own records; never select another user's token | None direct | Full dispatch/cleanup |
| `shared.notifications` | Select own; update only `read_at` on own row | Support read | Create/update/expire |
| `shared.notification_deliveries` | No direct read or write | Support read | Insert/update |
| `app_private.notification_jobs` | No direct access | No direct access | Workers only |
| `shared.billing_plans`, `billing_prices` | Select active public catalog | Read | Managed deploy/service only |
| `shared.subscriptions`, `payments` | Select own, never direct write | Support read via function | Webhook/reconciliation writes |
| `app_private.billing_webhook_events` | No direct access | No direct access | Webhook/reconciliation only |
| `shared.ai_interactions` | Select own redacted history only, no writes | Aggregated support view only | Insert/update |
| `shared.analytics_events` | No direct table access | Aggregate reporting only | Insert/export/retention |
| `shared.audit_logs`, `api_logs` | No direct access | Audited, scoped support query only | Append/retention |
| `labya.goals` | Owner CRUD; members read, editor members update via function | Support read | Full |
| `labya.goal_members` | Select memberships containing self | Support read | Owner-management function writes |
| `labya.tasks` | Owner CRUD; assigned/member visibility, collaboration mutations through function | Support read | Full |
| `labya.task_assignees` | Select rows containing self | Support read | Assignment function writes |
| `labya.activities` | CRUD own only | Support read | Full |
| `labya.habits`, `habit_schedules`, `habit_schedule_days` | CRUD only for an owned habit | Support read | Full |
| `labya.habit_checkins` | Own read/write via check-in function; no arbitrary foreign user/habit rows | Support read | Full |
| `labya.streaks` | Select own; no direct writes | Support read | RPC/worker writes |
| `labya.achievements` | Select active catalog | Read/write through deploy process | Full |
| `labya.user_achievements` | Select own only | Support read | Award worker writes |
| `labya.reports` | Select own and request via function; no direct path update | Support read | Worker writes |
| `reporting.*`, `app_private.*` | No direct access | No direct access | Worker/admin server only |

### Policy primitives and examples

```sql
-- RLS helper: only app_metadata may carry a staff role.
create function app_private.is_platform_admin() returns boolean
language sql stable security invoker set search_path = pg_catalog, auth as $$
  select coalesce(((select auth.jwt()) -> 'app_metadata' ->> 'platform_role') = 'platform_admin', false);
$$;
revoke all on function app_private.is_platform_admin() from public;
grant usage on schema app_private to authenticated;
grant execute on function app_private.is_platform_admin() to authenticated;

alter table shared.profiles enable row level security;
create policy profiles_select_own on shared.profiles for select to authenticated
  using (user_id = (select auth.uid()) or (select app_private.is_platform_admin()));
create policy profiles_insert_own on shared.profiles for insert to authenticated
  with check (user_id = (select auth.uid()));
create policy profiles_update_own on shared.profiles for update to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));

alter table shared.notifications enable row level security;
create policy notifications_read_own on shared.notifications for select to authenticated
  using (user_id = (select auth.uid()));
create policy notifications_ack_own on shared.notifications for update to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));
-- Column privileges prevent a client from changing title/body/data while acknowledging.
grant update (read_at) on shared.notifications to authenticated;

alter table labya.habits enable row level security;
create policy habits_owner_select on labya.habits for select to authenticated
  using (user_id = (select auth.uid()));
create policy habits_owner_insert on labya.habits for insert to authenticated
  with check (user_id = (select auth.uid()));
create policy habits_owner_update on labya.habits for update to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
create policy habits_owner_delete on labya.habits for delete to authenticated
  using (user_id = (select auth.uid()));

alter table labya.tasks enable row level security;
create policy tasks_visible_to_owner_or_assignee on labya.tasks for select to authenticated
  using (
    user_id = (select auth.uid())
    or exists (select 1 from labya.task_assignees ta
               where ta.task_id = id and ta.user_id = (select auth.uid()))
  );
create policy tasks_owner_insert on labya.tasks for insert to authenticated
  with check (user_id = (select auth.uid()));
create policy tasks_owner_update on labya.tasks for update to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
create policy tasks_owner_delete on labya.tasks for delete to authenticated
  using (user_id = (select auth.uid()));

-- Avoid blanket grants. These are illustrative client grants; list every client table explicitly.
revoke all on all tables in schema shared, labya from anon, authenticated;
grant usage on schema shared, labya to authenticated;
grant select, insert, update on shared.profiles, shared.settings, shared.device_installations to authenticated;
grant select, update on shared.notifications to authenticated;
grant select on shared.billing_plans, shared.billing_prices, shared.subscriptions, shared.payments, shared.ai_interactions to authenticated;
grant select, insert, update, delete on labya.goals, labya.tasks, labya.activities, labya.habits, labya.habit_schedules, labya.habit_schedule_days to authenticated;
grant select on labya.streaks, labya.achievements, labya.user_achievements, labya.reports to authenticated;
```

For tables accessible only through a function, grant no table privileges to `authenticated`; the function performs authorization and has the narrowest safe privilege. Test every policy with `supabase test db` using at least owner, another user, anonymous, and admin-token fixtures. Current Supabase guidance specifically recommends separate per-operation policies, ownership predicates, `WITH CHECK` on updates, explicit grants, and `(select auth.uid())` for policy performance. [RLS documentation](https://supabase.com/docs/guides/database/postgres/row-level-security).

---

## 6. Storage architecture

All buckets are private. Flutter requests a short-lived signed URL or uses a policy-scoped upload; it never receives a broad bucket credential. Object name format is `<auth.uid()>/<resource-id>/<filename>`.

| Bucket | Objects / max size | Access | Retention |
|---|---|---|---|
| `avatars` | JPEG/PNG/WebP, 2 MB | Owner upload/read/delete. App renders short signed URL. | Current object; remove replaced object after 7 days. |
| `documents` | PDF, TXT, CSV, 10 MB | Owner only; malware scan before usable state. | User-controlled, deleted within 30 days of account deletion. |
| `exports` | CSV/JSON, 25 MB | Owner via one-time signed URL. | 7 days. |
| `reports` | PDF/CSV, 25 MB | Owner via signed URL only. | 90 days default; plan-controlled extension. |
| `media` | JPEG/PNG/WebP/PDF, 25 MB | Owner only; no arbitrary executable types. | User-controlled, account-deletion lifecycle. |

```sql
-- Example Storage policy; repeat per bucket with a strict MIME/size rule.
create policy avatars_owner_object_access on storage.objects for all to authenticated
using (
  bucket_id = 'avatars'
  and (storage.foldername(name))[1] = (select auth.uid())::text
)
with check (
  bucket_id = 'avatars'
  and (storage.foldername(name))[1] = (select auth.uid())::text
  and lower(storage.extension(name)) in ('jpg', 'jpeg', 'png', 'webp')
);
```

Storage denies uploads by default until an RLS policy allows them. For upsert, provide the required `SELECT`, `INSERT`, and `UPDATE` permissions/policies; otherwise a replace operation will fail. [Supabase Storage access control](https://supabase.com/docs/guides/storage/security/access-control).

---

## 7. Analytics architecture

### Pipeline

```mermaid
sequenceDiagram
  participant App as Flutter
  participant Edge as track-event
  participant DB as analytics_events/outbox
  participant PH as PostHog
  App->>Edge: event envelope + idempotency key
  Edge->>Edge: validate event allowlist, remove PII, rate-limit
  Edge->>DB: durable insert (idempotent)
  Edge-->>App: 202 Accepted + event id
  DB->>PH: background batch export
  PH-->>DB: receipt / retry status
```

**Canonical event envelope**

```json
{
  "event_id": "uuid",
  "event_name": "task_created",
  "occurred_at": "2026-11-07T12:00:00Z",
  "user_id": "uuid | null",
  "app_key": "labya",
  "installation_id": "uuid",
  "request_id": "uuid",
  "properties": {
    "source": "quick_add",
    "goal_attached": true,
    "plan": "premium",
    "platform": "android"
  }
}
```

Do not emit task titles, notes, payment identifiers, full prompts, email, phone, IP address, or precise location to PostHog. Allowlisted events: `signup`, `login`, `onboarding_complete`, `task_created`, `task_completed`, `goal_created`, `habit_completed`, `achievement_unlocked`, `subscription_started`, `subscription_renewed`, `subscription_payment_failed`, `report_requested`, and `ai_feature_used`.

PostHog's event model is built around a named event, `distinct_id`, timestamp, and properties; its product-analytics views cover funnels, retention, paths, and trends. [PostHog event model](https://posthog.com/docs/data/events) and [product analytics](https://posthog.com/docs/product-analytics).

### KPI dashboard

| Dashboard | Metrics | Source |
|---|---|---|
| Acquisition | sign-up conversion, Google/email mix, onboarding completion | PostHog funnels |
| Activation | % creating first goal/task/habit in 24 h; time-to-first-value | PostHog + daily MV |
| Engagement | WAU/MAU, tasks completed per active user, habit completion rate, focus minutes | PostHog trends + `reporting` |
| Retention | D1/D7/D30 cohort retention, streak survival | PostHog cohorts |
| Revenue | trial→paid conversion, MRR, renewal success, failed-payment recovery, refunds | `shared.subscriptions/payments` |
| Reliability | Edge p95/p99 latency, job backlog, delivery success, webhook failure, crash-free users | Sentry + API logs + PostHog |

---

## 8. Notifications

1. A domain action inserts one `shared.notifications` inbox row and one job per requested channel in the same transaction.
2. `dedupe_key` is deterministic: `<app>:<type>:<subject-id>:<window>`. The partial unique index prevents a duplicate reminder/job while still permitting future reminders.
3. A cron-triggered worker claims a bounded batch with `FOR UPDATE SKIP LOCKED`, sends through an adapter, records a delivery, and marks the job sent or schedules exponential retry with jitter.
4. Invalid/unregistered FCM token marks its device installation disabled. Email hard bounces are suppressed in provider state and mirrored as a disabled channel preference.
5. In-app notifications are the durable source shown to the user. Push and email are transports, not state.

FCM send requests must originate in a trusted server environment; device registration tokens identify app installations and must be handled as sensitive data. [FCM architecture](https://firebase.google.com/docs/cloud-messaging/fcm-architecture).

---

## 9. Subscription and Razorpay architecture

### Entitlement model

- `Free`: no paid subscription row required; application resolves the active free plan.
- `Premium` and `Pro`: map an internal `billing_plans` record to immutable `billing_prices` and provider plan IDs. A price is never edited in place; create a new price, retire the old one.
- Server-side `resolve_entitlement(user_id, app_key)` uses the latest valid subscription plus the app's free fallback. Flutter receives a read-only entitlement response; it never computes access from cached checkout success.

### Checkout and webhook flow

```mermaid
sequenceDiagram
  participant F as Flutter
  participant C as create-checkout
  participant R as Razorpay
  participant W as razorpay-webhook
  participant D as Postgres
  F->>C: price_id + idempotency key
  C->>D: verify user/price; create pending subscription reference
  C->>R: create provider subscription/order
  C-->>F: provider checkout payload
  F->>R: hosted checkout
  R->>W: signed event (raw body)
  W->>W: HMAC verify before JSON parse
  W->>D: insert billing_webhook_event ON CONFLICT DO NOTHING
  W->>D: lock + update payment/subscription + audit + enqueue notification
  W-->>R: 2xx
  F->>C: refresh entitlement
```

Subscribe to payment and subscription lifecycle events including successful charge, failure, authorization, activation, cancellation, refund, and terminal completion. Accept a success callback as UX information only; final entitlement comes from verified webhook state plus periodic reconciliation. Verify Razorpay's signature from the raw request body with the webhook secret before parsing; use Razorpay's event id to reject duplicates. Razorpay documents its subscription events and event-id deduplication, and requires HMAC SHA-256 verification for the webhook signature. [Subscription events](https://d6xcmfyh68wv8.cloudfront.net/docs/payments/subscriptions/notifications/) and [webhook validation](https://tfs.np.razorpay.in/docs/us/webhooks/validate-test).

**Failure / refund rules**

- `payment.failed` moves subscription to `past_due` only if it applies to the current period; enqueue payment-recovery notification.
- Retry state belongs to Razorpay; store each observed change, do not manufacture a new paid period on client retry.
- A refund creates a new provider-confirmed payment state (`refunded`/`partially_refunded`) and an immutable audit entry. It does not delete payment records.
- A daily reconciler fetches recently changed/past-due subscriptions and repairs missed or out-of-order webhooks; every repair is idempotent and audited.

---

## 10. Security framework and threat model

### Controls

- **JWT/OAuth:** Supabase Auth JWTs, PKCE, verified email, Google OAuth. Refresh sessions after role change; revoke sessions when suspending an account.
- **Authorization:** RLS + table grants; ownership in policies; privileged mutations only via caller-scoped Edge Functions or narrowly privileged RPCs. No user metadata claims in authorization.
- **Rate limits:** Cloud/WAF limits for public endpoints; per-user and per-installation limits in Edge Functions for AI, reports, auth-adjacent functions, and analytics. Use a managed Redis rate limiter if sustained attack traffic makes database counters expensive.
- **Encryption/secrets:** TLS everywhere; provider secrets in Supabase Edge secrets/CI secret manager, not database rows or clients. Minimize PII, hash IP in audit logs, redact AI payloads by default, use signed URLs for private objects.
- **API safety:** Zod/Valibot equivalent runtime schemas in TypeScript; maximum request body sizes; request IDs; allowlisted patches; pagination cap; CORS allowlist; no SQL built from input.
- **Observability:** Sentry captures function/Flutter errors with PII scrubbing; structured API logs omit auth headers, tokens, FCM tokens, payment payloads, and full prompts.

| Threat | Severity | Mitigation |
|---|---:|---|
| Cross-user read/write (BOLA/IDOR) | Critical | RLS on every exposed table, ownership `USING` + `WITH CHECK`, server-side resource lookup, policy tests. |
| Privilege escalation by edited metadata | Critical | Only `app_metadata` staff role; no trust in user metadata; force token refresh after role updates. |
| Forged/replayed payment webhook | Critical | Raw-body HMAC, durable provider-event unique key, state transition lock, reconcile job, audit. |
| Secret leakage in Flutter/logs | Critical | Publishable key only in app; secret scan CI; redacted structured logs; provider keys Edge-only. |
| AI prompt/data exfiltration | High | Feature-specific schemas, redaction, no background private data retrieval without scope, quota, retention controls. |
| Storage path traversal / public data leak | High | Private buckets, strict UID-prefix Storage RLS, MIME/size validation, signed URLs. |
| Notification flooding / duplicate send | High | Dedupe key, job uniqueness, channel rate limit, bounded retries, dead-letter visibility. |
| Hot partitions / DB exhaustion | High at scale | Correct composite indexes, partitions, keyset pagination, pooled connections, batch workers. |
| Report/export data retention leak | Medium | Private paths, short expiry, scheduled purge, audit download action. |
| Stale staff authorization | Medium | Short access JWT, session refresh on role change, server-side admin action audit. |

---

## 11. Performance and scale strategy

| Scale | Database / API posture | Operations threshold |
|---:|---|---|
| 100–1,000 | One production Supabase project, indexes in this design, direct RLS CRUD, cron jobs every minute. | Baseline Sentry/PostHog dashboards and backup restore drill. |
| 10,000 | Partition append-only tables, enforce keyset pagination, batch FCM/PostHog exports, private reporting MVs. | Query/Index review from slow-query logs monthly; load test task list and report flows. |
| 100,000 | Use pooled database connections (transaction mode for app/API traffic), scheduled partition retention, cached entitlement read, report workers in bounded batches. | Connection pool, job lag, push success, webhook/reconcile SLO alerts. |
| 1,000,000 | Maintain operational Postgres for current user data; keep high-cardinality analytics in PostHog/warehouse; archive old partitions; introduce read replicas / regional strategy only after measured reads demand it. | Capacity plan per product, provider quotas, disaster-recovery test, multiregion decision based on latency/compliance. |

### Mandatory query patterns

- List tasks with `where user_id = ? and status in (...) order by due_at, created_at limit ?`; matches `tasks_owner_status_due_idx`.
- Cursor pagination uses `(due_at, id)` or `(created_at, id)`, never `OFFSET` on large tables.
- `analytics_events`, `audit_logs`, and `api_logs` always filter a time range so PostgreSQL prunes partitions.
- Do not put unindexed JSON predicates on hot paths. Promote repeated query properties to typed columns and index them.
- RLS filters must have supporting owner/membership indexes. Use `(select auth.uid())` in policies.
- Flutter uses local cache for immutable/static catalog and last known state; invalidate with Realtime only for user-visible deltas. Do not open one Realtime channel per task.

---

## 12. Multi-app ecosystem boundary

| Shared now | Product-owned forever unless a real cross-product use emerges |
|---|---|
| `auth.users`, `shared.users`, profiles, per-app settings, memberships, device installations, notification inbox/deliveries, analytics envelope, audit/API logs, billing catalog/subscriptions/payments, AI interaction ledger | `labya.*` work domain; future `lifeops.*` decisions/plans; future `money.*` accounts, transactions, budgets, financial calculations. |

Rules:

- Every product-scoped shared record has `app_key`; every product table is in that product's schema.
- A LifeOps feature must not query `labya.tasks` directly. Cross-product experiences use an explicit Edge Function / reporting contract with only user-consented aggregated data.
- Auth identity and billing entitlement are shared; user content is not. A user may delete Labya data without deleting their account, LifeOps data, or Money Autopilot data.
- Notification routing is shared, but message type/data contracts are versioned by `app_key`.
- AI uses a shared quota/audit interface, with each product supplying its own feature schema and redaction policy.

---

## 13. Implementation and migration plan

```mermaid
flowchart LR
  A[Foundation: environments, Auth, secrets] --> B[Shared schema + bootstrap trigger]
  B --> C[RLS/grants + policy tests]
  C --> D[Labya tasks/goals/habits + Flutter CRUD]
  D --> E[Notifications/storage/realtime]
  C --> F[Billing catalog + Razorpay webhook]
  D --> G[Analytics + Sentry]
  E & F & G --> H[Reports/AI/workers]
  H --> I[Load tests, runbooks, Play release]
```

| Window | Deliverables | Exit gate |
|---|---|---|
| Week 1 | Separate local/staging/prod projects; Supabase CLI and migration workflow; Auth (email + Google); custom SMTP; secret inventory; `shared.apps/users/profiles/settings/memberships`; user bootstrap trigger. | Sign-up/sign-in/sign-out, account deletion path, restore test, no secret in Flutter. |
| Week 2 | All Labya operational tables, indexes, RPCs, explicit grants, full RLS matrix and policy tests; Flutter direct CRUD with keyset pagination. | Owner/other-user/anon/admin policy tests pass; task and habit happy paths work offline/retry-safe. |
| Week 3 | FCM device registration, notification outbox/worker, private Storage buckets, Realtime inbox/task updates, Sentry and structured logs. | Duplicate notification, invalid token, storage cross-user, and job-retry tests pass. |
| Week 4 | Billing catalog, Razorpay test-mode checkout, raw webhook verification, idempotency, reconciliation, subscription entitlement gate. | Replay/out-of-order/failed/refunded webhook tests pass; no client amount or plan trust. |
| Month 2 | Analytics event gateway + PostHog dashboards; report generation; Postgres partition cron/retention; AI orchestrator with quotas and redaction. | KPI events validated, reports use private signed storage, operational dashboards and alerts live. |
| Month 3 | Load test at expected peak; backup/restore and incident rehearsal; privacy/deletion export; store release checks; production hardening. | Defined SLOs, runbooks, rollback drill, Play Store closed-test release. |

### Critical path

`environment + auth → shared identity → RLS/grants/tests → Labya domain → notification/storage → billing webhook → production observability/load test`.

Do not start Razorpay production collection or Play Store public release before the Week 4 idempotency/reconciliation tests, Week 3 device/storage policy tests, and Month 3 recovery runbook pass.

---

## 14. Production acceptance checklist

- [ ] Supabase schemas, grants, RLS policies, functions, and partitions are applied through reviewed migrations and tested in staging.
- [ ] Every client query is backed by an owner/time/order index and uses bounded/keyset pagination.
- [ ] `app_private`, `reporting`, audit, provider-event, and queue tables are absent from the Data API.
- [ ] A policy test proves that user B cannot read or mutate every resource created by user A.
- [ ] Edge Functions reject missing/invalid JWTs except the signed Razorpay webhook, which verifies its own signature from raw bytes.
- [ ] Razorpay webhook replay, provider retry, payment failure, cancellation, refund, and reconciliation are tested.
- [ ] Storage tests reject another user's path, oversized object, and disallowed MIME type.
- [ ] Notification jobs show queue depth, retry age, provider failures, dedupe rate, and invalid FCM tokens.
- [ ] Sentry scrubs PII/secrets; PostHog receives only allowlisted properties.
- [ ] Restore, account deletion, data export, and incident runbooks have been rehearsed in staging.

