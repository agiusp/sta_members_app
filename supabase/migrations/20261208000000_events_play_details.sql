-- Leagues and Tournaments, part 2:
-- * Each one says when and where it is played: first and last day of play,
--   the time (free text, e.g. "Wednesdays 7:00-9:00 PM") and the location.
--   Its description (what it is and its format) is now required.
-- * Members get separate Leagues and Tournaments tabs, shown only while they
--   can sign up for one of that kind, or are signed up for one that isn't
--   over yet (to follow it).
-- * A new league or tournament a member can sign up for, and hasn't seen on
--   its page yet, is announced at the top of every page (event_seen).

-- ---------- When and where ----------
alter table public.events
  add column play_starts_on date,
  add column play_ends_on   date,
  add column play_time      text not null default '' check (char_length(play_time) <= 200),
  add column location       text not null default '' check (char_length(location) <= 200);
update public.events
   set play_starts_on = (signups_close_at at time zone 'America/New_York')::date,
       play_ends_on   = (signups_close_at at time zone 'America/New_York')::date;
alter table public.events
  alter column play_starts_on set not null,
  alter column play_ends_on set not null,
  add constraint events_play_dates check (play_ends_on >= play_starts_on);

-- Who has seen which one on their Leagues or Tournaments page.
create table public.event_seen (
  event_id  bigint not null references public.events (id) on delete cascade,
  player_id bigint not null references public.players (id) on delete cascade,
  seen_at   timestamptz not null default now(),
  primary key (event_id, player_id)
);
alter table public.event_seen enable row level security;
revoke all on public.event_seen from anon, authenticated;

-- ---------- Status ----------
-- 'upcoming' (sign-ups not open yet), 'open', 'closed' (sign-ups closed,
-- play not over), or 'finished' (after its last day of play), on the app's clock.
create or replace function public.event_status(e events) returns text
language sql stable security definer set search_path = public as $$
  select case when app_now() < e.signups_open_at then 'upcoming'
              when app_now() < e.signups_close_at then 'open'
              when app_now() < ((e.play_ends_on + 1)::timestamp at time zone 'America/New_York') then 'closed'
              else 'finished' end;
$$;

-- Members see one while they can sign up, or while they are in it and it isn't over.
create function public.event_visible(e events, p_me bigint) returns boolean
language sql stable security definer set search_path = public as $$
  select event_status(e) = 'open'
      or (event_status(e) = 'closed'
          and exists (select 1 from event_signups s where s.event_id = e.id and s.player_id = p_me));
$$;

-- New to this member: open, not signed up, and not yet seen on its page.
create function public.event_is_new(e events, p_me bigint) returns boolean
language sql stable security definer set search_path = public as $$
  select p_me is not null and event_status(e) = 'open'
     and not exists (select 1 from event_signups s where s.event_id = e.id and s.player_id = p_me)
     and not exists (select 1 from event_seen s where s.event_id = e.id and s.player_id = p_me);
$$;

-- For the menu: per kind, whether to show the tab and what's new.
-- Empty while the feature is switched off.
create function public.event_tabs() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_object_agg(k.kind, jsonb_build_object(
           'show', exists (select 1 from events e where e.kind = k.kind and event_visible(e, rating_me())),
           'new', coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'name', e.name) order by e.signups_close_at, e.id)
                              from events e where e.kind = k.kind and event_is_new(e, rating_me())), '[]'::jsonb))),
         '{}'::jsonb)
    from (values ('league'), ('tournament')) k (kind)
   where (select events_on from settings);
$$;

create or replace function public.my_access() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'member', my_email() is not null,
    'sunday_doubles', my_sd_email() is not null,
    'developer', coalesce((select is_developer and membership_current from accounts
                            where user_id = auth.uid() and active), false),
    'confirmed', is_developer(),
    'dues_message', (select dues_message from settings),
    'casual_on', (select casual_on from settings),
    'rating_on', (select rating_on from settings),
    'events_on', (select events_on from settings),
    'events', case when my_email() is null then '{}'::jsonb else event_tabs() end);
$$;

-- ---------- Members ----------
create or replace function public.event_view(e events, p_me bigint) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'id', e.id, 'kind', e.kind, 'name', e.name, 'description', e.description, 'rules', e.rules,
    'signups_open_at', e.signups_open_at, 'signups_close_at', e.signups_close_at,
    'play_starts_on', e.play_starts_on, 'play_ends_on', e.play_ends_on,
    'play_time', e.play_time, 'location', e.location,
    'status', event_status(e),
    'visible', event_visible(e, p_me),
    'is_new', event_is_new(e, p_me),
    'signed_up', exists (select 1 from event_signups s where s.event_id = e.id and s.player_id = p_me),
    'my_note', (select note from event_signups s where s.event_id = e.id and s.player_id = p_me),
    'players', coalesce((select jsonb_agg(p.first_name || ' ' || p.last_name order by s.signed_up_at, p.id)
                           from event_signups s join players p on p.id = s.player_id
                          where s.event_id = e.id), '[]'::jsonb));
