-- Multiple workspaces per user. current_tenant_id() resolves to the active workspace.
create table if not exists public.memberships (
  user_id    uuid not null references auth.users(id) on delete cascade,
  tenant_id  uuid not null references public.tenants(id) on delete cascade,
  handle     text not null,
  role       text not null default 'member',
  created_at timestamptz not null default now(),
  primary key (user_id, tenant_id),
  unique (tenant_id, handle)
);
create table if not exists public.user_settings (
  user_id          uuid primary key references auth.users(id) on delete cascade,
  active_tenant_id uuid references public.tenants(id) on delete set null
);
insert into public.memberships (user_id, tenant_id, handle, role)
select id, tenant_id, handle, 'admin' from public.profiles on conflict do nothing;
insert into public.user_settings (user_id, active_tenant_id)
select id, tenant_id from public.profiles on conflict (user_id) do nothing;
do $$ begin
  alter table public.device_keys drop constraint device_keys_user_id_device_id_key;
exception when undefined_object then null; end $$;
alter table public.device_keys
  add constraint device_keys_tenant_user_device_key unique (tenant_id, user_id, device_id);
create or replace function public.current_tenant_id()
returns uuid language sql stable security definer set search_path = public as $$
  select coalesce(
    (select us.active_tenant_id from public.user_settings us
      where us.user_id = auth.uid()
        and exists (select 1 from public.memberships m
                    where m.user_id = auth.uid() and m.tenant_id = us.active_tenant_id)),
    (select m.tenant_id from public.memberships m
      where m.user_id = auth.uid() order by m.created_at limit 1),
    (select p.tenant_id from public.profiles p where p.id = auth.uid())
  );
$$;
alter table public.memberships   enable row level security;
alter table public.user_settings enable row level security;
create policy memberships_read on public.memberships
  for select using (tenant_id = public.current_tenant_id());
create policy user_settings_self on public.user_settings
  for all using (user_id = auth.uid()) with check (user_id = auth.uid());
drop policy if exists privacy_self on public.privacy_settings;
create policy privacy_self on public.privacy_settings
  for all using (user_id = auth.uid()) with check (user_id = auth.uid());
create or replace function public.list_my_workspaces()
returns table(id uuid, slug text, name text, active boolean)
language sql security definer set search_path = public as $$
  select t.id, t.slug, t.name,
    (t.id = (select active_tenant_id from public.user_settings where user_id = auth.uid())) as active
  from public.memberships m join public.tenants t on t.id = m.tenant_id
  where m.user_id = auth.uid() order by t.name;
$$;
grant execute on function public.list_my_workspaces() to authenticated;
