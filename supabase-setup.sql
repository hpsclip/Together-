-- Together live relationship sync
-- Run this entire file in Supabase SQL Editor after enabling Anonymous Sign-Ins.
create schema if not exists private;
revoke all on schema private from public, anon, authenticated;

create table if not exists private.together_secret (
  id boolean primary key default true check (id),
  secret text not null
);
insert into private.together_secret(id, secret)
values (true, md5(gen_random_uuid()::text || clock_timestamp()::text))
on conflict (id) do nothing;

create table if not exists public.together_relationships (
  id uuid primary key default gen_random_uuid(),
  state jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create table if not exists public.together_members (
  relationship_id uuid not null references public.together_relationships(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  display_name text not null default 'Together',
  joined_at timestamptz not null default now(),
  primary key (relationship_id, user_id),
  unique (user_id)
);

alter table public.together_relationships enable row level security;
alter table public.together_members enable row level security;
revoke all on public.together_relationships, public.together_members from anon, authenticated;

create or replace function private.together_code(p_id uuid)
returns text
language sql
security definer
set search_path = pg_catalog, public, private
as $$
  select lpad(((
    get_byte(decode(substr(md5(s.secret || p_id::text || to_char(timezone('utc', now()), 'YYYY-MM-DD')),1,6),'hex'),0)::bigint * 65536
    + get_byte(decode(substr(md5(s.secret || p_id::text || to_char(timezone('utc', now()), 'YYYY-MM-DD')),1,6),'hex'),1)::bigint * 256
    + get_byte(decode(substr(md5(s.secret || p_id::text || to_char(timezone('utc', now()), 'YYYY-MM-DD')),1,6),'hex'),2)::bigint
  ) % 1000000)::text, 6, '0')
  from private.together_secret s where s.id = true;
$$;
revoke all on function private.together_code(uuid) from public, anon, authenticated;

create or replace function public.create_together_relationship(p_state jsonb, p_name text default 'Together')
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private, auth
as $$
declare rid uuid;
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  select relationship_id into rid from public.together_members where user_id = auth.uid();
  if rid is not null then return public.get_my_together_relationship(); end if;
  insert into public.together_relationships(state) values (coalesce(p_state, '{}'::jsonb)) returning id into rid;
  insert into public.together_members(relationship_id,user_id,display_name)
  values (rid,auth.uid(),left(coalesce(nullif(p_name,''),'Together'),60));
  return public.get_my_together_relationship();
end;
$$;

create or replace function public.get_my_together_relationship()
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, auth
as $$
declare rid uuid; result jsonb;
begin
  if auth.uid() is null then return null; end if;
  select relationship_id into rid from public.together_members where user_id=auth.uid();
  if rid is null then return null; end if;
  select jsonb_build_object(
    'id', r.id,
    'state', r.state,
    'updated_at', r.updated_at,
    'members', coalesce((select jsonb_agg(jsonb_build_object('name',m.display_name,'joined_at',m.joined_at) order by m.joined_at)
                         from public.together_members m where m.relationship_id=rid),'[]'::jsonb)
  ) into result
  from public.together_relationships r where r.id=rid;
  return result;
end;
$$;

create or replace function public.get_together_daily_code()
returns text
language plpgsql
security definer
set search_path = pg_catalog, public, private, auth
as $$
declare rid uuid;
begin
  select relationship_id into rid from public.together_members where user_id=auth.uid();
  if rid is null then raise exception 'No relationship connected'; end if;
  return private.together_code(rid);
end;
$$;

create or replace function public.join_together_relationship(p_code text, p_name text default 'Partner')
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private, auth
as $$
declare candidate uuid;
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  if p_code !~ '^[0-9]{6}$' then raise exception 'Enter a six digit code'; end if;
  select r.id into candidate
  from public.together_relationships r
  where private.together_code(r.id)=p_code
  order by r.created_at desc
  limit 1;
  if candidate is null then raise exception 'That code is invalid or expired'; end if;
  if exists(select 1 from public.together_members where user_id=auth.uid() and relationship_id<>candidate) then
    raise exception 'This device is already connected to another relationship';
  end if;
  insert into public.together_members(relationship_id,user_id,display_name)
  values(candidate,auth.uid(),left(coalesce(nullif(p_name,''),'Partner'),60))
  on conflict (relationship_id,user_id) do update set display_name=excluded.display_name;
  return public.get_my_together_relationship();
end;
$$;

create or replace function public.update_together_relationship(p_state jsonb)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public, auth
as $$
declare rid uuid;
begin
  select relationship_id into rid from public.together_members where user_id=auth.uid();
  if rid is null then raise exception 'No relationship connected'; end if;
  update public.together_relationships
  set state=coalesce(p_state,'{}'::jsonb), updated_at=now()
  where id=rid;
end;
$$;

revoke all on function public.create_together_relationship(jsonb,text) from public;
revoke all on function public.get_my_together_relationship() from public;
revoke all on function public.get_together_daily_code() from public;
revoke all on function public.join_together_relationship(text,text) from public;
revoke all on function public.update_together_relationship(jsonb) from public;
grant execute on function public.create_together_relationship(jsonb,text) to authenticated;
grant execute on function public.get_my_together_relationship() to authenticated;
grant execute on function public.get_together_daily_code() to authenticated;
grant execute on function public.join_together_relationship(text,text) to authenticated;
grant execute on function public.update_together_relationship(jsonb) to authenticated;


-- Refresh PostgREST's function schema cache after creating the RPCs.
notify pgrst, 'reload schema';
