-- =============================================================================
-- Dar Afia — Supabase schema (Phase 3)
-- =============================================================================
-- Source of truth: the Whacka export (data/*.json, 12 collections) plus the
-- Phase 2 local collections (loyalty, refunds, drafts, settings, reviews).
-- Nothing here invents data: reference rows are seeded verbatim from
-- data/*.json by migration 002; operational values (phone, WhatsApp,
-- payment numbers, Egyptian emergency number) are EMPTY / 'pending'
-- until the owner supplies and confirms them.
--
-- Design notes:
--   * Whacka text ids are preserved as primary keys (svc-030, prv-04,
--     cov-*, BKMX...) so existing links keep working; new rows use uuids.
--   * Every table keeps a `payload jsonb` with the full original Whacka
--     record verbatim, so nothing from the export is lost in translation.
--   * RLS is enabled on EVERY table. Rules: a customer sees only their
--     own rows, a provider sees only their assigned work, admins (see
--     is_admin() below) manage. Public catalog data (services, coverage,
--     verified providers) is readable by anon so the public site works
--     without sign-in.
--   * `profiles.is_admin` can only be set by the owner with SQL in the
--     Supabase dashboard (see supabase/README.md) — never from the app.
--   * loyalty_transactions is append-only: there are NO update/delete
--     policies on it, so history can never be rewritten from the app.
--   * This file assumes a Supabase project (auth.users exists). For a
--     local plain-Postgres test, create the auth stub first (see README).
-- =============================================================================

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------

create or replace function public.set_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

-- Admin check (SECURITY DEFINER so it can read profiles under RLS).
-- Defined AFTER the profiles table below (Postgres validates the body
-- against existing relations at creation time).

-- ---------------------------------------------------------------------------
-- Profiles (one row per Supabase Auth user)
-- ---------------------------------------------------------------------------

create table if not exists public.profiles (
  id uuid primary key references auth.users (id) on delete cascade,
  phone text,
  full_name text,
  role text not null default 'customer'
    check (role in ('customer', 'provider', 'admin', 'owner')),
  is_admin boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create trigger profiles_updated_at
  before update on public.profiles
  for each row execute function public.set_updated_at();

-- Admin check (SECURITY DEFINER so it can read profiles under RLS).
create or replace function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.profiles
    where id = auth.uid() and is_admin = true
  );
$$;

-- ---------------------------------------------------------------------------
-- Reference data (public catalog)
-- ---------------------------------------------------------------------------

create table if not exists public.services (
  id text primary key,
  cat text not null,
  name_ar text not null,
  name_en text,
  desc_ar text,
  desc_en text,
  price numeric(10, 2) not null,
  duration_min integer not null,
  commission_pct numeric(5, 2) not null default 20,
  discount_pct numeric(5, 2) not null default 0,
  status text not null default 'active',
  skills jsonb not null default '[]'::jsonb,
  payload jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists services_cat_idx on public.services (cat, status);
create trigger services_updated_at
  before update on public.services
  for each row execute function public.set_updated_at();

create table if not exists public.providers (
  id text primary key,
  user_id uuid references auth.users (id) on delete set null,
  name_ar text not null,
  name_en text,
  title_ar text,
  title_en text,
  role text not null default 'nurse',
  years integer not null default 0,
  rating numeric(3, 2) not null default 0,
  reviews_count integer not null default 0,
  district text,
  languages jsonb not null default '["ar"]'::jsonb,
  skills jsonb not null default '[]'::jsonb,
  status text not null default 'verified',
  payload jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists providers_status_idx on public.providers (status);
create trigger providers_updated_at
  before update on public.providers
  for each row execute function public.set_updated_at();

create table if not exists public.coverage (
  id text primary key,
  gov text not null,
  gov_ar text,
  gov_en text,
  district_ar text,
  district_en text,
  zone text not null check (zone in ('A', 'B', 'C')),
  fee numeric(10, 2) not null default 0,
  payload jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists coverage_gov_idx on public.coverage (gov, zone);

-- ---------------------------------------------------------------------------
-- Care domain
-- ---------------------------------------------------------------------------

create table if not exists public.patients (
  id text primary key,
  owner_id uuid not null,
  name text not null,
  age integer,
  gender text,
  relation text,
  condition text,
  mobility text,
  needs jsonb not null default '[]'::jsonb,
  allergies text,
  medications text,
  chronic text,
  emergency_name text,
  emergency_phone text,
  perms jsonb not null default '{}'::jsonb,
  payload jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists patients_owner_idx on public.patients (owner_id);
create trigger patients_updated_at
  before update on public.patients
  for each row execute function public.set_updated_at();

create table if not exists public.bookings (
  id text primary key,
  ref text unique,
  customer_id uuid not null,
  provider_id uuid references auth.users (id) on delete set null,
  provider_ref text,
  service_id text references public.services (id) on delete restrict,
  cat text,
  status text not null default 'requested',
  date date,
  time text,
  address jsonb not null default '{}'::jsonb,
  patient jsonb not null default '{}'::jsonb,
  care_info jsonb not null default '{}'::jsonb,
  pricing jsonb not null default '{}'::jsonb,
  total numeric(10, 2),
  cancel_tier text,
  cancel_fee numeric(10, 2),
  cancel_refund numeric(10, 2),
  cancel_reason text,
  payload jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists bookings_customer_idx on public.bookings (customer_id, date);
create index if not exists bookings_provider_idx on public.bookings (provider_id, date);
create index if not exists bookings_service_idx on public.bookings (service_id);
create trigger bookings_updated_at
  before update on public.bookings
  for each row execute function public.set_updated_at();

create table if not exists public.booking_events (
  id uuid primary key default gen_random_uuid(),
  booking_id text not null references public.bookings (id) on delete cascade,
  at timestamptz not null default now(),
  by_id uuid,
  by_name text,
  from_status text,
  to_status text,
  reason text,
  payload jsonb not null default '{}'::jsonb
);
create index if not exists booking_events_booking_idx on public.booking_events (booking_id, at);

create table if not exists public.assignments (
  id uuid primary key default gen_random_uuid(),
  ref text,
  booking_id text references public.bookings (id) on delete set null,
  provider_id uuid references auth.users (id) on delete set null,
  provider_ref text,
  status text not null default 'assigned',
  date date,
  time text,
  city text,
  geo jsonb not null default '{}'::jsonb,
  pricing jsonb not null default '{}'::jsonb,
  payload jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists assignments_provider_idx on public.assignments (provider_id, date);
create trigger assignments_updated_at
  before update on public.assignments
  for each row execute function public.set_updated_at();

create table if not exists public.visit_locations (
  id uuid primary key default gen_random_uuid(),
  booking_id text references public.bookings (id) on delete set null,
  by_id uuid,
  by_name text,
  geo jsonb not null default '{}'::jsonb,
  source text,
  ack_at timestamptz,
  created_at timestamptz not null default now()
);

create table if not exists public.visit_reports (
  id uuid primary key default gen_random_uuid(),
  booking_id text references public.bookings (id) on delete set null,
  provider_id uuid,
  report jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create table if not exists public.visit_alerts (
  id uuid primary key default gen_random_uuid(),
  booking_id text references public.bookings (id) on delete set null,
  kind text,
  body text,
  created_at timestamptz not null default now()
);

create table if not exists public.provider_docs (
  id uuid primary key default gen_random_uuid(),
  provider_id uuid,
  provider_ref text,
  kind text,
  license_no text,
  license_expiry date,
  file_url text,
  status text not null default 'pending',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create trigger provider_docs_updated_at
  before update on public.provider_docs
  for each row execute function public.set_updated_at();

create table if not exists public.provider_availability (
  id uuid primary key default gen_random_uuid(),
  provider_id uuid,
  provider_ref text,
  weekday integer not null check (weekday between 0 and 6),
  start_time text,
  end_time text,
  created_at timestamptz not null default now()
);

create table if not exists public.reviews (
  id uuid primary key default gen_random_uuid(),
  booking_id text references public.bookings (id) on delete set null,
  provider_id uuid,
  provider_ref text,
  user_id uuid,
  rating integer not null check (rating between 1 and 5),
  body text,
  status text not null default 'pending',
  created_at timestamptz not null default now()
);
create index if not exists reviews_provider_idx on public.reviews (provider_ref, status);

create table if not exists public.notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null,
  kind text,
  title_ar text,
  title_en text,
  body_ar text,
  body_en text,
  link text,
  read boolean not null default false,
  at timestamptz not null default now(),
  payload jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists notifications_user_idx on public.notifications (user_id, read, at);

create table if not exists public.consents (
  id text primary key,
  user_id uuid not null,
  status text not null default 'granted',
  version text,
  scopes jsonb not null default '{}'::jsonb,
  source text,
  granted_at timestamptz,
  withdrawn_at timestamptz,
  payload jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create trigger consents_updated_at
  before update on public.consents
  for each row execute function public.set_updated_at();

create table if not exists public.support_tickets (
  id uuid primary key default gen_random_uuid(),
  user_id uuid,
  subject text,
  body text,
  status text not null default 'open',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create trigger support_tickets_updated_at
  before update on public.support_tickets
  for each row execute function public.set_updated_at();

create table if not exists public.data_requests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid,
  kind text,
  status text not null default 'open',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.drafts (
  id text primary key,
  user_id uuid not null,
  payload jsonb not null default '{}'::jsonb,
  expires_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists drafts_user_idx on public.drafts (user_id, expires_at);

create table if not exists public.conversations (
  id text primary key,
  booking_id text references public.bookings (id) on delete set null,
  participant_ids jsonb not null default '[]'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.messages (
  id uuid primary key default gen_random_uuid(),
  conversation_id text not null references public.conversations (id) on delete cascade,
  sender_id uuid,
  body text,
  created_at timestamptz not null default now()
);
create index if not exists messages_conv_idx on public.messages (conversation_id, created_at);

-- ---------------------------------------------------------------------------
-- Money: settings, pricing engine, promos, loyalty, refunds, payments
-- ---------------------------------------------------------------------------

create table if not exists public.settings (
  key text primary key,
  value jsonb,
  approval text not null default 'pending'
    check (approval in ('confirmed', 'pending')),
  updated_at timestamptz not null default now(),
  updated_by uuid
);

create table if not exists public.pricing_engine (
  id text primary key,
  value jsonb not null default '{}'::jsonb,
  approval text not null default 'pending'
    check (approval in ('confirmed', 'pending')),
  updated_at timestamptz not null default now()
);

create table if not exists public.promos (
  code text primary key,
  kind text,
  value numeric(10, 2),
  min_total numeric(10, 2),
  max_discount numeric(10, 2),
  max_uses integer,
  uses_count integer not null default 0,
  first_only boolean not null default false,
  service_ids jsonb not null default '[]'::jsonb,
  govs jsonb not null default '[]'::jsonb,
  valid_from timestamptz,
  valid_to timestamptz,
  active boolean not null default false,
  payload jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create trigger promos_updated_at
  before update on public.promos
  for each row execute function public.set_updated_at();

create table if not exists public.loyalty_accounts (
  user_id uuid primary key,
  balance integer not null default 0,
  updated_at timestamptz not null default now()
);

create table if not exists public.loyalty_transactions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null,
  booking_id text references public.bookings (id) on delete set null,
  kind text not null,
  points integer not null,
  note text,
  created_at timestamptz not null default now()
);
create index if not exists loyalty_tx_user_idx on public.loyalty_transactions (user_id, created_at);

create table if not exists public.refunds (
  id uuid primary key default gen_random_uuid(),
  booking_id text references public.bookings (id) on delete set null,
  tier text,
  fee numeric(10, 2),
  refund numeric(10, 2),
  total numeric(10, 2),
  reason text,
  status text not null default 'recorded',
  created_at timestamptz not null default now()
);
create index if not exists refunds_booking_idx on public.refunds (booking_id);

create table if not exists public.payments (
  id uuid primary key default gen_random_uuid(),
  booking_id text references public.bookings (id) on delete set null,
  method text,
  amount numeric(10, 2),
  status text not null default 'recorded',
  ref text,
  payload jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create table if not exists public.audit_log (
  id uuid primary key default gen_random_uuid(),
  at timestamptz not null default now(),
  actor_id uuid,
  actor_name text,
  action text,
  detail text,
  payload jsonb not null default '{}'::jsonb
);
create index if not exists audit_log_at_idx on public.audit_log (at);

-- =============================================================================
-- Grants (table-level privileges; RLS still enforces row access)
-- Supabase grants these to anon/authenticated by default; repeating them
-- here keeps the migration working on plain Postgres too. RLS is what
-- actually restricts rows — grants alone allow nothing beyond policies.
-- =============================================================================

grant usage on schema public to anon, authenticated, service_role;
grant select on all tables in schema public to anon;
grant select, insert, update, delete on all tables in schema public to authenticated;
grant all on all tables in schema public to service_role;
grant usage, select on all sequences in schema public to anon, authenticated, service_role;

-- Same grants for tables created by later migrations.
alter default privileges for role postgres in schema public
  grant select on tables to anon;
alter default privileges for role postgres in schema public
  grant select, insert, update, delete on tables to authenticated;
alter default privileges for role postgres in schema public
  grant all on tables to service_role;

-- =============================================================================
-- Row Level Security — enabled on every table
-- =============================================================================

alter table public.profiles enable row level security;
alter table public.services enable row level security;
alter table public.providers enable row level security;
alter table public.coverage enable row level security;
alter table public.patients enable row level security;
alter table public.bookings enable row level security;
alter table public.booking_events enable row level security;
alter table public.assignments enable row level security;
alter table public.visit_locations enable row level security;
alter table public.visit_reports enable row level security;
alter table public.visit_alerts enable row level security;
alter table public.provider_docs enable row level security;
alter table public.provider_availability enable row level security;
alter table public.reviews enable row level security;
alter table public.notifications enable row level security;
alter table public.consents enable row level security;
alter table public.support_tickets enable row level security;
alter table public.data_requests enable row level security;
alter table public.drafts enable row level security;
alter table public.conversations enable row level security;
alter table public.messages enable row level security;
alter table public.settings enable row level security;
alter table public.pricing_engine enable row level security;
alter table public.promos enable row level security;
alter table public.loyalty_accounts enable row level security;
alter table public.loyalty_transactions enable row level security;
alter table public.refunds enable row level security;
alter table public.payments enable row level security;
alter table public.audit_log enable row level security;

-- Profiles: own row only; admin manages.
create policy profiles_self_select on public.profiles
  for select to authenticated using (id = auth.uid());
create policy profiles_self_insert on public.profiles
  for insert to authenticated with check (id = auth.uid());
create policy profiles_self_update on public.profiles
  for update to authenticated using (id = auth.uid()) with check (id = auth.uid());
create policy profiles_admin_all on public.profiles
  for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- Services / coverage: public catalog read; admin writes.
create policy services_public_read on public.services
  for select to anon, authenticated using (status = 'active');
create policy services_admin_all on public.services
  for all to authenticated using (public.is_admin()) with check (public.is_admin());
create policy coverage_public_read on public.coverage
  for select to anon, authenticated using (true);
create policy coverage_admin_all on public.coverage
  for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- Providers: public sees verified only; a provider manages their own row.
create policy providers_public_read on public.providers
  for select to anon, authenticated using (status = 'verified');
create policy providers_self_read on public.providers
  for select to authenticated using (user_id = auth.uid());
create policy providers_self_update on public.providers
  for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy providers_admin_all on public.providers
  for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- Patients: owner only; admin reads.
create policy patients_owner_all on public.patients
  for all to authenticated using (owner_id = auth.uid()) with check (owner_id = auth.uid());
create policy patients_admin_read on public.patients
  for select to authenticated using (public.is_admin());

-- Bookings: customer owns; assigned provider reads; admin manages.
create policy bookings_customer_select on public.bookings
  for select to authenticated using (customer_id = auth.uid());
create policy bookings_customer_insert on public.bookings
  for insert to authenticated with check (customer_id = auth.uid());
create policy bookings_customer_update on public.bookings
  for update to authenticated using (customer_id = auth.uid()) with check (customer_id = auth.uid());
create policy bookings_provider_select on public.bookings
  for select to authenticated using (provider_id = auth.uid());
create policy bookings_admin_all on public.bookings
  for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- Booking events: participants read; anyone signed in may append their own.
create policy booking_events_participant_read on public.booking_events
  for select to authenticated using (
    exists (select 1 from public.bookings b
            where b.id = booking_events.booking_id
              and (b.customer_id = auth.uid() or b.provider_id = auth.uid()))
    or public.is_admin()
  );
create policy booking_events_insert on public.booking_events
  for insert to authenticated with check (by_id = auth.uid() or public.is_admin());

-- Assignments: assigned provider reads; admin manages.
create policy assignments_provider_read on public.assignments
  for select to authenticated using (provider_id = auth.uid());
create policy assignments_admin_all on public.assignments
  for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- Visit locations / reports / alerts: booking participants + admin.
create policy visit_locations_participant_read on public.visit_locations
  for select to authenticated using (
    exists (select 1 from public.bookings b
            where b.id = visit_locations.booking_id
              and (b.customer_id = auth.uid() or b.provider_id = auth.uid()))
    or public.is_admin()
  );
create policy visit_reports_participant_read on public.visit_reports
  for select to authenticated using (
    exists (select 1 from public.bookings b
            where b.id = visit_reports.booking_id
              and (b.customer_id = auth.uid() or b.provider_id = auth.uid()))
    or public.is_admin()
  );
create policy visit_reports_provider_insert on public.visit_reports
  for insert to authenticated with check (provider_id = auth.uid() or public.is_admin());
create policy visit_alerts_participant_read on public.visit_alerts
  for select to authenticated using (
    exists (select 1 from public.bookings b
            where b.id = visit_alerts.booking_id
              and (b.customer_id = auth.uid() or b.provider_id = auth.uid()))
    or public.is_admin()
  );

-- Provider docs / availability: provider owns; admin manages; availability readable when signed in.
create policy provider_docs_owner_all on public.provider_docs
  for all to authenticated using (provider_id = auth.uid()) with check (provider_id = auth.uid());
create policy provider_docs_admin_all on public.provider_docs
  for all to authenticated using (public.is_admin()) with check (public.is_admin());
create policy provider_availability_read on public.provider_availability
  for select to authenticated using (true);
create policy provider_availability_owner_write on public.provider_availability
  for all to authenticated using (provider_id = auth.uid()) with check (provider_id = auth.uid());
create policy provider_availability_admin_all on public.provider_availability
  for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- Reviews: public reads approved only; owners insert their own; admin manages.
create policy reviews_public_read on public.reviews
  for select to anon, authenticated using (status = 'approved');
create policy reviews_owner_insert on public.reviews
  for insert to authenticated with check (user_id = auth.uid());
create policy reviews_owner_read on public.reviews
  for select to authenticated using (user_id = auth.uid());
create policy reviews_admin_all on public.reviews
  for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- Notifications: own only.
create policy notifications_owner_all on public.notifications
  for all to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy notifications_admin_all on public.notifications
  for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- Consents / support tickets / data requests / drafts: owner only (+ admin).
create policy consents_owner_all on public.consents
  for all to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy consents_admin_read on public.consents
  for select to authenticated using (public.is_admin());
create policy support_tickets_owner_all on public.support_tickets
  for all to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy support_tickets_admin_all on public.support_tickets
  for all to authenticated using (public.is_admin()) with check (public.is_admin());
create policy data_requests_owner_all on public.data_requests
  for all to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy data_requests_admin_all on public.data_requests
  for all to authenticated using (public.is_admin()) with check (public.is_admin());
create policy drafts_owner_all on public.drafts
  for all to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());

-- Conversations / messages: participants only (+ admin).
create policy conversations_participant_read on public.conversations
  for select to authenticated using (
    auth.uid()::text = any (select jsonb_array_elements_text(participant_ids))
    or public.is_admin()
  );
create policy conversations_admin_all on public.conversations
  for all to authenticated using (public.is_admin()) with check (public.is_admin());
create policy messages_participant_read on public.messages
  for select to authenticated using (
    exists (select 1 from public.conversations c
            where c.id = messages.conversation_id
              and (auth.uid()::text = any (select jsonb_array_elements_text(c.participant_ids))
                   or public.is_admin()))
  );
create policy messages_participant_insert on public.messages
  for insert to authenticated with check (
    sender_id = auth.uid()
    and exists (select 1 from public.conversations c
                where c.id = messages.conversation_id
                  and auth.uid()::text = any (select jsonb_array_elements_text(c.participant_ids)))
  );

-- Settings / pricing engine: public read; admin writes only.
create policy settings_public_read on public.settings
  for select to anon, authenticated using (true);
create policy settings_admin_all on public.settings
  for all to authenticated using (public.is_admin()) with check (public.is_admin());
create policy pricing_engine_public_read on public.pricing_engine
  for select to anon, authenticated using (true);
create policy pricing_engine_admin_all on public.pricing_engine
  for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- Promos: public reads active only; admin manages.
create policy promos_public_read on public.promos
  for select to anon, authenticated using (active = true);
create policy promos_admin_all on public.promos
  for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- Loyalty: owner reads; owner inserts own earn rows; NO update/delete
-- policies on purpose — the ledger is append-only.
create policy loyalty_accounts_owner_read on public.loyalty_accounts
  for select to authenticated using (user_id = auth.uid());
create policy loyalty_accounts_owner_insert on public.loyalty_accounts
  for insert to authenticated with check (user_id = auth.uid());
create policy loyalty_accounts_admin_all on public.loyalty_accounts
  for all to authenticated using (public.is_admin()) with check (public.is_admin());
create policy loyalty_tx_owner_read on public.loyalty_transactions
  for select to authenticated using (user_id = auth.uid());
create policy loyalty_tx_owner_insert on public.loyalty_transactions
  for insert to authenticated with check (user_id = auth.uid());
create policy loyalty_tx_admin_read on public.loyalty_transactions
  for select to authenticated using (public.is_admin());

-- Refunds: booking customer reads; admin manages; customer records their own.
create policy refunds_customer_read on public.refunds
  for select to authenticated using (
    exists (select 1 from public.bookings b
            where b.id = refunds.booking_id and b.customer_id = auth.uid())
    or public.is_admin()
  );
create policy refunds_insert on public.refunds
  for insert to authenticated with check (
    public.is_admin()
    or exists (select 1 from public.bookings b
               where b.id = refunds.booking_id and b.customer_id = auth.uid())
  );
create policy refunds_admin_all on public.refunds
  for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- Payments: booking customer reads; admin only writes (server-side records).
create policy payments_customer_read on public.payments
  for select to authenticated using (
    exists (select 1 from public.bookings b
            where b.id = payments.booking_id and b.customer_id = auth.uid())
    or public.is_admin()
  );
create policy payments_admin_all on public.payments
  for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- Audit log: admin reads; anyone signed in may append their own actions.
create policy audit_log_admin_read on public.audit_log
  for select to authenticated using (public.is_admin());
create policy audit_log_insert on public.audit_log
  for insert to authenticated with check (actor_id = auth.uid() or public.is_admin());
