-- The database for shared shows. Run once in the Supabase SQL editor of an empty project.
-- The tables are closed to everyone. The page can only call the functions below, and each one checks who is asking.

create schema private;

create table public.shows (
  id text primary key check (id ~ '^[a-z0-9]{8,40}$'),
  info jsonb not null check (jsonb_typeof(info) = 'object' and length(info::text) < 100000),
  info_seq bigint not null default 1,
  seq bigint not null default 1,         -- goes up by one with every change to the show
  archived boolean not null default false
);
create table public.members (           -- who has opened each show, and who shared it (owner)
  show_id text not null references public.shows on delete cascade,
  user_id uuid not null references auth.users on delete cascade,
  email text not null,
  role text not null check (role in ('owner', 'editor')),
  at_story text not null default '' check (length(at_story) <= 40),
  seen timestamptz,
  primary key (show_id, user_id)
);
create index members_user on public.members (user_id);
create table public.stories (
  show_id text not null references public.shows on delete cascade,
  id text not null check (id ~ '^[a-z0-9]{8,40}$'),
  block int not null check (block between 0 and 25),
  pos double precision not null,
  data jsonb not null check (jsonb_typeof(data) = 'object' and length(data::text) < 300000),
  gone boolean not null default false,   -- kept, so the other laptops hear about it
  seq bigint not null,
  primary key (show_id, id)
);
create index stories_seq on public.stories (show_id, seq);

alter table public.shows enable row level security;
alter table public.members enable row level security;
alter table public.stories enable row level security;
revoke all on public.shows, public.members, public.stories from public, anon, authenticated;

-- Who can open a show is decided at the end of this file (Stations and links). Only whoever shared a show can delete it.
-- A deleted or banned account is refused at once, even if its sign-in has not run out.
create function private.need_account() returns void
language plpgsql stable security definer set search_path = '' as $$
begin
  if not exists (select 1 from auth.users where id = auth.uid() and (banned_until is null or banned_until < now())) then
    raise exception 'This account can no longer be used.' using errcode = '42501';
  end if;
end $$;

create function private.need_role(p_show text, p_roles text[]) returns text
language plpgsql stable security definer set search_path = '' as $$
declare r text := 'editor';
begin
  perform private.need_account();
  if not exists (select 1 from public.shows where id = p_show) then raise exception 'This show was deleted.' using errcode = '42501'; end if;
  if exists (select 1 from public.members where show_id = p_show and user_id = auth.uid() and role = 'owner') then r := 'owner'; end if;
  if not r = any (p_roles) then raise exception 'Only the person who shared this show can do that.' using errcode = '42501'; end if;
  return r;
end $$;

create function public.list_shows() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.need_account();
  return (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', info ->> 'name', 'onAir', info ->> 'onAir', 'archived', archived,
      'mine', exists (select 1 from public.members m where m.show_id = s.id and m.user_id = auth.uid() and m.role = 'owner')) order by info ->> 'name'), '[]') from public.shows s);
end $$;

create function public.create_show(p_show text, p_info jsonb) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.need_account();
  insert into public.shows (id, info) values (p_show, p_info);
  insert into public.members (show_id, user_id, email, role)
    select p_show, u.id, u.email, 'owner' from auth.users u where u.id = auth.uid();
end $$;

