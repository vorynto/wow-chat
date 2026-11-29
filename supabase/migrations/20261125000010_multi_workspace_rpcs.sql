-- Create/join now support MULTIPLE workspaces per user (membership + active pointer).
create or replace function public.create_tenant(p_slug text, p_name text, p_handle text)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); v_tenant uuid;
begin
  if v_uid is null then raise exception 'not authenticated'; end if;
  insert into public.tenants (slug, name) values (lower(p_slug), p_name) returning id into v_tenant;
  insert into public.memberships (user_id, tenant_id, handle, role) values (v_uid, v_tenant, p_handle, 'admin');
  insert into public.user_settings (user_id, active_tenant_id) values (v_uid, v_tenant)
    on conflict (user_id) do update set active_tenant_id = v_tenant;
  if not exists (select 1 from public.profiles where id = v_uid) then
    insert into public.profiles (id, tenant_id, handle) values (v_uid, v_tenant, p_handle);
  end if;
  if not exists (select 1 from public.privacy_settings where user_id = v_uid) then
    insert into public.privacy_settings (user_id, tenant_id) values (v_uid, v_tenant);
  end if;
  return v_tenant;
end; $$;

create or replace function public.join_tenant(p_slug text, p_invite_code text, p_handle text)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); v_tenant uuid; v_invite public.tenant_invites%rowtype;
begin
  if v_uid is null then raise exception 'not authenticated'; end if;
  select id into v_tenant from public.tenants where slug = lower(p_slug);
  if v_tenant is null then raise exception 'unknown tenant'; end if;
  if exists (select 1 from public.memberships where user_id = v_uid and tenant_id = v_tenant) then
    insert into public.user_settings (user_id, active_tenant_id) values (v_uid, v_tenant)
      on conflict (user_id) do update set active_tenant_id = v_tenant;
    return v_tenant;
  end if;
  select * into v_invite from public.tenant_invites where tenant_id = v_tenant and code = p_invite_code for update;
  if v_invite.id is null then raise exception 'invalid invite'; end if;
  if v_invite.expires_at is not null and v_invite.expires_at < now() then raise exception 'invite expired'; end if;
  if v_invite.max_uses is not null and v_invite.uses >= v_invite.max_uses then raise exception 'invite exhausted'; end if;
  insert into public.memberships (user_id, tenant_id, handle, role) values (v_uid, v_tenant, p_handle, 'member');
  insert into public.user_settings (user_id, active_tenant_id) values (v_uid, v_tenant)
    on conflict (user_id) do update set active_tenant_id = v_tenant;
  if not exists (select 1 from public.profiles where id = v_uid) then
    insert into public.profiles (id, tenant_id, handle) values (v_uid, v_tenant, p_handle);
  end if;
  if not exists (select 1 from public.privacy_settings where user_id = v_uid) then
    insert into public.privacy_settings (user_id, tenant_id) values (v_uid, v_tenant);
  end if;
  update public.tenant_invites set uses = uses + 1 where id = v_invite.id;
  return v_tenant;
end; $$;

grant execute on function public.create_tenant(text, text, text) to authenticated;
grant execute on function public.join_tenant(text, text, text) to authenticated;
