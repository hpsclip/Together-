-- Run once in the Supabase SQL Editor for Together.
-- Enables server-push notifications for shared profile and memory changes,
-- in addition to banner photo changes.

drop function if exists public.record_together_activity(text,text);

create function public.record_together_activity(p_event_type text, p_message text)
returns bigint
language plpgsql
security definer
set search_path = pg_catalog, public, auth
as $$
declare
  rid uuid;
  actor text;
  new_id bigint;
begin
  if auth.uid() is null then
    raise exception 'Sign in required';
  end if;

  if p_event_type not in ('banner_changed','relationship_updated') then
    raise exception 'Unsupported activity type';
  end if;

  select relationship_id, display_name
    into rid, actor
    from public.together_members
    where user_id = auth.uid();

  if rid is null then
    raise exception 'No relationship connected';
  end if;

  insert into public.together_activity
    (relationship_id, actor_id, actor_name, event_type, message)
  values
    (rid, auth.uid(), coalesce(actor, 'Your partner'), p_event_type,
     left(coalesce(p_message, 'updated Together'), 160))
  returning id into new_id;

  return new_id;
end;
$$;

revoke all on function public.record_together_activity(text,text) from public;
grant execute on function public.record_together_activity(text,text) to authenticated;
notify pgrst, 'reload schema';
