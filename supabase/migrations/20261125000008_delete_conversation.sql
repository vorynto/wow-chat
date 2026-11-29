-- Delete a conversation (and, via cascade, its members, messages and SKDMs) if the caller is a
-- member. SECURITY DEFINER because deleting conversations isn't granted by table RLS.
create or replace function public.delete_conversation(p_conversation uuid)
returns void
language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  v_tenant uuid := public.current_tenant_id();
begin
  if v_uid is null or v_tenant is null then
    raise exception 'not authenticated';
  end if;
  if not exists (
    select 1 from public.conversation_members m
    where m.conversation_id = p_conversation and m.user_id = v_uid
  ) then
    raise exception 'not a member';
  end if;

  delete from public.conversations
  where id = p_conversation and tenant_id = v_tenant;
end;
$$;

grant execute on function public.delete_conversation(uuid) to authenticated;
