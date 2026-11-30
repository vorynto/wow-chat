-- Profile picture stored as a small base64 PNG on the user's profile row.
-- Readable by same-tenant members via the existing profiles_read RLS policy.
alter table public.profiles add column if not exists avatar_b64 text;

-- Self-service avatar update that is independent of the active workspace.
create or replace function public.set_avatar(p_b64 text)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  update public.profiles
     set avatar_b64 = p_b64
   where id = auth.uid();
end;
$$;

revoke all on function public.set_avatar(text) from public, anon;
grant execute on function public.set_avatar(text) to authenticated;
