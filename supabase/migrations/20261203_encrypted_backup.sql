-- Password-derived encrypted backup so chats + vault survive reinstall. A random data key (DK)
-- encrypts payloads; DK is wrapped by a password-derived KEK (envelope). Server never sees DK.
create table if not exists public.backup_keys (
  user_id uuid primary key references auth.users(id) on delete cascade,
  salt text not null, wrapped_dk text not null, verifier text not null,
  created_at timestamptz not null default now()
);
alter table public.backup_keys enable row level security;
drop policy if exists backup_keys_rw on public.backup_keys;
create policy backup_keys_rw on public.backup_keys for all
  using (user_id = auth.uid()) with check (user_id = auth.uid());

create table if not exists public.message_backup (
  user_id uuid not null references auth.users(id) on delete cascade,
  message_id text not null, body_enc text not null,
  created_at timestamptz not null default now(),
  primary key (user_id, message_id)
);
alter table public.message_backup enable row level security;
drop policy if exists message_backup_rw on public.message_backup;
create policy message_backup_rw on public.message_backup for all
  using (user_id = auth.uid()) with check (user_id = auth.uid());

create table if not exists public.vault_backup (
  user_id uuid not null references auth.users(id) on delete cascade,
  item_id text not null, type text not null, meta_enc text not null, storage_path text,
  created_at timestamptz not null default now(),
  primary key (user_id, item_id)
);
alter table public.vault_backup enable row level security;
drop policy if exists vault_backup_rw on public.vault_backup;
create policy vault_backup_rw on public.vault_backup for all
  using (user_id = auth.uid()) with check (user_id = auth.uid());

insert into storage.buckets (id, name, public) values ('vault','vault', false)
  on conflict (id) do nothing;
drop policy if exists vault_objects_rw on storage.objects;
create policy vault_objects_rw on storage.objects for all to authenticated
  using (bucket_id = 'vault' and (storage.foldername(name))[1] = auth.uid()::text)
  with check (bucket_id = 'vault' and (storage.foldername(name))[1] = auth.uid()::text);
