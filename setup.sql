-- Phillips Paving Jobs: database setup for Supabase.
-- Paste all of this into Supabase → SQL Editor → New query, then click Run. Safe to run again.

-- 1. Staff accounts and their access level
create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  email text,
  name text,
  role text not null default 'pending' check (role in ('pending','field','office','admin')),
  fieldworker text,
  created_at timestamptz not null default now()
);

-- The very first person to sign up becomes admin; everyone after waits for approval.
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, email, name, role)
  values (new.id, lower(new.email), coalesce(new.raw_user_meta_data->>'name', ''),
          case when exists (select 1 from public.profiles where role = 'admin') then 'pending' else 'admin' end)
  on conflict (id) do nothing;
  return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

create or replace function public.my_role() returns text
language sql stable security definer set search_path = public as $$
  select role from public.profiles where id = auth.uid()
$$;

-- 2. Records (each row keeps the full record as JSON, the way the app reads it)
create table if not exists public.clients (code text primary key, data jsonb not null, updated_at timestamptz not null default now(), updated_by uuid);
create table if not exists public.jobs    (code text primary key, data jsonb not null, updated_at timestamptz not null default now(), updated_by uuid);
create table if not exists public.config  (id   text primary key, data jsonb not null, updated_at timestamptz not null default now(), updated_by uuid);
create table if not exists public.files   (job  text primary key, data jsonb not null, updated_at timestamptz not null default now(), updated_by uuid);

-- 3. Change log: every save keeps the version it replaced, so nothing is lost by mistake
create table if not exists public.audit (
  id bigserial primary key, tbl text not null, code text not null, action text not null,
  old_data jsonb, new_data jsonb, at timestamptz not null default now(), by uuid
);
create or replace function public.log_change() returns trigger
language plpgsql security definer set search_path = public as $$
declare k text;
begin
  k := coalesce(to_jsonb(new)->>'code', to_jsonb(new)->>'id', to_jsonb(new)->>'job', to_jsonb(old)->>'code', to_jsonb(old)->>'id', to_jsonb(old)->>'job');
  insert into public.audit (tbl, code, action, old_data, new_data, by)
  values (tg_table_name, k, lower(tg_op),
          case when tg_op <> 'INSERT' then old.data end,
          case when tg_op <> 'DELETE' then new.data end, auth.uid());
  return coalesce(new, old);
end $$;
drop trigger if exists clients_log on public.clients;
create trigger clients_log after update or delete on public.clients for each row execute function public.log_change();
drop trigger if exists jobs_log on public.jobs;
create trigger jobs_log after update or delete on public.jobs for each row execute function public.log_change();
drop trigger if exists config_log on public.config;
create trigger config_log after update or delete on public.config for each row execute function public.log_change();

-- 4. Lock everything: only approved staff can read or write, and only admins can change access
alter table public.profiles enable row level security;
alter table public.clients  enable row level security;
alter table public.jobs     enable row level security;
alter table public.config   enable row level security;
alter table public.files    enable row level security;
alter table public.audit    enable row level security;

drop policy if exists "read profiles" on public.profiles;
create policy "read profiles" on public.profiles for select to authenticated
  using (id = auth.uid() or public.my_role() in ('office','admin'));
drop policy if exists "admin edits profiles" on public.profiles;
create policy "admin edits profiles" on public.profiles for update to authenticated
  using (public.my_role() = 'admin') with check (public.my_role() = 'admin');

do $$ declare t text; begin
  foreach t in array array['clients','jobs','files'] loop
    execute format('drop policy if exists "staff read" on public.%I', t);
    execute format('create policy "staff read" on public.%I for select to authenticated using (public.my_role() in (''field'',''office'',''admin''))', t);
    execute format('drop policy if exists "staff add" on public.%I', t);
    execute format('create policy "staff add" on public.%I for insert to authenticated with check (public.my_role() in (''field'',''office'',''admin''))', t);
    execute format('drop policy if exists "staff change" on public.%I', t);
    execute format('create policy "staff change" on public.%I for update to authenticated using (public.my_role() in (''field'',''office'',''admin'')) with check (public.my_role() in (''field'',''office'',''admin''))', t);
    execute format('drop policy if exists "admin delete" on public.%I', t);
    execute format('create policy "admin delete" on public.%I for delete to authenticated using (public.my_role() = ''admin'')', t);
  end loop;
end $$;

drop policy if exists "staff read" on public.config;
create policy "staff read" on public.config for select to authenticated using (public.my_role() in ('field','office','admin'));
drop policy if exists "office writes" on public.config;
create policy "office writes" on public.config for insert to authenticated with check (public.my_role() in ('office','admin'));
drop policy if exists "office changes" on public.config;
create policy "office changes" on public.config for update to authenticated using (public.my_role() in ('office','admin')) with check (public.my_role() in ('office','admin'));

drop policy if exists "admin reads log" on public.audit;
create policy "admin reads log" on public.audit for select to authenticated using (public.my_role() = 'admin');

revoke all on public.profiles, public.clients, public.jobs, public.config, public.files, public.audit from anon;

-- 5. Private storage for photos, signatures and PDFs (20 MB per file)
insert into storage.buckets (id, name, public, file_size_limit)
values ('job-files', 'job-files', false, 20971520)
on conflict (id) do update set public = false, file_size_limit = 20971520;

drop policy if exists "staff read files" on storage.objects;
create policy "staff read files" on storage.objects for select to authenticated
  using (bucket_id = 'job-files' and public.my_role() in ('field','office','admin'));
drop policy if exists "staff upload files" on storage.objects;
create policy "staff upload files" on storage.objects for insert to authenticated
  with check (bucket_id = 'job-files' and public.my_role() in ('field','office','admin'));
drop policy if exists "admin delete files" on storage.objects;
create policy "admin delete files" on storage.objects for delete to authenticated
  using (bucket_id = 'job-files' and public.my_role() = 'admin');

-- 6. Live updates so a dispatched job shows on the field worker's phone right away
do $$ begin
  begin alter publication supabase_realtime add table public.clients; exception when duplicate_object then null; end;
  begin alter publication supabase_realtime add table public.jobs;    exception when duplicate_object then null; end;
  begin alter publication supabase_realtime add table public.config;  exception when duplicate_object then null; end;
end $$;

select 'Phillips Paving database is ready' as status;
