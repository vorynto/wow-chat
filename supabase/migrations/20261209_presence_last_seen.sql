-- Presence: last_seen_at on memberships + a heartbeat RPC. Same-tenant members can already
-- read each other's membership rows (memberships_read), so no new read policy is needed.
alter table public.memberships add column if not exists last_seen_at timestamptz;

-- Heartbeat: the signed-in user marks themselves active. SECURITY DEFINER so it can update only
-- the caller's own row without granting a broad UPDATE policy on memberships.
create or replace function public.touch_presence()
returns void
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  update public.memberships
     set last_seen_at = now()
   where user_id = auth.uid();
end; $$;

revoke all on function public.touch_presence() from public, anon;
grant execute on function public.touch_presence() to authenticated;

-- Realtime: other clients watch membership rows to detect "came online" and show last seen.
-- FULL replica identity so UPDATE events carry last_seen_at.
alter table public.memberships replica identity full;
do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname='supabase_realtime' and schemaname='public' and tablename='memberships'
  ) then
    execute 'alter publication supabase_realtime add table public.memberships';
  end if;
end $$;