$$;

-- The Leagues (p_kind 'league') or Tournaments page: the ones the member can
-- sign up for, then the ones they're in that aren't over. Developers also get
-- every other one, marked visible = false (for "See it as members do").
-- Marks the ones shown as seen, so they're no longer announced as new.
drop function public.events_list();
create function public.events_list(p_kind text default null) returns jsonb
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
               where (p_kind is null or e.kind = p_kind) and (dev or event_visible(e, me))), '[]'::jsonb));
  if me is not null then
    insert into event_seen (event_id, player_id)
    select e.id, me from events e
     where (p_kind is null or e.kind = p_kind) and event_status(e) = 'open'
    on conflict do nothing;
  end if;
  return out;
end;
$$;

create or replace function public.event_signup(p_event bigint, p_note text default '') returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  me bigint;
  e  events;
begin
  if my_email() is null then raise exception 'Not a member'; end if;
  me := rating_me();
  if me is null then raise exception 'Your account has no player in the Members table. Contact the program organizers.'; end if;
  select * into e from events where id = p_event;
  if e.id is null then raise exception 'That league or tournament no longer exists'; end if;
  if event_status(e) = 'upcoming' then raise exception 'Sign-ups haven''t opened yet'; end if;
  if event_status(e) in ('closed', 'finished') then raise exception 'Sign-ups are closed'; end if;
  if char_length(trim(coalesce(p_note, ''))) > 300 then raise exception 'The note can be at most 300 characters'; end if;
  insert into event_signups (event_id, player_id, note, signed_up_at)
  values (e.id, me, trim(coalesce(p_note, '')), app_now())
  on conflict (event_id, player_id) do update set note = excluded.note;
  return event_view(e, me);
end;
$$;

-- ---------- Developers ----------
create or replace function public.dev_events() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform require_developer();
  return jsonb_build_object(
    'now', app_now(),
    'invitable', (select count(*) from event_invitable()),
    'events', coalesce((select jsonb_agg(jsonb_build_object(
      'id', e.id, 'kind', e.kind, 'name', e.name, 'description', e.description, 'rules', e.rules,
      'signups_open_at', e.signups_open_at, 'signups_close_at', e.signups_close_at,
      'opens_local', to_char(e.signups_open_at at time zone 'America/New_York', 'YYYY-MM-DD"T"HH24:MI'),
      'closes_local', to_char(e.signups_close_at at time zone 'America/New_York', 'YYYY-MM-DD"T"HH24:MI'),
      'play_starts_on', e.play_starts_on, 'play_ends_on', e.play_ends_on,
      'play_time', e.play_time, 'location', e.location,
      'status', event_status(e),
      'news', (select jsonb_build_object('id', n.id, 'title', n.title, 'body', n.body) from news n where n.id = e.news_id),
      'created_by', e.created_by, 'created_at', e.created_at, 'updated_at', e.updated_at,
      'signups', coalesce((select jsonb_agg(jsonb_build_object(
          'player_id', p.id, 'first_name', p.first_name, 'last_name', p.last_name, 'email', p.account_email,
          'level', p.level, 'sex', p.sex, 'note', s.note, 'signed_up_at', s.signed_up_at, 'added_by', s.added_by)
          order by s.signed_up_at, p.id)
        from event_signups s join players p on p.id = s.player_id where s.event_id = e.id), '[]'::jsonb),
      'invites', coalesce((select jsonb_object_agg(i.player_id, jsonb_build_object('sent_at', i.sent_at, 'error', i.error))
        from (select distinct on (player_id) * from event_invites where event_id = e.id
               order by player_id, sent_at desc, id desc) i), '{}'::jsonb))
      order by e.signups_close_at desc, e.id desc) from events e), '[]'::jsonb));
end;
$$;

drop function public.dev_save_event(bigint, text, text, text, text, timestamp, timestamp, text, text);
-- p_id null adds a new one; otherwise edits it. Times are US Eastern.
-- p_news_title / p_news_body: post (or update) its announcement on the News
-- page; null leaves the News page alone.
create function public.dev_save_event(p_id bigint, p_kind text, p_name text, p_description text, p_rules text,
                                      p_opens timestamp, p_closes timestamp,
                                      p_play_starts date, p_play_ends date, p_play_time text, p_location text,
                                      p_news_title text default null, p_news_body text default null)
returns bigint
language plpgsql security definer set search_path = public as $$
declare
  v_id   bigint;
  v_news bigint;
