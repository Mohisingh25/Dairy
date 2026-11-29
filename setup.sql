-- =====================================================================
--  Dear Diary: database setup for Supabase
--
--  How to use:
--    1. Supabase dashboard > SQL Editor > New query
--    2. Paste this whole file and press Run
--    3. Then run this one line (with your own password) to set the
--       admin password:
--
--         select diary.set_admin_password('choose-a-long-password');
--
--  This file contains no passwords, so it is safe to keep on GitHub.
--  It is safe to run more than once. It never deletes diaries.
-- =====================================================================

create extension if not exists pgcrypto with schema extensions;

-- Everything lives in a private schema. The website can never read these
-- tables directly; it can only call the diary_* functions further down,
-- and every one of them checks the password first.
create schema if not exists diary;
revoke all on schema diary from public;

create table if not exists diary.settings (
  key   text primary key,
  value text not null
);

create table if not exists diary.diaries (
  id            uuid primary key default gen_random_uuid(),
  name          text not null,
  name_key      text not null unique,
  password_hash text not null,
  hint          text not null default '',
  created_at    timestamptz not null default now()
);

-- Each diary has a cover colour its owner can change.
alter table diary.diaries add column if not exists cover text not null default 'emerald';

create table if not exists diary.entries (
  id         uuid primary key default gen_random_uuid(),
  diary_id   uuid not null references diary.diaries(id) on delete cascade,
  entry_date date not null,
  title      text not null default '',
  mood       text not null default '',
  body       text not null default '',
  updated_at timestamptz not null default now(),
  unique (diary_id, entry_date)
);

create table if not exists diary.photos (
  id         uuid primary key default gen_random_uuid(),
  entry_id   uuid not null references diary.entries(id) on delete cascade,
  data       text not null,
  created_at timestamptz not null default now()
);
create index if not exists photos_entry_idx on diary.photos (entry_id);

create table if not exists diary.attempts (
  id  bigint generated always as identity primary key,
  who text not null,
  at  timestamptz not null default now()
);
create index if not exists attempts_who_idx on diary.attempts (who, at);

-- The visitor log shown to the admin: one row per visit to a diary.
--   mode   'link'  = opened the diary's link but did not sign in
--          'read'  = opened it with the password through the reading link
--          'write' = opened it through the owner's link
--   viewer = the name the reader typed, or their Google name
--   email  = filled only when the visitor signed in with Google (verified)
--   device = a random id kept in the visitor's browser, to tell visitors apart
--   agent  = browser and device type, e.g. "Chrome on Android"
create table if not exists diary.views (
  id       bigint generated always as identity primary key,
  diary_id uuid not null references diary.diaries(id) on delete cascade,
  viewer   text not null default '',
  mode     text not null default 'write',
  at       timestamptz not null default now()
);
alter table diary.views add column if not exists device text not null default '';
alter table diary.views add column if not exists agent  text not null default '';
alter table diary.views add column if not exists email  text not null default '';
create index if not exists views_diary_idx on diary.views (diary_id, at desc);

alter table diary.views    enable row level security;
alter table diary.settings enable row level security;
alter table diary.diaries  enable row level security;
alter table diary.entries  enable row level security;
alter table diary.photos   enable row level security;
alter table diary.attempts enable row level security;

-- ---------------------------------------------------------------------
--  Private helpers (not reachable from the website)
-- ---------------------------------------------------------------------

-- Checks a password against a stored hash and slows down guessing:
-- after 10 wrong tries in 15 minutes it answers 'locked'.
create or replace function diary.check_login(p_who text, p_password text, p_hash text)
returns text
language plpgsql security definer set search_path = ''
as $$
declare
  v_fails int;
begin
  select count(*) into v_fails
    from diary.attempts t
   where t.who = left(p_who, 80)
     and t.at > now() - interval '15 minutes';
  if v_fails >= 10 then
    return 'locked';
  end if;

  if p_hash is not null
     and coalesce(p_password, '') <> ''
     and extensions.crypt(p_password, p_hash) = p_hash then
    return 'ok';
  end if;

  insert into diary.attempts (who) values (left(p_who, 80));
  delete from diary.attempts t where t.at < now() - interval '1 day';
  return 'invalid';
