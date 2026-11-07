-- Explicit Data API privileges for Labya Phase 1 public tables.
-- RLS remains the row-level guard; these grants ensure anonymous callers have no
-- table privileges and authenticated callers receive only the operations needed.

revoke all on table
  public.notification_preferences,
  public.audit_logs,
  public.user_stats,
  public.xp_events,
  public.achievements,
  public.user_achievements
from anon, authenticated;

grant select, insert, update on public.notification_preferences to authenticated;
grant select on table
  public.audit_logs,
  public.user_stats,
  public.xp_events,
  public.achievements,
  public.user_achievements
to authenticated;
