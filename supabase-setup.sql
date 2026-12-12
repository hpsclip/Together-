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


-- Invite preview: disclose only the inviter's display name; does not join the caller.
create or replace function public.preview_together_invite(p_code text)
returns text
language plpgsql
security definer
set search_path = pg_catalog, public, private, auth
as $$
declare candidate uuid; inviter text;
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  if p_code !~ '^[0-9]{6}$' then raise exception 'Enter a six digit code'; end if;
  select r.id into candidate
  from public.together_relationships r
  where private.together_code(r.id)=p_code
  order by r.created_at desc limit 1;
  if candidate is null then raise exception 'That code is invalid or expired'; end if;
  select m.display_name into inviter
  from public.together_members m
  where m.relationship_id=candidate
  order by m.joined_at asc limit 1;
  return coalesce(inviter,'Your partner');
end;
$$;

-- Activity feed used to notify the other member on their next active connection.
create table if not exists public.together_activity (
  id bigint generated always as identity primary key,
  relationship_id uuid not null references public.together_relationships(id) on delete cascade,
  actor_id uuid not null references auth.users(id) on delete cascade,
  actor_name text not null,
  event_type text not null,
  message text not null,
  created_at timestamptz not null default now()
);
create index if not exists together_activity_relationship_created
  on public.together_activity(relationship_id, created_at);

alter table public.together_activity enable row level security;
revoke all on public.together_activity from anon, authenticated;

create or replace function public.record_together_activity(p_event_type text, p_message text)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public, auth
as $$
declare rid uuid; actor text;
begin
  select relationship_id, display_name into rid, actor
  from public.together_members where user_id=auth.uid();
  if rid is null then raise exception 'No relationship connected'; end if;
  if p_event_type not in ('banner_changed','relationship_updated') then raise exception 'Unsupported activity type'; end if;
  insert into public.together_activity(relationship_id,actor_id,actor_name,event_type,message)
  values(rid,auth.uid(),coalesce(actor,'Your partner'),p_event_type,left(coalesce(p_message,'updated Together'),160));
end;
$$;

create or replace function public.get_together_activity(p_since timestamptz default now() - interval '1 day')
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, auth
as $$
declare rid uuid; result jsonb;
begin
  select relationship_id into rid from public.together_members where user_id=auth.uid();
  if rid is null then raise exception 'No relationship connected'; end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'actor_name',a.actor_name,'message',a.message,'created_at',a.created_at
  ) order by a.created_at),'[]'::jsonb) into result
  from public.together_activity a
  where a.relationship_id=rid and a.actor_id<>auth.uid()
    and a.created_at>coalesce(p_since,now()-interval '1 day');
  return result;
end;
$$;

revoke all on function public.preview_together_invite(text) from public;
revoke all on function public.record_together_activity(text,text) from public;
revoke all on function public.get_together_activity(timestamptz) from public;
grant execute on function public.preview_together_invite(text) to authenticated;
grant execute on function public.record_together_activity(text,text) to authenticated;
grant execute on function public.get_together_activity(timestamptz) to authenticated;


notify pgrst, 'reload schema';


-- Web Push registrations. Each phone/browser has its own subscription.
create table if not exists public.together_push_subscriptions (
  id bigint generated always as identity primary key,
  relationship_id uuid not null references public.together_relationships(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  endpoint text not null unique,
  subscription jsonb not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists together_push_subscriptions_relationship
  on public.together_push_subscriptions(relationship_id);

alter table public.together_push_subscriptions enable row level security;
revoke all on public.together_push_subscriptions from anon, authenticated;

create or replace function public.save_together_push_subscription(p_subscription jsonb)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public, auth
as $$
declare rid uuid; ep text;
begin
  select relationship_id into rid from public.together_members where user_id=auth.uid();
  if rid is null then raise exception 'Connect to a relationship first'; end if;
  ep := p_subscription->>'endpoint';
  if ep is null or ep !~ '^https://' then raise exception 'Invalid push endpoint'; end if;
  if p_subscription->'keys'->>'p256dh' is null or p_subscription->'keys'->>'auth' is null then
    raise exception 'Invalid push subscription keys';
  end if;
  insert into public.together_push_subscriptions(relationship_id,user_id,endpoint,subscription,updated_at)
  values(rid,auth.uid(),ep,p_subscription,now())
  on conflict(endpoint) do update set relationship_id=excluded.relationship_id,
    user_id=excluded.user_id,subscription=excluded.subscription,updated_at=now();
end;
$$;

create or replace function public.remove_together_push_subscription(p_endpoint text)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public, auth
as $$
begin
  delete from public.together_push_subscriptions
  where endpoint=p_endpoint and user_id=auth.uid();
end;
$$;

drop function if exists public.record_together_activity(text,text);
create function public.record_together_activity(p_event_type text, p_message text)
returns bigint
language plpgsql
security definer
set search_path = pg_catalog, public, auth
as $$
declare rid uuid; actor text; new_id bigint;
begin
  select relationship_id, display_name into rid, actor
  from public.together_members where user_id=auth.uid();
  if rid is null then raise exception 'No relationship connected'; end if;
  if p_event_type not in ('banner_changed','relationship_updated') then raise exception 'Unsupported activity type'; end if;
  insert into public.together_activity(relationship_id,actor_id,actor_name,event_type,message)
  values(rid,auth.uid(),coalesce(actor,'Your partner'),p_event_type,left(coalesce(p_message,'updated Together'),160))
  returning id into new_id;
  return new_id;
end;
$$;

revoke all on function public.save_together_push_subscription(jsonb) from public;
revoke all on function public.remove_together_push_subscription(text) from public;
revoke all on function public.record_together_activity(text,text) from public;
grant execute on function public.save_together_push_subscription(jsonb) to authenticated;
grant execute on function public.remove_together_push_subscription(text) to authenticated;
grant execute on function public.record_together_activity(text,text) to authenticated;
notify pgrst, 'reload schema';


-- Native Firebase Cloud Messaging tokens. Tokens are private to each signed-in member.
create table if not exists public.together_fcm_tokens (
  id bigint generated always as identity primary key,
  relationship_id uuid not null references public.together_relationships(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  token text not null unique,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists together_fcm_tokens_relationship
  on public.together_fcm_tokens(relationship_id);
alter table public.together_fcm_tokens enable row level security;
revoke all on public.together_fcm_tokens from anon, authenticated;

create or replace function public.save_together_fcm_token(p_token text)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public, auth
as $$
declare rid uuid;
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  if p_token is null or length(p_token)<20 or length(p_token)>4096 then
    raise exception 'Invalid Firebase registration token';
  end if;
  select relationship_id into rid from public.together_members where user_id=auth.uid();
  if rid is null then raise exception 'Connect to a relationship first'; end if;
  insert into public.together_fcm_tokens(relationship_id,user_id,token,updated_at)
  values(rid,auth.uid(),p_token,now())
  on conflict(token) do update set relationship_id=excluded.relationship_id,
    user_id=excluded.user_id,updated_at=now();
end;
$$;
revoke all on function public.save_together_fcm_token(text) from public;
grant execute on function public.save_together_fcm_token(text) to authenticated;
notify pgrst, 'reload schema';
