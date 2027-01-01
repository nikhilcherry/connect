-- Vehicle to vehicle: two drivers scan a QR to connect their cars, and from
-- then on each phone reports its car's state about once a second and gets back
-- the state of the cars around it.
--
--   direct   a car I connected to
--   onward   a car that one of my connected cars is connected to, passed on
--            through it, if that driver allows it
--
-- Nothing is kept: a row holds only the latest state, and it goes when the
-- drive ends. Other drivers see make, model and colour, never a plate or name.
-- Everything goes through the functions below; the tables have no grants.
create table public.v2v_sessions (
  user_id      uuid primary key references auth.users(id) on delete cascade,
  sid          uuid not null unique default gen_random_uuid(),   -- what other cars know this one by
  vehicle_id   uuid references public.vehicles(id) on delete cascade,
  share_onward boolean not null default true,
  code_hash    text unique,
  code_until   timestamptz,
  ends_at      timestamptz not null,
  lat          double precision check (lat between -90 and 90),
  lng          double precision check (lng between -180 and 180),
  accuracy_m   real,
  speed_mps    real,
  heading      real,
  braking      boolean not null default false,
  hazard       text check (hazard in ('breakdown','accident','blocked','slippery')),
  updated_at   timestamptz
);
create table public.v2v_links (
  a          uuid not null references public.v2v_sessions(user_id) on delete cascade,
  b          uuid not null references public.v2v_sessions(user_id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (a, b),
  check (a < b)
);
create index on public.v2v_links (b);
revoke all on public.v2v_sessions, public.v2v_links from public, anon, authenticated;
alter table public.v2v_sessions enable row level security;
alter table public.v2v_links    enable row level security;

create or replace function public._v2v_neighbours(p_user uuid) returns setof uuid
language sql stable security definer set search_path = public as $$
  select s.user_id from v2v_links l
    join v2v_sessions s on s.user_id = case when l.a = p_user then l.b else l.a end
   where (l.a = p_user or l.b = p_user) and s.ends_at > now();
$$;
revoke all on function public._v2v_neighbours(uuid) from public, anon, authenticated;

-- Starts (or continues) a drive. Returns the code for the QR, good for 10 minutes and
-- for any number of cars, so a whole convoy can scan one phone.
create or replace function public.v2v_start(p_vehicle uuid, p_share_onward boolean default true) returns text
language plpgsql volatile security definer set search_path = public, extensions as $$
declare c text := gen_tag_code();
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  if p_vehicle is null or not can_access_vehicle(p_vehicle) then raise exception 'not found'; end if;
  delete from v2v_sessions where ends_at < now();
  insert into v2v_sessions (user_id, vehicle_id, share_onward, code_hash, code_until, ends_at)
  values (auth.uid(), p_vehicle, p_share_onward, encode(digest(c, 'sha256'), 'hex'), now() + interval '10 minutes', now() + interval '12 hours')
  on conflict (user_id) do update set vehicle_id = excluded.vehicle_id, share_onward = excluded.share_onward,
    code_hash = excluded.code_hash, code_until = excluded.code_until, ends_at = excluded.ends_at;
  return c;
end $$;

-- Connects my car to the one showing the code. Null for a wrong or expired code
-- (returned, not raised, so the failure is counted).
create or replace function public.v2v_join(p_code text) returns uuid
language plpgsql volatile security definer set search_path = public, extensions as $$
declare me uuid := auth.uid(); o v2v_sessions;
begin
  if not exists (select 1 from v2v_sessions where user_id = me and ends_at > now()) then raise exception 'not started'; end if;
  if (select count(*) from invite_failures where user_id = me and created_at > now() - interval '1 hour') >= 10 then
    raise exception 'too_many_attempts';
  end if;
  select * into o from v2v_sessions
   where code_hash = encode(digest(regexp_replace(upper(coalesce(p_code, '')), '[^A-Z0-9]', '', 'g'), 'sha256'), 'hex')
     and code_until > now() and ends_at > now();
  if o.user_id is null or o.user_id = me then
    insert into invite_failures (user_id) values (me);
    return null;
  end if;
  if (select count(*) from _v2v_neighbours(me)) >= 10 or (select count(*) from _v2v_neighbours(o.user_id)) >= 10 then
    raise exception 'convoy_full';
  end if;
  insert into v2v_links (a, b) values (least(me, o.user_id), greatest(me, o.user_id)) on conflict do nothing;
  return o.sid;
end $$;

-- The heartbeat: stores my state and returns the cars around me, in one round trip.
-- Null when my drive is over. Positions older than 30 s are withheld: a wrong place is
-- worse than none.
create or replace function public.v2v_tick(
  p_lat double precision default null, p_lng double precision default null, p_accuracy real default null,
  p_speed real default null, p_heading real default null, p_braking boolean default false, p_hazard text default null
) returns json
language plpgsql volatile security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if p_lat is null or p_lng is null then
    update v2v_sessions set braking = false, hazard = p_hazard where user_id = me and ends_at > now();
  else
    update v2v_sessions set lat = p_lat, lng = p_lng, accuracy_m = p_accuracy, speed_mps = p_speed, heading = p_heading,
           braking = coalesce(p_braking, false), hazard = p_hazard, updated_at = now()
     where user_id = me and ends_at > now();
  end if;
  if not found then return null; end if;
  return (
    with direct as (select n as u from _v2v_neighbours(me) n),
    onward as (
      -- Through the first connected car that knows it.
      select distinct on (n2) n2 as u, d.u as via
        from direct d cross join lateral _v2v_neighbours(d.u) n2
        join v2v_sessions s2 on s2.user_id = n2 and s2.share_onward
       where n2 <> me and n2 not in (select u from direct)
       order by n2, d.u
    ),
    cars as (select u, null::uuid as via from direct union all select u, via from onward)
    select coalesce(json_agg(json_build_object(
        'id', s.sid,
        'car', nullif(trim(concat_ws(' ', v.colour, v.make, v.model)), ''),
        'via', (select vs.sid from v2v_sessions vs where vs.user_id = c.via),
        'age_ms', case when f.fresh then (extract(epoch from clock_timestamp() - s.updated_at) * 1000)::int end,
        'lat', case when f.fresh then s.lat end, 'lng', case when f.fresh then s.lng end,
        'accuracy_m', case when f.fresh then s.accuracy_m end, 'speed_mps', case when f.fresh then s.speed_mps end,
        'heading', case when f.fresh then s.heading end,
        'braking', f.fresh and s.braking, 'hazard', case when f.fresh then s.hazard end
      ) order by c.via nulls first, s.sid), '[]'::json)
      from cars c join v2v_sessions s on s.user_id = c.u left join vehicles v on v.id = s.vehicle_id
      cross join lateral (select coalesce(s.updated_at > now() - interval '30 seconds', false) as fresh) f
  );
end $$;

create or replace function public.v2v_unlink(p_sid uuid) returns void
language sql volatile security definer set search_path = public as $$
  delete from v2v_links l using v2v_sessions o
   where o.sid = p_sid and l.a = least(auth.uid(), o.user_id) and l.b = greatest(auth.uid(), o.user_id);
$$;

create or replace function public.v2v_stop() returns void
language sql volatile security definer set search_path = public as $$
  delete from v2v_sessions where user_id = auth.uid();
$$;

revoke all on function public.v2v_start(uuid, boolean), public.v2v_join(text), public.v2v_unlink(uuid), public.v2v_stop(),
  public.v2v_tick(double precision, double precision, real, real, real, boolean, text) from public, anon;
grant execute on function public.v2v_start(uuid, boolean), public.v2v_join(text), public.v2v_unlink(uuid), public.v2v_stop(),
  public.v2v_tick(double precision, double precision, real, real, real, boolean, text) to authenticated;

-- Finished drives are also swept with the other short-lived rows.
create or replace function public.purge_failures() returns void
language sql volatile security definer set search_path = public as $$
  delete from scan_failures     where created_at < now() - interval '1 day';
  delete from invite_failures   where created_at < now() - interval '1 day';
  delete from recovery_failures where created_at < now() - interval '1 day';
  delete from v2v_sessions      where ends_at < now();
$$;