end;
$$;

create or replace function diary.auth(p_name text, p_password text, out o_id uuid, out o_status text)
language plpgsql security definer set search_path = ''
as $$
declare
  v_key  text := lower(btrim(coalesce(p_name, '')));
  v_id   uuid;
  v_hash text;
begin
  select d.id, d.password_hash into v_id, v_hash
    from diary.diaries d
   where d.name_key = v_key;
  o_status := diary.check_login('diary:' || v_key, p_password, v_hash);
  if o_status = 'ok' then
    o_id := v_id;
  end if;
end;
$$;

create or replace function diary.admin_status(p_password text)
returns text
language plpgsql security definer set search_path = ''
as $$
declare
  v_hash text;
begin
  select s.value into v_hash from diary.settings s where s.key = 'admin_hash';
  if v_hash is null then
    return 'not_setup';
  end if;
  return diary.check_login('admin', p_password, v_hash);
end;
$$;

-- The signed-in visitor's details, when they used "Continue with Google".
-- Supabase checks the sign-in token before the request reaches the database,
-- so an email found here is verified.
create or replace function diary.claims()
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v text;
begin
  v := nullif(current_setting('request.jwt.claims', true), '');
  if v is null then
    return '{}'::jsonb;
  end if;
  return v::jsonb;
exception when others then
  return '{}'::jsonb;
end;
$$;

-- Writes one visit to the log. A visitor who opens the link and then signs
-- in within half an hour stays one visit: the same row is upgraded.
create or replace function diary.log_view(
  p_diary uuid, p_mode text, p_viewer text, p_device text, p_agent text)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  c        jsonb := diary.claims();
  v_email  text := '';
  v_gname  text := '';
  v_viewer text := left(btrim(regexp_replace(coalesce(p_viewer, ''), '\s+', ' ', 'g')), 60);
  v_device text := left(regexp_replace(coalesce(p_device, ''), '[^A-Za-z0-9]', '', 'g'), 32);
  v_agent  text := left(btrim(regexp_replace(coalesce(p_agent, ''), '\s+', ' ', 'g')), 60);
  v_mode   text := case when p_mode in ('link', 'read', 'write') then p_mode else 'link' end;
  v_id     bigint;
  v_old    text;
