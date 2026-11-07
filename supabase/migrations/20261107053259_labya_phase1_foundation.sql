-- Labya V2 Phase 1 foundation.
-- This migration is additive and intentionally keeps the existing LifeOps public
-- schema and client contract in place. It does not backfill or mutate existing
-- production rows.

-- -----------------------------------------------------------------------------
-- Existing-resource hardening: keep soft-deleted resources hidden while allowing
-- an owner to set deleted_at. The prior UPDATE WITH CHECK required deleted_at to
-- remain null, which prevented the existing client-side soft-delete operation.
-- -----------------------------------------------------------------------------
alter table public.tasks add column if not exists deleted_at timestamptz;
alter table public.habits add column if not exists deleted_at timestamptz;
alter table public.goals add column if not exists deleted_at timestamptz;

create index if not exists tasks_user_active_idx
  on public.tasks (user_id, created_at desc) where deleted_at is null;
create index if not exists habits_user_active_idx
  on public.habits (user_id, created_at desc) where deleted_at is null;
create index if not exists goals_user_active_idx
  on public.goals (user_id, created_at desc) where deleted_at is null;

drop policy if exists tasks_select_own on public.tasks;
drop policy if exists tasks_insert_own on public.tasks;
drop policy if exists tasks_update_own on public.tasks;
drop policy if exists tasks_delete_own on public.tasks;
create policy tasks_select_own on public.tasks
  for select to authenticated
  using (user_id = (select auth.uid()) and deleted_at is null);
create policy tasks_insert_own on public.tasks
  for insert to authenticated
  with check (user_id = (select auth.uid()) and deleted_at is null);
create policy tasks_update_own on public.tasks
  for update to authenticated
  using (user_id = (select auth.uid()) and deleted_at is null)
  with check (user_id = (select auth.uid()));

drop policy if exists habits_select_own on public.habits;
drop policy if exists habits_insert_own on public.habits;
drop policy if exists habits_update_own on public.habits;
drop policy if exists habits_delete_own on public.habits;
create policy habits_select_own on public.habits
  for select to authenticated
  using (user_id = (select auth.uid()) and deleted_at is null);
create policy habits_insert_own on public.habits
  for insert to authenticated
  with check (user_id = (select auth.uid()) and deleted_at is null);
create policy habits_update_own on public.habits
  for update to authenticated
  using (user_id = (select auth.uid()) and deleted_at is null)
  with check (user_id = (select auth.uid()));

drop policy if exists goals_select_own on public.goals;
drop policy if exists goals_insert_own on public.goals;
drop policy if exists goals_update_own on public.goals;
drop policy if exists goals_delete_own on public.goals;
create policy goals_select_own on public.goals
  for select to authenticated
  using (user_id = (select auth.uid()) and deleted_at is null);
create policy goals_insert_own on public.goals
  for insert to authenticated
  with check (user_id = (select auth.uid()) and deleted_at is null);
create policy goals_update_own on public.goals
  for update to authenticated
  using (user_id = (select auth.uid()) and deleted_at is null)
  with check (user_id = (select auth.uid()));

-- -----------------------------------------------------------------------------
-- Profile additions and notification preferences. Existing profile rows retain
-- their values; no default preference rows are backfilled.
-- -----------------------------------------------------------------------------
alter table public.profiles
  add column if not exists avatar_path text,
  add column if not exists locale text not null default 'en-IN',
  add column if not exists onboarding_completed_at timestamptz;

alter table public.profiles
  drop constraint if exists profiles_avatar_path_length;
alter table public.profiles
  add constraint profiles_avatar_path_length
  check (avatar_path is null or char_length(avatar_path) <= 512);

create table if not exists public.notification_preferences (
  user_id uuid primary key references auth.users(id) on delete cascade,
  push_enabled boolean not null default true,
  email_enabled boolean not null default true,
  in_app_enabled boolean not null default true,
  quiet_hours_start time,
  quiet_hours_end time,
  timezone text not null default 'UTC' check (char_length(timezone) between 1 and 64),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint notification_preferences_quiet_hours_complete
    check ((quiet_hours_start is null) = (quiet_hours_end is null))
);
create index if not exists notification_preferences_enabled_idx
  on public.notification_preferences (user_id)
  where push_enabled or email_enabled or in_app_enabled;

alter table public.notification_preferences enable row level security;
drop policy if exists notification_preferences_select_own on public.notification_preferences;
drop policy if exists notification_preferences_insert_own on public.notification_preferences;
drop policy if exists notification_preferences_update_own on public.notification_preferences;
create policy notification_preferences_select_own on public.notification_preferences
  for select to authenticated using (user_id = (select auth.uid()));
