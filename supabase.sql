-- DV Home Physio: database setup for its own Supabase project.
-- Only the first 2 accounts that sign up become DV members; nobody else can read or write.

create table if not exists public.dv_members (
  user_id uuid primary key references auth.users(id) on delete cascade,
  email text,
  created_at timestamptz default now()
);

create table if not exists public.dv_patients (
  id text primary key,
  data jsonb not null,
  updated_at timestamptz default now()
);

create table if not exists public.dv_config (
  id text primary key,
  data jsonb not null,
  updated_at timestamptz default now()
);

create or replace function public.dv_is_member()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.dv_members where user_id = auth.uid());
$$;

-- First two sign-ups become members automatically
create or replace function public.dv_add_first_members()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if (select count(*) from public.dv_members) < 2 then
    insert into public.dv_members(user_id, email) values (new.id, new.email);
  end if;
  return new;
end $$;

drop trigger if exists dv_on_signup on auth.users;
create trigger dv_on_signup after insert on auth.users
  for each row execute function public.dv_add_first_members();

alter table public.dv_members  enable row level security;
alter table public.dv_patients enable row level security;
alter table public.dv_config   enable row level security;

create policy "members read members" on public.dv_members for select to authenticated using (public.dv_is_member());
create policy "members all patients" on public.dv_patients for all to authenticated using (public.dv_is_member()) with check (public.dv_is_member());
create policy "members all config"   on public.dv_config   for all to authenticated using (public.dv_is_member()) with check (public.dv_is_member());

revoke execute on function public.dv_is_member() from anon;

-- Live sync between both phones
alter publication supabase_realtime add table public.dv_patients;
alter publication supabase_realtime add table public.dv_config;

-- Daily copies (kept 30 days), taken at 02:30 IST
create extension if not exists pg_cron;
create table if not exists public.dv_backups (
  id bigint generated always as identity primary key,
  created_at timestamptz default now(),
  patients int,
  data jsonb not null
);
alter table public.dv_backups enable row level security;
create policy "members read backups" on public.dv_backups for select to authenticated using (public.dv_is_member());
create or replace function public.dv_take_backup()
returns void language plpgsql security definer set search_path = public as $$
begin
  insert into public.dv_backups(patients, data)
  select count(*), jsonb_build_object(
    'patients', coalesce(jsonb_object_agg(p.id, p.data), '{}'::jsonb),
    'settings', (select data from public.dv_config where id = 'main'))
  from public.dv_patients p;
  delete from public.dv_backups where created_at < now() - interval '30 days';
end $$;
revoke execute on function public.dv_take_backup() from anon, authenticated, public;
select cron.schedule('dv-daily-backup', '0 21 * * *', 'select public.dv_take_backup()');