begin
  if c ->> 'role' = 'authenticated' then
    v_email := left(coalesce(c ->> 'email', ''), 120);
    v_gname := left(coalesce(c #>> '{user_metadata,full_name}', c #>> '{user_metadata,name}', ''), 60);
  end if;
  if v_viewer = '' then
    v_viewer := v_gname;
  end if;

  select w.id, w.mode into v_id, v_old
    from diary.views w
   where w.diary_id = p_diary
     and w.at > now() - interval '30 minutes'
     and ((v_device <> '' and w.device = v_device)
       or (v_device = '' and w.device = '' and w.viewer = v_viewer and w.mode = v_mode))
   order by w.at desc
   limit 1;

  if found then
    update diary.views w
       set mode   = case when (case v_mode when 'write' then 3 when 'read' then 2 else 1 end)
                            > (case v_old  when 'write' then 3 when 'read' then 2 else 1 end)
                         then v_mode else w.mode end,
           viewer = case when v_viewer <> '' then v_viewer else w.viewer end,
           email  = case when v_email  <> '' then v_email  else w.email  end,
           agent  = case when v_agent  <> '' then v_agent  else w.agent  end
     where w.id = v_id;
    return;
  end if;

  -- Opening a link needs no password, so cap how fast those rows can pile up.
  if v_mode = 'link' and (select count(*) from diary.views w
                           where w.diary_id = p_diary and w.mode = 'link'
                             and w.at > now() - interval '1 hour') >= 200 then
    return;
  end if;

  insert into diary.views (diary_id, viewer, mode, device, agent, email)
  values (p_diary, v_viewer, v_mode, v_device, v_agent, v_email);
  delete from diary.views w where w.diary_id = p_diary and w.at < now() - interval '1 year';
end;
$$;

-- Run from the SQL Editor to set or change the admin password:
--   select diary.set_admin_password('choose-a-long-password');
create or replace function diary.set_admin_password(p_password text)
returns text
language plpgsql security definer set search_path = ''
as $$
begin
  if length(coalesce(p_password, '')) < 8 then
    raise exception 'Use at least 8 characters for the admin password.';
  end if;
  insert into diary.settings (key, value)
  values ('admin_hash', extensions.crypt(p_password, extensions.gen_salt('bf', 10)))
  on conflict (key) do update set value = excluded.value;
  delete from diary.attempts t where t.who = 'admin';
  return 'Admin password saved.';
end;
$$;

-- ---------------------------------------------------------------------
--  Functions the website calls
-- ---------------------------------------------------------------------

-- The password hint is public on purpose: anyone with the link sees it.
create or replace function public.diary_hint(p_name text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_name  text;
  v_hint  text;
  v_cover text;
begin
  select d.name, d.hint, d.cover into v_name, v_hint, v_cover
    from diary.diaries d
   where d.name_key = lower(btrim(coalesce(p_name, '')));
  if not found then
    return jsonb_build_object('ok', false, 'error', 'not_found');
  end if;
  return jsonb_build_object('ok', true, 'name', v_name, 'hint', v_hint, 'cover', v_cover);
end;
$$;

-- Called when someone opens a diary's link. Returns the same as diary_hint
-- and notes the visit, even if the visitor never enters the password.
create or replace function public.diary_visit(p_name text, p_device text default '', p_agent text default '')
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_id    uuid;
  v_name  text;
  v_hint  text;
  v_cover text;
begin
  select d.id, d.name, d.hint, d.cover into v_id, v_name, v_hint, v_cover
    from diary.diaries d
   where d.name_key = lower(btrim(coalesce(p_name, '')));
  if not found then
    return jsonb_build_object('ok', false, 'error', 'not_found');
  end if;
  perform diary.log_view(v_id, 'link', '', p_device, p_agent);
  return jsonb_build_object('ok', true, 'name', v_name, 'hint', v_hint, 'cover', v_cover);
end;
$$;

-- Opens a diary: returns its name, hint, cover and the list of days that
-- have an entry (no photos, so it stays fast). It also notes the visit for
-- the admin. p_mode is 'write' for the owner's own link and 'read' for the
-- shared reading link; p_viewer is the name a reader typed in.
drop function if exists public.diary_open(text, text);
drop function if exists public.diary_open(text, text, text, text);
create or replace function public.diary_open(
  p_name text, p_password text, p_viewer text default '', p_mode text default 'write',
  p_device text default '', p_agent text default '')
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  a       record;
  v_name  text;
  v_hint  text;
  v_cover text;
  v_list  jsonb;
  v_mode  text := case when p_mode = 'read' then 'read' else 'write' end;
begin
  select * into a from diary.auth(p_name, p_password);
  if a.o_status <> 'ok' then
    return jsonb_build_object('ok', false, 'error', a.o_status);
  end if;

  select d.name, d.hint, d.cover into v_name, v_hint, v_cover from diary.diaries d where d.id = a.o_id;

  perform diary.log_view(a.o_id, v_mode, case when v_mode = 'write' then v_name else p_viewer end, p_device, p_agent);

  select coalesce(jsonb_agg(jsonb_build_object(
           'date',    e.entry_date,
           'title',   e.title,
           'mood',    e.mood,
           'snippet', left(e.body, 160),
           'photos',  (select count(*) from diary.photos p where p.entry_id = e.id)
         ) order by e.entry_date desc), '[]'::jsonb)
    into v_list
    from diary.entries e
   where e.diary_id = a.o_id;

  return jsonb_build_object('ok', true, 'name', v_name, 'hint', v_hint, 'cover', v_cover, 'entries', v_list);
end;
$$;

-- The owner picks the colour of the diary's cover.
create or replace function public.diary_set_cover(p_name text, p_password text, p_cover text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  a record;
begin
  select * into a from diary.auth(p_name, p_password);
  if a.o_status <> 'ok' then
    return jsonb_build_object('ok', false, 'error', a.o_status);
  end if;
  if p_cover is null or p_cover not in ('emerald', 'sapphire', 'ruby', 'plum', 'peacock', 'saffron') then
    return jsonb_build_object('ok', false, 'error', 'bad_cover');
  end if;
  update diary.diaries d set cover = p_cover where d.id = a.o_id;
  return jsonb_build_object('ok', true, 'cover', p_cover);
end;
$$;

create or replace function public.diary_get_entry(p_name text, p_password text, p_date date)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  a        record;
  e        diary.entries;
  v_photos jsonb;
begin
  select * into a from diary.auth(p_name, p_password);
  if a.o_status <> 'ok' then
    return jsonb_build_object('ok', false, 'error', a.o_status);
  end if;

  select * into e from diary.entries x where x.diary_id = a.o_id and x.entry_date = p_date;
  if not found then
    return jsonb_build_object('ok', true, 'entry', null);
  end if;

  select coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'data', p.data)
                            order by p.created_at, p.id), '[]'::jsonb)
    into v_photos
    from diary.photos p
   where p.entry_id = e.id;

  return jsonb_build_object('ok', true, 'entry', jsonb_build_object(
    'date', e.entry_date, 'title', e.title, 'mood', e.mood, 'body', e.body,
    'updated_at', e.updated_at, 'photos', v_photos));
end;
$$;

create or replace function public.diary_save_entry(
  p_name text, p_password text, p_date date, p_title text, p_mood text, p_body text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  a    record;
  v_ts timestamptz;
begin
  select * into a from diary.auth(p_name, p_password);
  if a.o_status <> 'ok' then
    return jsonb_build_object('ok', false, 'error', a.o_status);
  end if;
  if p_date is null then
    return jsonb_build_object('ok', false, 'error', 'bad_date');
  end if;
  if length(coalesce(p_body, '')) > 100000 then
    return jsonb_build_object('ok', false, 'error', 'too_long');
  end if;

  insert into diary.entries (diary_id, entry_date, title, mood, body)
  values (a.o_id, p_date, left(coalesce(p_title, ''), 200), left(coalesce(p_mood, ''), 16), coalesce(p_body, ''))
  on conflict (diary_id, entry_date) do update
     set title = excluded.title, mood = excluded.mood, body = excluded.body, updated_at = now()
  returning updated_at into v_ts;

  return jsonb_build_object('ok', true, 'updated_at', v_ts);
end;
$$;

create or replace function public.diary_delete_entry(p_name text, p_password text, p_date date)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  a record;
begin
  select * into a from diary.auth(p_name, p_password);
  if a.o_status <> 'ok' then
    return jsonb_build_object('ok', false, 'error', a.o_status);
  end if;
  delete from diary.entries x where x.diary_id = a.o_id and x.entry_date = p_date;
  return jsonb_build_object('ok', true);
end;
$$;

create or replace function public.diary_add_photo(p_name text, p_password text, p_date date, p_data text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  a       record;
  v_entry uuid;
  v_count int;
  v_id    uuid;
begin
  select * into a from diary.auth(p_name, p_password);
  if a.o_status <> 'ok' then
    return jsonb_build_object('ok', false, 'error', a.o_status);
  end if;
  if p_date is null then
    return jsonb_build_object('ok', false, 'error', 'bad_date');
  end if;
  if p_data is null or p_data !~ '^data:image/(jpeg|png|webp|gif);base64,' then
    return jsonb_build_object('ok', false, 'error', 'bad_image');
  end if;
  if length(p_data) > 1500000 then
    return jsonb_build_object('ok', false, 'error', 'too_big');
  end if;

  insert into diary.entries (diary_id, entry_date) values (a.o_id, p_date)
  on conflict (diary_id, entry_date) do nothing;
  select x.id into v_entry from diary.entries x where x.diary_id = a.o_id and x.entry_date = p_date;

  select count(*) into v_count from diary.photos p where p.entry_id = v_entry;
  if v_count >= 10 then
    return jsonb_build_object('ok', false, 'error', 'too_many');
  end if;

  insert into diary.photos (entry_id, data) values (v_entry, p_data) returning id into v_id;
  update diary.entries x set updated_at = now() where x.id = v_entry;
  return jsonb_build_object('ok', true, 'id', v_id);
end;
$$;

create or replace function public.diary_delete_photo(p_name text, p_password text, p_photo_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  a record;
begin
  select * into a from diary.auth(p_name, p_password);
  if a.o_status <> 'ok' then
    return jsonb_build_object('ok', false, 'error', a.o_status);
  end if;
  delete from diary.photos p
   using diary.entries x
   where p.id = p_photo_id and p.entry_id = x.id and x.diary_id = a.o_id;
  return jsonb_build_object('ok', true);
end;
$$;

create or replace function public.diary_search(p_name text, p_password text, p_query text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  a       record;
  v_q     text := lower(btrim(coalesce(p_query, '')));
  v_dates jsonb;
begin
  select * into a from diary.auth(p_name, p_password);
  if a.o_status <> 'ok' then
    return jsonb_build_object('ok', false, 'error', a.o_status);
  end if;
  if v_q = '' then
    return jsonb_build_object('ok', true, 'dates', '[]'::jsonb);
  end if;
  select coalesce(jsonb_agg(e.entry_date order by e.entry_date desc), '[]'::jsonb)
    into v_dates
    from diary.entries e
   where e.diary_id = a.o_id
     and (position(v_q in lower(e.body)) > 0 or position(v_q in lower(e.title)) > 0);
  return jsonb_build_object('ok', true, 'dates', v_dates);
end;
$$;

-- ----- Admin: only the admin password can add or change diaries -------

create or replace function public.diary_admin_list(p_admin_password text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_status text;
  v_list   jsonb;
begin
  v_status := diary.admin_status(p_admin_password);
  if v_status <> 'ok' then
    return jsonb_build_object('ok', false, 'error', v_status);
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
           'name',       d.name,
           'hint',       d.hint,
           'created_at', d.created_at,
           'entries',    (select count(*) from diary.entries e where e.diary_id = d.id),
           'last_entry', (select max(e.entry_date) from diary.entries e where e.diary_id = d.id),
           'cover',      d.cover,
           'views',      (select count(*) from diary.views w where w.diary_id = d.id),
           'people',     (select count(distinct coalesce(nullif(w.email, ''), nullif(w.device, ''), w.viewer))
                            from diary.views w where w.diary_id = d.id),
           'last_view',  (select max(w.at) from diary.views w where w.diary_id = d.id)
         ) order by d.created_at), '[]'::jsonb)
    into v_list
    from diary.diaries d;
  return jsonb_build_object('ok', true, 'diaries', v_list);
end;
$$;

-- The admin's visitor log (latest 1000 visits). Leave p_name empty for
-- every diary, or give a name for one diary.
create or replace function public.diary_admin_views(p_admin_password text, p_name text default '')
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_status text;
  v_key    text := lower(btrim(coalesce(p_name, '')));
  v_list   jsonb;
begin
  v_status := diary.admin_status(p_admin_password);
  if v_status <> 'ok' then
    return jsonb_build_object('ok', false, 'error', v_status);
  end if;
  if v_key <> '' and not exists (select 1 from diary.diaries d where d.name_key = v_key) then
    return jsonb_build_object('ok', false, 'error', 'not_found');
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
           'diary', t.name, 'at', t.at, 'mode', t.mode, 'viewer', t.viewer,
           'email', t.email, 'device', left(t.device, 6), 'agent', t.agent
         ) order by t.at desc), '[]'::jsonb)
    into v_list
    from (select d.name, w.at, w.mode, w.viewer, w.email, w.device, w.agent
            from diary.views w
            join diary.diaries d on d.id = w.diary_id
           where v_key = '' or d.name_key = v_key
           order by w.at desc
           limit 1000) t;
  return jsonb_build_object('ok', true, 'views', v_list);
