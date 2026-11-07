# LifeOps / Labya V2 current-state audit

**Audited:** 7 November 2026  
**Evidence reviewed:** repository files, migration source, local Supabase configuration, Edge Functions, React queries, Vercel configuration, Android Capacitor project, and package manifest.  
**Scope boundary:** this is a source audit. The remote Supabase catalog and migration history were not queried, so a linked-project verification remains required before applying any migration.

## Repository inventory

| Area | Current implementation | Observations |
|---|---|---|
| Web client | React 19 + Vite 8 single-page app in `src/main.jsx` | Auth and domain CRUD are colocated in one large component. It is functional but has no TypeScript client typing yet. |
| Mobile shell | Capacitor Android project, application id `com.prajwalbendre.lifeops` | Native release/signing and Play Console work remain operational tasks, not code-complete guarantees. |
| Hosting | Vercel configuration with security headers | Web deployment exists; Edge Functions deploy separately through Supabase. |
| Authentication | Supabase Auth email/password, session restore, password reset, account deletion function | React uses a publishable key only. The account deletion Function manually validates an access token before using a service key. |
| Database | Supabase PostgreSQL, `public` schema | Source migrations define profiles, tasks, habits, habit completions, and goals. |
| Data access | `@supabase/supabase-js` 2.117.2 | React queries client tables directly with ownership RLS. |
| Observability | Optional provider abstraction for PostHog/Plausible/Umami; optional Sentry | Analytics and Sentry are configuration-gated; no server-side event pipeline yet. |

## Current Supabase schema from migrations

| Table | Purpose | Ownership / lifecycle |
|---|---|---|
| `public.profiles` | Name, pronouns, timezone | `id → auth.users.id`, lazily created by the React app. |
| `public.tasks` | User task list | `user_id → auth.users.id`; `completed`, `completed_at`, `deleted_at`. |
| `public.habits` | User habit definitions | `user_id → auth.users.id`; `archived_at`, `deleted_at`. |
| `public.habit_completions` | One completion per habit/day | `(habit_id, completed_on)` primary key; ownership derives through parent habit. |
| `public.goals` | User goals and numeric progress | `user_id → auth.users.id`; target/progress checks, `completed_at`, `deleted_at`. |

### Existing indexes

- Tasks: owner, owner/due date, owner/completed, owner/recent, owner/recent-active.
- Habits: owner, owner/archive state, owner/recent-active.
- Goals: owner, owner/deadline, owner/recent, owner/recent-active.
- Habit completions: `(habit_id, completed_on)` primary key.

### Existing RLS model

All five public tables have RLS enabled. Profiles are own-row CRUD. Tasks/habits/goals are user-owned CRUD while active; habit completion policies use an `exists` check on the parent active habit. The historical hardening migration deliberately has no physical `DELETE` policy.

**Finding:** the current soft-delete policies use `deleted_at is null` in their `WITH CHECK` clauses. This blocks an owner from setting `deleted_at` despite the React client attempting exactly that update. The new Phase 1 migration repairs the policy while retaining hidden deleted rows and no physical delete access.

## Current React data models and access patterns

| Model | Queries / mutations | Contract to preserve |
|---|---|---|
| Profile | Reads and lazily inserts/updates `profiles` by auth user id | `display_name`, `pronouns`, and `timezone` cannot be renamed or made required at signup. |
| Task | Reads active records ordered by `created_at`; creates/updates; marks `deleted_at`; toggles `completed` | `due` maps to `due_date`; UI expects `completed_at` to remain available. |
| Habit | Reads active/unarchived habits; separately reads completions; creates/deletes completion row | Completion remains one row per habit/local date. |
| Goal | Reads active records; clamps progress in client; completion when progress reaches target | Existing numeric target/progress constraints remain valid. |

The app does not yet invoke Phase 1 XP, achievement, audit, preference, or maintenance APIs. This is intentional for backward-compatible foundation work.

## Existing integrations and security posture

| Integration | Current implementation | Security posture |
|---|---|---|
| Supabase Auth/Data API | Browser uses `VITE_SUPABASE_PUBLISHABLE_KEY` | Correct: no service key in frontend source. |
| Account deletion | `supabase/functions/delete-account` | Validates caller then creates service client; its in-memory rate limit is process-local and best-effort. |
| Analytics | Client-only optional provider adapter | Events must not contain sensitive task/goal contents. No durable event outbox exists. |
| Sentry | Optional browser DSN | Ensure PII scrubbing is configured in Sentry project before broad release. |
| Vercel | Header policy in `vercel.json` | Review deployed header behavior after each Vercel change. |

## Comparison with Labya V2 blueprint

| Blueprint capability | Current state | Phase 1 position |
|---|---|---|
| Shared user/profile/settings domain | Minimal `public.profiles`; no shared schema | Add profile fields + notification preferences in place. |
| Full Labya work model | Legacy public task/habit/goal model | Preserve it; do not introduce a parallel product schema until an explicit migration plan exists. |
| Audit / XP / achievements | Absent | Add append-only audit, XP ledger/stats, achievement catalog and award join table. |
| Notification outbox, device tokens, FCM | Absent | Preferences only in Phase 1; defer provider delivery. |
| Billing / Razorpay | Absent | Defer. No paid entitlement is added. |
| Analytics event pipeline / AI | Client abstraction only | Defer. No prompt or private content is introduced into analytics. |
| Shared multi-app schemas | Absent | Defer. Moving public data now would risk existing users. |

## Audit conclusion

The application is a stable enough baseline for additive Phase 1 database work, but it is not yet the full Labya V2 platform. The correct incremental path is: repair soft-delete RLS, add private server-derived gamification/audit data, validate on staging, then introduce notifications, reports, and broader multi-app schemas in later phases.

See [Labya V2 gap analysis](labya-v2-gap-analysis.md) for the table-by-table delta and [Phase 1 implementation report](phase1-implementation-report.md) for files, security findings, and deployment gates.