create function public.delete_show(p_show text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.need_role(p_show, '{owner}');
  delete from public.shows where id = p_show;
end $$;

-- Sends this laptop's changes and returns everyone else's since p_since.
-- A change is taken only if it was made to the newest version ("base"). Otherwise it is refused, and the page
-- puts the two versions together and sends it again. So nobody's work is overwritten without being seen.
create function public.sync_show(p_show text, p_since bigint, p_at text default '', p_changes jsonb default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  my_role text := private.need_role(p_show, '{owner,editor}');
  s public.shows;
  c jsonb;
  had bigint;
  refused jsonb := '[]';
begin
  if p_changes is not null then
    if jsonb_array_length(coalesce(p_changes -> 'stories', '[]')) > 500 then raise exception 'Too many changes at once.'; end if;
    select * into s from public.shows where id = p_show for update;   -- one laptop at a time
    if p_changes ? 'info' then
      if s.info_seq = (p_changes -> 'info' ->> 'base')::bigint then
        s.seq := s.seq + 1;
        update public.shows set info = p_changes -> 'info' -> 'value', info_seq = s.seq where id = p_show;
      else refused := refused || '"info"'; end if;
    end if;
    for c in select * from jsonb_array_elements(coalesce(p_changes -> 'stories', '[]')) loop
      had := null;
      select seq into had from public.stories where show_id = p_show and id = c ->> 'id';
      if coalesce(had, 0) <> (c ->> 'base')::bigint then refused := refused || jsonb_build_array(c ->> 'id'); continue; end if;
      s.seq := s.seq + 1;
      insert into public.stories (show_id, id, block, pos, data, gone, seq)
        values (p_show, c ->> 'id', (c ->> 'block')::int, (c ->> 'pos')::float8, c -> 'data', (c ->> 'gone')::boolean, s.seq)
        on conflict (show_id, id) do update
        set block = excluded.block, pos = excluded.pos, data = excluded.data, gone = excluded.gone, seq = excluded.seq;
    end loop;
    if (select count(*) from public.stories where show_id = p_show) > 2000 then raise exception 'This show has too many stories.'; end if;
    update public.shows set seq = s.seq where id = p_show;
  end if;
  insert into public.members as m (show_id, user_id, email, role, at_story, seen)
    select p_show, u.id, u.email, 'editor', left(coalesce(p_at, ''), 40), now() from auth.users u where u.id = auth.uid()
    on conflict (show_id, user_id) do update set at_story = excluded.at_story, seen = excluded.seen
    where m.at_story <> excluded.at_story or m.seen is null or m.seen < now() - interval '5 seconds';
  select * into s from public.shows where id = p_show;
  return jsonb_build_object(
    'role', my_role, 'seq', s.seq, 'refused', refused,
    'info', case when s.info_seq > p_since then jsonb_build_object('seq', s.info_seq, 'value', s.info) end,
    'stories', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'block', block, 'pos', pos, 'data', data, 'gone', gone, 'seq', seq)), '[]')
      from public.stories where show_id = p_show and seq > p_since),
    'people', (select jsonb_agg(jsonb_build_object('email', email, 'role', role, 'at', at_story, 'me', user_id = auth.uid(),
        'here', coalesce(seen > now() - interval '15 seconds', false)) order by email)
      from public.members where show_id = p_show));
end $$;

-- Archiving only moves a show to another list. It can still be opened, so nothing stops if it is on the air. Anyone can do it and undo it.
create function public.archive_shows(p_shows text[], p_archived boolean) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.need_account();
  update public.shows set archived = p_archived where id = any (p_shows);
end $$;

-- Makes a day's shows in one go: all or none, and never a second one with the same name, even if two people ask at once.
create function public.build_shows(p_shows jsonb) returns int
language plpgsql security definer set search_path = '' as $$
declare c jsonb; made int := 0;
begin
  perform private.need_account();
  if jsonb_array_length(p_shows) > 40 then raise exception 'Too many shows at once.'; end if;
  perform pg_advisory_xact_lock(7001);
  for c in select * from jsonb_array_elements(p_shows) loop
    if exists (select 1 from public.shows where info ->> 'name' = c -> 'info' ->> 'name') then continue; end if;
    perform public.create_show(c ->> 'id', c -> 'info');
    perform public.sync_show(c ->> 'id', 0, '', jsonb_build_object('stories', c -> 'stories'));
    made := made + 1;
  end loop;
  return made;
end $$;

revoke all on schema private from public, anon, authenticated;
revoke all on all functions in schema private from public, anon, authenticated;
revoke all on function public.list_shows(), public.create_show(text, jsonb), public.delete_show(text),
  public.sync_show(text, bigint, text, jsonb) from public, anon;
