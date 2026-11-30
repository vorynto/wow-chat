-- Call history (metadata only; media + signaling stay E2E/peer-to-peer). One row per call,
-- written by the caller when the call ends. Each client renders direction from whether it is
-- from_user (outgoing) or to_user (incoming/missed).
create table if not exists public.call_logs (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  from_user uuid not null references auth.users(id) on delete cascade,
  to_user uuid not null references auth.users(id) on delete cascade,
  video boolean not null default false,
  status text not null default 'missed',           -- 'completed' | 'missed' | 'declined'
  duration_sec integer not null default 0,
  created_at timestamptz not null default now()     -- call end time (used for ordering)
);

create index if not exists call_logs_conversation_idx on public.call_logs (conversation_id, created_at);
create index if not exists call_logs_participants_idx on public.call_logs (from_user, to_user, created_at);

alter table public.call_logs enable row level security;

drop policy if exists call_logs_read on public.call_logs;
create policy call_logs_read on public.call_logs
  for select using (from_user = auth.uid() or to_user = auth.uid());

drop policy if exists call_logs_insert on public.call_logs;
create policy call_logs_insert on public.call_logs
  for insert with check (from_user = auth.uid() and tenant_id = current_tenant_id());

do $$ begin
  alter publication supabase_realtime add table public.call_logs;
exception when duplicate_object then null; end $$;
