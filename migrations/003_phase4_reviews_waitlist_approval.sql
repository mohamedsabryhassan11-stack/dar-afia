-- =============================================================================
-- Dar Afia — migration 003 (Phase 4, 2026-12-07)
-- Public reviews with admin moderation, manual provider approval,
-- reliability score storage, and the waitlist table.
-- Apply AFTER 001 + 002. Safe to re-run (IF NOT EXISTS / OR REPLACE).
-- No data is invented here: providers keep approval_status 'pending'
-- until the owner approves each one by name in the admin panel, and
-- the seeded providers have no reviews — reviews only ever come from
-- real completed visits, moderated by an admin.
-- UPDATE 2026-12-07: the owner approved ALL 8 export providers
-- ("موافق، واعتمد المقدمون") — section 4 below sets them 'approved'
-- with reason/by/at. Any provider added later still defaults to
-- 'pending' until the owner approves them by name.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- 1. Manual provider approval (Phase 4, item 4)
--    approval_status is separate from `status` (licence verification):
--    a provider is visible to customers only when BOTH hold.
--    Default 'pending': the 8 seeded providers stay unapproved until
--    the owner approves each one — no automatic approval for anyone.
-- ---------------------------------------------------------------------------
alter table public.providers
  add column if not exists approval_status text not null default 'pending'
    check (approval_status in ('pending', 'approved', 'rejected'));
alter table public.providers
  add column if not exists approval_reason text;
alter table public.providers
  add column if not exists approval_by text;
alter table public.providers
  add column if not exists approval_at timestamptz;
alter table public.providers
  add column if not exists reliability_score numeric(5, 2);
alter table public.providers
  add column if not exists reliability_at timestamptz;
create index if not exists providers_approval_idx on public.providers (approval_status);

-- Public reads now require BOTH gates: licence verified AND manually approved.
drop policy if exists providers_public_read on public.providers;
create policy providers_public_read on public.providers
  for select to anon, authenticated using (status = 'verified' and approval_status = 'approved');

-- ---------------------------------------------------------------------------
-- 2. Review moderation fields (Phase 4, item 1)
--    reviews.status already exists (001) and already defaults to
--    'pending'; the public-read policy already allows only
--    status = 'approved'. These columns record the decision itself.
-- ---------------------------------------------------------------------------
alter table public.reviews
  add column if not exists moderation_reason text;
alter table public.reviews
  add column if not exists moderated_at timestamptz;
alter table public.reviews
  add column if not exists moderated_by uuid;

-- ---------------------------------------------------------------------------
-- 3. Waitlist (Phase 4, item 3)
--    One row per customer + service + date + time (the app dedupes
--    before insert; the unique index below enforces it remotely too).
--    Notifications about freed slots are in-app only (no SMS/FCM/email).
-- ---------------------------------------------------------------------------
create table if not exists public.waitlist (
  id text primary key,
  user_id uuid,
  service_id text references public.services (id) on delete restrict,
  service_name_ar text,
  service_name_en text,
  date date not null,
  time text not null,
  gov text,
  district text,
  status text not null default 'waiting'
    check (status in ('waiting', 'notified', 'removed')),
  notified_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists waitlist_slot_idx on public.waitlist (service_id, date, status);
create unique index if not exists waitlist_unique_slot_idx
  on public.waitlist (user_id, service_id, date, time)
  where status in ('waiting', 'notified');
drop trigger if exists waitlist_updated_at on public.waitlist;
create trigger waitlist_updated_at
  before update on public.waitlist
  for each row execute function public.set_updated_at();

alter table public.waitlist enable row level security;

drop policy if exists waitlist_owner_insert on public.waitlist;
create policy waitlist_owner_insert on public.waitlist
  for insert to authenticated with check (user_id = auth.uid());
drop policy if exists waitlist_owner_read on public.waitlist;
create policy waitlist_owner_read on public.waitlist
  for select to authenticated using (user_id = auth.uid());
drop policy if exists waitlist_owner_update on public.waitlist;
create policy waitlist_owner_update on public.waitlist
  for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());
drop policy if exists waitlist_admin_all on public.waitlist;
create policy waitlist_admin_all on public.waitlist
  for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- ---------------------------------------------------------------------------
-- 4. Owner approval of the 8 export providers (2026-12-07)
--    The owner said "موافق، واعتمد المقدمون": all 8 providers from the
--    export are approved, with the decision recorded on each row.
--    Idempotent: re-running this UPDATE changes nothing further.
--    This must live here (not in 002): 002 runs BEFORE the
--    approval_status column exists, so only 003 can set it. The 002
--    payload already carries the same approval fields verbatim.
--    Any provider added later still defaults to 'pending'.
-- ---------------------------------------------------------------------------
update public.providers
  set approval_status = 'approved',
      approval_reason = 'اعتماد المالك 2026-12-07',
      approval_by = 'owner',
      approval_at = '2026-12-07 14:34:50+00'
  where id in ('prv-01', 'prv-02', 'prv-03', 'prv-04', 'prv-05', 'prv-06', 'prv-07', 'prv-08');