grant execute on function public.list_shows(), public.create_show(text, jsonb), public.delete_show(text),
  public.sync_show(text, bigint, text, jsonb) to authenticated;
revoke all on function public.archive_shows(text[], boolean), public.build_shows(jsonb) from public, anon;
grant execute on function public.archive_shows(text[], boolean), public.build_shows(jsonb) to authenticated;

-- ---------- Accounts, for the admins ----------
-- Admins add people, give them stations or a new password, and turn accounts off or on, from the sign-in box of the page.
-- Make the first admin by hand in the SQL editor:  insert into public.admins select id from auth.users where email = '...';
-- The accounts are Supabase's own (auth.users), written here the way Supabase writes them for an email and password.
create table public.admins (user_id uuid primary key references auth.users on delete cascade);
alter table public.admins enable row level security;
revoke all on public.admins from public, anon, authenticated;

create function private.need_admin() returns void
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.need_account();
  if not exists (select 1 from public.admins where user_id = auth.uid()) then
    raise exception 'Only an admin can do that.' using errcode = '42501';
  end if;
end $$;

create function private.good_password(p_password text) returns void
language plpgsql immutable set search_path = '' as $$
begin
  if length(coalesce(p_password, '')) < 8 then raise exception 'A password needs at least 8 characters.' using errcode = '22023'; end if;
  if length(p_password) > 72 then raise exception 'That password is too long.' using errcode = '22023'; end if;
end $$;

create function public.am_admin() returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.admins where user_id = auth.uid());
$$;

create function public.admin_users() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.need_admin();
  return coalesce((select jsonb_agg(jsonb_build_object('id', u.id, 'email', u.email, 'me', u.id = auth.uid(),
      'admin', exists (select 1 from public.admins a where a.user_id = u.id),
      'off', coalesce(u.banned_until > now(), false), 'last', u.last_sign_in_at) order by u.email) from auth.users u), '[]');
end $$;

