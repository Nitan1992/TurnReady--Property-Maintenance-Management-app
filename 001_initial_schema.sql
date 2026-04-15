-- ============================================================
-- TurnReady – Initial Schema
-- Run this in your Supabase SQL editor (Dashboard > SQL Editor)
-- ============================================================

-- ── ENUMS ────────────────────────────────────────────────────
create type user_role as enum ('resident', 'office_staff', 'worker', 'admin');

create type job_type as enum (
  'maintenance',
  'move_out_cleaning',
  'full_cleaning',
  'painting',
  'emergency'
);

create type job_priority as enum ('low', 'medium', 'high', 'emergency');

create type job_status as enum (
  'pending',
  'assigned',
  'on_the_way',
  'in_progress',
  'completed',
  'cancelled'
);

create type job_code as enum (
  'CLN-01',
  'CLN-02',
  'PNT-01',
  'MNT-01',
  'MNT-EMR',
  'SUP-01',
  'ADM-01'
);

-- ── PROFILES ─────────────────────────────────────────────────
-- Extends Supabase auth.users with app-specific fields
create table public.profiles (
  id            uuid primary key references auth.users(id) on delete cascade,
  full_name     text not null,
  role          user_role not null default 'resident',
  job_code      job_code,                        -- workers only
  unit_number   text,                            -- residents only
  property_name text,
  phone         text,
  language      text not null default 'en',      -- 'en' | 'es'
  is_active     boolean not null default true,
  is_on_call    boolean not null default false,  -- workers: on-call today?
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);

-- ── PROPERTIES ───────────────────────────────────────────────
create table public.properties (
  id            uuid primary key default gen_random_uuid(),
  name          text not null,
  address       text,
  property_code text unique not null,
  created_at    timestamptz not null default now()
);

-- ── JOB ORDERS ───────────────────────────────────────────────
create table public.jobs (
  id              uuid primary key default gen_random_uuid(),
  job_number      text unique not null,          -- e.g. TR-2024-0001
  property_id     uuid references public.properties(id),
  property_name   text not null,
  unit_number     text not null,
  resident_name   text,
  office_contact  text,
  job_type        job_type not null,
  required_code   job_code,                      -- which worker type can take this
  priority        job_priority not null default 'medium',
  status          job_status not null default 'pending',
  assigned_to     uuid references public.profiles(id),
  due_date        date,
  notes           text,
  created_by      uuid references public.profiles(id),
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now()
);

-- Auto-generate job numbers: TR-YYYY-NNNN
create sequence job_number_seq start 1;
create or replace function generate_job_number()
returns trigger language plpgsql as $$
begin
  new.job_number := 'TR-' || to_char(now(), 'YYYY') || '-' ||
                    lpad(nextval('job_number_seq')::text, 4, '0');
  return new;
end;
$$;
create trigger set_job_number
  before insert on public.jobs
  for each row execute function generate_job_number();

-- ── JOB PHOTOS ───────────────────────────────────────────────
create table public.job_photos (
  id          uuid primary key default gen_random_uuid(),
  job_id      uuid not null references public.jobs(id) on delete cascade,
  uploaded_by uuid references public.profiles(id),
  photo_type  text not null check (photo_type in ('before', 'after', 'request')),
  storage_path text not null,
  created_at  timestamptz not null default now()
);

-- ── AUDIT LOG ────────────────────────────────────────────────
create table public.audit_logs (
  id          uuid primary key default gen_random_uuid(),
  actor_id    uuid references public.profiles(id),
  actor_name  text,
  action      text not null,    -- e.g. 'job.created', 'job.status_changed'
  target_type text,             -- e.g. 'job', 'profile'
  target_id   uuid,
  old_value   jsonb,
  new_value   jsonb,
  created_at  timestamptz not null default now()
);

-- ── STATUS HISTORY ───────────────────────────────────────────
create table public.job_status_history (
  id         uuid primary key default gen_random_uuid(),
  job_id     uuid not null references public.jobs(id) on delete cascade,
  changed_by uuid references public.profiles(id),
  old_status job_status,
  new_status job_status not null,
  note       text,
  created_at timestamptz not null default now()
);

-- ── NOTIFICATIONS ────────────────────────────────────────────
create table public.notifications (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid references public.profiles(id) on delete cascade,
  title       text not null,
  body        text,
  type        text not null default 'info', -- 'info' | 'warning' | 'urgent'
  is_read     boolean not null default false,
  job_id      uuid references public.jobs(id),
  created_at  timestamptz not null default now()
);

-- ── UPDATED_AT TRIGGER ───────────────────────────────────────
create or replace function handle_updated_at()
returns trigger language plpgsql as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

create trigger profiles_updated_at
  before update on public.profiles
  for each row execute function handle_updated_at();

