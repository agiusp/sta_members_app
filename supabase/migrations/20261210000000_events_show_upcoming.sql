-- Leagues and Tournaments: a link to the Leagues or Tournaments page (from a
-- News announcement or an email) also shows the ones coming up (sign-ups not
-- open yet), so an announcement made early doesn't lead to an empty page. The
-- tabs themselves still only show while the member can sign up or is in one
-- (event_tabs, unchanged).

create or replace function public.events_list(p_kind text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  me  bigint;
  dev boolean := is_developer();
  out jsonb;
begin
  if my_email() is null then raise exception 'Not a member'; end if;
  me := rating_me();
  out := jsonb_build_object(
    'now', app_now(),
    'developer', dev,
    'events', coalesce((select jsonb_agg(event_view(e, me) order by
                  case event_status(e) when 'open' then 0 when 'closed' then 1 when 'upcoming' then 2 else 3 end,
                  e.signups_close_at, e.id)
                from events e
               where (p_kind is null or e.kind = p_kind)
                 and (dev or event_visible(e, me) or event_status(e) = 'upcoming')), '[]'::jsonb));
  if me is not null then
    insert into event_seen (event_id, player_id)
    select e.id, me from events e
     where (p_kind is null or e.kind = p_kind) and event_status(e) = 'open'
    on conflict do nothing;
  end if;
  return out;
end;
$$;
