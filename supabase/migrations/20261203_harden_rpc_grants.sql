-- Security hardening: all SECURITY DEFINER functions already set search_path. Here we also
-- stop anonymous (and, for maintenance helpers, all) clients from invoking privileged RPCs.
revoke execute on function public.create_conversation(boolean, uuid[]) from anon, public;
revoke execute on function public.create_invite(text, integer, timestamptz) from anon, public;
revoke execute on function public.create_tenant(text, text, text) from anon, public;
revoke execute on function public.delete_conversation(uuid) from anon, public;
revoke execute on function public.get_or_create_direct(uuid) from anon, public;
revoke execute on function public.join_tenant(text, text, text) from anon, public;
revoke execute on function public.list_my_workspaces() from anon, public;
revoke execute on function public.mark_messages_delivered(uuid) from anon, public;
revoke execute on function public.mark_messages_read(uuid) from anon, public;
revoke execute on function public.set_avatar(text) from anon, public;
revoke execute on function public.delete_expired_messages() from anon, authenticated, public;
revoke execute on function public.rls_auto_enable() from anon, authenticated, public;