create function public.admin_add_user(p_email text, p_password text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid := gen_random_uuid(); v_email text := lower(trim(p_email));
begin
  perform private.need_admin();
  perform private.good_password(p_password);
  if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'That is not an email address.' using errcode = '22023'; end if;
  if exists (select 1 from auth.users where lower(email) = v_email) then
    raise exception 'There is already an account for %.', v_email using errcode = '23505';
  end if;
  insert into auth.users (instance_id, id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data,
      raw_user_meta_data, created_at, updated_at, confirmation_token, recovery_token, email_change_token_new, email_change)
    values ('00000000-0000-0000-0000-000000000000', v_id, 'authenticated', 'authenticated', v_email,
      extensions.crypt(p_password, extensions.gen_salt('bf')), now(), '{"provider": "email", "providers": ["email"]}',
      '{}', now(), now(), '', '', '', '');
  insert into auth.identities (user_id, provider_id, provider, identity_data, last_sign_in_at, created_at, updated_at)
    values (v_id, v_id::text, 'email', jsonb_build_object('sub', v_id::text, 'email', v_email, 'email_verified', true), now(), now(), now());
  return v_id;
end $$;

-- A new password also signs the person out everywhere.
create function public.admin_set_password(p_user uuid, p_password text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.need_admin();
  perform private.good_password(p_password);
  update auth.users set encrypted_password = extensions.crypt(p_password, extensions.gen_salt('bf')), updated_at = now() where id = p_user;
  if not found then raise exception 'That account is gone.' using errcode = '22023'; end if;
  delete from auth.sessions where user_id = p_user;
end $$;

-- Off is reversible: the account and the shows it made stay. It is refused at once (see need_account).
create function public.admin_turn_off(p_user uuid, p_off boolean) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.need_admin();
  if p_user = auth.uid() then raise exception 'You can not turn off your own account.' using errcode = '22023'; end if;
  update auth.users set banned_until = case when p_off then now() + interval '100 years' end, updated_at = now() where id = p_user;
  if not found then raise exception 'That account is gone.' using errcode = '22023'; end if;
  if p_off then delete from auth.sessions where user_id = p_user; end if;
end $$;

revoke all on function private.need_admin(), private.good_password(text) from public, anon, authenticated;
revoke all on function public.am_admin(), public.admin_users(), public.admin_add_user(text, text),
  public.admin_set_password(uuid, text), public.admin_turn_off(uuid, boolean) from public, anon;
grant execute on function public.am_admin(), public.admin_users(), public.admin_add_user(text, text),
  public.admin_set_password(uuid, text), public.admin_turn_off(uuid, boolean) to authenticated;

-- ---------- Stations and links ----------
-- A show belongs to a station's people (by its call letters), or, without one, to its owner. Either way, the people it was
-- sent to by link can open it too. Anyone can make an account (sign-up is on, without email); an admin gives the stations.
alter table public.shows add column station text check (station ~ '^[A-Z0-9]{2,8}$');
alter table public.shows add column link text not null default encode(extensions.gen_random_bytes(12), 'hex');
update public.shows set station = 'KWES';   -- migration for earlier installs; no-op on a fresh database
create index shows_station on public.shows (station);
alter table public.members add column invited boolean not null default false;   -- came in by the link

create table public.station_people (
  user_id uuid not null references auth.users on delete cascade,
  station text not null check (station ~ '^[A-Z0-9]{2,8}$'),
  primary key (user_id, station)
);
alter table public.station_people enable row level security;
revoke all on public.station_people from public, anon, authenticated;
insert into public.station_people select id, 'KWES' from auth.users;   -- migration for earlier installs; no-op on a fresh database

create function private.can_open(p_show text) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.shows s where s.id = p_show and (
    s.station in (select p.station from public.station_people p where p.user_id = auth.uid())
    or exists (select 1 from public.members m where m.show_id = s.id and m.user_id = auth.uid() and (m.role = 'owner' or m.invited))));
$$;

create or replace function private.need_role(p_show text, p_roles text[]) returns text
language plpgsql stable security definer set search_path = '' as $$
declare r text := 'editor';
begin
  perform private.need_account();
  if not exists (select 1 from public.shows where id = p_show) then raise exception 'This show was deleted.' using errcode = '42501'; end if;
  if not private.can_open(p_show) then raise exception 'This show is not shared with you. Ask for its link.' using errcode = '42501'; end if;
  if exists (select 1 from public.members where show_id = p_show and user_id = auth.uid() and role = 'owner') then r := 'owner'; end if;
  if not r = any (p_roles) then raise exception 'Only the person who shared this show can do that.' using errcode = '42501'; end if;
  return r;
end $$;

create or replace function public.list_shows() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.need_account();
  return (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', info ->> 'name', 'onAir', info ->> 'onAir', 'archived', archived, 'station', station,
      'mine', exists (select 1 from public.members m where m.show_id = s.id and m.user_id = auth.uid() and m.role = 'owner')) order by info ->> 'name'), '[]')
    from public.shows s where private.can_open(s.id));
end $$;

-- Who is signed in: their stations, and whether they are an admin.
create function public.my_account() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.need_account();
  return jsonb_build_object('admin', exists (select 1 from public.admins where user_id = auth.uid()),
    'stations', coalesce((select jsonb_agg(station order by station) from public.station_people where user_id = auth.uid()), '[]'));
end $$;

drop function public.build_shows(jsonb);
drop function public.create_show(text, jsonb);
-- A show for a station can only be made by someone of that station. Without a station, someone can own up to 100 shows.
create function public.create_show(p_show text, p_info jsonb, p_station text default null) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.need_account();
  if p_station is not null and not exists (select 1 from public.station_people where user_id = auth.uid() and station = p_station) then
    raise exception 'You are not at %. Ask an admin.', p_station using errcode = '42501';
  end if;
  if not exists (select 1 from public.station_people where user_id = auth.uid())
     and (select count(*) from public.members where user_id = auth.uid() and role = 'owner') >= 100 then
    raise exception 'You have 100 shows. Delete some, or ask an admin to add you to your station.' using errcode = '42501';
  end if;
  insert into public.shows (id, info, station) values (p_show, p_info, p_station);
  insert into public.members (show_id, user_id, email, role)
    select p_show, u.id, u.email, 'owner' from auth.users u where u.id = auth.uid();
