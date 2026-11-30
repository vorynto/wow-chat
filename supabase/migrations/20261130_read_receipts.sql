-- WhatsApp-style delivery/read receipts.
alter table public.messages add column if not exists delivered_at timestamptz;
alter table public.messages add column if not exists read_at timestamptz;

create or replace function public.mark_messages_delivered(p_conversation uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from conversation_members
                 where conversation_id = p_conversation and user_id = auth.uid()) then
    return;
  end if;
  update public.messages set delivered_at = now()
   where conversation_id = p_conversation and sender_id <> auth.uid() and delivered_at is null;
end; $$;

create or replace function public.mark_messages_read(p_conversation uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from conversation_members
                 where conversation_id = p_conversation and user_id = auth.uid()) then
    return;
  end if;
  update public.messages set read_at = now(), delivered_at = coalesce(delivered_at, now())
   where conversation_id = p_conversation and sender_id <> auth.uid() and read_at is null;
end; $$;

revoke all on function public.mark_messages_delivered(uuid) from public, anon;
revoke all on function public.mark_messages_read(uuid) from public, anon;
grant execute on function public.mark_messages_delivered(uuid) to authenticated;
grant execute on function public.mark_messages_read(uuid) to authenticated;
