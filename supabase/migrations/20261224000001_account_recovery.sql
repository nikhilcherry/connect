-- Account recovery without a phone number, email or password.
--
-- Accounts are anonymous and live on one phone, so a reinstall used to lose the
-- car, and adding it again left its plate claimed by two accounts, which the
-- plate lookup then refuses. The owner now keeps a recovery code. Entering it
-- on a new install moves everything the old account had to the new one and
-- removes the old account, so the printed sticker and the plate keep working.
--
-- 16 characters over 31 symbols is about 79 bits. Only a hash is stored. The
-- code keeps working after a recovery, so the one written down stays valid.
create table public.recovery_codes (
  user_id    uuid primary key references auth.users(id) on delete cascade,
  code_hash  text not null unique,
  created_at timestamptz not null default now()
);
create table public.recovery_failures (
  id         bigint generated always as identity primary key,
  user_id    uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);
create index on public.recovery_failures (user_id, created_at desc);
revoke all on public.recovery_codes, public.recovery_failures from public, anon, authenticated;
alter table public.recovery_codes    enable row level security;
alter table public.recovery_failures enable row level security;

create or replace function public._recovery_hash(p_code text) returns text
language sql immutable set search_path = public, extensions as $$
  select encode(digest(regexp_replace(upper(coalesce(p_code, '')), '[^A-Z0-9]', '', 'g'), 'sha256'), 'hex');
$$;
revoke all on function public._recovery_hash(text) from public, anon, authenticated;

-- A new code replaces the old one.
create or replace function public.create_recovery_code() returns text
language plpgsql volatile security definer set search_path = public, extensions as $$
declare c text;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  c := gen_tag_code() || gen_tag_code();
  insert into recovery_codes (user_id, code_hash) values (auth.uid(), _recovery_hash(c))
  on conflict (user_id) do update set code_hash = excluded.code_hash, created_at = now();
  return c;
end $$;

-- True when the account was recovered. A wrong code returns false rather than
-- raising, so the row that counts the failure isn't rolled back.
create or replace function public.recover_account(p_code text) returns boolean
language plpgsql volatile security definer set search_path = public, auth, extensions as $$
declare me uuid := auth.uid(); old uuid;
begin
  if me is null then raise exception 'not signed in'; end if;
  if (select count(*) from recovery_failures
       where user_id = me and created_at > now() - interval '1 hour') >= 10 then
    raise exception 'too_many_attempts';
  end if;
  select user_id into old from recovery_codes where code_hash = _recovery_hash(p_code) for update;
  if old is null then
    insert into recovery_failures (user_id) values (me);
    return false;
  end if;
  if old = me then return true; end if;

  -- The same car added again on the new phone: keep the old row, whose tag is
  -- the one already printed.
  delete from vehicles n using vehicles o
   where n.owner = me and o.owner = old and n.reg_number = o.reg_number;
  update vehicles set owner = me where owner = old;
  update tags set owner = me where owner = old;
  update alerts set owner = me where owner = old;
  update alerts set handled_by = me where handled_by = old;
  update emergency_contacts set owner = me where owner = old;
  update trips set owner = me where owner = old;
  update vehicle_invites set used_by = me where used_by = old;

  insert into blocked_scanners (owner, ip_hash, created_at)
    select me, ip_hash, created_at from blocked_scanners where owner = old on conflict do nothing;
  insert into vehicle_members (vehicle_id, member, display_name, created_at)
    select vehicle_id, me, display_name, created_at from vehicle_members where member = old on conflict do nothing;
  -- Nobody is a family member of their own car.
  delete from vehicle_members m using vehicles v where m.vehicle_id = v.id and m.member = me and v.owner = me;

  update societies set admin = me where admin = old;
  update society_notices set author = me where author = old;
  insert into society_members (society_id, member, vehicle_id, flat, created_at)
    select society_id, me, vehicle_id, flat, created_at from society_members where member = old
    on conflict (society_id, member) do update set vehicle_id = excluded.vehicle_id, flat = excluded.flat;

  delete from recovery_codes where user_id = me;
  update recovery_codes set user_id = me where user_id = old;
  -- Takes the old phone's push tokens and sessions with it.
  delete from auth.users where id = old;
  return true;
end $$;

revoke all on function public.create_recovery_code() from public, anon;
revoke all on function public.recover_account(text) from public, anon;
grant execute on function public.create_recovery_code() to authenticated;
grant execute on function public.recover_account(text) to authenticated;

-- Failure rows only matter for minutes. The scan function calls this now and
-- then so hashed addresses aren't kept longer than they are useful.
create or replace function public.purge_failures() returns void
language sql volatile security definer set search_path = public as $$
  delete from scan_failures     where created_at < now() - interval '1 day';
  delete from invite_failures   where created_at < now() - interval '1 day';
  delete from recovery_failures where created_at < now() - interval '1 day';
$$;
revoke all on function public.purge_failures() from public, anon, authenticated;
grant execute on function public.purge_failures() to service_role;