end $$;

-- Makes a day's shows for a station in one go: all or none, and never a second one with the same name at that station.
create function public.build_shows(p_shows jsonb, p_station text default null) returns int
language plpgsql security definer set search_path = '' as $$
declare c jsonb; made int := 0;
begin
  perform private.need_account();
  if p_station is null then raise exception 'Making a day''s shows needs a station. Ask an admin to add you to yours.' using errcode = '42501'; end if;
  if jsonb_array_length(p_shows) > 40 then raise exception 'Too many shows at once.'; end if;
  perform pg_advisory_xact_lock(7001);
  for c in select * from jsonb_array_elements(p_shows) loop
    if exists (select 1 from public.shows where station = p_station and info ->> 'name' = c -> 'info' ->> 'name') then continue; end if;
    perform public.create_show(c ->> 'id', c -> 'info', p_station);
    perform public.sync_show(c ->> 'id', 0, '', jsonb_build_object('stories', c -> 'stories'));
    made := made + 1;
  end loop;
  return made;
end $$;

create or replace function public.archive_shows(p_shows text[], p_archived boolean) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.need_account();
  update public.shows set archived = p_archived where id = any (p_shows) and private.can_open(id);
end $$;

-- The show's link code and station, for whoever can open it.
create function public.show_link(p_show text) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.need_role(p_show, '{owner,editor}');
  return (select jsonb_build_object('link', link, 'station', station) from public.shows where id = p_show);
end $$;

