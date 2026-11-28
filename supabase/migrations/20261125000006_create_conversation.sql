-- Create a conversation + its members atomically. SECURITY DEFINER avoids the chicken-and-egg
-- where conversations RLS (read requires membership) blocks reading back a freshly-inserted
-- conversation before member rows exist. Only members in the caller's tenant are added; the
-- caller is always included as admin.
create or replace function public.create_conversation(
  p_is_group boolean,
  p_member_ids uuid[]
) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  v_tenant uuid := public.current_tenant_id();
  v_conv uuid;
begin
  if v_uid is null or v_tenant is null then
    raise exception 'not authenticated';
  end if;

  insert into public.conversations (tenant_id, is_group, created_by)
  values (v_tenant, p_is_group, v_uid)
  returning id into v_conv;

  insert into public.conversation_members (conversation_id, tenant_id, user_id, role)
  select v_conv, v_tenant, p.id, case when p.id = v_uid then 'admin' else 'member' end
  from public.profiles p
  where p.tenant_id = v_tenant and (p.id = v_uid or p.id = any(p_member_ids));

  return v_conv;
end;
$$;

grant execute on function public.create_conversation(boolean, uuid[]) to authenticated;