create trigger jobs_updated_at
  before update on public.jobs
  for each row execute function handle_updated_at();

-- ── NEW USER TRIGGER ─────────────────────────────────────────
-- Auto-creates a profile row when a user signs up via Supabase Auth
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer as $$
begin
  insert into public.profiles (id, full_name, role)
  values (
    new.id,
    coalesce(new.raw_user_meta_data->>'full_name', 'New User'),
    coalesce((new.raw_user_meta_data->>'role')::user_role, 'resident')
  );
  return new;
end;
$$;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- ═══════════════════════════════════════════════════════════
-- ROW LEVEL SECURITY (RLS)
-- ═══════════════════════════════════════════════════════════

alter table public.profiles          enable row level security;
alter table public.jobs              enable row level security;
alter table public.job_photos        enable row level security;
alter table public.audit_logs        enable row level security;
alter table public.job_status_history enable row level security;
alter table public.notifications     enable row level security;
alter table public.properties        enable row level security;

-- Helper: get current user's role
create or replace function current_user_role()
returns user_role language sql stable as $$
  select role from public.profiles where id = auth.uid();
$$;

-- Helper: get current user's job_code
create or replace function current_user_job_code()
returns job_code language sql stable as $$
  select job_code from public.profiles where id = auth.uid();
$$;

-- ── PROFILES POLICIES ────────────────────────────────────────
create policy "Users can view own profile"
  on public.profiles for select
  using (id = auth.uid());

create policy "Admins can view all profiles"
  on public.profiles for select
  using (current_user_role() in ('admin', 'office_staff'));

create policy "Users can update own profile"
  on public.profiles for update
  using (id = auth.uid());

create policy "Admins can update any profile"
  on public.profiles for update
  using (current_user_role() = 'admin');

create policy "Admins can insert profiles"
  on public.profiles for insert
  with check (current_user_role() = 'admin');

-- ── JOBS POLICIES ────────────────────────────────────────────
-- Residents: see only jobs for their unit
create policy "Residents see own unit jobs"
  on public.jobs for select
  using (
    current_user_role() = 'resident' and
    unit_number = (select unit_number from public.profiles where id = auth.uid())
  );

-- Workers: see only jobs assigned to them OR matching their job code
create policy "Workers see their jobs"
  on public.jobs for select
  using (
    current_user_role() = 'worker' and
    (assigned_to = auth.uid() or required_code = current_user_job_code())
  );

-- Office staff: see all jobs
create policy "Office staff see all jobs"
  on public.jobs for select
  using (current_user_role() in ('office_staff', 'admin'));

-- Office staff & admin: create jobs
create policy "Office staff can create jobs"
  on public.jobs for insert
  with check (current_user_role() in ('office_staff', 'admin'));

-- Admin: full update
create policy "Admins can update any job"
  on public.jobs for update
  using (current_user_role() = 'admin');

-- Office staff: update jobs they created or unassigned ones
create policy "Office staff can update jobs"
  on public.jobs for update
  using (
    current_user_role() = 'office_staff' and
    (created_by = auth.uid() or assigned_to is null)
  );

-- Workers: update status on their assigned job
create policy "Workers can update own job status"
  on public.jobs for update
  using (
    current_user_role() = 'worker' and
    assigned_to = auth.uid()
  );

-- ── PHOTOS POLICIES ──────────────────────────────────────────
create policy "Workers can upload photos"
  on public.job_photos for insert
  with check (
    current_user_role() in ('worker', 'office_staff', 'admin', 'resident')
  );

create policy "Relevant users can view photos"
  on public.job_photos for select
  using (
    current_user_role() in ('admin', 'office_staff') or
    uploaded_by = auth.uid() or
    exists (
      select 1 from public.jobs
      where jobs.id = job_photos.job_id and jobs.assigned_to = auth.uid()
    )
  );

-- ── NOTIFICATIONS POLICIES ───────────────────────────────────
create policy "Users see own notifications"
  on public.notifications for select
  using (user_id = auth.uid());

create policy "Users can mark own notifications read"
  on public.notifications for update
  using (user_id = auth.uid());

-- ── AUDIT LOG POLICIES ───────────────────────────────────────
create policy "Only admins can view audit log"
  on public.audit_logs for select
  using (current_user_role() = 'admin');

-- ── SEED: SAMPLE PROPERTY ────────────────────────────────────
insert into public.properties (name, address, property_code)
values ('Sunset Apartments', '1234 Sunset Blvd, Los Angeles, CA 90028', 'SUNSET-001');

-- ── STORAGE BUCKET ───────────────────────────────────────────
-- Run in Supabase Dashboard > Storage > New Bucket
-- Name: job-photos
-- Public: false
-- Allowed MIME types: image/jpeg, image/png, application/pdf
-- Max file size: 10MB
