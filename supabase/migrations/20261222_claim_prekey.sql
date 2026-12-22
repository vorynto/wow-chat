-- Hand out each one-time prekey exactly once.
--
-- Clients used to mark a peer's prekey consumed with a plain UPDATE, but RLS only lets the OWNER
-- write that row, so the update silently matched nothing and every sender was given the same
-- prekey. The device deletes a prekey after first use, so the second sender's first message could
-- never be decrypted. This claims one atomically. Highest id first: the low ids are the ones
-- already handed out (and used up) before this fix.
create index if not exists one_time_prekeys_available_idx
  on public.one_time_prekeys (user_id, device_id, prekey_id desc) where not consumed;

create or replace function public.claim_prekey(p_user uuid, p_device text)
returns table (prekey_id integer, prekey_pub text)
language sql security definer set search_path = public as $$
  update public.one_time_prekeys k
     set consumed = true
   where k.id = (
     select o.id from public.one_time_prekeys o
      where o.user_id = p_user
        and o.device_id = p_device
        and not o.consumed
        and o.tenant_id = public.current_tenant_id()
      order by o.prekey_id desc
      limit 1
      for update skip locked)
  returning k.prekey_id, k.prekey_pub;
$$;
revoke execute on function public.claim_prekey(uuid, text) from anon, public;
grant execute on function public.claim_prekey(uuid, text) to authenticated;