-- Opening a link: anyone signed in with the right code becomes one of the show's people.
create function public.join_show(p_show text, p_link text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_name text;
begin
  perform private.need_account();
  select info ->> 'name' into v_name from public.shows where id = p_show and link = p_link;
  if not found then raise exception 'This link does not work. The show may have been deleted.' using errcode = '42501'; end if;
  insert into public.members as m (show_id, user_id, email, role, invited)
    select p_show, u.id, u.email, 'editor', true from auth.users u where u.id = auth.uid()
    on conflict (show_id, user_id) do update set invited = true;
  return jsonb_build_object('name', v_name);
end $$;

-- Admins: everyone's stations, and setting them.
create or replace function public.admin_users() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.need_admin();
  return coalesce((select jsonb_agg(jsonb_build_object('id', u.id, 'email', u.email, 'me', u.id = auth.uid(),
      'admin', exists (select 1 from public.admins a where a.user_id = u.id),
      'stations', coalesce((select jsonb_agg(p.station order by p.station) from public.station_people p where p.user_id = u.id), '[]'),
      'off', coalesce(u.banned_until > now(), false), 'last', u.last_sign_in_at) order by u.email) from auth.users u), '[]');
end $$;

create function public.admin_set_stations(p_user uuid, p_stations text[]) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.need_admin();
  if not exists (select 1 from auth.users where id = p_user) then raise exception 'That account is gone.' using errcode = '22023'; end if;
  if exists (select 1 from unnest(p_stations) s where s !~ '^[A-Z0-9]{2,8}$') then
    raise exception 'Call letters are 2 to 8 capital letters or numbers, like KWES.' using errcode = '22023';
  end if;
  delete from public.station_people where user_id = p_user;
  insert into public.station_people select p_user, s from unnest(p_stations) s group by s;
end $$;

revoke all on function private.can_open(text) from public, anon, authenticated;
revoke all on function public.my_account(), public.create_show(text, jsonb, text), public.build_shows(jsonb, text), public.show_link(text),
  public.join_show(text, text), public.admin_set_stations(uuid, text[]) from public, anon;
grant execute on function public.my_account(), public.create_show(text, jsonb, text), public.build_shows(jsonb, text), public.show_link(text),
  public.join_show(text, text), public.admin_set_stations(uuid, text[]) to authenticated;

-- ---------- Resetting a share link, and cleanup ----------
-- On an existing database, run just this section in the Supabase SQL editor.
drop function if exists public.am_admin();

-- Gives a show a fresh link code and removes link-only access. Station members and the owner keep access.
create function public.reset_show_link(p_show text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_link text := encode(extensions.gen_random_bytes(12), 'hex');
begin
  perform private.need_role(p_show, '{owner}');
  update public.shows set link = v_link where id = p_show;
  delete from public.members m
  where m.show_id = p_show and m.role <> 'owner' and m.invited
    and not exists (
      select 1 from public.shows s
      join public.station_people p on p.station = s.station and p.user_id = m.user_id
      where s.id = p_show
    );
  update public.members set invited = false where show_id = p_show and invited;
  return jsonb_build_object('link', v_link);
end $$;

revoke all on function public.reset_show_link(text) from public, anon;
grant execute on function public.reset_show_link(text) to authenticated;

-- ---------- Pre-approved station emails ----------
-- Emails listed here receive their station(s) automatically when they create an account.
create table public.station_invites (
  email text not null check (email = lower(trim(email)) and email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  station text not null check (station ~ '^[A-Z0-9]{2,8}$'),
  primary key (email, station)
);
alter table public.station_invites enable row level security;
revoke all on public.station_invites from public, anon, authenticated;

create function private.claim_station_invites() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_email text := lower(trim(coalesce(new.email, '')));
begin
  if v_email <> '' then
    insert into public.station_people (user_id, station)
      select new.id, i.station from public.station_invites i where i.email = v_email
      on conflict do nothing;
    delete from public.station_invites where email = v_email;
  end if;
  return new;
end $$;

revoke all on function private.claim_station_invites() from public, anon, authenticated;

create trigger claim_station_invites
  after insert on auth.users
  for each row execute function private.claim_station_invites();

-- ---------- Prompters that scroll together ----------
-- Prompter.html sends where its leader is through a private Realtime channel, "prompter:<show id>". Only someone who can open
-- the show can listen to it or send to it. The messages hold a place in the script (a paragraph number and the first words of it), no more.
grant usage on schema private to authenticated;
grant execute on function private.can_open(text) to authenticated;   -- the private schema is not served by the API, so this opens nothing new
drop policy if exists "prompter place: listen" on realtime.messages;
drop policy if exists "prompter place: send" on realtime.messages;
create policy "prompter place: listen" on realtime.messages for select to authenticated
  using (realtime.messages.extension = 'broadcast' and realtime.topic() like 'prompter:%' and private.can_open(substr(realtime.topic(), 10)));
create policy "prompter place: send" on realtime.messages for insert to authenticated
  with check (realtime.messages.extension = 'broadcast' and realtime.topic() like 'prompter:%' and private.can_open(substr(realtime.topic(), 10)));

-- An admin can clear the prompter leader of a show, so that no prompter leads until one is turned on again.
-- The database sends the clear on the show's channel. Anyone on the channel could send a message that looks the same,
-- so a prompter asks prompter_lead_cleared() before it stops leading.
alter table public.shows add column if not exists lead_cleared timestamptz;
create or replace function public.clear_prompter_leader(p_show text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.need_admin();
  perform private.need_role(p_show, '{owner,editor}');
  update public.shows set lead_cleared = now() where id = p_show;
  perform realtime.send(jsonb_build_object('clear', true), 'place', 'prompter:' || p_show, true);
end $$;
create or replace function public.prompter_lead_cleared(p_show text) returns double precision   -- seconds since, or null
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.need_role(p_show, '{owner,editor}');
  return (select extract(epoch from now() - lead_cleared) from public.shows where id = p_show);
end $$;
revoke all on function public.clear_prompter_leader(text), public.prompter_lead_cleared(text) from public, anon;
grant execute on function public.clear_prompter_leader(text), public.prompter_lead_cleared(text) to authenticated;
