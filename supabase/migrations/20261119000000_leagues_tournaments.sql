-- Leagues and Tournaments: developers create an event (a league or a
-- tournament) with its name, description, rules and sign-up period, can
-- announce it on the News page, and can have the app email all or chosen
-- members an invitation to sign up. Members sign up (with an optional note,
-- e.g. a partner's name) and withdraw while sign-ups are open.
--
-- Like Casual Play and Ratings, it is a feature developers switch on under
-- Settings > App settings (settings.events_on). It starts Off.

-- ---------- Feature switch ----------
alter table public.settings add column events_on boolean not null default false;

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
    'events_on', (select events_on from settings));
$$;

create or replace function public.dev_app_settings() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform require_developer();
  return (select jsonb_build_object(
    'casual_on', s.casual_on, 'rating_on', s.rating_on, 'events_on', s.events_on,
    'backup_email', s.backup_email, 'backup_sent_at', s.backup_sent_at, 'backup_requested', s.backup_requested,
    'backup_error', (select error from email_log where kind = 'backup' order by id desc limit 1))
    from settings s);
end;
$$;

-- p_events: null leaves Leagues and Tournaments as it is.
drop function public.dev_save_features(boolean, boolean);
create function public.dev_save_features(p_casual boolean, p_rating boolean, p_events boolean default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform require_developer();
  if p_casual is null or p_rating is null then raise exception 'Choose On or Off for each feature'; end if;
  update settings set casual_on = p_casual, rating_on = p_rating, events_on = coalesce(p_events, events_on) where id;
  return dev_app_settings();
end;
$$;
revoke all on function public.dev_save_features(boolean, boolean, boolean) from anon, public;
grant execute on function public.dev_save_features(boolean, boolean, boolean) to authenticated;

-- ---------- Tables ----------
create table public.events (
  id               bigint generated always as identity primary key,
  kind             text not null check (kind in ('league', 'tournament')),
  name             text not null check (char_length(trim(name)) between 1 and 100),
  description      text not null default '' check (char_length(description) <= 5000),
  rules            text not null default '' check (char_length(rules) <= 10000),
  signups_open_at  timestamptz not null,
  signups_close_at timestamptz not null check (signups_close_at > signups_open_at),
  -- Its announcement on the News page, if any (a developer may delete it there).
  news_id          bigint references public.news (id) on delete set null,
  created_by       text not null,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz
);

create table public.event_signups (
  event_id     bigint not null references public.events (id) on delete cascade,
  player_id    bigint not null references public.players (id) on delete cascade,
  note         text not null default '' check (char_length(note) <= 300),
  signed_up_at timestamptz not null,
  -- The developer who added this member, or null if they signed up themselves.
  added_by     text,
  primary key (event_id, player_id)
);

-- Every invitation email: who it went to, when, and any sending error.
create table public.event_invites (
  id        bigint generated always as identity primary key,
  event_id  bigint not null references public.events (id) on delete cascade,
  player_id bigint not null references public.players (id) on delete cascade,
  email     text not null,
  sent_at   timestamptz not null default now(),
  sent_by   text not null,
  error     text
);
create index event_invites_event_idx on public.event_invites (event_id);

alter table public.events enable row level security;
alter table public.event_signups enable row level security;
alter table public.event_invites enable row level security;
-- Everything goes through the functions below.
revoke all on public.events, public.event_signups, public.event_invites from anon, authenticated;

-- ---------- Helpers ----------
-- 'upcoming' (sign-ups not open yet), 'open' or 'closed', on the app's clock.
create function public.event_status(e events) returns text
language sql stable security definer set search_path = public as $$
  select case when app_now() < e.signups_open_at then 'upcoming'
              when app_now() < e.signups_close_at then 'open' else 'closed' end;
$$;

-- Members who can be emailed an invitation: Active, and already using the app.
create function public.event_invitable() returns table (player_id bigint, first_name text, email text)
language sql stable security definer set search_path = public as $$
  select p.id, p.first_name, a.email
    from players p
    join accounts a on a.email = p.account_email
    join auth.users u on u.id = a.user_id
   where p.active and a.active and a.membership_current and u.email_confirmed_at is not null;
$$;

-- An event as members see it: who signed up shows names only.
create function public.event_view(e events, p_me bigint) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'id', e.id, 'kind', e.kind, 'name', e.name, 'description', e.description, 'rules', e.rules,
    'signups_open_at', e.signups_open_at, 'signups_close_at', e.signups_close_at,
    'status', event_status(e),
    'signed_up', exists (select 1 from event_signups s where s.event_id = e.id and s.player_id = p_me),
    'my_note', (select note from event_signups s where s.event_id = e.id and s.player_id = p_me),
    'players', coalesce((select jsonb_agg(p.first_name || ' ' || p.last_name order by s.signed_up_at, p.id)
                           from event_signups s join players p on p.id = s.player_id
                          where s.event_id = e.id), '[]'::jsonb));
