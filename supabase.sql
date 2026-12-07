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

-- Simple sign-in: numeric User ID + PIN (PIN is stretched in the app to meet the 6-character minimum)
create table if not exists public.dv_logins (
  user_id uuid primary key references auth.users(id) on delete cascade,
  login_id text unique not null check (login_id ~ '^[0-9]{3,10}$'),
  app_user text,
  created_at timestamptz default now()
);
alter table public.dv_logins enable row level security;
create policy "members read logins" on public.dv_logins for select to authenticated using (public.dv_is_member());
create policy "own login insert" on public.dv_logins for insert to authenticated with check (user_id = auth.uid() and public.dv_is_member());
create policy "own login update" on public.dv_logins for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid() and public.dv_is_member());
create or replace function public.dv_email_for(lid text)
returns text language sql stable security definer set search_path = public as $$
  select u.email from public.dv_logins l join auth.users u on u.id = l.user_id where l.login_id = lid;
$$;
revoke execute on function public.dv_email_for(text) from public;
grant execute on function public.dv_email_for(text) to anon, authenticated;
create or replace function public.dv_auto_confirm()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.email_confirmed_at is null then new.email_confirmed_at := now(); end if;
  return new;
end $$;
drop trigger if exists dv_auto_confirm on auth.users;
create trigger dv_auto_confirm before insert on auth.users for each row execute function public.dv_auto_confirm();

-- Let a signed-in DV member change their own recovery email (no confirmation step)
create or replace function public.dv_set_my_email(new_email text)
returns text language plpgsql security definer set search_path = public, auth as $$
declare e text := lower(trim(new_email));
begin
  if auth.uid() is null or not public.dv_is_member() then raise exception 'Not allowed'; end if;
  if e !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'That email does not look right'; end if;
  if exists (select 1 from auth.users where lower(email) = e and id <> auth.uid()) then raise exception 'That email is already used by another login'; end if;
  update auth.users set email = e, email_confirmed_at = coalesce(email_confirmed_at, now()), email_change = '', updated_at = now() where id = auth.uid();
  update auth.identities set identity_data = jsonb_set(identity_data, '{email}', to_jsonb(e)), updated_at = now() where user_id = auth.uid() and provider = 'email';
  return e;
end $$;
revoke execute on function public.dv_set_my_email(text) from public, anon;
grant execute on function public.dv_set_my_email(text) to authenticated;

-- Patient reports (private storage, DV members only)
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('dv-reports','dv-reports',false,52428800,array['image/jpeg','image/png','image/webp','image/heic','image/heif','application/pdf'])
on conflict (id) do nothing;
create policy "dv members read reports" on storage.objects for select to authenticated using (bucket_id = 'dv-reports' and public.dv_is_member());
create policy "dv members upload reports" on storage.objects for insert to authenticated with check (bucket_id = 'dv-reports' and public.dv_is_member());
create policy "dv members update reports" on storage.objects for update to authenticated using (bucket_id = 'dv-reports' and public.dv_is_member()) with check (bucket_id = 'dv-reports' and public.dv_is_member());
create policy "dv members delete reports" on storage.objects for delete to authenticated using (bucket_id = 'dv-reports' and public.dv_is_member());

-- Note: patient packages (pkgs) and referral source (ref, refType) are stored inside dv_patients.data; no schema change needed.

-- ===== Team members (migration dv_team_roles) =====
-- dv_members gains: role ('admin'|'member'), app_user, name, scope ('all'|'own'), money (bool), active (bool).
-- dv_is_member() requires active; dv_is_admin(); dv_can_see(owner) = admin or scope 'all' or own patient.
-- Only the very first account joins automatically (as admin). Everyone else needs an invite:
--   dv_invites(code, name, app_user, role, scope, money, expires_at +7 days, used_by, used_at) — admin only.
--   rpc dv_accept_invite(invite_code, login) — adds the signed-in user to dv_members and dv_logins, marks invite used.
-- RLS: members read own row, admin reads/updates/removes others; patients by dv_can_see(data->>'owner'),
-- delete admin only; dv_backups admin only; dv_logins own row or admin.
