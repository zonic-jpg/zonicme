-- Applied to the live hub on 2026-12-14 as "hub_app_metrics_v2_members_and_visits".
-- "Active users" used to add anonymous 30-minute visits to signed-in people, so one member
-- browsing ten times counted as ten users. v2 reports the two things separately:
--   members_7d = distinct signed-in people in the last 7 days
--   visits_7d  = visits (sessions) in the last 7 days, signed in or not
-- The row with app = '*' is the whole suite, counting a person once even if they used several apps.
create or replace function public.hub_app_metrics_v2()
returns table(app text, events_total bigint, events_24h bigint, sessions_24h bigint, members_7d bigint, visits_7d bigint, people bigint)
language sql
stable
security definer
set search_path to 'public'
as $f$
  select e.app,
         count(*) filter (where not e.is_demo),
         count(*) filter (where not e.is_demo and e.ts > now() - interval '24 hours'),
         count(distinct e.session_id) filter (where not e.is_demo and e.ts > now() - interval '24 hours'),
         count(distinct e.person_id) filter (where not e.is_demo and e.person_id is not null and e.ts > now() - interval '7 days'),
         count(distinct e.session_id) filter (where not e.is_demo and e.ts > now() - interval '7 days'),
         count(distinct e.person_id) filter (where not e.is_demo)
  from public.hub_events e
  group by e.app
  union all
  select '*',
         count(*) filter (where not e.is_demo),
         count(*) filter (where not e.is_demo and e.ts > now() - interval '24 hours'),
         count(distinct e.session_id) filter (where not e.is_demo and e.ts > now() - interval '24 hours'),
         count(distinct e.person_id) filter (where not e.is_demo and e.person_id is not null and e.ts > now() - interval '7 days'),
         count(distinct e.session_id) filter (where not e.is_demo and e.ts > now() - interval '7 days'),
         count(distinct e.person_id) filter (where not e.is_demo)
  from public.hub_events e;
$f$;

grant execute on function public.hub_app_metrics_v2() to anon, authenticated;
