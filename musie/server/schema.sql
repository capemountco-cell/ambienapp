-- Musie (iOS click-wheel music player) storage in the "fillsign" Supabase project.
-- Everything lives in its own `musie` schema so it never touches existing tables. The schema is
-- not exposed through the REST API: only the musie-api Edge Function reads or writes it, through
-- its direct database connection (SUPABASE_DB_URL).
create schema if not exists musie;
revoke all on schema musie from public, anon, authenticated;

create table if not exists musie.devices (
  id uuid primary key default gen_random_uuid(),
  token_hash text not null unique,
  created_at timestamptz not null default now(),
  last_seen_at timestamptz not null default now()
);

create table if not exists musie.tracks (
  video_id text primary key,
  title text not null,
  channel text not null default '',
  thumbnail_url text,
  duration_seconds int,
  published_at timestamptz,
  updated_at timestamptz not null default now()
);

create table if not exists musie.scorecards (
  id uuid primary key default gen_random_uuid(),
  device_id uuid not null references musie.devices(id) on delete cascade,
  query text not null,
  video_id text not null references musie.tracks(video_id),
  score int not null check (score between 0 and 100),
  reasons text[] not null default '{}',
  mood_tags text[] not null default '{}',
  created_at timestamptz not null default now()
);
create index if not exists scorecards_device_idx on musie.scorecards(device_id, created_at desc);
create index if not exists scorecards_video_idx on musie.scorecards(video_id);

create table if not exists musie.playlists (
  id uuid primary key default gen_random_uuid(),
  device_id uuid not null references musie.devices(id) on delete cascade,
  name text not null,
  mood text not null default '',
  description text not null default '',
  is_generated boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists playlists_device_idx on musie.playlists(device_id, updated_at desc);

create table if not exists musie.playlist_items (
  playlist_id uuid not null references musie.playlists(id) on delete cascade,
  video_id text not null references musie.tracks(video_id),
  position int not null,
  scorecard_id uuid references musie.scorecards(id) on delete set null,
  added_at timestamptz not null default now(),
  primary key (playlist_id, video_id)
);

create table if not exists musie.history (
  id bigserial primary key,
  device_id uuid not null references musie.devices(id) on delete cascade,
  video_id text not null references musie.tracks(video_id),
  query text,
  scorecard_id uuid references musie.scorecards(id) on delete set null,
  played_at timestamptz not null default now()
);
create index if not exists history_device_idx on musie.history(device_id, played_at desc);

create table if not exists musie.likes (
  device_id uuid not null references musie.devices(id) on delete cascade,
  video_id text not null references musie.tracks(video_id),
  created_at timestamptz not null default now(),
  primary key (device_id, video_id)
);

-- Caches YouTube search responses for a day to stay inside the Data API quota.
create table if not exists musie.search_cache (
  cache_key text primary key,
  payload jsonb not null,
  created_at timestamptz not null default now()
);

alter table musie.devices enable row level security;
alter table musie.tracks enable row level security;
alter table musie.scorecards enable row level security;
alter table musie.playlists enable row level security;
alter table musie.playlist_items enable row level security;
alter table musie.history enable row level security;
alter table musie.likes enable row level security;
alter table musie.search_cache enable row level security;

-- Friends: anonymous devices link up with a six-character code; each shares what it's playing.
alter table musie.devices add column if not exists display_name text;
alter table musie.devices add column if not exists friend_code text unique;
alter table musie.devices add column if not exists now_playing jsonb;
alter table musie.devices add column if not exists now_playing_at timestamptz;
-- Profile photo friends see next to your song: a small square JPEG, base64, and when it last changed.
alter table musie.devices add column if not exists avatar text;
alter table musie.devices add column if not exists avatar_at timestamptz;

create table if not exists musie.friends (
  device_id uuid not null references musie.devices(id) on delete cascade,
  friend_id uuid not null references musie.devices(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (device_id, friend_id),
  check (device_id <> friend_id)
);
create index if not exists friends_friend_idx on musie.friends(friend_id);
alter table musie.friends enable row level security;

-- Mood playlists learn from what you play in each mood: songs you finish or like pull the next
-- list toward them, songs you skip push it away.
create table if not exists musie.mood_feedback (
  id bigserial primary key,
  device_id uuid not null references musie.devices(id) on delete cascade,
  mood text not null,
  title text not null,
  artist text not null,
  signal text not null check (signal in ('played', 'skipped', 'liked')),
  created_at timestamptz not null default now()
);
create index if not exists mood_feedback_device_mood_idx on musie.mood_feedback(device_id, mood, created_at desc);
alter table musie.mood_feedback enable row level security;