$$;

-- Eastern wall-clock time from the developers' page, e.g. '2026-12-01T09:00'.
create function public.event_time(p_local timestamp) returns timestamptz
language sql stable as $$
  select p_local at time zone 'America/New_York';
$$;

-- ---------- Members ----------
-- Open sign-ups first, then upcoming ones, then closed ones (newest first).
create function public.events_list() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare me bigint;
begin
  if my_email() is null then raise exception 'Not a member'; end if;
  me := rating_me();
  return jsonb_build_object(
    'now', app_now(),
    'developer', is_developer(),
    'events', coalesce((select jsonb_agg(event_view(e, me) order by
                  case event_status(e) when 'open' then 0 when 'upcoming' then 1 else 2 end,
                  case when event_status(e) = 'closed' then null else e.signups_close_at end,
                  e.signups_close_at desc, e.id desc)
                from events e), '[]'::jsonb));
end;
$$;

-- Sign up, or change the note while signed up. Only while sign-ups are open.
create function public.event_signup(p_event bigint, p_note text default '') returns jsonb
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
  if event_status(e) = 'closed' then raise exception 'Sign-ups are closed'; end if;
  if char_length(trim(coalesce(p_note, ''))) > 300 then raise exception 'The note can be at most 300 characters'; end if;
  insert into event_signups (event_id, player_id, note, signed_up_at)
  values (e.id, me, trim(coalesce(p_note, '')), app_now())
  on conflict (event_id, player_id) do update set note = excluded.note;
  return event_view(e, me);
end;
$$;

create function public.event_withdraw(p_event bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  me bigint;
  e  events;
begin
  if my_email() is null then raise exception 'Not a member'; end if;
  me := rating_me();
  select * into e from events where id = p_event;
  if e.id is null then raise exception 'That league or tournament no longer exists'; end if;
  if event_status(e) <> 'open' then raise exception 'Sign-ups are closed. Contact the program organizers to withdraw.'; end if;
  delete from event_signups where event_id = e.id and player_id = me;
  return event_view(e, me);
end;
$$;

-- ---------- Developers ----------
create function public.dev_events() returns jsonb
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
      'status', event_status(e),
      'news', (select jsonb_build_object('id', n.id, 'title', n.title, 'body', n.body) from news n where n.id = e.news_id),
      'created_by', e.created_by, 'created_at', e.created_at, 'updated_at', e.updated_at,
      'signups', coalesce((select jsonb_agg(jsonb_build_object(
          'player_id', p.id, 'first_name', p.first_name, 'last_name', p.last_name, 'email', p.account_email,
          'level', p.level, 'sex', p.sex, 'note', s.note, 'signed_up_at', s.signed_up_at, 'added_by', s.added_by)
          order by s.signed_up_at, p.id)
        from event_signups s join players p on p.id = s.player_id where s.event_id = e.id), '[]'::jsonb),
      -- The last invitation each member was sent for this event.
      'invites', coalesce((select jsonb_object_agg(i.player_id, jsonb_build_object('sent_at', i.sent_at, 'error', i.error))
        from (select distinct on (player_id) * from event_invites where event_id = e.id
               order by player_id, sent_at desc, id desc) i), '{}'::jsonb))
      order by e.signups_close_at desc, e.id desc) from events e), '[]'::jsonb));
end;
$$;