end;
$$;

create or replace function public.diary_admin_create(
  p_admin_password text, p_name text, p_password text, p_hint text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_status text;
  v_name   text := btrim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g'));
begin
  v_status := diary.admin_status(p_admin_password);
  if v_status <> 'ok' then
    return jsonb_build_object('ok', false, 'error', v_status);
  end if;
  if length(v_name) < 2 or length(v_name) > 40 then
    return jsonb_build_object('ok', false, 'error', 'bad_name');
  end if;
  if length(coalesce(p_password, '')) < 4 then
    return jsonb_build_object('ok', false, 'error', 'short_password');
  end if;
  if exists (select 1 from diary.diaries d where d.name_key = lower(v_name)) then
    return jsonb_build_object('ok', false, 'error', 'exists');
  end if;

  insert into diary.diaries (name, name_key, password_hash, hint)
  values (v_name, lower(v_name),
          extensions.crypt(p_password, extensions.gen_salt('bf', 10)),
          left(btrim(coalesce(p_hint, '')), 200));
  return jsonb_build_object('ok', true, 'name', v_name);
end;
$$;

-- Pass an empty p_new_password to keep the current password.
create or replace function public.diary_admin_update(
  p_admin_password text, p_name text, p_new_password text, p_new_hint text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_status text;
  v_key    text := lower(btrim(coalesce(p_name, '')));
begin
  v_status := diary.admin_status(p_admin_password);
  if v_status <> 'ok' then
    return jsonb_build_object('ok', false, 'error', v_status);
  end if;
  if coalesce(p_new_password, '') <> '' and length(p_new_password) < 4 then
    return jsonb_build_object('ok', false, 'error', 'short_password');
  end if;

  update diary.diaries d
     set password_hash = case when coalesce(p_new_password, '') <> ''
                              then extensions.crypt(p_new_password, extensions.gen_salt('bf', 10))
                              else d.password_hash end,
         hint = case when p_new_hint is null then d.hint else left(btrim(p_new_hint), 200) end
   where d.name_key = v_key;
  if not found then
    return jsonb_build_object('ok', false, 'error', 'not_found');
  end if;
  delete from diary.attempts t where t.who = 'diary:' || v_key;
  return jsonb_build_object('ok', true);
end;
$$;

create or replace function public.diary_admin_delete(p_admin_password text, p_name text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_status text;
begin
  v_status := diary.admin_status(p_admin_password);
  if v_status <> 'ok' then
    return jsonb_build_object('ok', false, 'error', v_status);
  end if;
  delete from diary.diaries d where d.name_key = lower(btrim(coalesce(p_name, '')));
  if not found then
    return jsonb_build_object('ok', false, 'error', 'not_found');
  end if;
  return jsonb_build_object('ok', true);
end;
$$;

-- ---------------------------------------------------------------------
--  Permissions: the website may call the diary_* functions and nothing else
-- ---------------------------------------------------------------------
revoke all on all tables    in schema diary from public, anon, authenticated;
revoke all on all functions in schema diary from public, anon, authenticated;

grant execute on function public.diary_hint(text)                                  to anon, authenticated;
grant execute on function public.diary_open(text, text, text, text, text, text)    to anon, authenticated;
grant execute on function public.diary_visit(text, text, text)                     to anon, authenticated;
grant execute on function public.diary_set_cover(text, text, text)                 to anon, authenticated;
grant execute on function public.diary_admin_views(text, text)                     to anon, authenticated;
grant execute on function public.diary_get_entry(text, text, date)                 to anon, authenticated;
grant execute on function public.diary_save_entry(text, text, date, text, text, text) to anon, authenticated;
grant execute on function public.diary_delete_entry(text, text, date)              to anon, authenticated;
grant execute on function public.diary_add_photo(text, text, date, text)           to anon, authenticated;
grant execute on function public.diary_delete_photo(text, text, uuid)              to anon, authenticated;
grant execute on function public.diary_search(text, text, text)                    to anon, authenticated;
grant execute on function public.diary_admin_list(text)                            to anon, authenticated;
grant execute on function public.diary_admin_create(text, text, text, text)        to anon, authenticated;
grant execute on function public.diary_admin_update(text, text, text, text)        to anon, authenticated;
grant execute on function public.diary_admin_delete(text, text)                    to anon, authenticated;

notify pgrst, 'reload schema';
