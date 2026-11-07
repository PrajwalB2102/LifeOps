# Labya V2 Phase 1 implementation report

**Status:** implemented in repository; **not applied to a Supabase environment**.  
**Compatibility policy:** additive changes only. Existing LifeOps tables, columns, client queries, and historical migrations are untouched.

## Delivered files

| File | Purpose |
|---|---|
| `supabase/migrations/20261107053259_labya_phase1_foundation.sql` | Additive Phase 1 schema, safe RLS policy correction, server-only audit/XP/achievement functions and triggers. |
| `supabase/migrations/20261107060110_labya_phase1_access_hardening.sql` | Explicit least-privilege Data API grants; revokes all new-table access from `anon`. |
| `supabase/functions/_shared/http.ts` | Shared JWT validation, structured JSON logging, error response, CORS, and rate-limit contract. |
| `supabase/functions/xp-awarder/index.ts` | Authenticated, state-validated, idempotent XP replay/repair endpoint. |
| `supabase/functions/achievement-awarder/index.ts` | Authenticated award evaluator; returns only the caller's grants. |
| `supabase/functions/daily-maintenance/index.ts` | Internal-secret protected maintenance heartbeat; intentionally has no user-triggered access. |
| `src/types/database.ts` | Supabase-style database, Row/Insert/Update, RPC, helper, and query-result types. |
| `supabase/tests/phase1_foundation.sql` | pgTAP coverage for XP calculations, audit creation, idempotent rewards, stats, and foundation achievements. |
| `supabase/tests/phase1_rls.sql` | pgTAP ownership, no-direct-audit-write, and notification-preference RLS checks. |
| `docs/current-state-audit.md` | Full repository state audit. |
| `docs/labya-v2-gap-analysis.md` | Blueprint comparison and staged migration rationale. |

## Database additions

| Table | Core fields | Index / integrity strategy |
|---|---|---|
| `notification_preferences` | per-user channel flags, quiet-hours range, timezone, timestamps | Primary key user id; quiet-hours completeness check; owner-only RLS. |
| `audit_logs` | UUID, user, action, entity type/id, JSON metadata, time | User/recent and entity/recent indexes; append-only trigger writes; user-read-only RLS. |
| `user_stats` | XP, current level, completion counters, current/longest streak, time | One row per user; non-negative checks; created lazily on first award. |
| `xp_events` | user/action/entity/source key/xp/time | Unique `(user_id, action, source_key)` makes all rewards idempotent; user/recent index. |
| `achievements` | stable code, copy, criteria JSON, active state | Unique code; seed is conflict-safe. |
| `user_achievements` | user, achievement, awarded time | Composite primary key makes an achievement grant unique; user/recent index. |

## RLS and security findings

### Added policies

- `notification_preferences`: own-row `SELECT`, `INSERT`, and `UPDATE` only.
- `audit_logs`, `user_stats`, `xp_events`, `user_achievements`: own-row `SELECT` only.
- `achievements`: authenticated users may select active definitions only.
- No client policies permit direct audit, XP, stats, or achievement grant writes.
- Both migrations explicitly revoke all Phase 1 table privileges from `anon`; `authenticated` receives only own-preference CRUD and read-only access to derived tables.

### Soft-delete policy repair

Tasks, habits, and goals now use an active-row `USING` predicate and an ownership-only `WITH CHECK` predicate. The owner can set `deleted_at`, but soft-deleted rows remain invisible and cannot be restored by a client through the same policy.

### Security-definer containment

Audit/XP/achievement helpers have fixed search paths, accept no client grants, and are invoked by table triggers or service-only Edge Function calls. User metadata is not used for authorization. The Edge Functions authenticate a caller through `auth.getUser(accessToken)` before fetching or invoking user-scoped state. The internal maintenance function deliberately uses a distinct secret header, because a cron/system job is not a user JWT flow.

## XP and achievement behavior

| Event | XP | Idempotency key |
|---|---:|---|
| Task completion | 10 | `task:<task-id>` |
| Habit completion | 5 | `habit:<habit-id>:<completed-on>` |
| Goal completion | 100 | `goal:<goal-id>` |

`award_xp` performs the event-ledger insert and stats update in one transaction. Named wrappers (`award_task_xp`, `award_habit_xp`, `award_goal_xp`) make the domain contract explicit. A completion toggle may add a truthful additional audit record, but the unique XP ledger prevents duplicate XP and counters.

Seeded achievements: `FIRST_TASK`, `FIRST_HABIT`, `FIRST_GOAL`, `SEVEN_DAY_STREAK`, `THIRTY_DAY_STREAK`, and `ONE_HUNDRED_COMPLETIONS`.

## Validation performed

| Check | Result |
|---|---|
| Strict TypeScript check of `src/types/database.ts` | Passed with TypeScript 5.9.3. |
| Deno check of all three new Edge Functions | Passed with Deno 2.6.5. |
| Whitespace/error diff check | Passed. |
| Local database migration + pgTAP run | Blocked: Docker Desktop daemon is not running on this machine. Tests are created but not executed here. |
| Remote/staging migration history | Not queried or changed; no production data was accessed. |

## Risks and deployment gates

1. **Do not apply directly to production first.** Start Docker or provision a staging Supabase project; run a clean local migration and `supabase test db --local supabase/tests`.
2. **Verify remote migration history.** Run `supabase migration list --linked` and compare it with this repository before `db push`; do not repair or squash history blindly.
3. **Run a production data/API exposure review.** Current Supabase projects differ on automatic Data API exposure and grants. Confirm all new RLS tables are exposed only if intended and that `authenticated` grants match the migration.
4. **Historical XP is intentionally not backfilled.** No existing user data is rewritten. XP begins with post-deployment transitions; choose a separate, consented migration if legacy rewards are desired.
5. **Current streak is a daily habit-completion streak.** It counts days with at least one habit completion; per-habit streak caches are a later Phase 2 concern.
6. **Rate limiting is a typed scaffold only.** Before exposing XP/achievement functions to any client feature, replace the placeholder with an enforced durable limiter and configure `ALLOWED_ORIGINS`.
7. **Internal maintenance is a heartbeat.** Configure `INTERNAL_CRON_SECRET` and schedule it only after a real cron runner is selected; queue/report/notification jobs are not in this phase.

## Production readiness score

**Phase 1 code readiness: 72 / 100.**

The schema has ownership constraints, idempotency, indexes, RLS, tests, and statically checked Edge Functions. The remaining 28 points are staging database execution, pgTAP pass, remote migration-history comparison, Data API/grant verification, durable rate limit, operational secret/cron setup, and a rollout/rollback rehearsal.

## Recommended next steps

1. Start Docker Desktop and run `npx supabase start`, `npx supabase db reset`, and `npx supabase test db --local supabase/tests`.
2. Generate final types from the staging/linked schema with `supabase gen types typescript --linked --schema public` and compare against `src/types/database.ts`.
3. Apply only the Phase 1 migration to staging. Test an existing account's task/habit/goal create, complete, and soft-delete flows, then a second account's denial paths.
4. Configure Edge Function secrets: `ALLOWED_ORIGINS`, `INTERNAL_CRON_SECRET`, and server-only Supabase key variables supplied by the platform.
5. Add a durable rate-limit provider and Cloud/WAF limits before connecting the new public Functions to the client.
6. Proceed to Phase 2 only after adding a notification outbox/device model and a reviewed plan for the future `shared`/`labya` schema boundary.
