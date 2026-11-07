begin;

select plan(5);

insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password,
  email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values
  ('55555555-5555-4555-8555-555555555555', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'phase1-rls-a@example.com', 'not-used-in-test', now(), '{}'::jsonb, '{}'::jsonb, now(), now()),
  ('66666666-6666-4666-8666-666666666666', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'phase1-rls-b@example.com', 'not-used-in-test', now(), '{}'::jsonb, '{}'::jsonb, now(), now());

insert into public.tasks (id, user_id, title) values
  ('77777777-7777-4777-8777-777777777777', '55555555-5555-4555-8555-555555555555', 'User A task'),
  ('88888888-8888-4888-8888-888888888888', '66666666-6666-4666-8666-666666666666', 'User B task');

insert into public.notification_preferences (user_id)
values ('66666666-6666-4666-8666-666666666666');

select set_config('request.jwt.claim.sub', '55555555-5555-4555-8555-555555555555', true);
select set_config('request.jwt.claim.role', 'authenticated', true);
select set_config('request.jwt.claims', '{"sub":"55555555-5555-4555-8555-555555555555","role":"authenticated"}', true);
set local role authenticated;

select is(
  (select count(*) from public.audit_logs where action = 'TASK_CREATED'),
  1::bigint,
  'an authenticated user can read only their own audit rows'
);
select is(
  (select count(*) from public.audit_logs where user_id = '66666666-6666-4666-8666-666666666666'),
  0::bigint,
  'an authenticated user cannot read another user audit row'
);
select lives_ok(
  $$insert into public.notification_preferences (user_id) values ('55555555-5555-4555-8555-555555555555')$$,
  'an authenticated user can create their own notification preferences'
);
select throws_ok(
  $$insert into public.audit_logs (user_id, action, entity_type, entity_id) values ('55555555-5555-4555-8555-555555555555', 'TASK_CREATED', 'task', '77777777-7777-4777-8777-777777777777')$$,
  '42501',
  null,
  'an authenticated user cannot append an audit row directly'
);
select is(
  (select count(*) from public.notification_preferences where user_id = '66666666-6666-4666-8666-666666666666'),
  0::bigint,
  'an authenticated user cannot discover another user preferences'
);

select * from finish();
rollback;
