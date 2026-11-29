-- Find an existing 1:1 conversation between the caller and p_other, or create one. Prevents
-- duplicate direct conversations with the same person.
create or replace function public.get_or_create_direct(p_other uuid)
returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  v_tenant uuid := public.current_tenant_id();
  v_conv uuid;
begin
  if v_uid is null or v_tenant is null then
    raise exception 'not authenticated';
  end if;

  select c.id into v_conv
  from public.conversations c
  where c.tenant_id = v_tenant
    and c.is_group = false
    and exists (select 1 from public.conversation_members m
                where m.conversation_id = c.id and m.user_id = v_uid)
    and exists (select 1 from public.conversation_members m
                where m.conversation_id = c.id and m.user_id = p_other)
    and (select count(*) from public.conversation_members m where m.conversation_id = c.id) = 2
  order by c.created_at
  limit 1;

  if v_conv is not null then
    return v_conv;
  end if;

  insert into public.conversations (tenant_id, is_group, created_by)
  values (v_tenant, false, v_uid)
  returning id into v_conv;

  insert into public.conversation_members (conversation_id, tenant_id, user_id, role)
  select v_conv, v_tenant, p.id, case when p.id = v_uid then 'admin' else 'member' end
  from public.profiles p
  where p.tenant_id = v_tenant and (p.id = v_uid or p.id = p_other);

  return v_conv;
end;
$$;

grant execute on function public.get_or_create_direct(uuid) to authenticated;