-- p_id null adds a new event; otherwise edits it. Times are US Eastern.
-- p_news_title / p_news_body: post (or update) its announcement on the News
-- page; null leaves the News page alone.
create function public.dev_save_event(p_id bigint, p_kind text, p_name text, p_description text, p_rules text,
                                      p_opens timestamp, p_closes timestamp,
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
  if char_length(coalesce(p_description, '')) > 5000 then raise exception 'The description can be at most 5000 characters'; end if;
  if char_length(coalesce(p_rules, '')) > 10000 then raise exception 'The rules can be at most 10000 characters'; end if;
  if p_opens is null or p_closes is null then raise exception 'Choose when sign-ups open and close'; end if;
  if p_closes <= p_opens then raise exception 'Sign-ups must close after they open'; end if;
  if p_id is null then
    insert into events (kind, name, description, rules, signups_open_at, signups_close_at, created_by)
    values (p_kind, trim(p_name), trim(coalesce(p_description, '')), trim(coalesce(p_rules, '')),
            event_time(p_opens), event_time(p_closes), my_email())
    returning id into v_id;
  else
    update events set kind = p_kind, name = trim(p_name), description = trim(coalesce(p_description, '')),
                      rules = trim(coalesce(p_rules, '')), signups_open_at = event_time(p_opens),
                      signups_close_at = event_time(p_closes), updated_at = now()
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

-- Deletes the event, its sign-ups and its News announcement.
create function public.dev_delete_event(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare v_news bigint;
begin
  perform require_developer();
  delete from events where id = p_id returning news_id into v_news;
  if v_news is not null then delete from news where id = v_news; end if;
end;
$$;

-- Developers add or remove anyone, at any time (late entries, withdrawals
-- after sign-ups close).
create function public.dev_event_signup(p_event bigint, p_player bigint, p_add boolean, p_note text default '')
returns void
language plpgsql security definer set search_path = public as $$
begin
  perform require_developer();
  if not exists (select 1 from events where id = p_event) then raise exception 'That league or tournament no longer exists'; end if;
  if p_add then
    if not exists (select 1 from players where id = p_player and active) then raise exception 'No such member'; end if;
    insert into event_signups (event_id, player_id, note, signed_up_at, added_by)
    values (p_event, p_player, left(trim(coalesce(p_note, '')), 300), app_now(), my_email())
    on conflict (event_id, player_id) do nothing;
  else
    delete from event_signups where event_id = p_event and player_id = p_player;
  end if;
end;
$$;

-- For the event-invite function: records an invitation to each member and
-- says what to put in the emails. p_players null: every member who can be
-- emailed and hasn't signed up. p_preview: only counts, records nothing.
create function public.dev_event_invite(p_event bigint, p_players bigint[] default null, p_preview boolean default false)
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
  if event_status(e) = 'closed' then raise exception 'Sign-ups for this one are closed'; end if;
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
                                'signups_close_at', e.signups_close_at),
    'recipients', list,
    'first_name', (select first_name from players where id = rating_me()));
end;
$$;

revoke all on function public.event_status(events), public.event_invitable(), public.event_view(events, bigint),
  public.event_time(timestamp)
  from anon, authenticated, public;
revoke all on function public.events_list(), public.event_signup(bigint, text), public.event_withdraw(bigint),
  public.dev_events(), public.dev_save_event(bigint, text, text, text, text, timestamp, timestamp, text, text),
  public.dev_delete_event(bigint), public.dev_event_signup(bigint, bigint, boolean, text),
  public.dev_event_invite(bigint, bigint[], boolean)
  from anon, public;
grant execute on function public.events_list(), public.event_signup(bigint, text), public.event_withdraw(bigint),
  public.dev_events(), public.dev_save_event(bigint, text, text, text, text, timestamp, timestamp, text, text),
  public.dev_delete_event(bigint), public.dev_event_signup(bigint, bigint, boolean, text),
  public.dev_event_invite(bigint, bigint[], boolean)
  to authenticated;

-- The invitation is sent only when a developer asks for it, so like the
-- setup invitation it has no On/Off switch.
create or replace function public.dev_set_email_switch(p_key text, p_enabled boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform require_developer();
  if p_key is null or p_key !~ '^[a-z0-9_]+$' or p_key in ('setup_invite', 'event_invite') then
    raise exception 'That email can''t be switched off';
  end if;
  insert into email_switches (key, enabled, updated_by) values (p_key, coalesce(p_enabled, true), my_email())
  on conflict (key) do update set enabled = excluded.enabled, updated_at = now(), updated_by = excluded.updated_by;
end;
$$;
