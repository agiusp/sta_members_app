-- One kind of league: the leagues players report rated games for (My Rating >
-- Report a game) are now the leagues created under Developers > Leagues and
-- Tournaments. Developers > Ratings > Leagues (rating_leagues) goes away.
-- * A league game must be on one of the league's days of play, and every
--   player in it must have signed up for the league.
-- * Each league's standings (from its games that count) show with the league:
--   to developers, and to members on their Leagues tab.
-- * Existing rating leagues become leagues there ("To be announced" for the
--   time and place), with the players in their games signed up, and keep
--   their games.

-- ---------- Move the existing rating leagues ----------
create temporary table league_moves (old_id bigint primary key, new_id bigint) on commit drop;

do $$
declare
  l      record;
  today  date := (app_now() at time zone 'America/New_York')::date;
  first_ date;
  last_  date;
  starts date;
  ends   date;
  v_id   bigint;
begin
  for l in select * from rating_leagues order by id loop
    select min(played_on), max(played_on) into first_, last_ from rating_results where league_id = l.id;
    -- A finished league without games ended yesterday.
    starts := coalesce(first_, case when l.active then today else today - 1 end);
    ends := greatest(starts, case when l.active then greatest(coalesce(last_, today), today) + 60
                                  else coalesce(last_, today - 1) end);
    insert into events (kind, name, description, rules, signups_open_at, signups_close_at,
                        play_starts_on, play_ends_on, play_time, location, created_by)
    values ('league', l.name,
            'Moved from Developers > Ratings > Leagues. Edit it to describe the league and its format.', '',
            (starts - 30)::timestamp at time zone 'America/New_York', starts::timestamp at time zone 'America/New_York',
            starts, ends, 'To be announced', 'To be announced', 'moved from Ratings')
    returning id into v_id;
    insert into league_moves values (l.id, v_id);
    insert into event_signups (event_id, player_id, note, signed_up_at, added_by)
    select distinct v_id, x, '', starts::timestamp at time zone 'America/New_York', 'moved from Ratings'
      from rating_results r, unnest(r.team1 || r.team2) x
     where r.league_id = l.id
    on conflict do nothing;
  end loop;
end;
$$;

alter table public.rating_results drop constraint rating_results_league_id_fkey;
update public.rating_results r set league_id = m.new_id from league_moves m where r.league_id = m.old_id;
-- A league with games can't be deleted (dev_delete_event says so).
alter table public.rating_results
  add constraint rating_results_league_id_fkey foreign key (league_id) references public.events (id);

drop function public.dev_save_league(bigint, text, boolean);
drop table public.rating_leagues;

-- A league with games stays a league.
create function public.events_keep_league() returns trigger
language plpgsql set search_path = public as $$
begin
  if new.kind <> 'league' and exists (select 1 from rating_results where league_id = old.id) then
    raise exception 'Games have been reported for this league, so it has to stay a league';
  end if;
  return new;
end;
$$;
create trigger events_keep_league before update of kind on public.events
  for each row when (old.kind = 'league') execute function public.events_keep_league();

create or replace function public.dev_delete_event(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare v_news bigint;
begin
  perform require_developer();
  if exists (select 1 from rating_results where league_id = p_id) then
    raise exception 'Games have been reported for this league under My Rating, so it can''t be deleted';
  end if;
  delete from events where id = p_id returning news_id into v_news;
  if v_news is not null then delete from news where id = v_news; end if;
end;
$$;

-- ---------- Reporting league games ----------
-- Leagues this member can report games for: signed up, play has started,
-- and its last day of play was at most 30 days ago (games can be reported
-- for 30 days).
create or replace function public.rating_leagues() returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  me    bigint;
  today date := (app_now() at time zone 'America/New_York')::date;
begin
  if my_email() is null then raise exception 'Not a member'; end if;
  me := rating_me();
  if not (select events_on from settings) then return '[]'::jsonb; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'name', e.name,
                                      'play_starts_on', e.play_starts_on, 'play_ends_on', e.play_ends_on)
                                    order by e.name)
                     from events e
                    where e.kind = 'league' and e.play_starts_on <= today and e.play_ends_on >= today - 30
                      and exists (select 1 from event_signups s where s.event_id = e.id and s.player_id = me)),
                  '[]'::jsonb);