begin
  perform require_developer();
  if p_kind is null or p_kind not in ('league', 'tournament') then raise exception 'Choose League or Tournament'; end if;
  if p_name is null or char_length(trim(p_name)) not between 1 and 100 then
    raise exception 'The name must be 1 to 100 characters';
  end if;
  if char_length(trim(coalesce(p_description, ''))) = 0 then
    raise exception 'Describe it for members: what it is and its format';
  end if;
  if char_length(p_description) > 5000 then raise exception 'The description can be at most 5000 characters'; end if;
  if char_length(coalesce(p_rules, '')) > 10000 then raise exception 'The rules can be at most 10000 characters'; end if;
  if p_opens is null or p_closes is null then raise exception 'Choose when sign-ups open and the final sign-up date'; end if;
  if p_closes <= p_opens then raise exception 'Sign-ups must close after they open'; end if;
  if p_play_starts is null or p_play_ends is null then raise exception 'Choose the first and last day of play'; end if;
  if p_play_ends < p_play_starts then raise exception 'The last day of play can''t be before the first'; end if;
  if p_closes::date > p_play_ends then raise exception 'Sign-ups must close by the last day of play'; end if;
  if char_length(trim(coalesce(p_play_time, ''))) not between 1 and 200 then
    raise exception 'Say what time it''s played (up to 200 characters)';
  end if;
  if char_length(trim(coalesce(p_location, ''))) not between 1 and 200 then
    raise exception 'Say where it''s played (up to 200 characters)';
  end if;
  if p_id is null then
    insert into events (kind, name, description, rules, signups_open_at, signups_close_at,
                        play_starts_on, play_ends_on, play_time, location, created_by)
    values (p_kind, trim(p_name), trim(p_description), trim(coalesce(p_rules, '')),
            event_time(p_opens), event_time(p_closes),
            p_play_starts, p_play_ends, trim(p_play_time), trim(p_location), my_email())
    returning id into v_id;
  else
    update events set kind = p_kind, name = trim(p_name), description = trim(p_description),
                      rules = trim(coalesce(p_rules, '')), signups_open_at = event_time(p_opens),
                      signups_close_at = event_time(p_closes),
                      play_starts_on = p_play_starts, play_ends_on = p_play_ends,
                      play_time = trim(p_play_time), location = trim(p_location), updated_at = now()
     where id = p_id returning id into v_id;
    if v_id is null then raise exception 'That league or tournament no longer exists'; end if;
  end if;
  if p_news_title is not null then
    select news_id into v_news from events where id = v_id;
    v_news := dev_save_news(v_news, p_news_title, p_news_body);
    update events set news_id = v_news where id = v_id;
  end if;
  return v_id;
end;
$$;

create or replace function public.dev_event_invite(p_event bigint, p_players bigint[] default null, p_preview boolean default false)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  e    events;
  list jsonb;
  n    int;
begin
  perform require_developer();
  if not (select events_on from settings) then raise exception 'Leagues and Tournaments is switched off'; end if;
  select * into e from events where id = p_event;
  if e.id is null then raise exception 'That league or tournament no longer exists'; end if;
  if event_status(e) in ('closed', 'finished') then raise exception 'Sign-ups for this one are closed'; end if;
  select count(*) into n from event_invitable() m
   where case when p_players is null
              then not exists (select 1 from event_signups s where s.event_id = e.id and s.player_id = m.player_id)
              else m.player_id = any (p_players) end;
  if n = 0 and not p_preview then raise exception 'Nobody to email: choose at least one member who uses the app'; end if;
  if n > 300 then raise exception 'That is % emails. The email service sends at most 300 a day: choose fewer members.', n; end if;
  if p_preview then
    list := '[]'::jsonb;
  else
    with sent as (
      insert into event_invites (event_id, player_id, email, sent_at, sent_by)
      select e.id, m.player_id, m.email, now(), my_email() from event_invitable() m
       where case when p_players is null
                  then not exists (select 1 from event_signups s where s.event_id = e.id and s.player_id = m.player_id)
                  else m.player_id = any (p_players) end
      returning id, player_id, email)
    select coalesce(jsonb_agg(jsonb_build_object('invite_id', s.id, 'email', s.email, 'first_name', p.first_name)), '[]'::jsonb)
      into list from sent s join players p on p.id = s.player_id;
  end if;
  return jsonb_build_object(
    'count', n,
    'event', jsonb_build_object('id', e.id, 'kind', e.kind, 'name', e.name, 'description', e.description,
                                'rules', e.rules, 'signups_open_at', e.signups_open_at,
                                'signups_close_at', e.signups_close_at,
                                'play_starts_on', e.play_starts_on, 'play_ends_on', e.play_ends_on,
                                'play_time', e.play_time, 'location', e.location),
    'recipients', list,
    'first_name', (select first_name from players where id = rating_me()));
end;
$$;

revoke all on function public.event_visible(events, bigint), public.event_is_new(events, bigint), public.event_tabs()
  from anon, authenticated, public;
revoke all on function public.events_list(text),
  public.dev_save_event(bigint, text, text, text, text, timestamp, timestamp, date, date, text, text, text, text)
  from anon, public;
grant execute on function public.events_list(text),
  public.dev_save_event(bigint, text, text, text, text, timestamp, timestamp, date, date, text, text, text, text)
  to authenticated;
