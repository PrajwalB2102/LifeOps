# Labya V2 Phase 1 gap analysis

**Scope:** repository migration history, Edge Functions, and React data access as of 7 November 2026.  
**Important:** no live production catalog was queried. This is a migration-source analysis, not a substitute for `supabase db pull`, migration-history verification, or a staging rehearsal against the linked project.

## Executive decision

LifeOps is already a production `public`-schema application. Phase 1 must extend that contract in place; it must not rename, move, or replace existing profile, task, habit, completion, or goal tables. The later Labya V2 multi-schema target (`shared`, `labya`, `app_private`, `reporting`) remains the destination architecture, not a safe first migration for existing users.

## Existing database state

| Table | Existing columns | Existing indexes | Existing RLS |
|---|---|---|---|
| `public.profiles` | `id`, `display_name`, `pronouns`, `timezone`, `created_at`, `updated_at` | Primary key `id` | Own `SELECT`, `INSERT`, `UPDATE` |
| `public.tasks` | `id`, `user_id`, `title`, `notes`, `due_date`, `completed`, `completed_at`, timestamps, `deleted_at` | User; user/due date; user/completed; user/created; active-user partial | Own active `SELECT`, owner `INSERT`, active-owner `UPDATE`; no physical delete policy |
| `public.habits` | `id`, `user_id`, `title`, `frequency`, timestamps, `archived_at`, `deleted_at` | User; user/archived; active-user partial | Own active `SELECT`, owner `INSERT`, active-owner `UPDATE`; no physical delete policy |
| `public.habit_completions` | `habit_id`, `completed_on`, `created_at` | Composite primary key `(habit_id, completed_on)` | CRUD allowed only when the parent habit is owned and active |
| `public.goals` | `id`, `user_id`, `title`, `description`, `area`, `target`, `progress`, `deadline`, timestamps, `completed_at`, `deleted_at` | User; user/deadline; user/created; active-user partial | Own active `SELECT`, owner `INSERT`, active-owner `UPDATE`; no physical delete policy |

### Existing Edge Functions

| Function | Current behavior | Gap against Labya V2 |
|---|---|---|
| `delete-account` | Manually validates bearer access token, rate-limits in memory, deletes `auth.users` with service key | No shared structured Function utility, durable rate limit, audit event, or user-data lifecycle coordinator. It is not changed by this phase. |

### Existing React models and compatibility constraints

| Frontend model | Database mapping | Compatibility constraint |
|---|---|---|
| Task `{ id, title, notes, due, done }` | `tasks.title`, `notes`, `due_date`, `completed` | Existing client queries active rows with `deleted_at IS NULL`; `completed_at` is kept in a local metadata map. |
| Habit `{ id, title, frequency, completions }` | `habits`, joined client-side with `habit_completions` | Completion key is one row per habit/date. No `user_id` exists in completion rows, so ownership is derived via `habits`. |
| Goal `{ id, title, description, area, target, progress, deadline }` | `goals` | Completion is inferred from `progress >= target` and persisted in `completed_at`. |
| Profile `{ name, pronouns, timezone }` | `profiles` | The app creates a profile lazily after auth; a migration must not require profile additions to be populated at signup. |

## Blueprint comparison

### Tables

| Blueprint table / capability | Status | Phase 1 decision |
|---|---|---|
| Users / profiles / settings | Auth users + minimal `profiles` exist; no user settings | Enhance `profiles`; add `notification_preferences`. Defer a shared `users/settings` split. |
| Activities | Missing | Defer to product-domain Phase 2. |
| Tasks / goals / habits / completions | Present as LifeOps legacy model | Preserve public tables and add audit/XP hooks. Defer V2 `labya.*` model, memberships, schedules, and streak cache. |
| Streaks | Derived in React only | Defer persisted streak cache; achievement evaluator calculates consecutive completion dates from source rows. |
| Achievements | Missing | Add `achievements` and `user_achievements`. |
| Notifications / preferences | Missing | Add `notification_preferences`; defer inbox, jobs, provider delivery, and FCM device table. |
| Analytics / API logs / AI interactions | Missing | Defer durable pipelines to Phase 2. Existing provider-agnostic client analytics remains untouched. |
| Subscriptions / payments | Missing | Defer Razorpay and entitlement implementation. |
| Audit logs | Missing | Add append-only `audit_logs` for task, habit, and goal lifecycle events. |
| XP / user stats | Missing | Add idempotent `xp_events` ledger and `user_stats`. |

### Missing columns / indexes

| Object | Existing | Missing for Phase 1 | Action |
|---|---|---|---|
| `profiles` | Name, pronouns, timezone | `avatar_path`, `locale`, onboarding timestamp | Add nullable/defaulted columns without backfill. |
| `tasks`, `habits`, `goals` | Soft-delete columns and active partial indexes already exist | Safe soft-delete UPDATE policy | Replace only policies in a new migration. |
| `habit_completions` | `(habit_id, completed_on)` PK | User-oriented completion lookup | Not required now; parent-habit join is bounded by a user's habit ids. Reassess when reports/streak queries become hot. |
| Audit stream | None | User and entity access paths | Add `(user_id, created_at desc)` and `(entity_type, entity_id, created_at desc)`. |
| XP stream | None | Idempotency and history paths | Add unique `(user_id, action, source_key)` plus user/time index. |
| Achievement grants | None | Per-user award history | Add `(user_id, achievement_id)` PK and user/recent award index. |

### RLS gaps

1. **Soft-delete writes are currently blocked.** Existing `tasks`, `habits`, and `goals` updates require `deleted_at IS NULL` in `WITH CHECK`; an owner cannot change that column to a timestamp. The new migration changes `USING` to require an active old row while `WITH CHECK` verifies only ownership. Deleted rows stay hidden and cannot be restored through the client policy.
2. **New Phase 1 tables need RLS before Data API access.** Users may read only their own audit, XP, stats, preferences, and achievement grants. Clients cannot write audit, XP, stats, or achievement tables.
3. **Existing profile policies are sound for their current data shape.** Column-level restrictions are not needed until staff/system columns are added.
4. **No current policy grants physical deletion.** Preserve this; soft delete remains update-only.

## Implementation risks and controls

| Risk | Control in Phase 1 |
|---|---|
| Historical completed items receive surprise XP or achievement writes | Triggers operate only on new inserts/updates after deployment. No migration backfill runs. |
| A user repeatedly toggles an item to farm XP | `xp_events` has a user/action/source unique key. Tasks/goals award once per entity; habits once per habit/day. |
| Audit logs expose private notes/title content | Trigger metadata excludes user-entered titles, notes, and descriptions. |
| Security-definer helper becomes an API bypass | Every helper has fixed `search_path`, is never granted to client roles, and only service role gets the two explicit worker functions. |
| Current UI starts failing after RLS change | Existing table names and visible columns remain unchanged; the only behavior change is that its intended soft-delete update becomes permitted. |

## Verification required before production apply

1. Link the project and compare remote migration history with `supabase migration list --linked`.
2. Start local Supabase, apply migrations from zero, and run `supabase test db --local supabase/tests`.
3. Apply to staging first. Test an existing account's read/create/complete/soft-delete flows, then cross-user RLS denial.
4. Confirm production Data API exposure/grants match the linked project; do not rely on a fresh-project default.
