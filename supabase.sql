-- The database for shared shows. Run once in the Supabase SQL editor of an empty project.
-- The tables are closed to everyone. The page can only call the functions below, and each one checks who is asking.

create schema private;

create table public.shows (
  id text primary key check (id ~ '^[a-z0-9]{8,40}$'),
  info jsonb not null check (jsonb_typeof(info) = 'object' and length(info::text) < 100000),
  info_seq bigint not null default 1,
  seq bigint not null default 1          -- goes up by one with every change to the show
);
create table public.members (
  show_id text not null references public.shows on delete cascade,
  user_id uuid not null references auth.users on delete cascade,
  email text not null,
  role text not null check (role in ('owner', 'editor', 'viewer')),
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

create function private.need_role(p_show text, p_roles text[]) returns text
language plpgsql stable security definer set search_path = '' as $$
declare r text;
begin
  select role into r from public.members where show_id = p_show and user_id = auth.uid();
  if r is null then raise exception 'You do not have access to this show.' using errcode = '42501'; end if;
  if not r = any (p_roles) then raise exception 'Your access to this show does not allow that.' using errcode = '42501'; end if;
  return r;
end $$;

create function public.list_shows() returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'name', s.info ->> 'name', 'role', m.role) order by s.info ->> 'name'), '[]')
  from public.members m join public.shows s on s.id = m.show_id where m.user_id = auth.uid();
$$;

create function public.create_show(p_show text, p_info jsonb) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'Sign in first.' using errcode = '42501'; end if;
  insert into public.shows (id, info) values (p_show, p_info);
  insert into public.members (show_id, user_id, email, role)
    select p_show, u.id, u.email, 'owner' from auth.users u where u.id = auth.uid();
  if not found then raise exception 'Sign in first.' using errcode = '42501'; end if;
end $$;

create function public.delete_show(p_show text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.need_role(p_show, '{owner}');
  delete from public.shows where id = p_show;
end $$;

-- Adds someone who already has an account, changes what they can do, or (with no role) removes them.
create function public.set_person(p_show text, p_email text, p_role text) returns void
language plpgsql security definer set search_path = '' as $$
declare who uuid;
begin
  perform private.need_role(p_show, '{owner}');
  perform 1 from public.shows where id = p_show for update;
  select id into who from auth.users where lower(email) = lower(trim(p_email));
  if who is null then raise exception 'There is no account with that email.'; end if;
  if p_role is null then
    delete from public.members where show_id = p_show and user_id = who;
  else
    insert into public.members (show_id, user_id, email, role) values (p_show, who, lower(trim(p_email)), p_role)
      on conflict (show_id, user_id) do update set role = excluded.role;
  end if;
  if not exists (select 1 from public.members where show_id = p_show and role = 'owner') then
    raise exception 'A show needs at least one owner.';
  end if;
end $$;

-- Sends this laptop's changes and returns everyone else's since p_since.
-- A change is taken only if it was made to the newest version ("base"). Otherwise it is refused, and the page
-- puts the two versions together and sends it again. So nobody's work is overwritten without being seen.
create function public.sync_show(p_show text, p_since bigint, p_at text default '', p_changes jsonb default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  my_role text := private.need_role(p_show, '{owner,editor,viewer}');
  s public.shows;
  c jsonb;
  had bigint;
  refused jsonb := '[]';
begin
  if p_changes is not null then
    perform private.need_role(p_show, '{owner,editor}');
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
  update public.members set at_story = left(coalesce(p_at, ''), 40), seen = now()
    where show_id = p_show and user_id = auth.uid()
    and (at_story <> left(coalesce(p_at, ''), 40) or seen is null or seen < now() - interval '5 seconds');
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

revoke all on schema private from public, anon, authenticated;
revoke all on all functions in schema private from public, anon, authenticated;
revoke all on function public.list_shows(), public.create_show(text, jsonb), public.delete_show(text),
  public.set_person(text, text, text), public.sync_show(text, bigint, text, jsonb) from public, anon;
grant execute on function public.list_shows(), public.create_show(text, jsonb), public.delete_show(text),
  public.set_person(text, text, text), public.sync_show(text, bigint, text, jsonb) to authenticated;