create policy notification_preferences_insert_own on public.notification_preferences
  for insert to authenticated with check (user_id = (select auth.uid()));
create policy notification_preferences_update_own on public.notification_preferences
  for update to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));

drop trigger if exists notification_preferences_set_updated_at on public.notification_preferences;
create trigger notification_preferences_set_updated_at
before update on public.notification_preferences
for each row execute function public.set_updated_at();

-- -----------------------------------------------------------------------------
-- Audit log, XP ledger, user statistics, and achievements.
-- Audit and XP writes are performed only by narrowly scoped trigger/functions;
-- clients can read their own derived history but cannot insert or mutate it.
-- -----------------------------------------------------------------------------
create table if not exists public.audit_logs (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  action text not null check (action in (
    'TASK_CREATED', 'TASK_COMPLETED', 'TASK_DELETED',
    'HABIT_CREATED', 'HABIT_COMPLETED', 'HABIT_DELETED',
    'GOAL_CREATED', 'GOAL_COMPLETED', 'GOAL_DELETED'
  )),
  entity_type text not null check (entity_type in ('task', 'habit', 'goal')),
  entity_id uuid not null,
  metadata jsonb not null default '{}'::jsonb check (jsonb_typeof(metadata) = 'object'),
  created_at timestamptz not null default now()
);
create index if not exists audit_logs_user_created_idx
  on public.audit_logs (user_id, created_at desc);
create index if not exists audit_logs_entity_created_idx
  on public.audit_logs (entity_type, entity_id, created_at desc);