end;
$$;

-- ---------- Rating functions: league names now come from events ----------
create or replace function public.rating_view(r rating_results, p_player bigint) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'id', r.id, 'played_on', r.played_on, 'source', r.source, 'status', r.status,
    'counted', rating_counted(r.source, r.status, r.reported_at),
    'auto_confirmed', r.status = 'pending' and rating_counted(r.source, r.status, r.reported_at),
    'auto_confirms_at', case when r.source = 'sunday' then r.reported_at + interval '7 days' end,
    'kind', r.kind, 'league', (select name from events where id = r.league_id),
    'format', case when cardinality(r.team1) = 1 then 'singles' else 'doubles' end,
    -- Reported games: every other player's answer so far.
    'answers', case when r.source = 'reported' then (
      select jsonb_agg(jsonb_build_object('name', player_name(x), 'answer', c.answer) order by player_name(x))
        from unnest(r.team1 || r.team2) x
        left join rating_confirmations c on c.result_id = r.id and c.player_id = x
       where x <> r.reported_by) end,
    'auto_note', r.auto_note, 'disputed', rating_disputed(r.id), 'disputes', rating_disputes(r.id),
    'reported_by', player_name(r.reported_by), 'reported_by_me', r.reported_by = p_player,
    'reported_at', r.reported_at,
    'decided_by', player_name(r.decided_by), 'resolved', r.resolved_by is not null,
    'partner', (select player_name(x) from unnest(case when p_player = any (r.team1) then r.team1 else r.team2 end) x
                 where x <> p_player limit 1),
    'opponents', (select jsonb_agg(player_name(x) order by player_name(x))
                    from unnest(case when p_player = any (r.team1) then r.team2 else r.team1 end) x),
    'sets', case when p_player = any (r.team1) then r.sets else rating_flip(r.sets) end,
    -- Every score proposed so far, from this player's side.
    'history', (select jsonb_agg(jsonb_build_object(
                  'by', player_name(pr.proposed_by), 'by_me', pr.proposed_by = p_player,
                  'sets', case when p_player = any (pr.team1) then pr.sets else rating_flip(pr.sets) end,
                  'reason', pr.reason, 'at', pr.proposed_at) order by pr.id)
                  from rating_proposals pr where pr.result_id = r.id),
    'first_reported_by_me', (select proposed_by from rating_proposals where result_id = r.id order by id limit 1)
                            = p_player);
$$;

create or replace function public.report_rating_game(p_played_on date, p_kind text, p_league_id bigint,
                                          p_partner bigint, p_opponents bigint[], p_sets jsonb)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  me    bigint;
  today date := (app_now() at time zone 'America/New_York')::date;
  mine  bigint[];
  them  bigint[] := coalesce(p_opponents, '{}');
  p     bigint;
  k     text;
  rid   bigint;
  ev    events;
