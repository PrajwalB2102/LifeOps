begin;

select plan(17);

select is(public.xp_for_action('TASK_COMPLETED'), 10, 'task completion is worth 10 XP');
select is(public.xp_for_action('HABIT_COMPLETED'), 5, 'habit completion is worth 5 XP');
select is(public.xp_for_action('GOAL_COMPLETED'), 100, 'goal completion is worth 100 XP');
select is(public.level_for_xp(0), 1, 'zero XP is level one');
select is(public.level_for_xp(100), 2, '100 XP is level two');

insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password,
  email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values (
  '11111111-1111-4111-8111-111111111111',
  '00000000-0000-0000-0000-000000000000',
  'authenticated', 'authenticated', 'phase1-test@example.com', 'not-used-in-test',
  now(), '{}'::jsonb, '{}'::jsonb, now(), now()
);

insert into public.tasks (id, user_id, title)
values ('22222222-2222-4222-8222-222222222222', '11111111-1111-4111-8111-111111111111', 'Test task');

select is(
  (select count(*) from public.audit_logs where action = 'TASK_CREATED' and entity_id = '22222222-2222-4222-8222-222222222222'),
  1::bigint,
  'task creation writes one audit row'
);
select ok(
  exists (
    select 1
    from public.user_achievements ua
    join public.achievements a on a.id = ua.achievement_id
    where ua.user_id = '11111111-1111-4111-8111-111111111111' and a.code = 'FIRST_TASK'
  ),
  'first task achievement is granted'
);

update public.tasks
set completed = true, completed_at = now()
where id = '22222222-2222-4222-8222-222222222222';

select is((select total_xp from public.user_stats where user_id = '11111111-1111-4111-8111-111111111111'), 10::bigint, 'task completion awards 10 XP');
select is((select tasks_completed from public.user_stats where user_id = '11111111-1111-4111-8111-111111111111'), 1::bigint, 'task completion increments task statistic');
select is((select count(*) from public.audit_logs where action = 'TASK_COMPLETED' and entity_id = '22222222-2222-4222-8222-222222222222'), 1::bigint, 'task completion writes one audit row');

update public.tasks set completed = false, completed_at = null where id = '22222222-2222-4222-8222-222222222222';
update public.tasks set completed = true, completed_at = now() where id = '22222222-2222-4222-8222-222222222222';

select is((select total_xp from public.user_stats where user_id = '11111111-1111-4111-8111-111111111111'), 10::bigint, 'task XP ledger prevents repeat award after a toggle');

insert into public.habits (id, user_id, title)
values ('33333333-3333-4333-8333-333333333333', '11111111-1111-4111-8111-111111111111', 'Test habit');
insert into public.habit_completions (habit_id, completed_on)
values ('33333333-3333-4333-8333-333333333333', current_date);

select is((select total_xp from public.user_stats where user_id = '11111111-1111-4111-8111-111111111111'), 15::bigint, 'habit completion awards 5 XP');
select is((select habits_completed from public.user_stats where user_id = '11111111-1111-4111-8111-111111111111'), 1::bigint, 'habit completion increments habit statistic');
select is((select count(*) from public.audit_logs where action = 'HABIT_COMPLETED' and entity_id = '33333333-3333-4333-8333-333333333333'), 1::bigint, 'habit completion writes one audit row');

insert into public.goals (id, user_id, title, target, progress)
values ('44444444-4444-4444-8444-444444444444', '11111111-1111-4111-8111-111111111111', 'Test goal', 10, 0);
update public.goals set progress = 10, completed_at = now() where id = '44444444-4444-4444-8444-444444444444';

select is((select total_xp from public.user_stats where user_id = '11111111-1111-4111-8111-111111111111'), 115::bigint, 'goal completion awards 100 XP');
select is((select goals_completed from public.user_stats where user_id = '11111111-1111-4111-8111-111111111111'), 1::bigint, 'goal completion increments goal statistic');

update public.tasks set deleted_at = now() where id = '22222222-2222-4222-8222-222222222222';
select is((select count(*) from public.audit_logs where action = 'TASK_DELETED' and entity_id = '22222222-2222-4222-8222-222222222222'), 1::bigint, 'soft delete writes one audit row');

select * from finish();
rollback;