create table if not exists public.user_stats (
  user_id uuid primary key references auth.users(id) on delete cascade,
  total_xp bigint not null default 0 check (total_xp >= 0),
  current_level integer not null default 1 check (current_level >= 1),
  tasks_completed bigint not null default 0 check (tasks_completed >= 0),
  habits_completed bigint not null default 0 check (habits_completed >= 0),
  goals_completed bigint not null default 0 check (goals_completed >= 0),
  current_streak integer not null default 0 check (current_streak >= 0),
  longest_streak integer not null default 0 check (longest_streak >= 0),
  last_xp_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.xp_events (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  action text not null check (action in ('TASK_COMPLETED', 'HABIT_COMPLETED', 'GOAL_COMPLETED')),
  entity_type text not null check (entity_type in ('task', 'habit', 'goal')),
  entity_id uuid not null,
  source_key text not null check (char_length(source_key) between 1 and 200),
  xp_amount integer not null check (xp_amount > 0),
  created_at timestamptz not null default now(),
  unique (user_id, action, source_key)
);
create index if not exists xp_events_user_created_idx
  on public.xp_events (user_id, created_at desc);

create table if not exists public.achievements (
  id uuid primary key default gen_random_uuid(),
  code text not null unique check (code ~ '^[A-Z0-9_]{3,80}$'),
  title text not null check (char_length(title) between 1 and 120),
  description text not null check (char_length(description) between 1 and 500),
  criteria jsonb not null check (jsonb_typeof(criteria) = 'object'),
  is_active boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists public.user_achievements (
  user_id uuid not null references auth.users(id) on delete cascade,
  achievement_id uuid not null references public.achievements(id) on delete restrict,
  awarded_at timestamptz not null default now(),
  primary key (user_id, achievement_id)
);
create index if not exists user_achievements_user_awarded_idx
  on public.user_achievements (user_id, awarded_at desc);

insert into public.achievements (code, title, description, criteria) values
  ('FIRST_TASK', 'First step', 'Create your first task.', '{"event":"task_created","count":1}'::jsonb),
  ('FIRST_GOAL', 'A direction', 'Create your first goal.', '{"event":"goal_created","count":1}'::jsonb),
  ('FIRST_HABIT', 'A rhythm begins', 'Create your first habit.', '{"event":"habit_created","count":1}'::jsonb),
  ('SEVEN_DAY_STREAK', 'Seven in a row', 'Complete a habit for seven consecutive days.', '{"habit_streak_days":7}'::jsonb),
  ('THIRTY_DAY_STREAK', 'Thirty in a row', 'Complete a habit for thirty consecutive days.', '{"habit_streak_days":30}'::jsonb),
  ('ONE_HUNDRED_COMPLETIONS', 'Century of momentum', 'Complete one hundred tasks, habits, or goals.', '{"total_completions":100}'::jsonb)
on conflict (code) do nothing;

alter table public.audit_logs enable row level security;
alter table public.user_stats enable row level security;
alter table public.xp_events enable row level security;
alter table public.achievements enable row level security;
alter table public.user_achievements enable row level security;

drop policy if exists audit_logs_select_own on public.audit_logs;
create policy audit_logs_select_own on public.audit_logs
  for select to authenticated using (user_id = (select auth.uid()));

drop policy if exists user_stats_select_own on public.user_stats;
create policy user_stats_select_own on public.user_stats
  for select to authenticated using (user_id = (select auth.uid()));

drop policy if exists xp_events_select_own on public.xp_events;
create policy xp_events_select_own on public.xp_events
  for select to authenticated using (user_id = (select auth.uid()));

drop policy if exists achievements_select_active on public.achievements;
create policy achievements_select_active on public.achievements
  for select to authenticated using (is_active = true);

drop policy if exists user_achievements_select_own on public.user_achievements;
create policy user_achievements_select_own on public.user_achievements
  for select to authenticated using (user_id = (select auth.uid()));

grant select, insert, update on public.notification_preferences to authenticated;
grant select on public.audit_logs, public.user_stats, public.xp_events,
  public.achievements, public.user_achievements to authenticated;

drop trigger if exists user_stats_set_updated_at on public.user_stats;
create trigger user_stats_set_updated_at
before update on public.user_stats
for each row execute function public.set_updated_at();

-- Security-definer helpers are trigger / Edge Function internals. No public role
-- can invoke them directly.
create or replace function public.xp_for_action(p_action text)
returns integer
language sql
immutable
set search_path = pg_catalog
as $$
  select case p_action
    when 'TASK_COMPLETED' then 10
    when 'HABIT_COMPLETED' then 5
    when 'GOAL_COMPLETED' then 100
    else 0
  end;
$$;

create or replace function public.level_for_xp(p_total_xp bigint)
returns integer
language sql
immutable
set search_path = pg_catalog
as $$
  select greatest(1, floor(sqrt(greatest(p_total_xp, 0)::numeric / 100))::integer + 1);
$$;

create or replace function public.append_audit_log(
  p_user_id uuid,
  p_action text,
  p_entity_type text,
  p_entity_id uuid,
  p_metadata jsonb default '{}'::jsonb
)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
begin
  insert into public.audit_logs (user_id, action, entity_type, entity_id, metadata)
  values (p_user_id, p_action, p_entity_type, p_entity_id, coalesce(p_metadata, '{}'::jsonb));
end;
$$;

create or replace function public.award_xp(
  p_user_id uuid,
  p_action text,
  p_entity_type text,
  p_entity_id uuid,
  p_source_key text
)
returns table (awarded boolean, total_xp bigint, current_level integer)
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_xp integer;
  v_stats public.user_stats%rowtype;
  v_current_streak integer := 0;
  v_longest_streak integer := 0;
begin
  if p_user_id is null or p_entity_id is null or coalesce(btrim(p_source_key), '') = '' then
    raise exception 'Invalid XP award input' using errcode = '22023';
  end if;

  v_xp := public.xp_for_action(p_action);
  if v_xp = 0 then
    raise exception 'Unsupported XP action: %', p_action using errcode = '22023';
  end if;

  insert into public.xp_events (user_id, action, entity_type, entity_id, source_key, xp_amount)
  values (p_user_id, p_action, p_entity_type, p_entity_id, p_source_key, v_xp)
  on conflict (user_id, action, source_key) do nothing;

  if not found then
    select * into v_stats from public.user_stats where user_id = p_user_id;
    return query select false, coalesce(v_stats.total_xp, 0), coalesce(v_stats.current_level, 1);
    return;
  end if;

  if p_action = 'HABIT_COMPLETED' then
    with habit_days as (
      select distinct hc.completed_on
      from public.habit_completions hc
      join public.habits h on h.id = hc.habit_id
      where h.user_id = p_user_id
    ),
    grouped_days as (
      select completed_on,
             completed_on - row_number() over (order by completed_on)::integer as streak_group
      from habit_days
    ),
    streaks as (
      select count(*)::integer as days, max(completed_on) as last_day
      from grouped_days
      group by streak_group
    )
    select coalesce(max(days) filter (where last_day = current_date), 0), coalesce(max(days), 0)
    into v_current_streak, v_longest_streak
    from streaks;
  end if;

  insert into public.user_stats (
    user_id, total_xp, current_level, tasks_completed, habits_completed, goals_completed,
    current_streak, longest_streak, last_xp_at
  )
  values (
    p_user_id,
    v_xp,
    public.level_for_xp(v_xp),
    case when p_action = 'TASK_COMPLETED' then 1 else 0 end,
    case when p_action = 'HABIT_COMPLETED' then 1 else 0 end,
    case when p_action = 'GOAL_COMPLETED' then 1 else 0 end,
    v_current_streak,
    v_longest_streak,
    now()
  )
  on conflict (user_id) do update
  set total_xp = public.user_stats.total_xp + excluded.total_xp,
      current_level = public.level_for_xp(public.user_stats.total_xp + excluded.total_xp),
      tasks_completed = public.user_stats.tasks_completed + excluded.tasks_completed,
      habits_completed = public.user_stats.habits_completed + excluded.habits_completed,
      goals_completed = public.user_stats.goals_completed + excluded.goals_completed,
      current_streak = case when p_action = 'HABIT_COMPLETED' then excluded.current_streak else public.user_stats.current_streak end,
      longest_streak = greatest(public.user_stats.longest_streak, excluded.longest_streak),
      last_xp_at = excluded.last_xp_at
  returning * into v_stats;

  return query select true, v_stats.total_xp, v_stats.current_level;
end;
$$;

create or replace function public.award_task_xp(p_user_id uuid, p_task_id uuid)
returns table (awarded boolean, total_xp bigint, current_level integer)
language sql
security definer
set search_path = pg_catalog, public
as $$
  select * from public.award_xp(p_user_id, 'TASK_COMPLETED', 'task', p_task_id, format('task:%s', p_task_id));
$$;

create or replace function public.award_habit_xp(p_user_id uuid, p_habit_id uuid, p_completed_on date)
returns table (awarded boolean, total_xp bigint, current_level integer)
language sql
security definer
set search_path = pg_catalog, public
as $$
  select * from public.award_xp(
    p_user_id,
    'HABIT_COMPLETED',
    'habit',
    p_habit_id,
    format('habit:%s:%s', p_habit_id, p_completed_on)
  );
$$;

create or replace function public.award_goal_xp(p_user_id uuid, p_goal_id uuid)
returns table (awarded boolean, total_xp bigint, current_level integer)
language sql
security definer
set search_path = pg_catalog, public
as $$
  select * from public.award_xp(p_user_id, 'GOAL_COMPLETED', 'goal', p_goal_id, format('goal:%s', p_goal_id));
$$;

create or replace function public.evaluate_achievements(p_user_id uuid)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
begin
  if p_user_id is null then
    raise exception 'User is required' using errcode = '22023';
  end if;

  with habit_days as (
    select distinct hc.habit_id, hc.completed_on
    from public.habit_completions hc
    join public.habits h on h.id = hc.habit_id
    where h.user_id = p_user_id
  ),
  grouped_habit_days as (
    select habit_id,
           completed_on,
           completed_on - row_number() over (partition by habit_id order by completed_on)::integer as streak_group
    from habit_days
  ),
  streak_lengths as (
    select count(*)::integer as days
    from grouped_habit_days
    group by habit_id, streak_group
  ),
  eligible as (
    select 'FIRST_TASK'::text as code
      where exists (select 1 from public.tasks where user_id = p_user_id)
    union all
    select 'FIRST_GOAL'
      where exists (select 1 from public.goals where user_id = p_user_id)
    union all
    select 'FIRST_HABIT'
      where exists (select 1 from public.habits where user_id = p_user_id)
    union all
    select 'SEVEN_DAY_STREAK'
      where exists (select 1 from streak_lengths where days >= 7)
    union all
    select 'THIRTY_DAY_STREAK'
      where exists (select 1 from streak_lengths where days >= 30)
    union all
    select 'ONE_HUNDRED_COMPLETIONS'
      where coalesce((
        select tasks_completed + habits_completed + goals_completed
        from public.user_stats
        where user_id = p_user_id
      ), 0) >= 100
  )
  insert into public.user_achievements (user_id, achievement_id)
  select p_user_id, a.id
  from eligible e
  join public.achievements a on a.code = e.code and a.is_active
  on conflict do nothing;
end;
$$;

-- Audit and XP trigger functions. Metadata intentionally excludes task notes,
-- titles, and user-entered descriptions so the audit stream remains safe to query.
create or replace function public.audit_task_change()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
begin
  if tg_op = 'INSERT' then
    perform public.append_audit_log(new.user_id, 'TASK_CREATED', 'task', new.id, '{}'::jsonb);
    if new.completed then
      perform public.append_audit_log(new.user_id, 'TASK_COMPLETED', 'task', new.id, '{}'::jsonb);
      perform public.award_task_xp(new.user_id, new.id);
    end if;
    perform public.evaluate_achievements(new.user_id);
  elsif old.deleted_at is null and new.deleted_at is not null then
    perform public.append_audit_log(new.user_id, 'TASK_DELETED', 'task', new.id, '{}'::jsonb);
  elsif not old.completed and new.completed then
    perform public.append_audit_log(new.user_id, 'TASK_COMPLETED', 'task', new.id, '{}'::jsonb);
    perform public.award_task_xp(new.user_id, new.id);
    perform public.evaluate_achievements(new.user_id);
  end if;
  return new;
end;
$$;

create or replace function public.audit_habit_change()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
begin
  if tg_op = 'INSERT' then
    perform public.append_audit_log(new.user_id, 'HABIT_CREATED', 'habit', new.id,
      jsonb_build_object('frequency', new.frequency));
    perform public.evaluate_achievements(new.user_id);
  elsif old.deleted_at is null and new.deleted_at is not null then
    perform public.append_audit_log(new.user_id, 'HABIT_DELETED', 'habit', new.id, '{}'::jsonb);
  end if;
  return new;
end;
$$;

create or replace function public.audit_habit_completion()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_user_id uuid;
begin
  select user_id into v_user_id from public.habits where id = new.habit_id;
  if v_user_id is null then
    raise exception 'Habit owner not found' using errcode = '23503';
  end if;
  perform public.append_audit_log(v_user_id, 'HABIT_COMPLETED', 'habit', new.habit_id,
    jsonb_build_object('completed_on', new.completed_on));
  perform public.award_habit_xp(v_user_id, new.habit_id, new.completed_on);
  perform public.evaluate_achievements(v_user_id);
  return new;
end;
$$;

create or replace function public.audit_goal_change()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_new_completed boolean;
  v_old_completed boolean;
begin
  v_new_completed := new.completed_at is not null or new.progress >= new.target;
  if tg_op = 'INSERT' then
    perform public.append_audit_log(new.user_id, 'GOAL_CREATED', 'goal', new.id, '{}'::jsonb);
    if v_new_completed then
      perform public.append_audit_log(new.user_id, 'GOAL_COMPLETED', 'goal', new.id, '{}'::jsonb);
      perform public.award_goal_xp(new.user_id, new.id);
    end if;
    perform public.evaluate_achievements(new.user_id);
  elsif old.deleted_at is null and new.deleted_at is not null then
    perform public.append_audit_log(new.user_id, 'GOAL_DELETED', 'goal', new.id, '{}'::jsonb);
  else
    v_old_completed := old.completed_at is not null or old.progress >= old.target;
    if not v_old_completed and v_new_completed then
      perform public.append_audit_log(new.user_id, 'GOAL_COMPLETED', 'goal', new.id, '{}'::jsonb);
      perform public.award_goal_xp(new.user_id, new.id);
      perform public.evaluate_achievements(new.user_id);
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists tasks_audit_xp on public.tasks;
create trigger tasks_audit_xp
after insert or update of completed, deleted_at on public.tasks
for each row execute function public.audit_task_change();

drop trigger if exists habits_audit on public.habits;
create trigger habits_audit
after insert or update of deleted_at on public.habits
for each row execute function public.audit_habit_change();

drop trigger if exists habit_completions_audit_xp on public.habit_completions;
create trigger habit_completions_audit_xp
after insert on public.habit_completions
for each row execute function public.audit_habit_completion();

drop trigger if exists goals_audit_xp on public.goals;
create trigger goals_audit_xp
after insert or update of progress, completed_at, deleted_at on public.goals
for each row execute function public.audit_goal_change();

revoke all on function public.xp_for_action(text) from public;
revoke all on function public.level_for_xp(bigint) from public;
revoke all on function public.append_audit_log(uuid, text, text, uuid, jsonb) from public;
revoke all on function public.award_xp(uuid, text, text, uuid, text) from public;
revoke all on function public.award_task_xp(uuid, uuid) from public;
revoke all on function public.award_habit_xp(uuid, uuid, date) from public;
revoke all on function public.award_goal_xp(uuid, uuid) from public;
revoke all on function public.evaluate_achievements(uuid) from public;
revoke all on function public.audit_task_change() from public;
revoke all on function public.audit_habit_change() from public;
revoke all on function public.audit_habit_completion() from public;
revoke all on function public.audit_goal_change() from public;

grant execute on function public.award_xp(uuid, text, text, uuid, text) to service_role;
grant execute on function public.award_task_xp(uuid, uuid) to service_role;
grant execute on function public.award_habit_xp(uuid, uuid, date) to service_role;
grant execute on function public.award_goal_xp(uuid, uuid) to service_role;
grant execute on function public.evaluate_achievements(uuid) to service_role;