begin
  if my_email() is null then raise exception 'Not a member'; end if;
  me := rating_me();
  if p_played_on is null or p_played_on > today then raise exception 'Choose the day you played (not a future day)'; end if;
  if p_played_on < today - 30 then raise exception 'Only games from the last 30 days can be reported'; end if;
  if p_kind is null or p_kind not in ('casual', 'league') then
    raise exception 'Choose whether it was casual play or a league game';
  end if;
  -- League games: a league (Leagues and Tournaments) the players signed up for, on one of its days of play.
  if p_kind = 'league' then
    select * into ev from events where id = p_league_id and kind = 'league';
    if ev.id is null or not (select events_on from settings) then raise exception 'Choose the league'; end if;
    if p_played_on not between ev.play_starts_on and ev.play_ends_on then
      raise exception '% is played from % to %: choose a day in between', ev.name,
        to_char(ev.play_starts_on, 'FMMonth FMDD, YYYY'), to_char(ev.play_ends_on, 'FMMonth FMDD, YYYY');
    end if;
  end if;
  mine := case when p_partner is null then array[me] else array[me, p_partner] end;
  if cardinality(them) <> cardinality(mine) then
    raise exception 'Choose % opponent%', cardinality(mine), case when cardinality(mine) = 1 then '' else 's' end;
  end if;
  if (select count(distinct x) from unnest(mine || them) x) <> cardinality(mine || them) then
    raise exception 'Each player can only be in the game once';
  end if;
  foreach p in array mine || them loop
    if p <> me and not exists (select 1 from players pl join accounts a on a.email = pl.account_email
                                where pl.id = p and pl.active and a.active and a.membership_current) then
      raise exception 'Choose players from the member list';
    end if;
    if rating_level((select level from players where id = p)) is null then
      raise exception '% has no starting level yet, so this game can''t be rated. Please ask a developer to set it in the Members table',
        player_name(p);
    end if;
  end loop;
  if p_kind = 'league' then
    foreach p in array mine || them loop
      if not exists (select 1 from event_signups s where s.event_id = ev.id and s.player_id = p) then
        raise exception '% isn''t signed up for %, so this can''t be a league game', player_name(p), ev.name;
      end if;
    end loop;
  end if;
  perform rating_check_sets(p_sets);
  k := rating_teams_key(mine, them);
  if exists (select 1 from rating_results where played_on = p_played_on and teams_key = k and status <> 'discarded') then
    raise exception 'This game has already been reported';
  end if;
  insert into rating_results (played_on, source, kind, league_id, teams_key, team1, team2, sets, reported_by, reported_at)
  values (p_played_on, 'reported', p_kind, case when p_kind = 'league' then p_league_id end,
          k, mine, them, p_sets, me, app_now())
  returning id into rid;
  perform rating_first_proposal(rid);
  return my_rating();
end;
$$;

create or replace function public.dev_rating_disputes() returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform require_developer();
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', r.id, 'played_on', r.played_on, 'source', r.source, 'court', r.court,
             'status', r.status, 'disputes', rating_disputes(r.id),
             'kind', r.kind, 'league', (select name from events where id = r.league_id),
             'team1', (select jsonb_agg(player_name(x)) from unnest(r.team1) x),
             'team2', (select jsonb_agg(player_name(x)) from unnest(r.team2) x),
             'sets', r.sets, 'reported_by', player_name(r.reported_by), 'reported_at', r.reported_at,
             'waiting_for', (select jsonb_agg(player_name(x) order by player_name(x))
                               from unnest(case when r.source = 'sunday' then r.team2 else r.team1 || r.team2 end) x
                              where x <> r.reported_by
                                and not exists (select 1 from rating_confirmations c
                                                 where c.result_id = r.id and c.player_id = x)),
             'history', (select jsonb_agg(jsonb_build_object(
                           'by', player_name(pr.proposed_by), 'reason', pr.reason, 'at', pr.proposed_at,
                           'sets', case when pr.proposed_by = any (r.team1) then pr.sets else rating_flip(pr.sets) end)
                           order by pr.id)
                           from rating_proposals pr where pr.result_id = r.id))
           order by r.status <> 'developers', r.played_on, r.id)
      from rating_results r
     where r.status = 'developers'
        or (r.status = 'pending' and not rating_counted(r.source, r.status, r.reported_at)
            and rating_disputed(r.id))), '[]'::jsonb);
end;
$$;

