-- Run once in Supabase SQL Editor to enable native Android FCM token storage.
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
