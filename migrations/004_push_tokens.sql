-- =============================================================================
-- Dar Afia — migration 004 (Phase 5 free parts, 2026-12-07)
-- Device push tokens for FCM: one row per device (+ the cloud user who
-- owns it). The app saves the token locally first (localStorage) and
-- syncs it here when the cloud account is linked (src/push.js +
-- src/sync.js). Sending a push still needs a sender (Firebase console
-- or a later server-side step) — this table only stores where a push
-- may be delivered. Apply AFTER 001–003. Safe to re-run.
-- No data is invented here: rows only ever come from a real device
-- that enabled push. A token row is deleted/disabled when the user
-- turns push off on that device.
-- =============================================================================

create table if not exists public.push_tokens (
  id text primary key,
  user_id uuid not null references auth.users (id) on delete cascade,
  token text not null unique,
  platform text not null default 'web',
  enabled boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists push_tokens_user_idx on public.push_tokens (user_id);
create index if not exists push_tokens_enabled_idx on public.push_tokens (enabled);

alter table public.push_tokens enable row level security;

-- A user manages only their own device tokens; anonymous reads none.
drop policy if exists push_tokens_owner_all on public.push_tokens;
create policy push_tokens_owner_all on public.push_tokens
  for all to authenticated
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);