create or replace function public.dev_rating_games() returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform require_developer();
  return jsonb_build_object(
    'leagues', coalesce((
      select jsonb_agg(jsonb_build_object('id', l.id, 'name', l.name, 'active', event_status(l) <> 'finished',
               'games', (select count(*) from rating_results r where r.league_id = l.id and r.status <> 'discarded'))
             order by event_status(l) = 'finished', l.name)
        from events l where l.kind = 'league'), '[]'::jsonb),
    'games', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', r.id, 'played_on', r.played_on, 'source', r.source, 'kind', r.kind,
               'league_id', r.league_id, 'league', (select name from events where id = r.league_id),
               'court', r.court, 'format', case when cardinality(r.team1) = 1 then 'singles' else 'doubles' end,
               'team1', (select jsonb_agg(jsonb_build_object('id', x, 'name', player_name(x))) from unnest(r.team1) x),
               'team2', (select jsonb_agg(jsonb_build_object('id', x, 'name', player_name(x))) from unnest(r.team2) x),
               'sets', r.sets, 'status', r.status, 'counted', rating_counted(r.source, r.status, r.reported_at),
               'reported_by', player_name(r.reported_by), 'reported_at', r.reported_at,
               'resolved_by', r.resolved_by, 'simulated', r.simulated,
               'disputed', rating_disputed(r.id), 'disputes', rating_disputes(r.id),
               'rounds', (select count(*) from rating_proposals pr where pr.result_id = r.id),
               'answers', (select jsonb_agg(jsonb_build_object('name', player_name(x), 'answer', c.answer)
                                            order by player_name(x))
                             from unnest(r.team1 || r.team2) x
                             left join rating_confirmations c on c.result_id = r.id and c.player_id = x
                            where x <> r.reported_by))
             order by r.played_on desc, r.id desc)
        from rating_results r), '[]'::jsonb));
end;
$$;

create or replace function public.dev_simulate_rating_results(p_count int) returns int
language plpgsql security definer set search_path = public as $$
declare
  me    bigint;
  today date := (app_now() at time zone 'America/New_York')::date;
  i     int;
  dbl   boolean;
  pick  bigint[];
  mine  bigint[];
  them  bigint[];
  e     numeric;
  pg    numeric;
  sets  jsonb;
  g1    int;
  g2    int;
  setn  int;
  waits boolean;
  lg    bigint;
  rid   bigint;
begin
  perform require_developer();
  if not (select test_mode from settings) then raise exception 'Only in test mode'; end if;
  if p_count is null or p_count not between 1 and 40 then raise exception 'Choose 1 to 40 results'; end if;
  me := rating_me();
  if rating_level((select level from players where id = me)) is null then
    raise exception 'Give yourself a level in the Members table first';
  end if;
  for i in 1 .. p_count loop
    dbl := random() < 0.7;
    select array_agg(id) into pick from (
      select p.id from players p where p.active and p.id <> me and rating_level(p.level) is not null
       order by random() limit case when dbl then 3 else 1 end) x;
    mine := case when dbl then array[me, pick[1]] else array[me] end;
    them := case when dbl then pick[2:3] else pick[1:1] end;
    select rating_expected(
             (select avg(rating_level(level)) from players where id = any (mine))
           - (select avg(rating_level(level)) from players where id = any (them))) into e;
    -- Luck on the day: a game-winning chance up to 15 points either side.
    pg := least(0.95, greatest(0.05, e + (random() - 0.5) * 0.3));
    sets := '[]';
    for setn in 1 .. 2 loop
      g1 := 0; g2 := 0;
      while not ((g1 >= 6 or g2 >= 6) and abs(g1 - g2) >= 2) and g1 < 7 and g2 < 7 loop
        if random() < pg then g1 := g1 + 1; else g2 := g2 + 1; end if;
      end loop;
      sets := sets || jsonb_build_array(jsonb_build_array(g1, g2));
    end loop;
    waits := i > p_count - 2;
    -- Half of them in a league, when there is one.
    lg := case when random() < 0.5 then (select l.id from events l where l.kind = 'league' and event_status(l) <> 'finished' order by random() limit 1) end;
    insert into rating_results (played_on, source, kind, league_id, teams_key, team1, team2, sets, reported_by,
                                reported_at, status, simulated)
    values (today - 7 * (p_count - i + 1) + 6, 'reported', case when lg is null then 'casual' else 'league' end, lg,
            rating_teams_key(mine, them),
            case when waits then them else mine end, case when waits then mine else them end,
            case when waits then rating_flip(sets) else sets end,
            case when waits then them[1] else me end,
            case when waits then app_now() else (today - 7 * (p_count - i + 1) + 6)::timestamptz end,
            case when waits then 'pending' else 'confirmed' end, true)
    returning id into rid;
    perform rating_first_proposal(rid);
    -- Everyone but the reporter confirmed; on the waiting ones, everyone but
    -- the developer too, so the developer's answer decides.
    insert into rating_confirmations (result_id, player_id, answer, answered_at)
    select rid, x, 'confirmed', app_now() from unnest(mine || them) x
     where x <> case when waits then them[1] else me end and not (waits and x = me);
  end loop;
  return p_count;
end;
$$;

-- ---------- Standings ----------
-- A league's standings, from its games that count: a game is won by the side
-- with more sets, then more games.
create function public.event_standings(p_event bigint) returns jsonb
language sql stable security definer set search_path = public as $$
  with g as (
    select r.team1, r.team2,
           (select count(*) from jsonb_array_elements(r.sets) s where (s ->> 0)::int > (s ->> 1)::int) s1,
           (select count(*) from jsonb_array_elements(r.sets) s where (s ->> 1)::int > (s ->> 0)::int) s2,
           (select coalesce(sum((s ->> 0)::int), 0) from jsonb_array_elements(r.sets) s) g1,
           (select coalesce(sum((s ->> 1)::int), 0) from jsonb_array_elements(r.sets) s) g2
      from rating_results r
     where r.league_id = p_event and r.status not in ('discarded', 'developers')
       and rating_counted(r.source, r.status, r.reported_at)),
  sides as (
    select unnest(team1) pid, s1 sw, s2 sl, g1 gw, g2 gl from g
    union all
    select unnest(team2), s2, s1, g2, g1 from g),
  t as (
    select pid, count(*) played,
           count(*) filter (where sw > sl or (sw = sl and gw > gl)) won,
           count(*) filter (where sl > sw or (sw = sl and gl > gw)) lost,
           sum(sw) sw, sum(sl) sl, sum(gw) gw, sum(gl) gl
      from sides group by pid)
  select coalesce(jsonb_agg(jsonb_build_object(
           'name', player_name(pid), 'played', played, 'won', won, 'lost', lost,
           'sets', sw || '-' || sl, 'games', gw || '-' || gl)
           order by won desc, lost, gw - gl desc, player_name(pid)), '[]'::jsonb)
    from t;
$$;
revoke all on function public.event_standings(bigint) from anon, authenticated, public;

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
    -- Leagues: games reported under My Rating that count.
    'games', case when e.kind = 'league' then (select count(*) from rating_results r where r.league_id = e.id
                    and r.status not in ('discarded', 'developers') and rating_counted(r.source, r.status, r.reported_at)) end,
    'standings', case when e.kind = 'league' then event_standings(e.id) end,
    'signed_up', exists (select 1 from event_signups s where s.event_id = e.id and s.player_id = p_me),
    'my_note', (select note from event_signups s where s.event_id = e.id and s.player_id = p_me),
    'players', coalesce((select jsonb_agg(p.first_name || ' ' || p.last_name order by s.signed_up_at, p.id)
                           from event_signups s join players p on p.id = s.player_id
                          where s.event_id = e.id), '[]'::jsonb));
$$;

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
      'games', case when e.kind = 'league' then (select count(*) from rating_results r where r.league_id = e.id
                      and r.status <> 'discarded') end,
      'standings', case when e.kind = 'league' then event_standings(e.id) end,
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
