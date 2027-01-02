-- WoW Forever Planner: Supabase schema + seed data
-- Run in Supabase → SQL Editor. Safe to re-run.

create table if not exists public.docs (
  coll       text        not null,
  id         text        not null,
  data       jsonb       not null default '{}'::jsonb,
  updated_at timestamptz not null default now(),
  primary key (coll, id)
);

-- Recursive merge so two people editing different fields of the same player never overwrite each other.
create or replace function public.jsonb_deep_merge(a jsonb, b jsonb)
returns jsonb language sql immutable as $$
  select case
    when jsonb_typeof(a) = 'object' and jsonb_typeof(b) = 'object' then
      (select coalesce(jsonb_object_agg(k,
         case when a ? k and b ? k then public.jsonb_deep_merge(a->k, b->k)
              when b ? k then b->k else a->k end), '{}'::jsonb)
       from (select jsonb_object_keys(a) k union select jsonb_object_keys(b)) keys)
    else b end
$$;

-- ===== Login =====
-- accounts and sessions are invisible to the page (RLS on, no grants); only the functions below use them.
-- Passwords are stored as bcrypt hashes. Initial passwords are NOT in this file (the repo is public): Kirill's admin
-- account is created by a one-off script, the others start with the shared password "Forever" and must change it.
create extension if not exists pgcrypto with schema extensions;
create table if not exists public.accounts (
  player_id   text        primary key,
  pass_hash   text        not null,
  must_change boolean     not null default true,
  is_admin    boolean     not null default false,
  updated_at  timestamptz not null default now()
);
create table if not exists public.sessions (
  token      uuid        primary key default gen_random_uuid(),
  player_id  text        not null references public.accounts (player_id) on delete cascade,
  created_at timestamptz not null default now()
);
alter table public.accounts enable row level security;
alter table public.sessions enable row level security;
revoke all on public.accounts, public.sessions from anon, authenticated;

-- Who is calling: the session's player (null if the token is unknown or older than 90 days).
create or replace function public.auth_session(p_token text, out pid text, out admin boolean, out must_change boolean)
language plpgsql stable security definer set search_path = public as $$
begin
  if p_token is null or p_token !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then return; end if;
  select a.player_id, a.is_admin, a.must_change into pid, admin, must_change
  from sessions s join accounts a on a.player_id = s.player_id
  where s.token = p_token::uuid and s.created_at > now() - interval '90 days';
end $$;
revoke execute on function public.auth_session(text) from public, anon, authenticated;

create or replace function public.login(p_player text, p_pass text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare a public.accounts; t uuid;
begin
  select * into a from accounts where player_id = p_player;
  if not found or a.pass_hash <> crypt(coalesce(p_pass, ''), a.pass_hash) then
    perform pg_sleep(0.7);  -- slows down password guessing
    raise exception 'bad login';
  end if;
  delete from sessions where created_at < now() - interval '90 days';
  insert into sessions (player_id) values (a.player_id) returning token into t;
  return jsonb_build_object('token', t, 'player', a.player_id, 'admin', a.is_admin, 'must_change', a.must_change);
end $$;

create or replace function public.whoami(p_token text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare s record;
begin
  select * into s from auth_session(p_token);
  if s.pid is null then return null; end if;
  return jsonb_build_object('player', s.pid, 'admin', s.admin, 'must_change', s.must_change);
end $$;

create or replace function public.logout(p_token text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if p_token ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    delete from sessions where token = p_token::uuid;
  end if;
end $$;

create or replace function public.change_password(p_token text, p_old text, p_new text)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare s record; h text;
begin
  select * into s from auth_session(p_token);
  if s.pid is null then raise exception 'login required'; end if;
  select pass_hash into h from accounts where player_id = s.pid;
  if h <> crypt(coalesce(p_old, ''), h) then perform pg_sleep(0.7); raise exception 'bad old password'; end if;
  if char_length(coalesce(p_new, '')) < 4 or char_length(p_new) > 64 or p_new = 'Forever' then
    raise exception 'bad new password';
  end if;
  update accounts set pass_hash = crypt(p_new, gen_salt('bf')), must_change = false, updated_at = now() where player_id = s.pid;
  delete from sessions where player_id = s.pid and token <> p_token::uuid;  -- log out other devices
end $$;

-- Admin tools: list accounts (never the hashes), reset a password to "Forever", grant or take admin.
create or replace function public.admin_accounts(p_token text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare s record;
begin
  select * into s from auth_session(p_token);
  if not coalesce(s.admin, false) then raise exception 'admin only'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('player', player_id, 'admin', is_admin, 'must_change', must_change)), '[]'::jsonb) from accounts);
end $$;

create or replace function public.admin_reset(p_token text, p_player text)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare s record;
begin
  select * into s from auth_session(p_token);
  if not coalesce(s.admin, false) then raise exception 'admin only'; end if;
  if not exists (select 1 from docs where coll = 'players' and id = p_player) then raise exception 'unknown player'; end if;
  insert into accounts (player_id, pass_hash, must_change) values (p_player, crypt('Forever', gen_salt('bf')), true)
  on conflict (player_id) do update set pass_hash = excluded.pass_hash, must_change = true, updated_at = now();
  delete from sessions where player_id = p_player;
end $$;

create or replace function public.admin_set_admin(p_token text, p_player text, p_admin boolean)
returns void language plpgsql security definer set search_path = public as $$
declare s record;
begin
  select * into s from auth_session(p_token);
  if not coalesce(s.admin, false) then raise exception 'admin only'; end if;
  if p_player = s.pid and not p_admin then raise exception 'cannot remove own admin'; end if;
  update accounts set is_admin = p_admin, updated_at = now() where player_id = p_player;
end $$;

-- Starting accounts for the group (Kirill's comes from the one-off admin script). Existing accounts are left alone.
insert into public.accounts (player_id, pass_hash, must_change)
select id, extensions.crypt('Forever', extensions.gen_salt('bf')), true
from public.docs where coll = 'players' and id in ('p_denis', 'p_yan', 'p_olesya')
on conflict (player_id) do nothing;

-- ===== Writes =====
-- The only way the page can write: merge-only (no deletes, no full overwrite), validated, and limited to what the
-- logged-in player may change. Admins may change anything.
drop function if exists public.patch_doc(text, text, jsonb);  -- the old version without a login
create or replace function public.patch_doc(p_token text, p_coll text, p_id text, p_patch jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare s record; owner text; od jsonb;
begin
  select * into s from auth_session(p_token);
  if s.pid is null then raise exception 'login required'; end if;
  if s.must_change then raise exception 'change password first'; end if;
  perform set_config('wf.by', s.pid, true);  -- docs_history.by_player
  if p_coll not in ('players', 'votes', 'meta', 'tasks', 'goals', 'wants', 'deaths', 'bets', 'fame', 'rolls', 'pays', 'orders') then
    raise exception 'unknown collection %', p_coll;
  end if;
  -- Roll to Death duels are created and rolled only by deathroll_new / deathroll_roll; the page may only hide one.
  if p_coll = 'rolls' and exists (select 1 from jsonb_object_keys(p_patch) k where k <> 'deleted') then
    raise exception 'rolls are changed only by deathroll functions';
  end if;
  if p_coll = 'meta' and p_id <> 'settings' then raise exception 'unknown meta doc %', p_id; end if;
  -- Bets: once there is a result, picks and gold are frozen. Gold is whole silver, 0..100000000.
  if p_coll = 'bets' and (p_patch ? 'picks' or p_patch ? 'stakes') then
    if exists (select 1 from docs where coll = 'bets' and id = p_id and coalesce((data->>'result')::int, -1) >= 0) then
      raise exception 'bet closed';
    end if;
    if jsonb_typeof(p_patch->'stakes') = 'object' and exists (
      select 1 from jsonb_each(p_patch->'stakes') e
      where jsonb_typeof(e.value) <> 'number' or (e.value)::numeric < 0 or (e.value)::numeric > 100000000 or (e.value)::numeric <> trunc((e.value)::numeric)) then
      raise exception 'bad stake';
    end if;
  end if;
  -- Wallet settlements ("Рассчитались"): written once, never edited; amount in silver.
  if p_coll = 'pays' then
    if exists (select 1 from docs where coll = 'pays' and id = p_id) and not s.admin then raise exception 'not yours'; end if;
    if coalesce(p_patch->>'from', '') = '' or coalesce(p_patch->>'to', '') = '' or jsonb_typeof(p_patch->'s') <> 'number'
       or (p_patch->>'s')::numeric <= 0 or (p_patch->>'s')::numeric > 100000000 or (p_patch->>'s')::numeric <> trunc((p_patch->>'s')::numeric) then
      raise exception 'bad payment';
    end if;
    if not s.admin and s.pid not in (p_patch->>'from', p_patch->>'to') then raise exception 'not yours'; end if;
  end if;
  if jsonb_typeof(p_patch) <> 'object' or octet_length(p_patch::text) > 20000 then raise exception 'bad patch'; end if;
  -- 2026-11-18: craft orders ("Заявки на крафт"). The author creates, comments and cancels; a player one of whose characters
  -- (main or twink) knows the recipe takes it and marks it done. Profession and recipe never change after creation.
  if p_coll = 'orders' then
    if exists (select 1 from jsonb_object_keys(p_patch) k where k not in ('by', 'prof', 'rid', 'n', 'note', 'st', 'taker', 'at', 'doneAt', 'deleted'))
       or coalesce(p_patch->>'st', 'open') not in ('open', 'taken', 'done') or char_length(coalesce(p_patch->>'note', '')) > 200
       or char_length(coalesce(p_patch->>'n', '')) > 120 then
      raise exception 'bad order';
    end if;
    select data into od from docs where coll = 'orders' and id = p_id;
    if od is null and (coalesce(p_patch->>'rid', '') !~ '^[0-9]{1,12}$' or coalesce(p_patch->>'prof', '') = '' or char_length(p_patch->>'prof') > 40) then
      raise exception 'bad order';
    end if;
    if od is not null and (p_patch ? 'by' or p_patch ? 'prof' or p_patch ? 'rid') then raise exception 'bad order'; end if;
    if not s.admin then
      if od is null then
        if p_patch->>'by' is distinct from s.pid or coalesce(p_patch->>'st', 'open') <> 'open' or p_patch ? 'taker' then raise exception 'not yours'; end if;
      elsif od->>'by' is distinct from s.pid then
        if exists (select 1 from jsonb_object_keys(p_patch) k where k not in ('st', 'taker', 'doneAt')) then raise exception 'not yours'; end if;
        if coalesce(od->>'taker', '') not in ('', s.pid) or coalesce(p_patch->>'taker', s.pid) not in ('', s.pid) then raise exception 'not yours'; end if;
        if not exists (select 1 from docs p, docs g where p.coll = 'players' and p.id = s.pid and g.coll = 'grecipes'
                       and (g.id = p.data->>'char' or coalesce((p.data->'alts'->>g.id)::boolean, false))
                       and g.data->'r'->(od->>'prof') @> to_jsonb((od->>'rid')::bigint)) then
          raise exception 'cannot craft';
        end if;
      elsif coalesce(p_patch->>'taker', '') not in ('', s.pid) then
        raise exception 'not yours';
      end if;
    end if;
  end if;
  if p_coll = 'votes' then
    if not exists (select 1 from docs where coll = 'players' and id = p_id
                   and not coalesce((data->>'deleted')::boolean, false)) then
      raise exception 'only group players can vote';
    end if;
    if coalesce(p_patch->>'vote', '') not in ('pve', 'pvp', '') then raise exception 'bad vote'; end if;
  end if;
  -- 2026-11-23: player rows are read by every visitor's page, so only known keys with sane shapes (a bad main.cls broke render()).
  if p_coll = 'players' then
    if exists (select 1 from jsonb_object_keys(p_patch) k where k not in
               ('name', 'createdAt', 'picks', 'main', 'profs', 'avail', 'char', 'alts', 'fav', 'level', 'xp', 'dungeons', 'deleted', 'ahw'))
       or (p_patch ? 'name' and (jsonb_typeof(p_patch->'name') <> 'string' or char_length(p_patch->>'name') not between 1 and 40))
       or (p_patch ? 'char' and jsonb_typeof(p_patch->'char') <> 'string')
       or exists (select 1 from unnest(array['picks', 'main', 'profs', 'avail', 'alts', 'fav', 'dungeons', 'ahw']) k
                  where p_patch ? k and jsonb_typeof(p_patch->k) <> 'object')
       or exists (select 1 from unnest(array['createdAt', 'level', 'xp']) k where p_patch ? k and jsonb_typeof(p_patch->k) <> 'number')
       or exists (select 1 from jsonb_each(coalesce(p_patch->'main', '{}')) e where e.key not in ('cls', 'race', 'role') or jsonb_typeof(e.value) <> 'string'
                  or (e.key = 'cls' and e.value #>> '{}' not in ('', 'Druid', 'Hunter', 'Mage', 'Paladin', 'Priest', 'Rogue', 'Shaman', 'Warlock', 'Warrior'))
                  or (e.key = 'race' and e.value #>> '{}' not in ('', 'Human', 'Dwarf', 'Night Elf', 'Gnome', 'Orc', 'Undead', 'Tauren', 'Troll', 'Skyborne-A', 'Skyborne-H'))
                  or (e.key = 'role' and e.value #>> '{}' not in ('', 'tank', 'healer', 'dps', 'pie')))
       or exists (select 1 from jsonb_each(coalesce(p_patch->'picks', '{}')) e
                  where e.key not in ('Druid', 'Hunter', 'Mage', 'Paladin', 'Priest', 'Rogue', 'Shaman', 'Warlock', 'Warrior')
                     or e.value::text not in ('-1', '0', '1', '2'))
       -- 2026-12-01: auction watchlist ahw = { itemId: { lo?, hi? } (alert thresholds in copper, null = none) | false (removed) }
       or (select count(*) from jsonb_object_keys(coalesce(p_patch->'ahw', '{}'))) > 100
       -- the whole row too (patches only merge, removed items stay as false): 100 watched, 300 keys at most
       or (jsonb_typeof(p_patch->'ahw') = 'object' and exists (select 1 from (select jsonb_deep_merge(coalesce((select data->'ahw' from docs where coll = 'players' and id = p_id), '{}'), p_patch->'ahw') m) x
           where (select count(*) from jsonb_each(x.m) e where e.value <> 'false'::jsonb) > 100 or (select count(*) from jsonb_object_keys(x.m)) > 300))
       or exists (select 1 from jsonb_each(coalesce(p_patch->'ahw', '{}')) e
                  where e.key !~ '^[0-9]{1,9}$' or (e.value <> 'false'::jsonb and jsonb_typeof(e.value) <> 'object')
                     or (jsonb_typeof(e.value) = 'object' and exists (select 1 from jsonb_each(e.value) x
                         where x.key not in ('lo', 'hi') or (jsonb_typeof(x.value) <> 'null' and (jsonb_typeof(x.value) <> 'number'
                               or (x.value)::numeric < 0 or (x.value)::numeric > 10000000000 or (x.value)::numeric <> trunc((x.value)::numeric)))))) then
      raise exception 'bad player';
    end if;
  end if;
  if not s.admin then
    if p_coll = 'meta' then raise exception 'admin only'; end if;
    -- 2026-11-23: a bet's question and options are fixed once created; the first result is anyone's call, changing or
    -- cancelling it is the author's or an admin's (picks and stakes are frozen meanwhile, see above).
    if p_coll = 'bets' then
      select data into od from docs where coll = 'bets' and id = p_id;
      if od is not null and (p_patch ? 'q' or p_patch ? 'opts' or p_patch ? 'cat' or p_patch ? 'by') then raise exception 'not yours'; end if;
      if (p_patch ? 'result' or p_patch ? 'resolvedAt') and od is not null and coalesce((od->>'result')::int, -1) >= 0
         and od->>'by' is distinct from s.pid then
        raise exception 'not yours';
      end if;
      if p_patch ? 'result' and (jsonb_typeof(p_patch->'result') <> 'number' or (p_patch->>'result')::numeric < -1
         or (p_patch->>'result')::numeric >= jsonb_array_length(coalesce(od->'opts', p_patch->'opts', '[]'))
         or (p_patch->>'result')::numeric <> trunc((p_patch->>'result')::numeric)) then
        raise exception 'bad result';
      end if;
    end if;
    -- 2026-11-23: a finished duel is a debt; only an admin hides it. A settlement is recorded by whoever received the gold.
    if p_coll = 'rolls' and exists (select 1 from docs where coll = 'rolls' and id = p_id and coalesce(data->>'loser', '') <> '') then
      raise exception 'admin only';
    end if;
    if p_coll = 'pays' and (p_patch->>'to' is distinct from s.pid or p_patch->>'by' is distinct from s.pid) then raise exception 'not yours'; end if;
    if p_coll = 'players' and p_patch ? 'deleted' then raise exception 'admin only'; end if;
    if p_coll in ('players', 'votes') and p_id <> s.pid then raise exception 'not yours'; end if;
    if p_coll = 'bets' and jsonb_typeof(p_patch->'picks') = 'object'
       and exists (select 1 from jsonb_object_keys(p_patch->'picks') k where k <> s.pid) then raise exception 'not yours'; end if;
    if p_coll = 'bets' and jsonb_typeof(p_patch->'stakes') = 'object'
       and exists (select 1 from jsonb_object_keys(p_patch->'stakes') k where k <> s.pid) then raise exception 'not yours'; end if;
    if p_coll = 'goals' and jsonb_typeof(p_patch->'done') = 'object'
       and exists (select 1 from jsonb_object_keys(p_patch->'done') k where k <> s.pid) then raise exception 'not yours'; end if;
    if p_coll in ('wants', 'deaths') then
      select data->>'by' into owner from docs where coll = p_coll and id = p_id;
      if coalesce(owner, p_patch->>'by') is distinct from s.pid or (p_patch ? 'by' and p_patch->>'by' <> s.pid) then
        raise exception 'not yours';
      end if;
    end if;
    if p_coll = 'bets' then
      select data->>'by' into owner from docs where coll = 'bets' and id = p_id;
      if p_patch ? 'deleted' and owner is distinct from s.pid then raise exception 'not yours'; end if;
      if p_patch ? 'by' and p_patch->>'by' <> s.pid then raise exception 'not yours'; end if;
    end if;
    if p_coll = 'fame' and p_patch ? 'deleted' then
      select coalesce(data->>'who', '') into owner from docs where coll = 'fame' and id = p_id;
      if coalesce(owner, '') not in ('', s.pid) then raise exception 'not yours'; end if;
    end if;
    if p_coll = 'rolls' and not exists (select 1 from docs where coll = 'rolls' and id = p_id and s.pid in (data->>'a', data->>'b')) then
      raise exception 'not yours';
    end if;
  end if;
  insert into docs (coll, id, data) values (p_coll, p_id, p_patch)
  on conflict (coll, id) do update
    set data = jsonb_deep_merge(docs.data, excluded.data), updated_at = now();
end $$;

-- No login: anyone with the page link can read, but writes only go through patch_doc above.
alter table public.docs enable row level security;
drop policy if exists "open access" on public.docs;
drop policy if exists "read" on public.docs;
create policy "read" on public.docs for select to anon, authenticated using (true);
revoke insert, update, delete on public.docs from anon, authenticated;
grant select on public.docs to anon, authenticated;
grant execute on function public.patch_doc(text, text, text, jsonb) to anon, authenticated;
grant execute on function public.login(text, text), public.whoami(text), public.logout(text),
  public.change_password(text, text, text), public.admin_accounts(text), public.admin_reset(text, text),
  public.admin_set_admin(text, text, boolean) to anon, authenticated;

-- Every change keeps the previous version here (not readable from the page), so vandalism can be undone.
create table if not exists public.docs_history (
  hid        bigserial   primary key,
  coll       text        not null,
  id         text        not null,
  data       jsonb,
  changed_at timestamptz not null default now()
);
alter table public.docs_history enable row level security;
revoke all on public.docs_history from anon, authenticated;
-- 2026-12-14: who made the change (patch_doc sets wf.by for its transaction; empty for server jobs and older rows).
alter table public.docs_history add column if not exists by_player text;
create or replace function public.docs_keep_history()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into docs_history (coll, id, data, by_player) values (old.coll, old.id, old.data, nullif(current_setting('wf.by', true), ''));
  return coalesce(new, old);
end $$;
drop trigger if exists docs_history on public.docs;
create trigger docs_history before update or delete on public.docs
  for each row when (old.coll not in ('guild', 'glevels', 'gchars', 'grecipes', 'gcat', 'gzones', 'news', 'wchars', 'gtalents', 'wlogs', 'wranks'))  -- synced rows (Blizzard, Wowhead): nothing to undo there
  execute function public.docs_keep_history();

-- Live sync
alter table public.docs replica identity full;
do $$ begin
  alter publication supabase_realtime add table public.docs;
exception when duplicate_object then null; end $$;

-- Starting data of the group (2026-10-22)
insert into public.docs (coll, id, data) values
  ('meta', 'settings', $j${"size": 5}$j$::jsonb),
  ('players', 'p_denis', $j${"createdAt": 1, "main": {"cls": "", "race": "", "role": ""}, "name": "Denis", "picks": {"Druid": 2, "Hunter": -1, "Mage": -1, "Paladin": 1, "Priest": 2, "Rogue": -1, "Shaman": 2, "Warlock": -1, "Warrior": 1}, "profs": {}}$j$::jsonb),
  ('players', 'p_kirill', $j${"avail": {"2026-11-04": "no", "2026-11-05": "full", "2026-11-06": "full", "2026-11-07": "full", "2026-11-08": "", "2026-11-09": "full", "2026-11-10": "e", "2026-11-11": "e", "2026-11-12": "e", "2026-11-13": "e"}, "createdAt": 2, "main": {"cls": "Mage", "race": "Orc", "role": "dps"}, "name": "Kirill", "picks": {"Druid": 1, "Mage": 0, "Paladin": -1, "Priest": 2, "Rogue": -1, "Shaman": 1, "Warrior": -1}, "profs": {"Blacksmithing": true, "Cooking": true, "Enchanting": false, "First Aid": true, "Fishing": true, "Leatherworking": false, "Mining": false, "Tailoring": true}}$j$::jsonb),
  ('players', 'p_olesya', $j${"avail": {"2026-11-05": ""}, "createdAt": 3, "main": {"cls": "", "race": "", "role": ""}, "name": "Olesya", "picks": {"Druid": 2, "Hunter": 2, "Rogue": 2}, "profs": {"Leatherworking": true, "Skinning": true}}$j$::jsonb),
  ('players', 'p_yan', $j${"createdAt": 4, "main": {"cls": "", "race": "", "role": ""}, "name": "Yan", "picks": {"Priest": 2, "Shaman": 2, "Warlock": 2, "Warrior": 1}, "profs": {"Blacksmithing": true, "Mining": true}}$j$::jsonb),
  ('votes', 'p_kirill', $j${"at": 1792658307605, "vote": "pvp"}$j$::jsonb)
on conflict (coll, id) do nothing;

-- Migration 2026-10-23: votes moved from votes/{browserId} {vote, name, at} to votes/{playerId} {vote, at}.
insert into public.docs (coll, id, data)
select 'votes', p.id, jsonb_build_object('vote', v.data->'vote', 'at', v.data->'at')
from public.docs v
join public.docs p on p.coll = 'players' and lower(p.data->>'name') = lower(v.data->>'name')
where v.coll = 'votes' and v.id not like 'p\_%'
on conflict (coll, id) do nothing;
delete from public.docs where coll = 'votes' and id not in (select id from public.docs where coll = 'players');

-- 2026-10-23: "Скоро" tab. New collections (soft delete via data.deleted = true, like players):
--   tasks/{id} {text, due, done, at}   goals/{id} {title, done: {playerId: true}, at}
--   wants/{id} {by: playerId, item, src, at}   deaths/{id} {by: playerId, lvl, killer, words, at}
-- New optional player fields: level (1-60), xp (0-100, % to next level), dungeons {dungeonId: true}.
-- Starter checklist and goals. A re-run refreshes their wording and order but keeps who ticked what.
insert into public.docs (coll, id, data) values
  ('tasks', 't_server',  $j${"text": "Выбрать сервер и фракцию", "due": "до 27 окт", "done": false, "at": 1}$j$::jsonb),
  ('tasks', 't_names',   $j${"text": "Зарезервировать имена (все 4)", "due": "27 окт", "done": false, "at": 2}$j$::jsonb),
  ('tasks', 't_addons',  $j${"text": "Поставить аддоны: Questie, Details", "due": "до 4 ноя", "done": false, "at": 3}$j$::jsonb),
  ('tasks', 't_chars',   $j${"text": "Создать персонажей", "due": "27 окт", "done": false, "at": 4}$j$::jsonb),
  ('tasks', 't_launch',  $j${"text": "Старт в 00:00, все онлайн", "due": "5 ноя", "done": false, "at": 5}$j$::jsonb),
  ('goals', 'g_mount',   $j${"title": "Маунт на 40 у всех (100 золота каждому)", "done": {}, "at": 1}$j$::jsonb),
  ('goals', 'g_artisan', $j${"title": "Артизан в основных профессиях (300)", "done": {}, "at": 2}$j$::jsonb)
on conflict (coll, id) do update
  set data = public.docs.data
    || jsonb_strip_nulls(jsonb_build_object('text', excluded.data->'text', 'due', excluded.data->'due',
                                            'title', excluded.data->'title', 'at', excluded.data->'at'));

-- 2026-10-23: Таверна (Roll to Death), Ставки, Зал славы.
--   bets/{id}  {q, opts: [text], picks: {playerId: optionIndex | -1}, result: optionIndex | -1, resolvedAt, at}
--   bets also get stakes: {playerId: silver}. pays/{id} {from, to, s (silver), by, at}: "Рассчитались" settlements.
--   2026-11-18: orders/{id} {by, prof, rid (recipe id), n (recipe name), note, st: open | taken | done, taker, doneAt, at, deleted}:
--   craft orders on the "Профессии" page (rules in patch_doc). players/{id}.fav {"Profession:recipe id": true | false} = favourites.
--   fame/{id}  {who: playerId | "" (whole group), title, icon, at, auto}. Auto ids are deterministic (e.g. lvl20_p_kirill).
--   rolls/{id} {a, b, start, stakeS, rolls: [{by, max, r, at}], winner, loser, endedAt, at}. Written only by the functions
--   below, so the dice are rolled on the server and turns are enforced. stakeS is in silver (1 gold = 100 silver);
--   duels created before 2026-10-23 evening have "stake" in gold instead, and the page reads both.
drop function if exists public.deathroll_new(text, text, text, int, int);  -- older versions without a login
create or replace function public.deathroll_new(p_token text, p_id text, p_a text, p_b text, p_start int, p_stake_s int)
returns jsonb language plpgsql security definer set search_path = public as $$
declare g jsonb; s record;
begin
  select * into s from auth_session(p_token);
  if s.pid is null then raise exception 'login required'; end if;
  if s.must_change then raise exception 'change password first'; end if;
  if not s.admin and s.pid not in (p_a, p_b) then raise exception 'not yours'; end if;
  if p_id !~ '^[a-z0-9]{6,32}$' then raise exception 'bad id'; end if;
  if p_a = p_b then raise exception 'need two different players'; end if;
  if (select count(*) from docs where coll = 'players' and id in (p_a, p_b)
      and not coalesce((data->>'deleted')::boolean, false)) <> 2 then
    raise exception 'unknown player';
  end if;
  if p_start < 2 or p_start > 1000000 or p_stake_s < 0 or p_stake_s > 100000000 then raise exception 'bad numbers'; end if;
  g := jsonb_build_object('a', p_a, 'b', p_b, 'start', p_start, 'stakeS', p_stake_s, 'rolls', '[]'::jsonb,
                          'at', floor(extract(epoch from clock_timestamp()) * 1000));
  insert into docs (coll, id, data) values ('rolls', p_id, g);
  return g;
end $$;

drop function if exists public.deathroll_roll(text, text);  -- older version took the player id instead of a login
create or replace function public.deathroll_roll(p_token text, p_id text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare g jsonb; rs jsonb; n int; mx int; r int; turn text; now_ms numeric; s record; p_by text;
begin
  select * into s from auth_session(p_token);
  if s.pid is null then raise exception 'login required'; end if;
  if s.must_change then raise exception 'change password first'; end if;
  p_by := s.pid;  -- you always roll as yourself
  select data into g from docs where coll = 'rolls' and id = p_id for update;
  if g is null or coalesce((g->>'deleted')::boolean, false) then raise exception 'no such duel'; end if;
  if coalesce(g->>'loser', '') <> '' then raise exception 'game over'; end if;
  rs := coalesce(g->'rolls', '[]'::jsonb);
  n := jsonb_array_length(rs);
  turn := case when n % 2 = 0 then g->>'a' else g->>'b' end;
  if p_by is distinct from turn then raise exception 'not your turn'; end if;
  mx := case when n = 0 then (g->>'start')::int else (rs->(n - 1)->>'r')::int end;
  r := floor(random() * mx)::int + 1;
  now_ms := floor(extract(epoch from clock_timestamp()) * 1000);
  g := g || jsonb_build_object('rolls', rs || jsonb_build_array(jsonb_build_object('by', p_by, 'max', mx, 'r', r, 'at', now_ms)));
  if r = 1 then
    g := g || jsonb_build_object('loser', p_by, 'winner', case when p_by = g->>'a' then g->>'b' else g->>'a' end, 'endedAt', now_ms);
  end if;
  update docs set data = g, updated_at = now() where coll = 'rolls' and id = p_id;
  return g;
end $$;

grant execute on function public.deathroll_new(text, text, text, text, int, int) to anon, authenticated;
grant execute on function public.deathroll_roll(text, text) to anon, authenticated;

-- 2026-10-23: the "story so far" Hall of Fame entries. Existing rows are left alone.
insert into public.docs (coll, id, data) values
  ('fame', 'f_site',   $j${"who": "", "title": "Планировщик переехал на свой сайт", "icon": "inv_misc_book_09", "at": 1792701000000, "auto": true}$j$::jsonb),
  ('fame', 'f_bots',   $j${"who": "", "title": "Пережили набег ботов: Pipiska, Donald Trump и компания", "icon": "spell_shadow_deathcoil", "at": 1792702800000, "auto": true}$j$::jsonb),
  ('fame', 'f_dropdb', $j${"who": "", "title": "Отбили атаку «DROP DATABASE»", "icon": "spell_holy_divineprotection", "at": 1792703460000, "auto": true}$j$::jsonb),
  ('fame', 'f_pvp',    $j${"who": "", "title": "Группа выбрала PvP (3:0)", "icon": "inv_bannerpvp_02", "at": 1792746000000, "auto": true}$j$::jsonb),
  ('fame', 'f_pie',    $j${"who": "p_denis", "title": "Получил уникальную роль Pirozochek", "icon": "inv_misc_food_11", "at": 1792749600000, "auto": true}$j$::jsonb),
  ('fame', 'f_tavern', $j${"who": "", "title": "Открылась Таверна: первые дуэли Roll to Death", "icon": "inv_misc_dice_02", "at": 1792760400000, "auto": true}$j$::jsonb)
on conflict (coll, id) do nothing;

-- Starter bets (26, grouped by cat). A re-run refreshes wording, options, category and order but keeps picks and results.
insert into public.docs (coll, id, data) values
  ('bets', 'b_l10', $j${"q":"Кто первым возьмёт 10 уровень?","opts":["Denis","Kirill","Olesya","Yan"],"cat":"Уровни","picks":{},"result":-1,"at":1792778400000}$j$::jsonb),
  ('bets', 'b_l20', $j${"q":"Кто первым возьмёт 20 уровень?","opts":["Denis","Kirill","Olesya","Yan"],"cat":"Уровни","picks":{},"result":-1,"at":1792778401000}$j$::jsonb),
  ('bets', 'b_l30', $j${"q":"Кто первым возьмёт 30 уровень?","opts":["Denis","Kirill","Olesya","Yan"],"cat":"Уровни","picks":{},"result":-1,"at":1792778402000}$j$::jsonb),
  ('bets', 'b_l40', $j${"q":"Кто первым возьмёт 40 уровень?","opts":["Denis","Kirill","Olesya","Yan"],"cat":"Уровни","picks":{},"result":-1,"at":1792778403000}$j$::jsonb),
  ('bets', 'b_l50', $j${"q":"Кто первым возьмёт 50 уровень?","opts":["Denis","Kirill","Olesya","Yan"],"cat":"Уровни","picks":{},"result":-1,"at":1792778404000}$j$::jsonb),
  ('bets', 'b_60', $j${"q":"Кто первым дойдёт до 60?","opts":["Denis","Kirill","Olesya","Yan"],"cat":"Уровни","picks":{},"result":-1,"at":1792778405000}$j$::jsonb),
  ('bets', 'b_last60', $j${"q":"Кто дойдёт до 60 последним?","opts":["Denis","Kirill","Olesya","Yan"],"cat":"Уровни","picks":{},"result":-1,"at":1792778406000}$j$::jsonb),
  ('bets', 'b_fish', $j${"q":"Кто первым прокачает рыбалку до 300?","opts":["Denis","Kirill","Olesya","Yan"],"cat":"Профессии","picks":{},"result":-1,"at":1792778407000}$j$::jsonb),
  ('bets', 'b_aid', $j${"q":"Кто первым прокачает первую помощь до 300?","opts":["Denis","Kirill","Olesya","Yan"],"cat":"Профессии","picks":{},"result":-1,"at":1792778408000}$j$::jsonb),
  ('bets', 'b_cook', $j${"q":"Кто первым прокачает кулинарию до 300?","opts":["Denis","Kirill","Olesya","Yan"],"cat":"Профессии","picks":{},"result":-1,"at":1792778409000}$j$::jsonb),
  ('bets', 'b_artisan', $j${"q":"Кто первым станет артизаном (300) в основной профессии?","opts":["Denis","Kirill","Olesya","Yan"],"cat":"Профессии","picks":{},"result":-1,"at":1792778410000}$j$::jsonb),
  ('bets', 'b_craftsell', $j${"q":"Кто первым продаст скрафченную вещь на аукционе?","opts":["Denis","Kirill","Olesya","Yan"],"cat":"Профессии","picks":{},"result":-1,"at":1792778411000}$j$::jsonb),
  ('bets', 'b_epic1', $j${"q":"Кто первым получит эпик?","opts":["Denis","Kirill","Olesya","Yan"],"cat":"Подземелья и рейды","picks":{},"result":-1,"at":1792778412000}$j$::jsonb),
  ('bets', 'b_epic', $j${"q":"Когда у группы будет первый эпик?","opts":["Первая неделя","Первый месяц","К рейдам","Не дождёмся"],"cat":"Подземелья и рейды","picks":{},"result":-1,"at":1792778413000}$j$::jsonb),
  ('bets', 'b_newdg', $j${"q":"Какое новое подземелье пройдём первым?","opts":["Ruins of Lordaeron","Excavation Site","City of Dalaran","The Drowned City"],"cat":"Подземелья и рейды","picks":{},"result":-1,"at":1792778414000}$j$::jsonb),
  ('bets', 'b_pie', $j${"q":"Pirozochek удержит агро на первом боссе?","opts":["Да","Нет","Агро? Какое агро?"],"cat":"Подземелья и рейды","picks":{},"result":-1,"at":1792778415000}$j$::jsonb),
  ('bets', 'b_dgdeath', $j${"q":"Кто чаще всех будет умирать в подземельях?","opts":["Denis","Kirill","Olesya","Yan"],"cat":"Подземелья и рейды","picks":{},"result":-1,"at":1792778416000}$j$::jsonb),
  ('bets', 'b_ony', $j${"q":"Сколько вайпов на Onyxia в первый вечер?","opts":["0–2","3–5","6–10","Больше 10"],"cat":"Подземелья и рейды","picks":{},"result":-1,"at":1792778417000}$j$::jsonb),
  ('bets', 'b_hc', $j${"q":"Кто первым умрёт в Hardcore?","opts":["Denis","Kirill","Olesya","Yan"],"cat":"Hardcore","picks":{},"result":-1,"at":1792778418000}$j$::jsonb),
  ('bets', 'b_hclvl', $j${"q":"На каком уровне будет первая смерть в Hardcore?","opts":["1–10","11–20","21–30","31+"],"cat":"Hardcore","picks":{},"result":-1,"at":1792778419000}$j$::jsonb),
  ('bets', 'b_hc60', $j${"q":"Кто первым дойдёт до 60 в Hardcore?","opts":["Denis","Kirill","Olesya","Yan"],"cat":"Hardcore","picks":{},"result":-1,"at":1792778420000}$j$::jsonb),
  ('bets', 'b_mount', $j${"q":"Кто первым купит маунта?","opts":["Denis","Kirill","Olesya","Yan"],"cat":"Таверна и разное","picks":{},"result":-1,"at":1792778421000}$j$::jsonb),
  ('bets', 'b_100g', $j${"q":"Кто первым заработает 100 золота?","opts":["Denis","Kirill","Olesya","Yan"],"cat":"Таверна и разное","picks":{},"result":-1,"at":1792778422000}$j$::jsonb),
  ('bets', 'b_drloss', $j${"q":"Кто больше всех проиграет в Roll to Death за первый месяц?","opts":["Denis","Kirill","Olesya","Yan"],"cat":"Таверна и разное","picks":{},"result":-1,"at":1792778423000}$j$::jsonb),
  ('bets', 'b_afk', $j${"q":"Кто первым скажет «я на минутку» и пропадёт на час?","opts":["Denis","Kirill","Olesya","Yan"],"cat":"Таверна и разное","picks":{},"result":-1,"at":1792778424000}$j$::jsonb),
  ('bets', 'b_late', $j${"q":"Кто первым опоздает на собранную группу?","opts":["Denis","Kirill","Olesya","Yan"],"cat":"Таверна и разное","picks":{},"result":-1,"at":1792778425000}$j$::jsonb)
on conflict (coll, id) do update
  set data = public.docs.data || jsonb_build_object('q', excluded.data->'q', 'opts', excluded.data->'opts',
                                                    'cat', excluded.data->'cat', 'at', excluded.data->'at');

-- 2026-11-13: "Гильдия" tab. Guild levels come from Blizzard's WoW Forever API (undocumented so far), fetched here on
-- the server once an hour, so the API secret never reaches the page. The page only reads these rows:
--   guild/roster          {name, at (ms), members: {slug: {name, surname, level, cls, race, rank}}}  (cls/race: Blizzard ids)
--   glevels/{YYYY-MM-DD}  {at, lv: {slug: level}, pr: {slug: {Profession: skill}}}  one row per day (Central European time),
--                         overwritten until the day ends (pr since 2026-11-13, older rows have none);
--                         since 2026-11-14 also hk: {slug: honorable kills}, pd: {slug: deaths from other players}
-- Neither collection is in patch_doc's allow-list, so nobody can write them from the page.
-- One-off setup, in the SQL Editor (NOT in this file, the repo is public):
--   insert into public.bnet_config (k, v) values ('client_id', '...'), ('client_secret', '...')
--   on conflict (k) do update set v = excluded.v;
--   select public.guild_sync();   -- first snapshot right away; after that it runs hourly
-- Optional keys: 'region' (default eu), 'guild' (guild slug, default kute-expats).
create extension if not exists http with schema extensions;
create extension if not exists pg_cron;

create table if not exists public.bnet_config (k text primary key, v text not null);
alter table public.bnet_config enable row level security;
revoke all on public.bnet_config from anon, authenticated;

-- 2026-11-16: Wowhead's display id and inventory slot of each item, for the 3D model on the character card.
-- Blizzard's API has no display ids; they come from Wowhead's item XML, once per item. disp 0 = Wowhead has none.
create table if not exists public.bnet_display (id bigint primary key, disp int not null, inv int not null);
alter table public.bnet_display enable row level security;
revoke all on public.bnet_display from anon, authenticated;
-- v2 (2026-11-16): the slot is Wowhead's "slotbak" when it has one: a robe is slot 20 there, while its inventorySlot says
-- 5 (chest) and the viewer then draws no robe. Rows saved before that are looked up again.
alter table public.bnet_display add column if not exists v smallint not null default 1;
delete from public.bnet_display where v < 2;

-- Item icon URLs, looked up once per item (Blizzard media ids). '' = Blizzard has no icon for it.
create table if not exists public.bnet_icons (id bigint primary key, icon text not null);
alter table public.bnet_icons enable row level security;
revoke all on public.bnet_icons from anon, authenticated;
-- 2026-12-01: item level per item id. Around 25 Nov Blizzard stopped sending equipped_item_level (profile) and level (each
-- equipped item), so both come from Blizzard's static item data now. lvl 0 = no source knows the item (asked
-- again after a day); many new Forever items are missing there. 2026-12-14: those now fall back to Wowhead (see bnet_item_lvl_fill),
-- because without them GearScore came out lower than the Forever armories show (Swift: 719 instead of 787).
create table if not exists public.bnet_item_lvl (id bigint primary key, lvl smallint not null, at timestamptz not null default now());
-- 2026-12-14: where the level came from: blizzard / wowhead (new Forever items Blizzard's API doesn't have) / none (0, retried daily)
alter table public.bnet_item_lvl add column if not exists src text;
alter table public.bnet_item_lvl enable row level security;
revoke all on public.bnet_item_lvl from anon, authenticated;

-- 2026-11-14: "Рецепты" tab: who in the guild can craft what.
-- Hidden cache of every recipe seen: its profession, category (from the profession's recipe catalogue) and details.
--   detail: null = not fetched yet, else {v: 2, i: crafted item, iid, q: quantity, ds: description, re: [[reagent, quantity], ...]}
--   icon:   null = not fetched yet, '' = none
create table if not exists public.bnet_recipes (
  id bigint primary key, prof text not null, name text not null, cat text, detail jsonb, icon text);
create table if not exists public.bnet_prof_cat (prof text primary key, at timestamptz not null default now());
-- 2026-11-14 (later): details gain the recipe's description (ds: what an enchant does) and the crafted item's id (iid);
-- item = the crafted item's tooltip: null = not fetched yet, {} = none, else {iq: quality, il: item level, tip: lines}.
-- Details saved before this (no "v" marker) are fetched again once.
alter table public.bnet_recipes add column if not exists item jsonb;
-- 2026-11-22 (docs/DECISIONS.md): daily refresh. at = when the details were last fetched, item_at = the crafted item's tooltip;
-- guild_recipes_fill fetches rows older than a day again after the missing ones, keeping the old values until then.
alter table public.bnet_recipes add column if not exists at timestamptz not null default now();
alter table public.bnet_recipes add column if not exists item_at timestamptz not null default now();
update public.bnet_recipes set detail = null, item = null where detail is not null and not (detail ? 'v');
update public.bnet_recipes set icon = null where icon = '' and detail is null;
alter table public.bnet_recipes enable row level security;
alter table public.bnet_prof_cat enable row level security;
revoke all on public.bnet_recipes, public.bnet_prof_cat from anon, authenticated;
-- What the page reads (written only by guild_sync):
--   grecipes/{slug}     {at, r: {Profession: [recipe id, ...]}}   the recipes a level 10+ character knows
--   gcat/{Profession}   {at, r: {recipe id: {n: name, c: category, ok (details loaded), i, iid, q, ds, re, icon, iq, il, tip}}}
--                       (iid, the crafted item's id, since 2026-11-18: the page links it to Wowhead)
--                       details of the recipes someone in the guild knows and, since 2026-11-18, of the rest of the catalogue
--                       of the guild's professions (the page tells them apart with grecipes)

-- 2026-11-14: dungeons per character come from the "Spelunker" achievements, whose criteria are the dungeons themselves
-- (Excavation Site: Wetlands, each Scarlet Monastery wing, ...) with a completion count.
-- Hidden cache of those achievement definitions: crit = {criterion id: dungeon name}, ord = the order of its dungeons.
create table if not exists public.bnet_ach (id bigint primary key, name text not null, crit jsonb not null, ord jsonb not null);
alter table public.bnet_ach enable row level security;
revoke all on public.bnet_ach from anon, authenticated;
-- What the page reads: guild/dungeons {at, list: [[dungeon, achievement name], ...]}  every dungeon the game tracks, in order;
--   gchars/{slug}.dg  [[dungeon, times completed, done], ...]   and   gchars/{slug}.ach  [[achievement, completed at (ms), id], ...]
--   (the id since 2026-11-17)

-- 2026-12-23: when each source was last checked successfully, for Data health (admin page, «What's new»). The data rows
-- change only when something new arrives (no write, no realtime event otherwise), so their `at` says when the data last
-- changed, not whether the check still works. A job marks its source here only when the whole chain worked: the source
-- answered and the result was stored (or there was nothing new). Keys as in admin_status.fresh. Times only, nothing secret.
create table if not exists public.src_check (k text primary key, at timestamptz not null default now());
alter table public.src_check enable row level security;
revoke all on public.src_check from anon, authenticated;
create or replace function public.src_ok(p_keys text[]) returns void language sql security definer set search_path = public as $$
  insert into src_check (k, at) select distinct unnest(p_keys), now() on conflict (k) do update set at = excluded.at;
$$;
revoke execute on function public.src_ok(text[]) from public, anon, authenticated;
-- What the page reads: {key: last successful check (ms)}
create or replace function public.src_checked() returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_object_agg(k, (extract(epoch from at) * 1000)::bigint), '{}'::jsonb) from src_check;
$$;
revoke execute on function public.src_checked() from public;
grant execute on function public.src_checked() to anon, authenticated;

-- 2026-11-14: quest progress per zone. Hidden caches: the game's zones with their quests, and each character's completed quests.
create table if not exists public.bnet_quest_areas (id bigint primary key, name text not null, total int not null default 0, loaded boolean not null default false);
alter table public.bnet_quest_areas add column if not exists at timestamptz not null default now();  -- 2026-11-22: daily refresh
create table if not exists public.bnet_quests (id bigint primary key, area_id bigint not null);
create table if not exists public.bnet_char_quests (char_slug text primary key, ids jsonb not null);
alter table public.bnet_quest_areas enable row level security;
alter table public.bnet_quests enable row level security;
alter table public.bnet_char_quests enable row level security;
revoke all on public.bnet_quest_areas, public.bnet_quests, public.bnet_char_quests from anon, authenticated;
-- What the page reads: gzones/{slug} {at, z: [[zone, completed, quests in the zone], ...], other: completed quests outside any zone}
--   (zones with at least one completed quest, most completed first).
create or replace function public.guild_zones_publish()
returns void language plpgsql security definer set search_path = public as $$
declare members jsonb; now_ms numeric := floor(extract(epoch from clock_timestamp()) * 1000);
begin
  if not exists (select 1 from bnet_quest_areas where loaded) then return; end if;  -- nothing to count against yet
  select data->'members' into members from docs where coll = 'guild' and id = 'roster';
  insert into docs (coll, id, data)
  select 'gzones', c.char_slug, jsonb_build_object('at', now_ms,
    'z', coalesce((select jsonb_agg(jsonb_build_array(t.name, t.done, t.total) order by t.done desc, t.name)
                   from (select a.name, count(*) done, a.total from jsonb_array_elements(c.ids) e
                         join bnet_quests q on q.id = (e #>> '{}')::bigint join bnet_quest_areas a on a.id = q.area_id
                         group by a.id, a.name, a.total) t), '[]'::jsonb),
    'other', (select count(*) from jsonb_array_elements(c.ids) e where not exists (select 1 from bnet_quests q where q.id = (e #>> '{}')::bigint)))
  from bnet_char_quests c where members ? c.char_slug
  on conflict (coll, id) do update set data = excluded.data, updated_at = now()
  where docs.data->'z' is distinct from excluded.data->'z' or docs.data->'other' is distinct from excluded.data->'other';
  perform src_ok(array['zones']);
end $$;
revoke execute on function public.guild_zones_publish() from public, anon, authenticated;

-- Loads the zones and their quest lists, one request per zone, for at most p_seconds; makes no request once all are loaded.
create or replace function public.guild_zones_fill(p_seconds int default 30)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare cid text; sec text; region text; st int; body text; hdr http_header[]; aid bigint; did boolean := false;
        t0 timestamptz := clock_timestamp(); lim interval := make_interval(secs => greatest(1, least(coalesce(p_seconds, 30), 50)));
begin
  if not pg_try_advisory_xact_lock(4273002) then return jsonb_build_object('busy', true); end if;
  if exists (select 1 from bnet_quest_areas) and not exists (select 1 from bnet_quest_areas where not loaded or at < now() - interval '1 day') then
    return jsonb_build_object('zones_to_load', 0);
  end if;
  select v into cid from bnet_config where k = 'client_id';
  select v into sec from bnet_config where k = 'client_secret';
  if coalesce(cid, '') = '' or coalesce(sec, '') = '' then raise exception 'bnet_config: client_id / client_secret are not set'; end if;
  region := coalesce((select v from bnet_config where k = 'region'), 'eu');
  if region !~ '^[a-z]{2}$' then raise exception 'bnet_config: bad region'; end if;
  perform http_set_curlopt('CURLOPT_TIMEOUT', '20');
  select h.status, h.content into st, body from http(('POST', 'https://oauth.battle.net/token',
    array[http_header('Authorization', 'Basic ' || replace(encode(convert_to(cid || ':' || sec, 'utf8'), 'base64'), E'\n', ''))],
    'application/x-www-form-urlencoded', 'grant_type=client_credentials')::http_request) h;
  if st <> 200 then raise exception 'battle.net token: HTTP %', st; end if;
  hdr := array[http_header('Authorization', 'Bearer ' || (body::jsonb->>'access_token'))];
  if not exists (select 1 from bnet_quest_areas) then
    select h.status, h.content into st, body from http(('GET',
      format('https://%s.api.blizzard.com/data/wow/quest/area/index?namespace=static-forever-%s&locale=en_US', region, region), hdr, null, null)::http_request) h;
    if st <> 200 then raise exception 'quest areas: HTTP %', st; end if;
    insert into bnet_quest_areas (id, name)
    select distinct on ((a->>'id')::bigint) (a->>'id')::bigint, a->>'name' from jsonb_array_elements(coalesce(body::jsonb->'areas', '[]'::jsonb)) a
    where a->>'id' ~ '^[0-9]+$' and coalesce(a->>'name', '') <> ''
    on conflict (id) do nothing;
  end if;
  for aid in select a.id from bnet_quest_areas a where not a.loaded or a.at < now() - interval '1 day' order by a.loaded, a.at, a.id loop
    exit when clock_timestamp() - t0 > lim;
    select h.status, h.content into st, body from http(('GET',
      format('https://%s.api.blizzard.com/data/wow/quest/area/%s?namespace=static-forever-%s&locale=en_US', region, aid, region), hdr, null, null)::http_request) h;
    if st not in (200, 404) then update bnet_quest_areas set at = now() - interval '23 hours' where id = aid and loaded; continue; end if;
    if st = 200 then
      insert into bnet_quests (id, area_id)
      select distinct on ((x->>'id')::bigint) (x->>'id')::bigint, aid from jsonb_array_elements(coalesce(body::jsonb->'quests', '[]'::jsonb)) x where x->>'id' ~ '^[0-9]+$'
      on conflict (id) do nothing;
    end if;
    update bnet_quest_areas set loaded = true, at = now(), total = (select count(*) from bnet_quests q where q.area_id = aid) where id = aid;
    did := true;
  end loop;
  if did then perform guild_zones_publish(); end if;
  return jsonb_build_object('zones_to_load', (select count(*) from bnet_quest_areas where not loaded));
end $$;
revoke execute on function public.guild_zones_fill(int) from public, anon, authenticated;

-- Tooltip lines for one equipped item, in the armory's order: [[text, kind, right?], ...].
-- kind: '' plain, 'g' green (bonuses, enchants, use effects), 'y' gold (set name, flavour text), 'm' muted (inactive, sell price).
-- "right" is the right-aligned half of a two-part line (Head | Mail, 39 - 74 Damage | Speed 1.90).
create or replace function public.bnet_item_tip(i jsonb)
returns jsonb language sql immutable as $$
  select coalesce(jsonb_agg(l order by ord), '[]'::jsonb) from (
    select 1::numeric ord, jsonb_build_array(i->'binding'->>'name', '') l where i->'binding'->>'name' is not null
    union all select 2, jsonb_build_array(i->>'unique_equipped', '') where jsonb_typeof(i->'unique_equipped') = 'string'
    union all select 3, jsonb_build_array(i->'inventory_type'->>'name', '',
        case when coalesce((i->>'is_subclass_hidden')::boolean, false) then '' else coalesce(i->'item_subclass'->>'name', '') end)
      where i->'inventory_type'->>'name' is not null
    union all select 3.5, jsonb_build_array(i->'container_slots'->>'display_string', '') where i->'container_slots'->>'display_string' is not null
    union all select 4, jsonb_build_array(i->'weapon'->'damage'->>'display_string', '', coalesce(i->'weapon'->'attack_speed'->>'display_string', ''))
      where i->'weapon'->'damage'->>'display_string' is not null
    union all select 5, jsonb_build_array(i->'weapon'->'dps'->>'display_string', '') where i->'weapon'->'dps'->>'display_string' is not null
    union all select 6, jsonb_build_array(i->'armor'->'display'->>'display_string', '') where i->'armor'->'display'->>'display_string' is not null
    union all select 7, jsonb_build_array(i->'shield_block'->'display'->>'display_string', '') where i->'shield_block'->'display'->>'display_string' is not null
    union all select 8 + case when coalesce((s.v->>'is_equip_bonus')::boolean, false) then 0.5 else 0 end + s.n / 1000.0,
        jsonb_build_array(s.v->'display'->>'display_string', case when coalesce((s.v->>'is_equip_bonus')::boolean, false) then 'g' else '' end)
      from jsonb_array_elements(case when jsonb_typeof(i->'stats') = 'array' then i->'stats' else '[]'::jsonb end) with ordinality s(v, n)
      where s.v->'display'->>'display_string' is not null
    union all select 10 + e.n / 1000.0, jsonb_build_array(e.v->>'display_string', 'g')
      from jsonb_array_elements(case when jsonb_typeof(i->'enchantments') = 'array' then i->'enchantments' else '[]'::jsonb end) with ordinality e(v, n)
      where e.v->>'display_string' is not null
    union all select 11, jsonb_build_array(i->'durability'->>'display_string', '') where i->'durability'->>'display_string' is not null
    union all select 12, jsonb_build_array(i->'requirements'->'level'->>'display_string', '') where i->'requirements'->'level'->>'display_string' is not null
    union all select 13 + p.n / 1000.0, jsonb_build_array(p.v->>'description', 'g')
      from jsonb_array_elements(case when jsonb_typeof(i->'spells') = 'array' then i->'spells' else '[]'::jsonb end) with ordinality p(v, n)
      where coalesce(p.v->>'description', '') <> ''
    union all select 14, jsonb_build_array(coalesce(i->'set'->>'display_string', i->'set'->'item_set'->>'name'), 'y')
      where coalesce(i->'set'->>'display_string', i->'set'->'item_set'->>'name') is not null
    union all select 14.1 + t.n / 1000.0, jsonb_build_array(t.v->'item'->>'name', case when coalesce((t.v->>'is_equipped')::boolean, false) then 'y' else 'm' end)
      from jsonb_array_elements(case when jsonb_typeof(i->'set'->'items') = 'array' then i->'set'->'items' else '[]'::jsonb end) with ordinality t(v, n)
      where t.v->'item'->>'name' is not null
    union all select 14.5 + f.n / 1000.0, jsonb_build_array(f.v->>'display_string', case when coalesce((f.v->>'is_active')::boolean, false) then 'g' else 'm' end)
      from jsonb_array_elements(case when jsonb_typeof(i->'set'->'effects') = 'array' then i->'set'->'effects' else '[]'::jsonb end) with ordinality f(v, n)
      where f.v->>'display_string' is not null
    union all select 15, jsonb_build_array('"' || (i->>'description') || '"', 'y') where jsonb_typeof(i->'description') = 'string' and i->>'description' <> ''
    union all select 16, jsonb_build_array(concat_ws(' ', coalesce(i->'sell_price'->'display_strings'->>'header', 'Sell Price:'),
        nullif(i->'sell_price'->'display_strings'->>'gold', '0') || 'g', nullif(i->'sell_price'->'display_strings'->>'silver', '0') || 's',
        nullif(i->'sell_price'->'display_strings'->>'copper', '0') || 'c'), 'm')
      where coalesce((i->'sell_price'->>'value')::numeric, 0) > 0
  ) x
$$;
revoke execute on function public.bnet_item_tip(jsonb) from public, anon, authenticated;

-- 2026-11-20: learned talents from a /specializations response: {tl: [[talent id, rank, spell id], ...] (active group), tl2: (the other),
-- tlx: the first raw talent entry of the active group, kept to check the API's field names}. Blizzard's talent ids differ from Wowhead's;
-- the page matches the spell id against each Wowhead talent's rank spells.
-- Blizzard's field names for Forever are not documented, so both the retail-like shape (talents[].talent.id, talent_rank)
-- and a flat one (talents[].id, rank) are read; talents can sit under each tree or directly under the group.
-- Talent ids are the ones Wowhead's talent calculator uses (gtalents below).
create or replace function public.bnet_talents(b jsonb)
returns jsonb language sql immutable as $$
  select coalesce((select jsonb_object_agg(case when coalesce((g->>'is_active')::boolean, false) then 'tl' else 'tl2' end, (
           select coalesce(jsonb_agg(jsonb_build_array(x.id, x.r, x.sid) order by x.id), '[]'::jsonb)
           from (select distinct on (tid) tid id, greatest(1, coalesce(r, 1)) r, sid from (
                   select case when z.i ~ '^[0-9]{1,12}$' then z.i::bigint end tid, case when z.k ~ '^[0-9]{1,3}$' then z.k::int end r,
                          case when z.p ~ '^[0-9]{1,12}$' then z.p::bigint end sid
                   from (select coalesce(nullif(t->'talent'->>'id', ''), t->>'id') i, coalesce(t->>'talent_rank', t->>'rank') k,
                                coalesce(t->'spell_tooltip'->'spell'->>'id', t->>'spellId', t->'spell'->>'id') p
                         from jsonb_path_query(g, 'lax $.specializations[*].talents[*]') t
                         union all
                         select coalesce(nullif(t->'talent'->>'id', ''), t->>'id'), coalesce(t->>'talent_rank', t->>'rank'),
                                coalesce(t->'spell_tooltip'->'spell'->>'id', t->>'spellId', t->'spell'->>'id')
                         from jsonb_path_query(g, 'lax $.talents[*]') t) z) y
                 where tid is not null order by tid, r desc nulls last) x))
    from jsonb_array_elements(case when jsonb_typeof(b->'specialization_groups') = 'array' then b->'specialization_groups' else '[]'::jsonb end) g), '{}'::jsonb)
  || jsonb_strip_nulls(jsonb_build_object('tlx', (select t from jsonb_path_query(b, 'lax $.specialization_groups[*].specializations[*].talents[*]') t limit 1)))
$$;
revoke execute on function public.bnet_talents(jsonb) from public, anon, authenticated;

-- 2026-12-01: fill bnet_item_lvl for up to p_max missing item ids. WoW Forever items are in static-forever, the classic
-- ones (e.g. Lightforge Helm) only in static-classic1x. A failed request (not 200/404) inserts nothing, so it is retried later.
-- 2026-12-14: some new Forever items (e.g. Arcanoweave Cloak 272411) are in neither namespace, which made GearScore and the
-- average item level too low. Those fall back to Wowhead's tooltip (src 'wowhead'); an id still unknown is stored as 0
-- (src 'none') and asked again after a day.
create or replace function public.bnet_item_lvl_fill(p_region text, p_hdr http_header[], p_ids bigint[], p_max int)
returns int language plpgsql security definer set search_path = public, extensions as $$
declare mid bigint; ns text; st int; body text; lv int; ok boolean; sr text; n int := 0;
begin
  for mid in select distinct x from unnest(p_ids) x where x is not null
             and not exists (select 1 from bnet_item_lvl l where l.id = x and (l.lvl > 0 or l.at > now() - interval '1 day')) loop
    exit when n >= p_max;
    n := n + 1; lv := null; ok := true; sr := 'none';
    foreach ns in array array['static-forever-', 'static-classic1x-'] loop
      select h.status, h.content into st, body from http(('GET',
        format('https://%s.api.blizzard.com/data/wow/item/%s?namespace=%s%s&locale=en_US', p_region, mid, ns, p_region), p_hdr, null, null)::http_request) h;
      if st = 200 then lv := (body::jsonb->>'level')::int; sr := 'blizzard'; exit; end if;
      if st <> 404 then ok := false; exit; end if;
    end loop;
    if ok and coalesce(lv, 0) = 0 then
      select h.status, h.content into st, body from http(('GET', format('https://nether.wowhead.com/tooltip/item/%s?dataEnv=16', mid),
        array[http_header('User-Agent', 'KuteExpats guild site (+https://kirillyoutopia.github.io/forever-planner/)')], null, null)::http_request) h;
      if st = 200 and body ~ 'Item Level <!--ilvl-->[0-9]+' then lv := substring(body from 'Item Level <!--ilvl-->([0-9]+)')::int; sr := 'wowhead';
      elsif st not in (200, 404) then ok := false; end if;
    end if;
    if ok then insert into bnet_item_lvl (id, lvl, src, at) values (mid, coalesce(lv, 0), sr, now())
               on conflict (id) do update set lvl = excluded.lvl, src = excluded.src, at = excluded.at; end if;
  end loop;
  return n;
end $$;
revoke execute on function public.bnet_item_lvl_fill(text, http_header[], bigint[], int) from public, anon, authenticated;

-- 2026-12-01: a character's item level = the average level of the equipped items we know (shirt and tabard left out).
-- Computed here because Blizzard no longer sends equipped_item_level; null when no item level is known yet.
create or replace function public.bnet_avg_ilvl(p_items jsonb) returns int language sql immutable set search_path = public as $$
  select round(avg((e.value->>'lvl')::numeric))::int from jsonb_each(case when jsonb_typeof(p_items) = 'object' then p_items else '{}'::jsonb end) e
  where e.key not in ('SHIRT', 'TABARD') and e.value->>'lvl' ~ '^[0-9]+$' and (e.value->>'lvl')::int > 0
$$;
revoke execute on function public.bnet_avg_ilvl(jsonb) from public, anon, authenticated;

-- 2026-11-20: talent trees for the character card, from Wowhead's WoW Forever talent calculator data (Blizzard has no
-- talent layout API for Classic-era; its talent ids differ, learned talents are matched by spell id). One doc, refreshed at most once a week by guild_sync:
--   gtalents/forever {at, t: {tree id: [[talent id, row, col, icon, max rank, required talent id, its rank, tree points needed,
--                                         name, [description per rank], [spell id per rank]], ...]}}
-- Tree ids are the game's (41 Fire, 61 Frost, 81 Arcane, ...); the page maps them to classes and names.
create or replace function public.talents_import()
returns int language plpgsql security definer set search_path = public, extensions as $$
declare st int; body text; a int; b int; j jsonb; t jsonb; n int;
        hdr http_header[] := array[http_header('User-Agent', 'KuteExpats guild site (+https://kirillyoutopia.github.io/forever-planner/)')];
begin
  perform http_set_curlopt('CURLOPT_TIMEOUT', '30');
  select h.status, h.content into st, body from http(('GET', 'https://nether.wowhead.com/forever/data/talents-classic', hdr, null, null)::http_request) h;
  if st <> 200 or body is null then raise exception 'wowhead talents: HTTP %', st; end if;
  -- WH.setPageData("...", {json});\nWH.Gatherer...: the first argument object is plain JSON
  a := position(',' in body);
  b := position(E');\nWH.Gatherer' in body);
  if a = 0 or b <= a then raise exception 'wowhead talents: unexpected format'; end if;
  j := substring(body from a + 1 for b - a - 1)::jsonb;
  select jsonb_object_agg(tr.key, (
           select jsonb_agg(jsonb_build_array((x->>'id')::bigint, (x->>'row')::int, (x->>'col')::int, x->>'icon',
                    jsonb_array_length(coalesce(x->'ranks', '[]'::jsonb)), (x->'requires'->0->>'id')::bigint, (x->'requires'->0->>'qty')::int,
                    coalesce((x->>'requiredPoints')::int, 0), x->>'name',
                    (select coalesce(jsonb_agg(regexp_replace(d.value #>> '{}', '<!--.*?-->', '', 'g') order by d.key::int), '[]'::jsonb)
                     from jsonb_each(coalesce(x->'descriptions', '{}'::jsonb)) d where d.key ~ '^[0-9]+$'),
                    coalesce(x->'ranks', '[]'::jsonb))
                  order by (x->>'row')::int, (x->>'col')::int)
           from jsonb_each(tr.value) e(k, x) where x->>'id' ~ '^[0-9]+$'))
    into t
  from jsonb_each(j->'talents') tr where tr.key ~ '^[0-9]+$';
  select count(*) into n from jsonb_each(coalesce(t, '{}'::jsonb)) tr, jsonb_array_elements(tr.value);
  if n < 300 then raise exception 'wowhead talents: only % talents, not saved', n; end if;  -- a changed format must not wipe the trees
  insert into docs (coll, id, data) values ('gtalents', 'forever', jsonb_build_object('at', floor(extract(epoch from clock_timestamp()) * 1000), 't', t))
  on conflict (coll, id) do update set data = excluded.data, updated_at = now();  -- 'at' tells guild_sync when to look again
  return n;
end $$;
revoke execute on function public.talents_import() from public, anon, authenticated;

-- 2026-11-13: character sheets. For every guild character of level 10+ (Blizzard has no profile below that):
--   gchars/{slug}  {at, ilvl, ruleset, login (ms), img (full-body render), avatar,
--                   items: {SLOT: {id, name, q (POOR..LEGENDARY), lvl, icon, tip}},   SLOT is Blizzard's slot type (HEAD, FINGER_1, ...);
--                          tip = tooltip lines from bnet_item_tip() above
--                   profs: {Profession: {s (skill), max, n (known recipes)}}}    English names, as in the page's PROFS
-- A character that fails to load keeps its previous sheet. At most 60 new icons are fetched per run, the rest next hour.
create or replace function public.guild_sync()
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare cid text; sec text; region text; slug text; tok text; st int; body text; r jsonb; members jsonb; lv jsonb;
        hdr http_header[]; ch text; base text; q text; pr jsonb; eq jsonb; md jsonb; items jsonb; mid bigint; profs jsonb;
        pf jsonb; ptiers jsonb := '{}'::jsonb; pk text; rid bigint; rd jsonb; t0 timestamptz;
        oldd jsonb; stt jsonb; pvp jsonb; reps jsonb; qs jsonb; j jsonb; ast jsonb; ach jsonb; dgs jsonb; aid bigint; spz jsonb;
        icons_left int := 60; sheets int := 0; cz jsonb; mit jsonb; wh_left int := 60;
        whdr http_header[] := array[http_header('User-Agent', 'KuteExpats guild site (+https://kirillyoutopia.github.io/forever-planner/)')];
        now_ms numeric := floor(extract(epoch from clock_timestamp()) * 1000);
begin
  select v into cid from bnet_config where k = 'client_id';
  select v into sec from bnet_config where k = 'client_secret';
  if coalesce(cid, '') = '' or coalesce(sec, '') = '' then raise exception 'bnet_config: client_id / client_secret are not set'; end if;
  region := coalesce((select v from bnet_config where k = 'region'), 'eu');
  slug := coalesce((select v from bnet_config where k = 'guild'), 'kute-expats');
  if region !~ '^[a-z]{2}$' or slug !~ '^[a-z0-9-]{1,64}$' then raise exception 'bnet_config: bad region or guild'; end if;
  perform http_set_curlopt('CURLOPT_TIMEOUT', '20');
  -- encode() wraps base64 at 76 characters, so the line breaks have to go
  select h.status, h.content into st, body from http(('POST', 'https://oauth.battle.net/token',
    array[http_header('Authorization', 'Basic ' || replace(encode(convert_to(cid || ':' || sec, 'utf8'), 'base64'), E'\n', ''))],
    'application/x-www-form-urlencoded', 'grant_type=client_credentials')::http_request) h;
  if st <> 200 then raise exception 'battle.net token: HTTP %', st; end if;
  tok := body::jsonb->>'access_token';
  hdr := array[http_header('Authorization', 'Bearer ' || tok)];
  select h.status, h.content into st, body from http(('GET',
    format('https://%s.api.blizzard.com/data/wow/guild/%s/roster?namespace=profile-forever-%s&locale=en_US', region, slug, region),
    hdr, null, null)::http_request) h;
  if st <> 200 then raise exception 'guild roster: HTTP %', st; end if;
  r := body::jsonb;
  select jsonb_object_agg(m->'character'->>'slug', jsonb_build_object(
           'name', m->'character'->'name', 'surname', coalesce(m->'character'->'surname', '""'::jsonb),
           'level', m->'character'->'level', 'cls', m->'character'->'playable_class'->'id',
           'race', m->'character'->'playable_race'->'id', 'rank', m->'rank')),
         jsonb_object_agg(m->'character'->>'slug', m->'character'->'level')
    into members, lv
  from jsonb_array_elements(r->'members') m
  where coalesce(m->'character'->>'slug', '') <> '' and jsonb_typeof(m->'character'->'level') = 'number';
  if members is null then raise exception 'guild roster: no members'; end if;
  insert into docs (coll, id, data) values
    ('guild', 'roster', jsonb_build_object('name', coalesce(r->'guild'->>'name', slug), 'at', now_ms, 'members', members)),
    ('glevels', to_char(now() at time zone 'Europe/Paris', 'YYYY-MM-DD'), jsonb_build_object('at', now_ms, 'lv', lv))
  on conflict (coll, id) do update set data = excluded.data, updated_at = now();

  -- Character sheets: profile, equipment and renders. One character failing must not stop the rest.
  q := format('?namespace=profile-forever-%s&locale=en_US', region);
  for ch in select e.key from jsonb_each(members) e where (e.value->>'level')::int >= 10 order by e.key loop
    begin
      base := format('https://%s.api.blizzard.com/profile/wow/character/%s', region, urlencode(ch));
      select h.status, h.content into st, body from http(('GET', base || q, hdr, null, null)::http_request) h;
      if st <> 200 then continue; end if;
      pr := body::jsonb;
      -- The guild roster only says who is in the guild. The level comes from the character's own profile, the same source
      -- the armory uses: Blizzard refreshes the roster on its own schedule, hours behind. Characters without a profile
      -- (below level 10) keep the roster's level.
      if pr->>'level' ~ '^[0-9]+$' and (pr->>'level')::int > 0 then
        members := jsonb_set(members, array[ch, 'level'], pr->'level');
        lv := jsonb_set(lv, array[ch], pr->'level');
      end if;
      select h.status, h.content into st, body from http(('GET', base || '/equipment' || q, hdr, null, null)::http_request) h;
      if st <> 200 then continue; end if;
      eq := body::jsonb;
      select h.status, h.content into st, body from http(('GET', base || '/character-media' || q, hdr, null, null)::http_request) h;
      md := case when st = 200 then body::jsonb else null end;  -- renders can lag the profile by hours
      select h.status, h.content into st, body from http(('GET', base || '/professions' || q, hdr, null, null)::http_request) h;
      profs := null;
      if st = 200 then
        select coalesce(jsonb_object_agg(x->'profession'->>'name', jsonb_build_object(
                 's', coalesce(x->'tiers'->0->'skill_points', '0'::jsonb), 'max', coalesce(x->'tiers'->0->'max_skill_points', '0'::jsonb),
                 'n', jsonb_array_length(coalesce(x->'tiers'->0->'known_recipes', '[]'::jsonb)))), '{}'::jsonb)
          into profs
        from jsonb_array_elements(coalesce(body::jsonb->'primaries', '[]'::jsonb) || coalesce(body::jsonb->'secondaries', '[]'::jsonb)) x
        where x->'profession'->>'name' is not null;
        -- Known recipes: remember each one (name, profession) and store the character's list for the "Рецепты" tab.
        pf := coalesce(body::jsonb->'primaries', '[]'::jsonb) || coalesce(body::jsonb->'secondaries', '[]'::jsonb);
        insert into bnet_recipes (id, prof, name)
        select distinct on ((k->>'id')::bigint) (k->>'id')::bigint, x->'profession'->>'name', k->>'name'
        from jsonb_array_elements(pf) x, jsonb_array_elements(coalesce(x->'tiers'->0->'known_recipes', '[]'::jsonb)) k
        where x->'profession'->>'name' is not null and k->>'id' ~ '^[0-9]+$' and coalesce(k->>'name', '') <> ''
        on conflict (id) do nothing;
        insert into docs (coll, id, data) values ('grecipes', ch, jsonb_build_object('at', now_ms, 'r', (
          select coalesce(jsonb_object_agg(x->'profession'->>'name', (
                   select coalesce(jsonb_agg((k->>'id')::bigint), '[]'::jsonb)
                   from jsonb_array_elements(coalesce(x->'tiers'->0->'known_recipes', '[]'::jsonb)) k where k->>'id' ~ '^[0-9]+$')), '{}'::jsonb)
          from jsonb_array_elements(pf) x where x->'profession'->>'name' is not null)))
        on conflict (coll, id) do update set data = excluded.data, updated_at = now();
        ptiers := ptiers || coalesce((select jsonb_object_agg(x->'profession'->>'name', jsonb_build_array(x->'profession'->'id', x->'tiers'->0->'tier'->'id'))
          from jsonb_array_elements(pf) x
          where x->'profession'->>'name' is not null and x->'profession'->>'id' ~ '^[0-9]+$' and x->'tiers'->0->'tier'->>'id' ~ '^[0-9]+$'), '{}'::jsonb);
      end if;
      -- 2026-11-14: more of the character sheet. Each part keeps its previous value when its request fails.
      --   st   {hp, pw, pt (power type), str, agi, sta, int, spi, arm, ap, sp, mc, sc, dg}   attributes (crit and dodge in %)
      --   pvp  {hk, rank, maps: [[battleground, played, won, lost]]}
      --   reps [[faction, standing, value, max, tier]]   highest first
      --   q    {done: completed quests, log: [quest names in progress]}
      select d.data into oldd from docs d where d.coll = 'gchars' and d.id = ch;
      stt := oldd->'st'; pvp := oldd->'pvp'; reps := oldd->'reps'; qs := oldd->'q'; ast := oldd->'ast'; ach := oldd->'ach'; dgs := oldd->'dg';
      select h.status, h.content into st, body from http(('GET', base || '/achievements' || q, hdr, null, null)::http_request) h;
      if st = 200 then
        j := case when jsonb_typeof(body::jsonb->'achievements') = 'array' then body::jsonb->'achievements' else '[]'::jsonb end;
        select coalesce(jsonb_agg(jsonb_build_array(x->'achievement'->'name', x->'completed_timestamp', x->'achievement'->'id') order by (x->>'completed_timestamp')::numeric), '[]'::jsonb)
          into ach
        from jsonb_array_elements(j) x where jsonb_typeof(x->'completed_timestamp') = 'number' and x->'achievement'->>'name' is not null;
        -- definitions of the Spelunker achievements this character has, fetched once each
        for aid in select (x->'achievement'->>'id')::bigint from jsonb_array_elements(j) x
                   where x->'achievement'->>'name' like '%Spelunker' and x->'achievement'->>'id' ~ '^[0-9]+$'
                     and not exists (select 1 from bnet_ach b where b.id = (x->'achievement'->>'id')::bigint) loop
          select h.status, h.content into st, body from http(('GET',
            format('https://%s.api.blizzard.com/data/wow/achievement/%s?namespace=static-forever-%s&locale=en_US', region, aid, region), hdr, null, null)::http_request) h;
          continue when st <> 200;
          insert into bnet_ach (id, name, crit, ord)
          select aid, body::jsonb->>'name', coalesce(jsonb_object_agg(c.v->>'id', c.v->'description'), '{}'::jsonb), coalesce(jsonb_agg(c.v->'description' order by c.n), '[]'::jsonb)
          from jsonb_array_elements(case when jsonb_typeof(body::jsonb->'criteria'->'child_criteria') = 'array' then body::jsonb->'criteria'->'child_criteria' else '[]'::jsonb end)
               with ordinality c(v, n)
          where c.v->>'id' is not null and coalesce(c.v->>'description', '') <> ''
          having body::jsonb->>'name' is not null
          on conflict (id) do nothing;
        end loop;
        select coalesce(jsonb_agg(jsonb_build_array(b.crit->(cc->>'id'), coalesce(cc->'amount', '0'::jsonb), coalesce(cc->'is_completed', 'false'::jsonb)) order by b.id), '[]'::jsonb)
          into dgs
        from jsonb_array_elements(j) x
        join bnet_ach b on b.id = (x->'achievement'->>'id')::bigint,
             jsonb_array_elements(case when jsonb_typeof(x->'criteria'->'child_criteria') = 'array' then x->'criteria'->'child_criteria' else '[]'::jsonb end) cc
        where x->'achievement'->>'id' ~ '^[0-9]+$' and b.crit ? (cc->>'id');
      end if;
      -- 2026-11-14: ast = the game's own statistics ("Total deaths", "World Honorable Kills", boss kills per dungeon, ...):
      --   [[category, name, quantity, description], ...]; sub-categories appear as "Category / Sub-category".
      select h.status, h.content into st, body from http(('GET', base || '/achievements/statistics' || q, hdr, null, null)::http_request) h;
      if st = 200 then
        j := case when jsonb_typeof(body::jsonb->'categories') = 'array' then body::jsonb->'categories' else '[]'::jsonb end;
        select coalesce(jsonb_agg(jsonb_build_array(t.cat, t.v->'name', t.v->'quantity', coalesce(t.v->'description', '""'::jsonb)) order by t.o), '[]'::jsonb)
          into ast
        from (
          select c.v->>'name' cat, x.v, c.n * 1000000 + x.n o
          from jsonb_array_elements(j) with ordinality c(v, n),
               jsonb_array_elements(case when jsonb_typeof(c.v->'statistics') = 'array' then c.v->'statistics' else '[]'::jsonb end) with ordinality x(v, n)
          union all
          select (c.v->>'name') || ' / ' || (sc.v->>'name'), x.v, c.n * 1000000 + sc.n * 1000 + x.n
          from jsonb_array_elements(j) with ordinality c(v, n),
               jsonb_array_elements(case when jsonb_typeof(c.v->'sub_categories') = 'array' then c.v->'sub_categories' else '[]'::jsonb end) with ordinality sc(v, n),
               jsonb_array_elements(case when jsonb_typeof(sc.v->'statistics') = 'array' then sc.v->'statistics' else '[]'::jsonb end) with ordinality x(v, n)
        ) t where t.v->>'name' is not null;
      end if;
      select h.status, h.content into st, body from http(('GET', base || '/statistics' || q, hdr, null, null)::http_request) h;
      if st = 200 then
        j := body::jsonb;
        stt := jsonb_strip_nulls(jsonb_build_object('hp', j->'health', 'pw', j->'power', 'pt', j->'power_type'->'name',
          'str', j->'strength'->'effective', 'agi', j->'agility'->'effective', 'sta', j->'stamina'->'effective',
          'int', j->'intellect'->'effective', 'spi', j->'spirit'->'effective', 'arm', j->'armor'->'effective',
          'ap', j->'attack_power', 'sp', j->'spell_power', 'mc', round((j->'melee_crit'->>'value')::numeric, 2),
          'sc', round((j->'spell_crit'->>'value')::numeric, 2), 'dg', round((j->'dodge'->>'value')::numeric, 2)));
      end if;
      select h.status, h.content into st, body from http(('GET', base || '/pvp-summary' || q, hdr, null, null)::http_request) h;
      if st = 200 then
        j := body::jsonb;
        pvp := jsonb_strip_nulls(jsonb_build_object('hk', j->'honorable_kills', 'rank', j->'pvp_rank', 'maps', (
          select jsonb_agg(jsonb_build_array(m->'world_map'->'name', m->'match_statistics'->'played', m->'match_statistics'->'won', m->'match_statistics'->'lost'))
          from jsonb_array_elements(case when jsonb_typeof(j->'pvp_map_statistics') = 'array' then j->'pvp_map_statistics' else '[]'::jsonb end) m)));
      end if;
      select h.status, h.content into st, body from http(('GET', base || '/reputations' || q, hdr, null, null)::http_request) h;
      if st = 200 then
        -- 2026-11-16: 6th element = raw, the running total across all standings (for the day-by-day chart)
        select coalesce(jsonb_agg(jsonb_build_array(x->'faction'->'name', x->'standing'->'name', x->'standing'->'value', x->'standing'->'max', x->'standing'->'tier', x->'standing'->'raw')
                 order by (x->'standing'->>'raw')::numeric desc nulls last, x->'faction'->>'name'), '[]'::jsonb)
          into reps
        from jsonb_array_elements(case when jsonb_typeof(body::jsonb->'reputations') = 'array' then body::jsonb->'reputations' else '[]'::jsonb end) x
        where x->'faction'->>'name' is not null;
      end if;
      select h.status, h.content into st, body from http(('GET', base || '/quests' || q, hdr, null, null)::http_request) h;
      if st = 200 then
        qs := coalesce(qs, '{}'::jsonb) || jsonb_build_object('log', coalesce((
          select jsonb_agg(x->'name') from jsonb_array_elements(case when jsonb_typeof(body::jsonb->'in_progress') = 'array' then body::jsonb->'in_progress' else '[]'::jsonb end) x
          where x->>'name' is not null), '[]'::jsonb));
      end if;
      select h.status, h.content into st, body from http(('GET', base || '/quests/completed' || q, hdr, null, null)::http_request) h;
      if st = 200 then
        qs := coalesce(qs, '{}'::jsonb) || jsonb_build_object('done',
          jsonb_array_length(case when jsonb_typeof(body::jsonb->'quests') = 'array' then body::jsonb->'quests' else '[]'::jsonb end));
        insert into bnet_char_quests (char_slug, ids) values (ch, coalesce((
          select jsonb_agg((x->>'id')::bigint) from jsonb_array_elements(case when jsonb_typeof(body::jsonb->'quests') = 'array' then body::jsonb->'quests' else '[]'::jsonb end) x
          where x->>'id' ~ '^[0-9]+$'), '[]'::jsonb))
        on conflict (char_slug) do update set ids = excluded.ids;
      end if;
      -- 2026-11-16: talent points per tree, active group (sp) and the other one (sp2): [[tree, points], ...], most points first.
      -- Kept from the previous sync when the request fails.
      select h.status, h.content into st, body from http(('GET', base || '/specializations' || q, hdr, null, null)::http_request) h;
      spz := null;
      if st = 200 then
        select jsonb_object_agg(case when (g->>'is_active')::boolean then 'sp' else 'sp2' end, (
                 select coalesce(jsonb_agg(jsonb_build_array(t->'specialization'->'name', coalesce(t->'spent_points', '0'::jsonb))
                                           order by (t->>'spent_points')::numeric desc nulls last, t->'specialization'->>'name'), '[]'::jsonb)
                 from jsonb_array_elements(case when jsonb_typeof(g->'specializations') = 'array' then g->'specializations' else '[]'::jsonb end) t
                 where t->'specialization'->>'name' is not null))
          into spz
        from jsonb_array_elements(case when jsonb_typeof(body::jsonb->'specialization_groups') = 'array' then body::jsonb->'specialization_groups' else '[]'::jsonb end) g;
        spz := coalesce(spz, '{}'::jsonb) || bnet_talents(body::jsonb);  -- 2026-11-20: learned talents, tl / tl2
      end if;
      for mid in select distinct (i->'media'->>'id')::bigint from jsonb_array_elements(coalesce(eq->'equipped_items', '[]'::jsonb)) i
                 where i->'media'->>'id' is not null and not exists (select 1 from bnet_icons b where b.id = (i->'media'->>'id')::bigint) loop
        exit when icons_left <= 0;
        icons_left := icons_left - 1;
        select h.status, h.content into st, body from http(('GET',
          format('https://%s.api.blizzard.com/data/wow/media/item/%s?namespace=static-forever-%s', region, mid, region), hdr, null, null)::http_request) h;
        if st in (200, 404) then
          insert into bnet_icons (id, icon) values (mid, coalesce((select a->>'value' from jsonb_array_elements(
            case when st = 200 then body::jsonb->'assets' else '[]'::jsonb end) a where a->>'key' = 'icon' limit 1), ''))
          on conflict (id) do nothing;
        end if;
      end loop;
      -- 2026-11-16: 3D model (Wowhead's viewer, see supabase/functions/modelviewer):
      --   mdl {cz: [{optionId, choiceId}] (appearance from Blizzard), it: [[inventory slot, display id]] (visible gear)}
      -- Each part keeps its previous value when its request fails. At most 60 new items are looked up per run.
      -- Wowhead or Blizzard failing here must not cost the rest of the sheet: the model keeps its previous data.
      cz := oldd->'mdl'->'cz'; mit := oldd->'mdl'->'it';
      begin
      select h.status, h.content into st, body from http(('GET', base || '/appearance' || q, hdr, null, null)::http_request) h;
      if st = 200 and jsonb_typeof(body::jsonb->'customizations') = 'array' then
        select coalesce(jsonb_agg(jsonb_build_object('optionId', (x->'option'->>'id')::int, 'choiceId', (x->'choice'->>'id')::int)), '[]'::jsonb) into cz
        from jsonb_array_elements(body::jsonb->'customizations') x where x->'option'->>'id' ~ '^[0-9]+$' and x->'choice'->>'id' ~ '^[0-9]+$';
      end if;
      for mid in select distinct (i->'item'->>'id')::bigint from jsonb_array_elements(coalesce(eq->'equipped_items', '[]'::jsonb)) i
                 where i->'item'->>'id' ~ '^[0-9]+$' and not exists (select 1 from bnet_display b where b.id = (i->'item'->>'id')::bigint) loop
        exit when wh_left <= 0;
        wh_left := wh_left - 1;
        select h.status, h.content into st, body from http(('GET', format('https://www.wowhead.com/forever/item=%s&xml', mid), whdr, null, null)::http_request) h;
        continue when st <> 200 or body !~ '<wowhead>';  -- only Wowhead's own XML is cached (not an error or challenge page)
        insert into bnet_display (id, disp, inv, v)
        values (mid, coalesce(substring(body from 'displayId="([0-9]+)"')::int, 0),
                coalesce(substring(body from '"slotbak":([0-9]+)')::int, substring(body from '<inventorySlot id="([0-9]+)"')::int, 0), 2)
        on conflict (id) do nothing;
      end loop;
      -- not drawn on the model: neck, rings, trinkets, ranged, bags, ammo, relics; a one-hander goes to the hand it is in
      select coalesce(jsonb_agg(jsonb_build_array(case when b.inv = 13 and i->'slot'->>'type' = 'OFF_HAND' then 22 when b.inv = 13 then 21 else b.inv end, b.disp)
                                order by b.inv), '[]'::jsonb) into mit
      from jsonb_array_elements(coalesce(eq->'equipped_items', '[]'::jsonb)) i join bnet_display b on b.id = (i->'item'->>'id')::bigint
      where b.disp > 0 and b.inv not in (0, 2, 11, 12, 15, 18, 24, 25, 26, 28);
      exception when others then
        raise warning 'guild_sync: % model skipped: %', ch, sqlerrm;
      end;
      begin  -- 2026-12-01: item levels, see bnet_item_lvl; a failure here must not cost the rest of the sheet
        perform bnet_item_lvl_fill(region, hdr, array(select (i->'item'->>'id')::bigint from jsonb_array_elements(coalesce(eq->'equipped_items', '[]'::jsonb)) i
                                        where i->'item'->>'id' ~ '^[0-9]+$'), 10);
      exception when others then raise warning 'item levels skipped: %', sqlerrm;
      end;
      select coalesce(jsonb_object_agg(i->'slot'->>'type', jsonb_strip_nulls(jsonb_build_object(
               'id', i->'item'->'id', 'name', i->'name', 'q', i->'quality'->'type', 'lvl', coalesce(i->'level'->'value', to_jsonb(nullif(l.lvl, 0))), 'icon', nullif(b.icon, ''), 'tip', bnet_item_tip(i),
               -- 2026-11-16: permanent enchantment, e.g. "Intellect +6"
               'en', (select string_agg(regexp_replace(x->>'display_string', '^Enchanted: ', ''), '; ')
                      from jsonb_array_elements(case when jsonb_typeof(i->'enchantments') = 'array' then i->'enchantments' else '[]'::jsonb end) x
                      where x->'enchantment_slot'->>'type' = 'PERMANENT' and coalesce(x->>'display_string', '') <> '')))), '{}'::jsonb)
        into items
      from jsonb_array_elements(coalesce(eq->'equipped_items', '[]'::jsonb)) i
      left join bnet_icons b on b.id = (i->'media'->>'id')::bigint
      left join bnet_item_lvl l on l.id = (i->'item'->>'id')::bigint
      where i->'slot'->>'type' is not null;
      insert into docs (coll, id, data) values ('gchars', ch, jsonb_strip_nulls(jsonb_build_object(
        'at', now_ms, 'ilvl', coalesce(pr->'equipped_item_level', to_jsonb(bnet_avg_ilvl(items))), 'ruleset', pr->'ruleset'->'name', 'login', pr->'last_login_timestamp',
        'img', coalesce((select a->'value' from jsonb_array_elements(md->'assets') a where a->>'key' = 'main-raw' limit 1),
                        (select d.data->'img' from docs d where d.coll = 'gchars' and d.id = ch)),
        'avatar', coalesce((select a->'value' from jsonb_array_elements(md->'assets') a where a->>'key' = 'avatar' limit 1),
                           (select d.data->'avatar' from docs d where d.coll = 'gchars' and d.id = ch)),
        'profs', coalesce(profs, (select d.data->'profs' from docs d where d.coll = 'gchars' and d.id = ch)),
        'st', stt, 'pvp', pvp, 'reps', reps, 'q', qs, 'ast', ast, 'ach', ach, 'dg', dgs,
        'gender', pr->'gender'->'type', 'sp', coalesce(spz->'sp', oldd->'sp'), 'sp2', case when spz is null then oldd->'sp2' else spz->'sp2' end,
        'tl', coalesce(spz->'tl', oldd->'tl'), 'tl2', case when spz is null then oldd->'tl2' else spz->'tl2' end, 'tlx', coalesce(spz->'tlx', oldd->'tlx'),
        'items', items, 'mdl', jsonb_build_object('cz', cz, 'it', mit))))
      on conflict (coll, id) do update set data = excluded.data, updated_at = now();
      sheets := sheets + 1;
    exception when others then
      raise warning 'guild_sync: % skipped: %', ch, sqlerrm;
    end;
  end loop;
  -- Every dungeon the game tracks, for the "Подземелья" tab. The full list needs all Spelunker definitions, also the ones
  -- nobody has started, so they are read from the "Dungeons" achievement category once. Never allowed to break the sync.
  begin
    if not exists (select 1 from bnet_ach where name like 'Master%') then
      select h.status, h.content into st, body from http(('GET',
        format('https://%s.api.blizzard.com/data/wow/achievement-category/index?namespace=static-forever-%s&locale=en_US', region, region), hdr, null, null)::http_request) h;
      if st = 200 then
        select (c->>'id')::bigint into aid from jsonb_array_elements(coalesce(body::jsonb->'categories', '[]'::jsonb)) c where c->>'name' = 'Dungeons' and c->>'id' ~ '^[0-9]+$' limit 1;
        if aid is not null then
          select h.status, h.content into st, body from http(('GET',
            format('https://%s.api.blizzard.com/data/wow/achievement-category/%s?namespace=static-forever-%s&locale=en_US', region, aid, region), hdr, null, null)::http_request) h;
          if st = 200 then
            j := coalesce(body::jsonb->'achievements', '[]'::jsonb);
            for aid in select (x->>'id')::bigint from jsonb_array_elements(j) x
                       where x->>'name' like '%Spelunker' and x->>'id' ~ '^[0-9]+$' and not exists (select 1 from bnet_ach b where b.id = (x->>'id')::bigint) loop
              select h.status, h.content into st, body from http(('GET',
                format('https://%s.api.blizzard.com/data/wow/achievement/%s?namespace=static-forever-%s&locale=en_US', region, aid, region), hdr, null, null)::http_request) h;
              continue when st <> 200;
              insert into bnet_ach (id, name, crit, ord)
              select aid, body::jsonb->>'name', coalesce(jsonb_object_agg(c.v->>'id', c.v->'description'), '{}'::jsonb), coalesce(jsonb_agg(c.v->'description' order by c.n), '[]'::jsonb)
              from jsonb_array_elements(case when jsonb_typeof(body::jsonb->'criteria'->'child_criteria') = 'array' then body::jsonb->'criteria'->'child_criteria' else '[]'::jsonb end)
                   with ordinality c(v, n)
              where c.v->>'id' is not null and coalesce(c.v->>'description', '') <> ''
              having body::jsonb->>'name' is not null
              on conflict (id) do nothing;
            end loop;
          end if;
        end if;
      end if;
    end if;
    -- the same achievement exists in several copies with the same dungeons: keep the first copy of each name
    insert into docs (coll, id, data)
    select 'guild', 'dungeons', jsonb_build_object('at', now_ms, 'list', coalesce(jsonb_agg(jsonb_build_array(d.v, f.name) order by f.id, d.n), '[]'::jsonb))
    from (select distinct on (name) id, name, ord from bnet_ach order by name, id) f, jsonb_array_elements(f.ord) with ordinality d(v, n)
    having count(*) > 0
    on conflict (coll, id) do update set data = excluded.data, updated_at = now()
    where docs.data->'list' is distinct from excluded.data->'list';
  exception when others then
    raise warning 'guild_sync: dungeon list skipped: %', sqlerrm;
  end;
  -- Levels taken from the profiles above
  update docs set data = jsonb_set(data, '{members}', members), updated_at = now()
  where coll = 'guild' and id = 'roster' and data->'members' is distinct from members;
  update docs set data = jsonb_set(data, '{lv}', lv), updated_at = now()
  where coll = 'glevels' and id = to_char(now() at time zone 'Europe/Paris', 'YYYY-MM-DD') and data->'lv' is distinct from lv;
  -- Quest progress per zone (the zone lists themselves are loaded by guild_zones_fill every 5 minutes until complete).
  begin
    perform guild_zones_publish();
  exception when others then
    raise warning 'guild_sync: zones skipped: %', sqlerrm;
  end;
  -- Recipes. Never allowed to break the rest of the sync.
  begin
    -- 1. Categories: one catalogue request per profession, once.
    for pk in select e.key from jsonb_each(ptiers) e where not exists (select 1 from bnet_prof_cat c where c.prof = e.key) loop
      select h.status, h.content into st, body from http(('GET',
        format('https://%s.api.blizzard.com/data/wow/profession/%s/skill-tier/%s?namespace=static-forever-%s&locale=en_US', region, ptiers->pk->>0, ptiers->pk->>1, region),
        hdr, null, null)::http_request) h;
      continue when st <> 200;
      insert into bnet_recipes (id, prof, name, cat)
      select distinct on ((x->>'id')::bigint) (x->>'id')::bigint, pk, x->>'name', c->>'name'
      from jsonb_array_elements(coalesce(body::jsonb->'categories', '[]'::jsonb)) c, jsonb_array_elements(coalesce(c->'recipes', '[]'::jsonb)) x
      where x->>'id' ~ '^[0-9]+$' and coalesce(x->>'name', '') <> ''
      on conflict (id) do update set cat = excluded.cat;
      insert into bnet_prof_cat (prof) values (pk) on conflict (prof) do update set at = now();
    end loop;
    -- 2. Details, icons and item tooltips are loaded by guild_recipes_fill every 5 minutes. Here it gets only a few
    --    seconds, mostly to publish the lists: a longer sync times out when run by hand from the SQL Editor.
    perform guild_recipes_fill(5);
    perform src_ok(array['recipes']);
  exception when others then
    raise warning 'guild_sync: recipes skipped: %', sqlerrm;
  end;
  -- Profession skills of the day, for the "Профессии по дням" charts: glevels/{day}.pr = {slug: {Profession: skill}}
  update docs set updated_at = now(), data = data || jsonb_build_object('pr', coalesce((
    select jsonb_object_agg(d.id, (select jsonb_object_agg(e.key, e.value->'s') from jsonb_each(d.data->'profs') e))
    from docs d where d.coll = 'gchars' and members ? d.id and jsonb_typeof(d.data->'profs') = 'object' and d.data->'profs' <> '{}'::jsonb), '{}'::jsonb))
  where coll = 'glevels' and id = to_char(now() at time zone 'Europe/Paris', 'YYYY-MM-DD');
  -- PvP of the day, for the "PvP" tab: glevels/{day}.hk = {slug: honorable kills so far}, .pd = {slug: deaths from other players so far}
  -- 2026-11-16: also .il = {slug: equipped item level} and .dt = {slug: all deaths so far}, for the day-by-day table,
  -- and .bk = {slug: {"Boss Kills (Dungeon)": kills so far}}, the game's dungeon boss counters, for the card's progress tab;
  -- .qd = {slug: completed quests} and .rp = {slug: {faction: reputation raw total}} likewise
  update docs set updated_at = now(), data = data || jsonb_build_object(
    'qd', coalesce((select jsonb_object_agg(d.id, d.data->'q'->'done') from docs d
                    where d.coll = 'gchars' and members ? d.id and jsonb_typeof(d.data->'q'->'done') = 'number'), '{}'::jsonb),
    'rp', coalesce((select jsonb_object_agg(x.id, x.k) from (
                      select d.id, jsonb_object_agg(e->>0, e->5) k from docs d, jsonb_array_elements(d.data->'reps') e
                      where d.coll = 'gchars' and members ? d.id and jsonb_typeof(d.data->'reps') = 'array' and jsonb_typeof(e->5) = 'number'
                      group by d.id) x), '{}'::jsonb),
    'bk', coalesce((select jsonb_object_agg(x.id, x.k) from (
                      select d.id, jsonb_object_agg(e->>1, e->2) k from docs d, jsonb_array_elements(d.data->'ast') e
                      where d.coll = 'gchars' and members ? d.id and jsonb_typeof(d.data->'ast') = 'array'
                        and e->>0 = 'Dungeons & Raids / Boss Kills' and jsonb_typeof(e->2) = 'number'
                      group by d.id) x), '{}'::jsonb),
    'il', coalesce((select jsonb_object_agg(d.id, d.data->'ilvl') from docs d
                    where d.coll = 'gchars' and members ? d.id and jsonb_typeof(d.data->'ilvl') = 'number'), '{}'::jsonb),
    'dt', coalesce((select jsonb_object_agg(d.id, e->2) from docs d, jsonb_array_elements(d.data->'ast') e
                    where d.coll = 'gchars' and members ? d.id and jsonb_typeof(d.data->'ast') = 'array'
                      and e->>1 = 'Total deaths' and jsonb_typeof(e->2) = 'number'), '{}'::jsonb),
    'hk', coalesce((select jsonb_object_agg(d.id, d.data->'pvp'->'hk') from docs d
                    where d.coll = 'gchars' and members ? d.id and jsonb_typeof(d.data->'pvp'->'hk') = 'number'), '{}'::jsonb),
    'pd', coalesce((select jsonb_object_agg(d.id, e->2) from docs d, jsonb_array_elements(d.data->'ast') e
                    where d.coll = 'gchars' and members ? d.id and jsonb_typeof(d.data->'ast') = 'array'
                      and e->>1 = 'Total deaths from other players' and jsonb_typeof(e->2) = 'number'), '{}'::jsonb))
  where coll = 'glevels' and id = to_char(now() at time zone 'Europe/Paris', 'YYYY-MM-DD');
  -- 2026-11-20: talent trees from Wowhead, at most once a week. Never allowed to break the sync.
  begin
    if not exists (select 1 from docs where coll = 'gtalents' and id = 'forever' and updated_at > now() - interval '7 days') then
      perform talents_import();
    end if;
  exception when others then
    raise warning 'guild_sync: talents skipped: %', sqlerrm;
  end;
  -- 2026-11-20: characters outside the guild (streamers, friends) for the comparison page. Never allowed to break the sync.
  begin
    perform watch_sync();
  exception when others then
    raise warning 'guild_sync: watched characters skipped: %', sqlerrm;
  end;
  perform src_ok(array['roster', 'levels'] || case when sheets > 0 then array['chars'] else '{}'::text[] end);
  return jsonb_build_object('members', (select count(*) from jsonb_object_keys(members)), 'sheets', sheets, 'at', now_ms,
    'recipes_to_load', (select count(*) from bnet_recipes b where (b.detail is null or b.icon is null or b.item is null) and b.id in (
      select (e.value #>> '{}')::bigint from docs d, jsonb_each(d.data->'r') p, jsonb_array_elements(p.value) e
      where d.coll = 'grecipes' and members ? d.id)));
end $$;
revoke execute on function public.guild_sync() from public, anon, authenticated;

-- Loads what is still missing for the recipes guild members know, for at most p_seconds, then publishes gcat/{Profession}.
-- 2026-11-18: also every other recipe in the catalogue of a profession someone in the guild has (cat is set for those),
-- for the "not learned yet" list; the known ones are loaded first.
-- Three kinds of request, in this order: recipe details (reagents, description), recipe icons, crafted item tooltips.
-- Does nothing (and makes no request) when everything is loaded. Returns how many recipes still miss something.
create or replace function public.guild_recipes_fill(p_seconds int default 40)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare cid text; sec text; region text; st int; body text; hdr http_header[]; members jsonb; known bigint[]; rid bigint; iid bigint;
        rd jsonb; t0 timestamptz := clock_timestamp(); lim interval := make_interval(secs => greatest(1, least(coalesce(p_seconds, 40), 50)));
        now_ms numeric := floor(extract(epoch from clock_timestamp()) * 1000); todo int; miss boolean;
begin
  if not pg_try_advisory_xact_lock(4273001) then return jsonb_build_object('busy', true); end if;  -- one loader at a time
  select data->'members' into members from docs where coll = 'guild' and id = 'roster';
  select array_agg(distinct (e.value #>> '{}')::bigint) into known
  from docs d, jsonb_each(d.data->'r') p, jsonb_array_elements(p.value) e
  where d.coll = 'grecipes' and members ? d.id;
  select count(*) into todo from bnet_recipes b where (b.id = any(known) or b.cat is not null) and (b.detail is null or b.icon is null or b.item is null
    or b.at < now() - interval '1 day' or b.item_at < now() - interval '1 day');
  if coalesce(todo, 0) > 0 then
    select v into cid from bnet_config where k = 'client_id';
    select v into sec from bnet_config where k = 'client_secret';
    if coalesce(cid, '') = '' or coalesce(sec, '') = '' then raise exception 'bnet_config: client_id / client_secret are not set'; end if;
    region := coalesce((select v from bnet_config where k = 'region'), 'eu');
    if region !~ '^[a-z]{2}$' then raise exception 'bnet_config: bad region'; end if;
    perform http_set_curlopt('CURLOPT_TIMEOUT', '20');
    select h.status, h.content into st, body from http(('POST', 'https://oauth.battle.net/token',
      array[http_header('Authorization', 'Basic ' || replace(encode(convert_to(cid || ':' || sec, 'utf8'), 'base64'), E'\n', ''))],
      'application/x-www-form-urlencoded', 'grant_type=client_credentials')::http_request) h;
    if st <> 200 then raise exception 'battle.net token: HTTP %', st; end if;
    hdr := array[http_header('Authorization', 'Bearer ' || (body::jsonb->>'access_token'))];
    -- 1. recipe details
    -- stale rows (daily refresh) get at most half of the time; a failed or 404 refresh keeps what is stored
    for rid, miss in select b.id, b.detail is null from bnet_recipes b where (b.id = any(known) or b.cat is not null) and (b.detail is null or b.at < now() - interval '1 day')
               order by (b.detail is null) desc, (b.id = any(known)) desc nulls last, b.at, b.id loop
      exit when clock_timestamp() - t0 > case when miss then lim else lim / 2 end;
      select h.status, h.content into st, body from http(('GET',
        format('https://%s.api.blizzard.com/data/wow/recipe/%s?namespace=static-forever-%s&locale=en_US', region, rid, region), hdr, null, null)::http_request) h;
      if st not in (200, 404) or (st = 404 and not miss) then
        update bnet_recipes set at = case when st = 404 then now() else now() - interval '23 hours' end where id = rid;
        continue;
      end if;
      rd := case when st = 200 then body::jsonb else '{}'::jsonb end;
      update bnet_recipes set
        detail = jsonb_strip_nulls(jsonb_build_object('v', 2, 'i', rd->'crafted_item'->'name', 'iid', rd->'crafted_item'->'id',
          'q', rd->'crafted_quantity'->'value', 'ds', nullif(rd->>'description', ''),
          're', (select jsonb_agg(jsonb_build_array(g->'reagent'->'name', g->'quantity')) from jsonb_array_elements(coalesce(rd->'reagents', '[]'::jsonb)) g))),
        item = case when rd->'crafted_item'->>'id' ~ '^[0-9]+$' then item else '{}'::jsonb end,  -- nothing crafted (an enchant): no item tooltip to fetch
        at = now()
      where id = rid;
    end loop;
    -- 2. recipe icons
    for rid in select b.id from bnet_recipes b where (b.id = any(known) or b.cat is not null) and b.icon is null order by (b.id = any(known)) desc nulls last, b.id loop
      exit when clock_timestamp() - t0 > lim;
      select h.status, h.content into st, body from http(('GET',
        format('https://%s.api.blizzard.com/data/wow/media/recipe/%s?namespace=static-forever-%s', region, rid, region), hdr, null, null)::http_request) h;
      continue when st not in (200, 404);
      update bnet_recipes set icon = case when st = 200 then coalesce((
        select a->>'value' from jsonb_array_elements(coalesce(body::jsonb->'assets', '[]'::jsonb)) a where a->>'key' = 'icon' limit 1), '') else '' end
      where id = rid;
    end loop;
    -- 3. tooltip of the crafted item (the same lines as on the character sheet)
    for rid, iid, miss in select b.id, (b.detail->>'iid')::bigint, b.item is null from bnet_recipes b
                    where (b.id = any(known) or b.cat is not null) and (b.item is null or b.item_at < now() - interval '1 day') and b.detail->>'iid' ~ '^[0-9]+$'
                    order by (b.item is null) desc, (b.id = any(known)) desc nulls last, b.item_at, b.id loop
      exit when clock_timestamp() - t0 > case when miss then lim else lim / 2 end;
      select h.status, h.content into st, body from http(('GET',
        format('https://%s.api.blizzard.com/data/wow/item/%s?namespace=static-forever-%s&locale=en_US', region, iid, region), hdr, null, null)::http_request) h;
      if st not in (200, 404) then update bnet_recipes set item_at = now() - interval '23 hours' where id = rid; continue; end if;
      rd := case when st = 200 then body::jsonb->'preview_item' else null end;
      update bnet_recipes set item = case when jsonb_typeof(rd) = 'object' then jsonb_strip_nulls(jsonb_build_object(
        'iq', rd->'quality'->'type', 'il', coalesce(rd->'level'->'value', body::jsonb->'level'), 'tip', bnet_item_tip(rd))) else coalesce(item, '{}'::jsonb) end,
        item_at = now()
      where id = rid;
    end loop;
  end if;
  -- publish one row per profession with everything the guild can craft
  insert into docs (coll, id, data)
  select 'gcat', b.prof, jsonb_build_object('at', now_ms, 'r', jsonb_object_agg(b.id::text,
    jsonb_strip_nulls(jsonb_build_object('n', b.name, 'c', b.cat, 'icon', nullif(b.icon, ''), 'ok', case when b.detail is not null then true end))
      || (coalesce(b.detail, '{}'::jsonb) - 'v') || coalesce(b.item, '{}'::jsonb)))
  from bnet_recipes b where b.id = any(known) or b.cat is not null
  group by b.prof
  on conflict (coll, id) do update set data = excluded.data, updated_at = now()
  where docs.data->'r' is distinct from excluded.data->'r';  -- an idle run rewrites nothing
  return jsonb_build_object('recipes_to_load', (select count(*) from bnet_recipes b
    where (b.id = any(known) or b.cat is not null) and (b.detail is null or b.icon is null or b.item is null)));
end $$;
revoke execute on function public.guild_recipes_fill(int) from public, anon, authenticated;
select cron.schedule('guild-recipes', '*/5 * * * *', 'select public.guild_recipes_fill(40)');

select cron.schedule('guild-zones', '*/5 * * * *', 'select public.guild_zones_fill(30)');

-- 2026-11-17: achievements on the character card with icon, category, description and points.
-- Hidden caches, filled by guild_ach_fill every 5 minutes, one request per achievement / category / icon:
--   bnet_ach_info  info: null = not fetched yet, {} = Blizzard has none, else {d: description, p: points, c: category id}
--                  icon: null = not fetched yet, '' = none
--   bnet_ach_cat   category name and its parent's name ('' = Blizzard has none)
-- What the page reads: guild/achinfo {at, a: {achievement id: {d, p, c: "Parent / Category", icon}}}
--   for every achievement a guild character has.
create table if not exists public.bnet_ach_info (id bigint primary key, info jsonb, icon text);
alter table public.bnet_ach_info add column if not exists at timestamptz not null default now();  -- 2026-11-22: daily refresh of info
create table if not exists public.bnet_ach_cat (id bigint primary key, name text not null, parent text);
alter table public.bnet_ach_info enable row level security;
alter table public.bnet_ach_cat enable row level security;
revoke all on public.bnet_ach_info, public.bnet_ach_cat from anon, authenticated;
create or replace function public.guild_ach_fill(p_seconds int default 30)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare cid text; sec text; region text; st int; body text; hdr http_header[]; aid bigint; j jsonb; members jsonb;
        t0 timestamptz := clock_timestamp(); lim interval := make_interval(secs => greatest(1, least(coalesce(p_seconds, 30), 50)));
        now_ms numeric := floor(extract(epoch from clock_timestamp()) * 1000);
begin
  if not pg_try_advisory_xact_lock(4273003) then return jsonb_build_object('busy', true); end if;
  select data->'members' into members from docs where coll = 'guild' and id = 'roster';
  insert into bnet_ach_info (id)
  select distinct (e->>2)::bigint from docs d, jsonb_array_elements(case when jsonb_typeof(d.data->'ach') = 'array' then d.data->'ach' else '[]'::jsonb end) e
  where d.coll = 'gchars' and members ? d.id and e->>2 ~ '^[0-9]+$'
  on conflict (id) do nothing;
  if exists (select 1 from bnet_ach_info i where i.info is null or i.icon is null or i.at < now() - interval '1 day'
             or (i.info->>'c' ~ '^[0-9]+$' and not exists (select 1 from bnet_ach_cat c where c.id = (i.info->>'c')::bigint))) then
    select v into cid from bnet_config where k = 'client_id';
    select v into sec from bnet_config where k = 'client_secret';
    if coalesce(cid, '') = '' or coalesce(sec, '') = '' then raise exception 'bnet_config: client_id / client_secret are not set'; end if;
    region := coalesce((select v from bnet_config where k = 'region'), 'eu');
    if region !~ '^[a-z]{2}$' then raise exception 'bnet_config: bad region'; end if;
    perform http_set_curlopt('CURLOPT_TIMEOUT', '20');
    select h.status, h.content into st, body from http(('POST', 'https://oauth.battle.net/token',
      array[http_header('Authorization', 'Basic ' || replace(encode(convert_to(cid || ':' || sec, 'utf8'), 'base64'), E'\n', ''))],
      'application/x-www-form-urlencoded', 'grant_type=client_credentials')::http_request) h;
    if st <> 200 then raise exception 'battle.net token: HTTP %', st; end if;
    hdr := array[http_header('Authorization', 'Bearer ' || (body::jsonb->>'access_token'))];
    -- 1. description, points, category
    declare miss boolean; begin
    for aid, miss in select i.id, i.info is null from bnet_ach_info i where i.info is null or i.at < now() - interval '1 day' order by (i.info is null) desc, i.at, i.id loop
      exit when clock_timestamp() - t0 > case when miss then lim else lim / 2 end;
      select h.status, h.content into st, body from http(('GET',
        format('https://%s.api.blizzard.com/data/wow/achievement/%s?namespace=static-forever-%s&locale=en_US', region, aid, region), hdr, null, null)::http_request) h;
      if st not in (200, 404) or (st = 404 and not miss) then
        update bnet_ach_info set at = case when st = 404 then now() else now() - interval '23 hours' end where id = aid;
        continue;
      end if;
      j := case when st = 200 then body::jsonb else '{}'::jsonb end;
      update bnet_ach_info set info = jsonb_strip_nulls(jsonb_build_object('d', nullif(j->>'description', ''),
        'p', case when jsonb_typeof(j->'points') = 'number' then j->'points' end,
        'c', case when j->'category'->>'id' ~ '^[0-9]+$' then j->'category'->'id' end)), at = now() where id = aid;
    end loop;
    end;
    -- 2. categories, with the parent's name
    for aid in select distinct (i.info->>'c')::bigint from bnet_ach_info i
               where i.info->>'c' ~ '^[0-9]+$' and not exists (select 1 from bnet_ach_cat c where c.id = (i.info->>'c')::bigint) loop
      exit when clock_timestamp() - t0 > lim;
      select h.status, h.content into st, body from http(('GET',
        format('https://%s.api.blizzard.com/data/wow/achievement-category/%s?namespace=static-forever-%s&locale=en_US', region, aid, region), hdr, null, null)::http_request) h;
      continue when st not in (200, 404);
      j := case when st = 200 then body::jsonb else '{}'::jsonb end;
      insert into bnet_ach_cat (id, name, parent) values (aid, coalesce(j->>'name', ''), nullif(j->'parent_category'->>'name', ''))
      on conflict (id) do nothing;
    end loop;
    -- 3. icons
    for aid in select i.id from bnet_ach_info i where i.icon is null order by i.id loop
      exit when clock_timestamp() - t0 > lim;
      select h.status, h.content into st, body from http(('GET',
        format('https://%s.api.blizzard.com/data/wow/media/achievement/%s?namespace=static-forever-%s', region, aid, region), hdr, null, null)::http_request) h;
      continue when st not in (200, 404);
      update bnet_ach_info set icon = case when st = 200 then coalesce((
        select a->>'value' from jsonb_array_elements(coalesce(body::jsonb->'assets', '[]'::jsonb)) a where a->>'key' = 'icon' limit 1), '') else '' end
      where id = aid;
    end loop;
  end if;
  insert into docs (coll, id, data)
  select 'guild', 'achinfo', jsonb_build_object('at', now_ms, 'a', coalesce(jsonb_object_agg(i.id::text, jsonb_strip_nulls(jsonb_build_object(
    'd', i.info->'d', 'p', i.info->'p', 'c', case when c.name <> '' then concat_ws(' / ', c.parent, c.name) end, 'icon', nullif(i.icon, '')))), '{}'::jsonb))
  from bnet_ach_info i left join bnet_ach_cat c on c.id::text = i.info->>'c'
  where i.info is not null
  on conflict (coll, id) do update set data = excluded.data, updated_at = now()
  where docs.data->'a' is distinct from excluded.data->'a';  -- an idle run rewrites nothing
  return jsonb_build_object('to_load', (select count(*) from bnet_ach_info i where i.info is null or i.icon is null));
end $$;
revoke execute on function public.guild_ach_fill(int) from public, anon, authenticated;
select cron.schedule('guild-ach', '*/5 * * * *', 'select public.guild_ach_fill(30)');

-- 2026-11-20: characters outside the guild to compare with (streamers, friends), any region. Added and removed by an admin
-- from the comparison page (watch_add / watch_del); refreshed hourly by watch_sync(), which guild_sync() calls at the end.
-- Hidden list: bnet_watch (id = "<region>.<slug>"). What the page reads (read-only, not in patch_doc's allow-list):
--   wchars/{region}.{slug}  {at, label, region, name, surname, level, cls, race, faction, ilvl, avatar,
--                            items: {SLOT: {name, q, lvl, tip: [[inventory type]]}} (enough for GearScore),
--                            st, pvp: {hk, rank}, profs, ast, achn (achievements done), q: {done},
--                            hist: {YYYY-MM-DD: {lv, il, qd, hk, dt}} (Central European day, last 120 days), deleted}
create table if not exists public.bnet_watch (
  id text primary key, slug text not null, region text not null, label text not null default '', added timestamptz not null default now());
alter table public.bnet_watch enable row level security;
revoke all on public.bnet_watch from anon, authenticated;

create or replace function public.bnet_token() returns text
language plpgsql security definer set search_path = public, extensions as $$
declare cid text; sec text; st int; body text;
begin
  select v into cid from bnet_config where k = 'client_id';
  select v into sec from bnet_config where k = 'client_secret';
  if coalesce(cid, '') = '' or coalesce(sec, '') = '' then raise exception 'bnet_config: client_id / client_secret are not set'; end if;
  perform http_set_curlopt('CURLOPT_TIMEOUT', '20');
  select h.status, h.content into st, body from http(('POST', 'https://oauth.battle.net/token',
    array[http_header('Authorization', 'Basic ' || replace(encode(convert_to(cid || ':' || sec, 'utf8'), 'base64'), E'\n', ''))],
    'application/x-www-form-urlencoded', 'grant_type=client_credentials')::http_request) h;
  if st <> 200 then raise exception 'battle.net token: HTTP %', st; end if;
  return body::jsonb->>'access_token';
end $$;
revoke execute on function public.bnet_token() from public, anon, authenticated;

-- One watched character: profile and the parts the comparison shows. Each part keeps its previous value when its request fails.
drop function if exists public.watch_fetch(text, text);  -- 2026-11-20: gained p_icons and p_full
drop function if exists public.watch_fetch(text, text, int);
create or replace function public.watch_fetch(p_id text, p_tok text default null, p_icons int default 40, p_full boolean default true)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare w public.bnet_watch; hdr http_header[]; base text; q text; st int; body text; pr jsonb; old jsonb; j jsonb; d jsonb;
        items jsonb; stt jsonb; pvp jsonb; profs jsonb; ast jsonb; achn jsonb; qdone jsonb; avatar jsonb; hist jsonb;
        eq jsonb; img jsonb; spz jsonb; reps jsonb; ach jsonb; mid bigint; icons_left int := greatest(0, coalesce(p_icons, 40));
        cz jsonb; mit jsonb; wh_left int := 20;
        whdr http_header[] := array[http_header('User-Agent', 'KuteExpats guild site (+https://kirillyoutopia.github.io/forever-planner/)')];
        day text := to_char(now() at time zone 'Europe/Paris', 'YYYY-MM-DD'); now_ms numeric := floor(extract(epoch from clock_timestamp()) * 1000);
begin
  select * into w from bnet_watch where id = p_id;
  if not found then return null; end if;
  hdr := array[http_header('Authorization', 'Bearer ' || coalesce(p_tok, bnet_token()))];
  perform http_set_curlopt('CURLOPT_TIMEOUT', '20');
  base := format('https://%s.api.blizzard.com/profile/wow/character/%s', w.region, urlencode(w.slug));
  q := format('?namespace=profile-forever-%s&locale=en_US', w.region);
  select h.status, h.content into st, body from http(('GET', base || q, hdr, null, null)::http_request) h;
  if st = 404 then raise exception 'character not found'; end if;
  if st <> 200 then raise exception 'profile: HTTP %', st; end if;
  pr := body::jsonb;
  select data into old from docs where coll = 'wchars' and id = p_id;
  items := old->'items'; stt := old->'st'; pvp := old->'pvp'; profs := old->'profs'; ast := old->'ast'; achn := old->'achn'; qdone := old->'q'->'done'; avatar := old->'avatar';
  img := old->'img'; reps := old->'reps'; ach := old->'ach'; spz := null; cz := old->'mdl'->'cz'; mit := old->'mdl'->'it';
  -- p_full = false (watch_add, which must stay short): only the profile above and the pictures below; the rest comes with the next hourly sync
  if p_full then
  -- equipment like a guild sheet: icon (cached in bnet_icons, at most 40 new ones per run) and the tooltip lines
  select h.status, h.content into st, body from http(('GET', base || '/equipment' || q, hdr, null, null)::http_request) h;
  if st = 200 then
    eq := body::jsonb;
    for mid in select distinct (i->'media'->>'id')::bigint from jsonb_array_elements(coalesce(eq->'equipped_items', '[]'::jsonb)) i
               where i->'media'->>'id' ~ '^[0-9]+$' and not exists (select 1 from bnet_icons b where b.id = (i->'media'->>'id')::bigint) loop
      exit when icons_left <= 0;
      icons_left := icons_left - 1;
      select h.status, h.content into st, body from http(('GET',
        format('https://%s.api.blizzard.com/data/wow/media/item/%s?namespace=static-forever-%s', w.region, mid, w.region), hdr, null, null)::http_request) h;
      if st in (200, 404) then
        insert into bnet_icons (id, icon) values (mid, coalesce((select a->>'value' from jsonb_array_elements(
          case when st = 200 then body::jsonb->'assets' else '[]'::jsonb end) a where a->>'key' = 'icon' limit 1), ''))
        on conflict (id) do nothing;
      end if;
    end loop;
    -- 2026-12-16: 3D model, the same as guild_sync (mdl {cz, it}); at most 20 new Wowhead lookups per character and run
    begin
      select h.status, h.content into st, body from http(('GET', base || '/appearance' || q, hdr, null, null)::http_request) h;
      if st = 200 and jsonb_typeof(body::jsonb->'customizations') = 'array' then
        select coalesce(jsonb_agg(jsonb_build_object('optionId', (x->'option'->>'id')::int, 'choiceId', (x->'choice'->>'id')::int)), '[]'::jsonb) into cz
        from jsonb_array_elements(body::jsonb->'customizations') x where x->'option'->>'id' ~ '^[0-9]+$' and x->'choice'->>'id' ~ '^[0-9]+$';
      end if;
      for mid in select distinct (i->'item'->>'id')::bigint from jsonb_array_elements(coalesce(eq->'equipped_items', '[]'::jsonb)) i
                 where i->'item'->>'id' ~ '^[0-9]+$' and not exists (select 1 from bnet_display b where b.id = (i->'item'->>'id')::bigint) loop
        exit when wh_left <= 0;
        wh_left := wh_left - 1;
        select h.status, h.content into st, body from http(('GET', format('https://www.wowhead.com/forever/item=%s&xml', mid), whdr, null, null)::http_request) h;
        continue when st <> 200 or body !~ '<wowhead>';
        insert into bnet_display (id, disp, inv, v)
        values (mid, coalesce(substring(body from 'displayId="([0-9]+)"')::int, 0),
                coalesce(substring(body from '"slotbak":([0-9]+)')::int, substring(body from '<inventorySlot id="([0-9]+)"')::int, 0), 2)
        on conflict (id) do nothing;
      end loop;
      select coalesce(jsonb_agg(jsonb_build_array(case when b.inv = 13 and i->'slot'->>'type' = 'OFF_HAND' then 22 when b.inv = 13 then 21 else b.inv end, b.disp)
                                order by b.inv), '[]'::jsonb) into mit
      from jsonb_array_elements(coalesce(eq->'equipped_items', '[]'::jsonb)) i join bnet_display b on b.id = (i->'item'->>'id')::bigint
      where b.disp > 0 and b.inv not in (0, 2, 11, 12, 15, 18, 24, 25, 26, 28);
    exception when others then
      raise warning 'watch_fetch: % model skipped: %', p_id, sqlerrm;
    end;
    begin  -- 2026-12-01: item levels, see bnet_item_lvl; a failure here must not cost the rest of the sheet
      perform bnet_item_lvl_fill(w.region, hdr, array(select (i->'item'->>'id')::bigint from jsonb_array_elements(coalesce(eq->'equipped_items', '[]'::jsonb)) i
                                      where i->'item'->>'id' ~ '^[0-9]+$'), 10);
    exception when others then raise warning 'item levels skipped: %', sqlerrm;
    end;
    select coalesce(jsonb_object_agg(i->'slot'->>'type', jsonb_strip_nulls(jsonb_build_object(
             'id', i->'item'->'id', 'name', i->'name', 'q', i->'quality'->'type', 'lvl', coalesce(i->'level'->'value', to_jsonb(nullif(l.lvl, 0))), 'icon', nullif(b.icon, ''), 'tip', bnet_item_tip(i),
             'en', (select string_agg(regexp_replace(x->>'display_string', '^Enchanted: ', ''), '; ')
                    from jsonb_array_elements(case when jsonb_typeof(i->'enchantments') = 'array' then i->'enchantments' else '[]'::jsonb end) x
                    where x->'enchantment_slot'->>'type' = 'PERMANENT' and coalesce(x->>'display_string', '') <> '')))), '{}'::jsonb)
      into items
    from jsonb_array_elements(coalesce(eq->'equipped_items', '[]'::jsonb)) i
    left join bnet_icons b on b.id = (i->'media'->>'id')::bigint
    left join bnet_item_lvl l on l.id = (i->'item'->>'id')::bigint
    where i->'slot'->>'type' is not null;
  end if;
  -- talents: points per tree (sp / sp2) and learned talents (tl / tl2), as for the guild
  select h.status, h.content into st, body from http(('GET', base || '/specializations' || q, hdr, null, null)::http_request) h;
  if st = 200 then
    select jsonb_object_agg(case when (g->>'is_active')::boolean then 'sp' else 'sp2' end, (
             select coalesce(jsonb_agg(jsonb_build_array(t->'specialization'->'name', coalesce(t->'spent_points', '0'::jsonb))
                                       order by (t->>'spent_points')::numeric desc nulls last, t->'specialization'->>'name'), '[]'::jsonb)
             from jsonb_array_elements(case when jsonb_typeof(g->'specializations') = 'array' then g->'specializations' else '[]'::jsonb end) t
             where t->'specialization'->>'name' is not null))
      into spz
    from jsonb_array_elements(case when jsonb_typeof(body::jsonb->'specialization_groups') = 'array' then body::jsonb->'specialization_groups' else '[]'::jsonb end) g;
    spz := coalesce(spz, '{}'::jsonb) || bnet_talents(body::jsonb);
  end if;
  select h.status, h.content into st, body from http(('GET', base || '/reputations' || q, hdr, null, null)::http_request) h;
  if st = 200 then
    select coalesce(jsonb_agg(jsonb_build_array(x->'faction'->'name', x->'standing'->'name', x->'standing'->'value', x->'standing'->'max', x->'standing'->'tier', x->'standing'->'raw')
             order by (x->'standing'->>'raw')::numeric desc nulls last, x->'faction'->>'name'), '[]'::jsonb)
      into reps
    from jsonb_array_elements(case when jsonb_typeof(body::jsonb->'reputations') = 'array' then body::jsonb->'reputations' else '[]'::jsonb end) x
    where x->'faction'->>'name' is not null;
  end if;
  select h.status, h.content into st, body from http(('GET', base || '/statistics' || q, hdr, null, null)::http_request) h;
  if st = 200 then
    j := body::jsonb;
    stt := jsonb_strip_nulls(jsonb_build_object('hp', j->'health', 'pw', j->'power', 'pt', j->'power_type'->'name',
      'str', j->'strength'->'effective', 'agi', j->'agility'->'effective', 'sta', j->'stamina'->'effective',
      'int', j->'intellect'->'effective', 'spi', j->'spirit'->'effective', 'arm', j->'armor'->'effective',
      'ap', j->'attack_power', 'sp', j->'spell_power', 'mc', round((j->'melee_crit'->>'value')::numeric, 2),
      'sc', round((j->'spell_crit'->>'value')::numeric, 2), 'dg', round((j->'dodge'->>'value')::numeric, 2)));
  end if;
  select h.status, h.content into st, body from http(('GET', base || '/pvp-summary' || q, hdr, null, null)::http_request) h;
  if st = 200 then pvp := jsonb_strip_nulls(jsonb_build_object('hk', body::jsonb->'honorable_kills', 'rank', body::jsonb->'pvp_rank')); end if;
  select h.status, h.content into st, body from http(('GET', base || '/achievements/statistics' || q, hdr, null, null)::http_request) h;
  if st = 200 then
    j := case when jsonb_typeof(body::jsonb->'categories') = 'array' then body::jsonb->'categories' else '[]'::jsonb end;
    select coalesce(jsonb_agg(jsonb_build_array(t.cat, t.v->'name', t.v->'quantity', coalesce(t.v->'description', '""'::jsonb)) order by t.o), '[]'::jsonb)
      into ast
    from (
      select c.v->>'name' cat, x.v, c.n * 1000000 + x.n o
      from jsonb_array_elements(j) with ordinality c(v, n),
           jsonb_array_elements(case when jsonb_typeof(c.v->'statistics') = 'array' then c.v->'statistics' else '[]'::jsonb end) with ordinality x(v, n)
      union all
      select (c.v->>'name') || ' / ' || (sc.v->>'name'), x.v, c.n * 1000000 + sc.n * 1000 + x.n
      from jsonb_array_elements(j) with ordinality c(v, n),
           jsonb_array_elements(case when jsonb_typeof(c.v->'sub_categories') = 'array' then c.v->'sub_categories' else '[]'::jsonb end) with ordinality sc(v, n),
           jsonb_array_elements(case when jsonb_typeof(sc.v->'statistics') = 'array' then sc.v->'statistics' else '[]'::jsonb end) with ordinality x(v, n)
    ) t where t.v->>'name' is not null;
  end if;
  select h.status, h.content into st, body from http(('GET', base || '/achievements' || q, hdr, null, null)::http_request) h;
  if st = 200 then
    select coalesce(jsonb_agg(jsonb_build_array(x->'achievement'->'name', x->'completed_timestamp', x->'achievement'->'id') order by (x->>'completed_timestamp')::numeric), '[]'::jsonb)
      into ach
    from jsonb_array_elements(case when jsonb_typeof(body::jsonb->'achievements') = 'array' then body::jsonb->'achievements' else '[]'::jsonb end) x
    where jsonb_typeof(x->'completed_timestamp') = 'number' and x->'achievement'->>'name' is not null;
    achn := to_jsonb(jsonb_array_length(ach));
  end if;
  select h.status, h.content into st, body from http(('GET', base || '/quests/completed' || q, hdr, null, null)::http_request) h;
  if st = 200 then qdone := to_jsonb(jsonb_array_length(case when jsonb_typeof(body::jsonb->'quests') = 'array' then body::jsonb->'quests' else '[]'::jsonb end)); end if;
  select h.status, h.content into st, body from http(('GET', base || '/professions' || q, hdr, null, null)::http_request) h;
  if st = 200 then
    select coalesce(jsonb_object_agg(x->'profession'->>'name', jsonb_build_object(
             's', coalesce(x->'tiers'->0->'skill_points', '0'::jsonb), 'max', coalesce(x->'tiers'->0->'max_skill_points', '0'::jsonb))), '{}'::jsonb)
      into profs
    from jsonb_array_elements(coalesce(body::jsonb->'primaries', '[]'::jsonb) || coalesce(body::jsonb->'secondaries', '[]'::jsonb)) x
    where x->'profession'->>'name' is not null;
  end if;
  end if;  -- p_full
  select h.status, h.content into st, body from http(('GET', base || '/character-media' || q, hdr, null, null)::http_request) h;
  if st = 200 then
    avatar := coalesce((select a->'value' from jsonb_array_elements(coalesce(body::jsonb->'assets', '[]'::jsonb)) a where a->>'key' = 'avatar' limit 1), avatar);
    img := coalesce((select a->'value' from jsonb_array_elements(coalesce(body::jsonb->'assets', '[]'::jsonb)) a where a->>'key' = 'main-raw' limit 1), img);
  end if;
  -- today's snapshot for the day-by-day charts (the same keys as glevels/{day}), the last 120 days kept
  hist := coalesce(old->'hist', '{}'::jsonb) || jsonb_build_object(day, jsonb_strip_nulls(jsonb_build_object('lv', pr->'level', 'il', coalesce(pr->'equipped_item_level', to_jsonb(bnet_avg_ilvl(items))),
    'qd', qdone, 'hk', pvp->'hk', 'dt', (select e->2 from jsonb_array_elements(coalesce(ast, '[]'::jsonb)) e where e->>1 = 'Total deaths' limit 1),
    'pd', (select e->2 from jsonb_array_elements(coalesce(ast, '[]'::jsonb)) e where e->>1 = 'Total deaths from other players' limit 1),
    'pr', (select jsonb_object_agg(e.key, e.value->'s') from jsonb_each(coalesce(profs, '{}'::jsonb)) e),
    'bk', (select jsonb_object_agg(e->>1, e->2) from jsonb_array_elements(coalesce(ast, '[]'::jsonb)) e
           where e->>0 = 'Dungeons & Raids / Boss Kills' and jsonb_typeof(e->2) = 'number'))));
  select coalesce(jsonb_object_agg(k, v), '{}'::jsonb) into hist from (select key k, value v from jsonb_each(hist) order by key desc limit 120) x;
  d := jsonb_strip_nulls(jsonb_build_object('at', now_ms, 'label', w.label, 'region', w.region, 'name', pr->'name', 'surname', pr->'surname',
    'level', pr->'level', 'cls', coalesce(pr->'character_class'->'id', pr->'playable_class'->'id'), 'race', coalesce(pr->'race'->'id', pr->'playable_race'->'id'),
    'faction', pr->'faction'->'type', 'ilvl', coalesce(pr->'equipped_item_level', to_jsonb(bnet_avg_ilvl(items))), 'avatar', avatar, 'img', img, 'items', items, 'st', stt, 'pvp', pvp, 'profs', profs,
    'ast', ast, 'achn', achn, 'ach', ach, 'reps', reps, 'q', jsonb_build_object('done', qdone), 'hist', hist,
    'ruleset', pr->'ruleset'->'name', 'login', pr->'last_login_timestamp', 'gender', pr->'gender'->'type',
    'sp', coalesce(spz->'sp', old->'sp'), 'sp2', case when spz is null then old->'sp2' else spz->'sp2' end,
    'tl', coalesce(spz->'tl', old->'tl'), 'tl2', case when spz is null then old->'tl2' else spz->'tl2' end, 'tlx', coalesce(spz->'tlx', old->'tlx'),
    'mdl', case when mit is not null then jsonb_build_object('cz', coalesce(cz, '[]'::jsonb), 'it', mit) end));
  insert into docs (coll, id, data) values ('wchars', p_id, d)
  on conflict (coll, id) do update set data = excluded.data, updated_at = now();
  return d;
end $$;
revoke execute on function public.watch_fetch(text, text, int, boolean) from public, anon, authenticated;

create or replace function public.watch_sync()
returns int language plpgsql security definer set search_path = public, extensions as $$
declare tok text; r record; n int := 0;
begin
  if not exists (select 1 from bnet_watch) then return 0; end if;
  tok := bnet_token();
  for r in select id from bnet_watch order by id loop
    begin
      perform watch_fetch(r.id, tok);
      n := n + 1;
    exception when others then
      raise warning 'watch_sync: % skipped: %', r.id, sqlerrm;
    end;
  end loop;
  if n > 0 then perform src_ok(array['watch']); end if;
  return n;
end $$;
revoke execute on function public.watch_sync() from public, anon, authenticated;

-- Admin only. "Имя Фамилия" as in the game; the character is fetched right away, so a wrong name fails here ("character not found").
create or replace function public.watch_add(p_token text, p_name text, p_region text, p_label text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare s record; sl text; wid text;
begin
  select * into s from auth_session(p_token);
  if not coalesce(s.admin, false) then raise exception 'admin only'; end if;
  if coalesce(p_region, '') not in ('eu', 'us', 'kr', 'tw') then raise exception 'bad region'; end if;
  sl := lower(regexp_replace(btrim(coalesce(p_name, '')), '\s+', '-', 'g'));
  if sl !~ '^[^/?#.%\s]{2,64}$' then raise exception 'bad name'; end if;
  if char_length(coalesce(p_label, '')) > 40 then raise exception 'bad label'; end if;
  wid := p_region || '.' || sl;
  if not exists (select 1 from bnet_watch where id = wid) and (select count(*) from bnet_watch) >= 30 then raise exception 'too many'; end if;
  insert into bnet_watch (id, slug, region, label) values (wid, sl, p_region, coalesce(nullif(btrim(p_label), ''), initcap(split_part(sl, '-', 1))))
  on conflict (id) do update set label = excluded.label;
  return watch_fetch(wid, null, 0, false);  -- profile and pictures only (the request must stay short); an error undoes the insert as well
end $$;
create or replace function public.watch_del(p_token text, p_id text)
returns void language plpgsql security definer set search_path = public as $$
declare s record;
begin
  select * into s from auth_session(p_token);
  if not coalesce(s.admin, false) then raise exception 'admin only'; end if;
  delete from bnet_watch where id = p_id;
  update docs set data = data || '{"deleted": true}'::jsonb, updated_at = now() where coll = 'wchars' and id = p_id;
end $$;
grant execute on function public.watch_add(text, text, text, text), public.watch_del(text, text) to anon, authenticated;
insert into public.bnet_watch (id, slug, region, label) values
  ('us.xaryu-forever', 'xaryu-forever', 'us', 'Xaryu'), ('us.shobek-forever', 'shobek-forever', 'us', 'Shobek'),
  -- 2026-11-20: more streamers (names checked on forever.raider.io)
  ('eu.grubtor-steelheart', 'grubtor-steelheart', 'eu', 'Grubby'), ('eu.pshero-brickasso', 'pshero-brickasso', 'eu', 'Pshero'),
  ('us.black-lizard', 'black-lizard', 'us', 'Ziqo'), ('us.esfand-television', 'esfand-television', 'us', 'Esfand'),
  ('us.savix-ashwalker', 'savix-ashwalker', 'us', 'Savix'), ('us.pikaboo-themove', 'pikaboo-themove', 'us', 'Pikaboo'),
  ('us.asmongold-thereal', 'asmongold-thereal', 'us', 'Asmongold'), ('eu.jokerd-prime', 'jokerd-prime', 'eu', 'Jokerd')
on conflict (id) do nothing;

-- Every hour at :07. Scheduling under the same name again replaces the job, so a re-run is safe.
select cron.schedule('guild-sync', '7 * * * *', 'select public.guild_sync()');

-- 2026-11-16: WoW Forever news for the "Новости" page, from Wowhead's RSS feeds: blue posts and news articles.
-- Titles, links, dates, a short text and the article picture are kept. Fetched every 30 minutes; Wowhead answers 403 without a User-Agent.
-- What the page reads: news/forever {at, items: [[title, link, published (ms), "blue" | "news", text, image], ...]}, newest first, at most 40.
-- 2026-11-20: text (the feed's description up to its first <br>, tags stripped, at most 300 characters) and image (media:content,
-- wow.zamimg.com only, else "") were added at the end of each item. Older 4-element items still show; the next run rewrites the feed.
create or replace function public.news_text(p text) returns text language sql immutable set search_path = public as $$
  select replace(replace(replace(replace(replace(replace(
    regexp_replace(btrim(coalesce(p, '')), '^<!\[CDATA\[(.*)\]\]>$', '\1'),
    '&lt;', '<'), '&gt;', '>'), '&quot;', '"'), '&#39;', ''''), '&#039;', ''''), '&amp;', '&')
$$;
create or replace function public.news_ts(p text) returns numeric language plpgsql immutable set search_path = public as $$
begin
  return floor(extract(epoch from p::timestamptz) * 1000);  -- RFC 822 dates, e.g. "Sat, 14 Nov 2026 19:18:42 -0600"
exception when others then
  return null;
end $$;
create or replace function public.news_sync()
returns int language plpgsql security definer set search_path = public, extensions as $$
declare st int; body text; f record; items jsonb := '[]'::jsonb; nw jsonb; done text[] := '{}';
        hdr http_header[] := array[http_header('User-Agent', 'KuteExpats guild site (+https://kirillyoutopia.github.io/forever-planner/)')];
begin
  perform http_set_curlopt('CURLOPT_TIMEOUT', '20');
  for f in select * from (values ('blue', 'https://www.wowhead.com/forever/blue-tracker?rss'), ('news', 'https://www.wowhead.com/news/rss/forever')) v(kind, url) loop
    begin
      select h.status, h.content into st, body from http(('GET', f.url, hdr, null, null)::http_request) h;
      continue when st <> 200 or body is null;
      nw := coalesce((
        select jsonb_agg(jsonb_build_array(t.title, t.link, news_ts(t.d), f.kind,
                 left(btrim(regexp_replace(regexp_replace(split_part(news_text(t.ds), '<br', 1), '<[^>]*>', '', 'g'), '\s+', ' ', 'g')), 300),
                 coalesce(substring(t.img from '^https://wow\.zamimg\.com/[^"''<>\s]+$'), '')))
        from (select regexp_replace(news_text(substring(m[1] from '<title>(.*?)</title>')), ' — World of Warcraft — Blizzard News$', '') title, news_text(substring(m[1] from '<link>(.*?)</link>')) link,
                     substring(m[1] from '<pubDate>(.*?)</pubDate>') d, substring(m[1] from '<description>(.*?)</description>') ds,
                     substring(m[1] from '<media:content url="([^"]+)"') img
              from regexp_matches(body, '<item>(.*?)</item>', 'g') m) t
        where t.title <> '' and t.link ~ '^https://www\.wowhead\.com/'), '[]'::jsonb);
      -- a 200 without items (an error or challenge page) counts as a failure: the feed keeps its previous items
      continue when jsonb_array_length(nw) = 0;
      items := items || nw;
      done := done || f.kind::text;
    exception when others then
      raise warning 'news_sync: % skipped: %', f.kind, sqlerrm;
    end;
  end loop;
  if cardinality(done) = 0 then return 0; end if;
  -- a feed that failed this time keeps its previous items
  items := items || coalesce((select jsonb_agg(v) from docs d, jsonb_array_elements(d.data->'items') v
                              where d.coll = 'news' and d.id = 'forever' and not (v->>3 = any(done))), '[]'::jsonb);
  select coalesce(jsonb_agg(x.v order by x.ts desc nulls last), '[]'::jsonb) into items
  from (select v, (v->>2)::numeric ts from (  -- the same post often comes twice (EU and US forums): keep one per kind and title, the newest
          select distinct on (v->>3, v->>0) v from jsonb_array_elements(items) v order by v->>3, v->>0, (v->>2)::numeric desc nulls last) u
        order by (v->>2)::numeric desc nulls last limit 40) x;
  insert into docs (coll, id, data) values ('news', 'forever', jsonb_build_object('at', floor(extract(epoch from clock_timestamp()) * 1000), 'items', items))
  on conflict (coll, id) do update set data = excluded.data, updated_at = now()
  where docs.data->'items' is distinct from excluded.data->'items';  -- nothing new: no write, no realtime event
  perform src_ok(array['news']);
  return jsonb_array_length(items);
end $$;
revoke execute on function public.news_sync() from public, anon, authenticated;
select cron.schedule('news-sync', '*/30 * * * *', 'select public.news_sync()');

-- 2026-11-13: players get an optional "char" (guild character slug). The page reads the player's level, class and
-- avatar from that character; the manual level/xp fields stay as a fallback and are no longer edited.
-- Known links, set once and only if the player has none yet (players can change theirs on the character sheet).
update public.docs set data = data || '{"char": "swift-erasborn"}'::jsonb
  where coll = 'players' and id = 'p_kirill' and not (data ? 'char');
update public.docs set data = data || '{"char": "hele-pirozochek"}'::jsonb
  where coll = 'players' and id = 'p_denis' and not (data ? 'char');
update public.docs set data = data || '{"char": "hoof-poof"}'::jsonb
  where coll = 'players' and id = 'p_olesya' and not (data ? 'char');
update public.docs set data = data || '{"char": "searing-steak"}'::jsonb
  where coll = 'players' and id = 'p_yan' and not (data ? 'char');
-- Fifth core player, with a login like the others (password "Forever", must be changed on first login).
insert into public.docs (coll, id, data) values
  ('players', 'p_alexey', $j${"name": "Alexey", "createdAt": 5, "main": {"cls": "", "race": "", "role": ""}, "picks": {}, "profs": {}, "char": "druido-eltorro"}$j$::jsonb)
on conflict (coll, id) do nothing;
insert into public.accounts (player_id, pass_hash, must_change)
values ('p_alexey', extensions.crypt('Forever', extensions.gen_salt('bf')), true)
on conflict (player_id) do nothing;
-- Twinks: players also get an optional "alts" {slug: true} (false = unlinked), set on the character sheet.

-- 2026-11-22: auction prices for the "Аукцион" page. Houses: 113 = PvP Horde (checked in game), 116 = PvP Blackwater.
-- Blizzard's snapshot (ruleset/1/auctions/{id} + /commodities) is ~30 MB an hour, too big for the http extension here, so
-- GitHub Actions (scripts/ah.py, .github/workflows/ah.yml) fetches it and pushes per-item aggregates through ah_publish,
-- guarded by a shared secret: insert into bnet_config values ('ah_secret', '<long random>') (never committed).
-- d = { "<item id>": [min unit price, market (avg of the cheapest 10% of units), quantity, lots] }, prices in copper.
-- Kept OUT of docs on purpose: the page loads the whole docs table on start and gets every change by realtime.
-- ah_hour: one row per snapshot, 7 days. ah_day: per Paris day, 30 days: min of the hourly mins, average of the rest.
create table if not exists public.ah_hour (house int not null, at timestamptz not null, d jsonb not null, primary key (house, at));
create table if not exists public.ah_day (house int not null, day date not null, at timestamptz not null, d jsonb not null,
  primary key (house, day));
alter table public.ah_hour enable row level security;
alter table public.ah_day enable row level security;
revoke all on public.ah_hour, public.ah_day from anon, authenticated;
-- 2026-11-22: totals of each snapshot for the overview, t = { items, lots, units, max (highest lot id), new (lots with a higher id
-- than the previous snapshot's max), gone (previous lots + new - lots now: sold, cancelled or expired, the API can't tell) }.
-- ah_day.t: per Paris day, items / lots / units averaged, new / gone summed, n = snapshots that day.
alter table public.ah_hour add column if not exists t jsonb;
alter table public.ah_day add column if not exists t jsonb;
-- 2026-11-22: g = per item { "<item id>": [units listed now (all lots, also bid-only), new units this hour (lot ids above the
-- previous snapshot's highest), units gone this hour (previous units + new - now: sold, cancelled or expired; only when the
-- previous snapshot is at most 90 minutes older)] }, items gone completely included with 0 units now. 7 days, like the rest.
alter table public.ah_hour add column if not exists g jsonb;

-- p_t: the snapshot's totals; p_ladder: { "<item id>": [[unit price, units listed at or below it], ...] } for stackables, the
-- cheapest price steps only, kept for the latest snapshot in ah_meta ('ladder:<house>'). Both optional.
drop function if exists public.ah_publish(text, int, timestamptz, jsonb);
drop function if exists public.ah_publish(text, int, timestamptz, jsonb, jsonb, jsonb);  -- 2026-11-22: gained p_g
create or replace function public.ah_publish(p_secret text, p_house int, p_at timestamptz, p_d jsonb, p_t jsonb default null,
  p_ladder jsonb default null, p_g jsonb default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare sec text; v_day date; n int;
begin
  select v into sec from bnet_config where k = 'ah_secret';
  if coalesce(sec, '') = '' or length(sec) < 24 or p_secret is distinct from sec then raise exception 'denied'; end if;
  if p_house not in (113, 116) then raise exception 'bad house'; end if;
  if p_at is null or p_at > now() + interval '1 hour' or p_at < now() - interval '7 days' then raise exception 'bad time'; end if;
  if jsonb_typeof(p_d) <> 'object' or pg_column_size(p_d) > 8000000 then raise exception 'bad data'; end if;
  if p_t is not null and jsonb_typeof(p_t) <> 'object' then raise exception 'bad totals'; end if;
  if p_ladder is not null and (jsonb_typeof(p_ladder) <> 'object' or pg_column_size(p_ladder) > 4000000) then raise exception 'bad ladder'; end if;
  if p_g is not null and (jsonb_typeof(p_g) <> 'object' or pg_column_size(p_g) > 4000000) then raise exception 'bad flow'; end if;
  insert into ah_hour (house, at, d, t, g) values (p_house, p_at, p_d, p_t, p_g)
    on conflict (house, at) do update set d = excluded.d, t = coalesce(excluded.t, ah_hour.t), g = coalesce(excluded.g, ah_hour.g);
  v_day := (p_at at time zone 'Europe/Paris')::date;
  insert into ah_day (house, day, at, d, t)
  select p_house, v_day, now(), coalesce(jsonb_object_agg(k, jsonb_build_array(mn, mk, qty, lots)), '{}'::jsonb),
    (select jsonb_build_object('items', round(avg((h.t->>'items')::numeric)), 'lots', round(avg((h.t->>'lots')::numeric)),
       'units', round(avg((h.t->>'units')::numeric)), 'new', sum((h.t->>'new')::bigint), 'gone', sum((h.t->>'gone')::bigint), 'n', count(*))
     from ah_hour h where h.house = p_house and h.t is not null and h.at >= (v_day::timestamp at time zone 'Europe/Paris')
       and h.at < ((v_day + 1)::timestamp at time zone 'Europe/Paris'))
  from (select e.key k, min((e.value->>0)::bigint) mn, round(avg((e.value->>1)::numeric))::bigint mk,
               round(avg((e.value->>2)::numeric))::bigint qty, round(avg((e.value->>3)::numeric))::bigint lots
        from ah_hour h, jsonb_each(h.d) e
        where h.house = p_house and h.at >= (v_day::timestamp at time zone 'Europe/Paris')
          and h.at < ((v_day + 1)::timestamp at time zone 'Europe/Paris')
        group by e.key) s
  on conflict (house, day) do update set d = excluded.d, at = excluded.at, t = excluded.t;
  if p_ladder is not null then
    insert into ah_meta (k, d) values ('ladder:' || p_house, p_ladder) on conflict (k) do update set d = excluded.d;
  end if;
  delete from ah_hour where at < now() - interval '7 days';
  delete from ah_day where day < (now() at time zone 'Europe/Paris')::date - 30;
  select count(*) into n from jsonb_object_keys(p_d);
  perform src_ok(array['ah' || p_house, 'ahday']);
  return jsonb_build_object('house', p_house, 'at', p_at, 'day', v_day, 'items', n);
end $$;
revoke execute on function public.ah_publish(text, int, timestamptz, jsonb, jsonb, jsonb, jsonb) from public;
grant execute on function public.ah_publish(text, int, timestamptz, jsonb, jsonb, jsonb, jsonb) to anon, authenticated;

-- Page reads: the latest snapshot of a house, and one item's history (hourly 7 days, daily 30 days).
create or replace function public.ah_latest(p_house int)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('at', floor(extract(epoch from at) * 1000), 'd', d)
  from ah_hour where house = p_house order by at desc limit 1;
$$;
-- ah_item (one item's history) is defined further down, after the cache it reads (ah_hist_c).
revoke execute on function public.ah_latest(int) from public;
grant execute on function public.ah_latest(int) to anon, authenticated;
-- 2026-12-01: the latest prices of a few items (a player's watchlist), for price alerts on any page without loading the whole house
create or replace function public.ah_watch(p_house int, p_ids int[])
returns jsonb language sql stable security definer set search_path = public as $$
  -- each big jsonb (a snapshot, the name catalogue) is unpacked once, not once per id
  with ids as (select distinct i::text k from unnest(p_ids[1:100]) i),
       h as materialized (select at, d from ah_hour where house = p_house order by at desc limit 1),
       m as materialized (select d from ah_meta where k = 'items')
  select jsonb_build_object('at', floor(extract(epoch from h.at) * 1000),
    'd', coalesce((select jsonb_object_agg(e.key, e.value) from jsonb_each(h.d) e where e.key in (select k from ids)), '{}'::jsonb),
    'n', coalesce((select jsonb_object_agg(e.key, e.value->0) from m, jsonb_each(m.d) e where e.key in (select k from ids)), '{}'::jsonb))
  from h;
$$;
revoke execute on function public.ah_watch(int, int[]) from public;
grant execute on function public.ah_watch(int, int[]) to anon, authenticated;

-- 2026-11-22: item names for the auction page. scripts/ah.py adds every item id it sees on our houses that is not here yet,
-- from Blizzard's bulk search (search/item + search/media, 1000 per request). One row per key, merged:
-- 'items' = { "<id>": [name (en_US), quality 0-7, class id, subclass id, item level, required level, icon file id, vendor sell price, vendor buy price per unit (copper)] }
-- 'classes' = { "<class id>": name, "<class id>.<subclass id>": name }. Blizzard's Forever catalogue first, then Classic Era, then Wowhead; an id none of them knows is stored as [""].
create table if not exists public.ah_meta (k text primary key, d jsonb not null default '{}'::jsonb);
alter table public.ah_meta enable row level security;
revoke all on public.ah_meta from anon, authenticated;

create or replace function public.ah_names_put(p_secret text, p_items jsonb, p_classes jsonb)
returns int language plpgsql security definer set search_path = public as $$
declare sec text; n int;
begin
  select v into sec from bnet_config where k = 'ah_secret';
  if coalesce(sec, '') = '' or length(sec) < 24 or p_secret is distinct from sec then raise exception 'denied'; end if;
  if jsonb_typeof(p_items) <> 'object' or jsonb_typeof(p_classes) <> 'object'
     or pg_column_size(p_items) + pg_column_size(p_classes) > 8000000 then raise exception 'bad data'; end if;
  insert into ah_meta (k, d) values ('items', p_items) on conflict (k) do update set d = ah_meta.d || excluded.d;
  insert into ah_meta (k, d) values ('classes', p_classes) on conflict (k) do update set d = ah_meta.d || excluded.d;
  select count(*) into n from ah_meta m, jsonb_object_keys(m.d) where m.k = 'items';
  return n;
end $$;
revoke execute on function public.ah_names_put(text, jsonb, jsonb) from public;
grant execute on function public.ah_names_put(text, jsonb, jsonb) to anon, authenticated;

create or replace function public.ah_names()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('items', coalesce((select d from ah_meta where k = 'items'), '{}'::jsonb),
                            'classes', coalesce((select d from ah_meta where k = 'classes'), '{}'::jsonb));
$$;
-- The newest snapshot taken at or before p_at (the page compares the latest one with ~24 hours earlier).
create or replace function public.ah_before(p_house int, p_at timestamptz)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('at', floor(extract(epoch from at) * 1000), 'd', d)
  from ah_hour where house = p_house and at <= p_at order by at desc limit 1;
$$;
revoke execute on function public.ah_names(), public.ah_before(int, timestamptz) from public;
grant execute on function public.ah_names(), public.ah_before(int, timestamptz) to anon, authenticated;

-- 2026-11-22: auction overview and «Крафт → NPC». Snapshot totals (hourly 7 days, daily 30 days), the price ladder of the latest
-- snapshot, and the crafted item ids of every catalogued recipe (scripts/ah.py adds their vendor prices to the item catalogue).
create or replace function public.ah_totals(p_house int)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'h', coalesce((select jsonb_agg(jsonb_build_array(floor(extract(epoch from at) * 1000), t) order by at)
                   from ah_hour where house = p_house and t is not null), '[]'::jsonb),
    'd', coalesce((select jsonb_agg(jsonb_build_array(day, t) order by day)
                   from ah_day where house = p_house and t is not null), '[]'::jsonb));
$$;
create or replace function public.ah_ladder(p_house int)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce((select d from ah_meta where k = 'ladder:' || p_house), '{}'::jsonb);
$$;
create or replace function public.ah_craft_items()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(distinct (r.value->>'iid')::int), '[]'::jsonb)
  from docs d, jsonb_each(case when jsonb_typeof(d.data->'r') = 'object' then d.data->'r' else '{}'::jsonb end) r
  where d.coll = 'gcat' and (r.value->>'iid') ~ '^[0-9]{1,9}$';
$$;
revoke execute on function public.ah_totals(int), public.ah_ladder(int), public.ah_craft_items() from public;
grant execute on function public.ah_totals(int), public.ah_ladder(int), public.ah_craft_items() to anon, authenticated;

-- 2026-11-22: item list like an auction tracker. ah_prev_g: the latest snapshot's flow (scripts/ah.py compares against it).
-- ah_flow24: per item over the last 24 hours of snapshots { "<item id>": [units gone, new units] } plus how many hours had data.
-- ah_spark: market price per snapshot for up to 200 items over 7 days, for the little charts in the list.
create or replace function public.ah_prev_g(p_house int)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('at', floor(extract(epoch from at) * 1000), 'g', g, 't', t)
  from ah_hour where house = p_house order by at desc limit 1;
$$;
create or replace function public.ah_flow24(p_house int)
returns jsonb language sql stable security definer set search_path = public as $$
  with last as (select max(at) m from ah_hour where house = p_house),
       rows as (select h.g from ah_hour h, last where h.house = p_house and h.g is not null and h.at > last.m - interval '24 hours')
  select jsonb_build_object('hours', (select count(*) from rows), 'f', coalesce((
    select jsonb_object_agg(k, jsonb_build_array(gone, nw)) from (
      select e.key k, sum(coalesce((e.value->>2)::bigint, 0)) gone, sum(coalesce((e.value->>1)::bigint, 0)) nw
      from rows r, jsonb_each(r.g) e group by e.key) x), '{}'::jsonb));
$$;
-- 2026-12-14: one item's hourly history comes from a cache, one row per house and item: pts = [[ms, value]] with the
-- snapshot's whole value [min, market, qty, lots, ...] (the same as ah_hour.d). Reading straight from ah_hour unpacked all
-- 7 days of snapshots (15 MB) per call: sparklines 1.3 s on average (up to 3 s, so they hit anon's statement_timeout),
-- an item's card 0.75 s. ah_hist_refresh() (pg_cron 'ah-hist', every 5 minutes; ~30 ms when there is no new snapshot)
-- appends each new snapshot (~3 s per house). Points older than 7 days are cut from a row once they are a day past that
-- (each row is rewritten with the cut about once a day, not every hour); readers filter them out meanwhile. An empty cache
-- for a house is built in full from ah_hour (~15 s); `truncate ah_hist_c;` forces that rebuild.
-- First version (same day): ah_spark_c with the market price only, job 'ah-spark'; dropped below.
create table if not exists public.ah_hist_c (house int not null, id int not null, pts jsonb not null, last timestamptz not null,
  primary key (house, id));
alter table public.ah_hist_c enable row level security;
revoke all on public.ah_hist_c from anon, authenticated;

create or replace function public.ah_hist_refresh()
returns int language plpgsql security definer set search_path = public as $$
declare hs int; mark timestamptz; s record; n int := 0; cut numeric := floor(extract(epoch from now() - interval '7 days') * 1000);
        late numeric := cut - 86400000;
begin
  if not pg_try_advisory_xact_lock(4273012) then return 0; end if;
  foreach hs in array array[113, 116] loop
    select max(last) into mark from ah_hist_c where house = hs;
    if mark is null then
      insert into ah_hist_c (house, id, pts, last)
      select hs, e.key::int, jsonb_agg(jsonb_build_array(floor(extract(epoch from h.at) * 1000), e.value) order by h.at), max(h.at)
      from ah_hour h, jsonb_each(h.d) e where h.house = hs and e.key ~ '^[0-9]{1,9}$' group by e.key
      on conflict (house, id) do nothing;
      n := n + 1;
      continue;
    end if;
    for s in select at, d from ah_hour where house = hs and at > mark order by at loop
      insert into ah_hist_c (house, id, pts, last)
      select hs, e.key::int, jsonb_build_array(jsonb_build_array(floor(extract(epoch from s.at) * 1000), e.value)), s.at
      from jsonb_each(s.d) e where e.key ~ '^[0-9]{1,9}$'
      on conflict (house, id) do update set
        pts = case when (ah_hist_c.pts->0->>0)::numeric < late
                   then coalesce((select jsonb_agg(x) from jsonb_array_elements(ah_hist_c.pts) x where (x->>0)::numeric >= cut), '[]'::jsonb)
                   else ah_hist_c.pts end || excluded.pts,
        last = excluded.last;
      n := n + 1;
    end loop;
  end loop;
  delete from ah_hist_c where last < now() - interval '7 days';
  perform src_ok(array['hist']);  -- caught up with ah_hour
  return n;
end $$;
revoke execute on function public.ah_hist_refresh() from public, anon, authenticated;
select cron.schedule('ah-hist', '*/5 * * * *', 'select public.ah_hist_refresh()');

-- Sparklines: [[ms, market price]] of up to 200 items, last 7 days.
create or replace function public.ah_spark(p_house int, p_ids int[])
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_object_agg(c.id::text, (select jsonb_agg(jsonb_build_array(p->0, p->1->1)) from jsonb_array_elements(c.pts) p
                                               where (p->>0)::numeric >= x.cut)), '{}'::jsonb)
  from ah_hist_c c, (select floor(extract(epoch from now() - interval '7 days') * 1000) cut) x
  where c.house = p_house and c.id = any (p_ids[1:200]);
$$;
-- One item: hourly values (7 days, from the cache) and daily ones (30 days).
create or replace function public.ah_item(p_house int, p_item int)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'h', coalesce((select jsonb_agg(p) from ah_hist_c c, jsonb_array_elements(c.pts) p
                   where c.house = p_house and c.id = p_item and (p->>0)::numeric >= floor(extract(epoch from now() - interval '7 days') * 1000)), '[]'::jsonb),
    'd', coalesce((select jsonb_agg(jsonb_build_array(day, x.v) order by day)
                   from ah_day, lateral (select d->(p_item::text) v) x where house = p_house and x.v is not null), '[]'::jsonb));
$$;
revoke execute on function public.ah_item(int, int) from public;
grant execute on function public.ah_item(int, int) to anon, authenticated;
-- The first version of the cache (2026-12-14, market price only).
select cron.unschedule('ah-spark') where exists (select 1 from cron.job where jobname = 'ah-spark');
drop function if exists public.ah_spark_refresh();
drop table if exists public.ah_spark_c;

revoke execute on function public.ah_prev_g(int), public.ah_flow24(int), public.ah_spark(int, int[]) from public;
grant execute on function public.ah_prev_g(int), public.ah_flow24(int), public.ah_spark(int, int[]) to anon, authenticated;

-- 2026-11-22: dimension tables (docs/DECISIONS.md): reference data the page reads from the database instead of calling any API.
-- dim_item: an item's description as tooltip lines [[text, kind, right?]] (the same format as gear on the character card),
-- src = 'blizzard' (built here by bnet_item_tip from Blizzard's preview_item) or 'wowhead' (Wowhead's WoW Forever tooltip as
-- text, for items Blizzard's Forever catalogue doesn't have) or 'none' (neither knows it). Refreshed daily by GitHub Actions
-- (scripts/ah.py --dims, .github/workflows/dims.yml); the hourly auction job adds items it hasn't seen yet.
create table if not exists public.dim_item (id int primary key, src text not null, tip jsonb not null default '[]'::jsonb,
  at timestamptz not null default now());
alter table public.dim_item enable row level security;
revoke all on public.dim_item from anon, authenticated;

-- p_bnet: { "<id>": Blizzard's preview_item }, p_other: { "<id>": [src, lines] }. Guarded by the auction job's secret.
create or replace function public.dim_item_put(p_secret text, p_bnet jsonb default '{}'::jsonb, p_other jsonb default '{}'::jsonb)
returns int language plpgsql security definer set search_path = public as $$
declare sec text; n int;
begin
  select v into sec from bnet_config where k = 'ah_secret';
  if coalesce(sec, '') = '' or length(sec) < 24 or p_secret is distinct from sec then raise exception 'denied'; end if;
  if jsonb_typeof(p_bnet) <> 'object' or jsonb_typeof(p_other) <> 'object'
     or pg_column_size(p_bnet) + pg_column_size(p_other) > 8000000 then raise exception 'bad data'; end if;
  insert into dim_item (id, src, tip, at)
  select e.key::int, 'blizzard', bnet_item_tip(e.value), now() from jsonb_each(p_bnet) e
  where e.key ~ '^[0-9]{1,9}$' and jsonb_typeof(e.value) = 'object'
  on conflict (id) do update set src = excluded.src, tip = excluded.tip, at = excluded.at;
  insert into dim_item (id, src, tip, at)
  select e.key::int, e.value->>0, coalesce(e.value->1, '[]'::jsonb), now() from jsonb_each(p_other) e
  where e.key ~ '^[0-9]{1,9}$' and e.value->>0 in ('wowhead', 'none') and jsonb_typeof(coalesce(e.value->1, '[]'::jsonb)) = 'array'
  on conflict (id) do update set src = excluded.src, tip = excluded.tip, at = excluded.at;
  select count(*) into n from dim_item;
  return n;
end $$;
revoke execute on function public.dim_item_put(text, jsonb, jsonb) from public;
grant execute on function public.dim_item_put(text, jsonb, jsonb) to anon, authenticated;

-- Which ids are there (the job only fetches the rest each hour), and one item for the page's hover card.
create or replace function public.dim_item_ids()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(id), '[]'::jsonb) from dim_item;
$$;
create or replace function public.dim_item_get(p_id int)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('src', src, 'tip', tip, 'at', floor(extract(epoch from at) * 1000)) from dim_item where id = p_id;
$$;
revoke execute on function public.dim_item_ids(), public.dim_item_get(int) from public;
grant execute on function public.dim_item_ids(), public.dim_item_get(int) to anon, authenticated;

-- 2026-12-14: what starts the GitHub Actions jobs. GitHub's own schedule ran ah.yml only 2 times out of 30 (best-effort
-- and often skipped), so ah.yml has no schedule any more and this job starts it. Blizzard refreshes the snapshot once an
-- hour at a minute that drifts from day to day (seen :03-:06, :17-:21, :37), so ah_poll() asks every 5 minutes whether
-- it has: a GET of each house's commodities with If-Modified-Since = our newest snapshot answers 304 with no body when
-- nothing changed (HEAD is not supported: 404). On a newer snapshot it starts ah.yml, then waits 8 minutes before asking
-- again (the run takes ~30 s; a failed run is retried after that). Data reach the page ~3-6 minutes after Blizzard,
-- instead of ~45 with the old :50 watchdog. dims.yml (scheduled daily, often hours late) is started here when the item
-- descriptions are over 26 hours old, at most every 6 hours.
-- Needs a fine-grained GitHub token (this repository only, Actions: read and write), stored by hand, never committed:
--   insert into public.bnet_config (k, v) values ('gh_token', '...') on conflict (k) do update set v = excluded.v;
-- Optional 'gh_repo' (default KirillYoutopia/forever-planner). Last starts are kept in bnet_config 'gh_started:<workflow>'.
-- Starts a GitHub workflow of this repo (ah.yml, dims.yml) and notes when, for the cooldowns. Used by ah_poll() and admin_run().
-- p_inputs (2027-01-01): the workflow's inputs, e.g. {"find": "true"} for wcl.yml; the old one-argument version is dropped.
drop function if exists public.gh_dispatch(text);
create or replace function public.gh_dispatch(p_wf text, p_inputs jsonb default '{}'::jsonb)
returns int language plpgsql security definer set search_path = public, extensions as $$
declare tok text; repo text; st int;
begin
  if p_wf not in ('ah.yml', 'dims.yml', 'wcl.yml') then raise exception 'unknown workflow'; end if;
  if jsonb_typeof(p_inputs) <> 'object' then raise exception 'bad inputs'; end if;
  select v into tok from bnet_config where k = 'gh_token';
  if coalesce(tok, '') = '' then raise exception 'no gh_token'; end if;
  repo := coalesce((select v from bnet_config where k = 'gh_repo'), 'KirillYoutopia/forever-planner');
  if repo !~ '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$' then raise exception 'bad gh_repo'; end if;
  perform http_set_curlopt('CURLOPT_TIMEOUT', '20');
  select h.status into st from http(('POST', format('https://api.github.com/repos/%s/actions/workflows/%s/dispatches', repo, p_wf),
    array[http_header('Authorization', 'Bearer ' || tok), http_header('Accept', 'application/vnd.github+json'),
          http_header('User-Agent', 'forever-planner-poll')],
    'application/json', jsonb_build_object('ref', 'main', 'inputs', p_inputs)::text)::http_request) h;
  if st = 204 then
    insert into bnet_config (k, v) values ('gh_started:' || p_wf, now()::text) on conflict (k) do update set v = excluded.v;
  end if;
  return st;
end $$;
revoke execute on function public.gh_dispatch(text, jsonb) from public, anon, authenticated;

-- Daily Warcraft Logs (2027-01-01, Kirill): new raid reports of our 60s (wcl.py --find), then streamers' and friends'
-- rankings (--watch). 04:40 UTC, after the evening raids, away from guild-sync (:07) and cron-clean (03:17).
-- A refused dispatch (not 204) raises, so pg_cron shows the run as failed.
select cron.schedule('wcl-daily', '40 4 * * *', $c$do $d$ declare st int := public.gh_dispatch('wcl.yml', '{"find": "true", "watch": "true"}');
  begin if st <> 204 then raise exception 'wcl.yml dispatch: HTTP %', st; end if; end $d$$c$);

create or replace function public.ah_poll()
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare tok text; cid text; sec text; btok text; st int; hs int; since timestamptz; out jsonb := '{}'::jsonb;
        wf text; want text[] := '{}';
begin
  if not pg_try_advisory_xact_lock(4273013) then return jsonb_build_object('busy', true); end if;
  select v into tok from bnet_config where k = 'gh_token';
  if coalesce(tok, '') = '' then return jsonb_build_object('skipped', 'no gh_token'); end if;
  perform http_set_curlopt('CURLOPT_TIMEOUT', '20');
  -- auction snapshot: only when the last start is over 8 minutes ago
  if coalesce((select v::timestamptz from bnet_config where k = 'gh_started:ah.yml'), '-infinity') < now() - interval '8 minutes' then
    select v into cid from bnet_config where k = 'client_id';
    select v into sec from bnet_config where k = 'client_secret';
    select h.status, h.content::jsonb->>'access_token' into st, btok from http(('POST', 'https://oauth.battle.net/token',
      array[http_header('Authorization', 'Basic ' || replace(encode(convert_to(cid || ':' || sec, 'utf8'), 'base64'), E'\n', ''))],
      'application/x-www-form-urlencoded', 'grant_type=client_credentials')::http_request) h;
    if st <> 200 then raise exception 'battle.net token: HTTP %', st; end if;
    foreach hs in array array[113, 116] loop
      since := coalesce((select max(at) from ah_hour where house = hs), '-infinity');
      select h.status into st from http(('GET',
        format('https://eu.api.blizzard.com/data/wow/ruleset/1/auctions/%s/commodities?namespace=dynamic-forever-eu&locale=en_US', hs),
        array[http_header('Authorization', 'Bearer ' || btok)]
          || case when since > '-infinity' then array[http_header('If-Modified-Since', to_char(since at time zone 'GMT', 'Dy, DD Mon YYYY HH24:MI:SS "GMT"'))]
                  else '{}'::http_header[] end, null, null)::http_request) h;
      out := out || jsonb_build_object(hs::text, st);  -- 304 = nothing new
      if st = 304 then perform src_ok(array['ah' || hs, 'ahday']); end if;  -- what we have is the latest: checked
      if st = 200 then want := array['ah.yml']; exit; end if;
    end loop;
  end if;
  if coalesce((select max(at) from dim_item), '-infinity') < now() - interval '26 hours'
     and coalesce((select v::timestamptz from bnet_config where k = 'gh_started:dims.yml'), '-infinity') < now() - interval '6 hours' then
    want := want || 'dims.yml';
  end if;
  foreach wf in array want loop
    out := out || jsonb_build_object(wf, gh_dispatch(wf));  -- 204 = started
  end loop;
  -- A refused start (e.g. 401 from an expired gh_token, 22 Dec 2026) must fail the pg_cron run, not pass as "succeeded".
  if exists (select 1 from jsonb_each_text(out) e where e.key like '%.yml' and e.value <> '204') then
    raise exception 'gh_dispatch refused: %', out;
  end if;
  return out;
end $$;
revoke execute on function public.ah_poll() from public, anon, authenticated;
select cron.schedule('ah-poll', '*/5 * * * *', 'select public.ah_poll()');
-- Its predecessor (2026-11-22 to 2026-12-14): ah_watchdog() at :50, started ah.yml when the newest snapshot was 75 minutes old.
select cron.unschedule('ah-watchdog') where exists (select 1 from cron.job where jobname = 'ah-watchdog');
drop function if exists public.ah_watchdog();

-- ============================================================================================================
-- Admin page (#admin), 2026-12-14. Admin-only reads and actions; every function checks the session token.
-- Nothing secret leaves the database: of bnet_config only the gh_started:* / admin_run:* timestamps are returned.
-- ============================================================================================================
create or replace function public.admin_status(p_token text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare s record;
begin
  select * into s from auth_session(p_token);
  if not coalesce(s.admin, false) then raise exception 'admin only'; end if;
  return jsonb_build_object(
    'now', (extract(epoch from now()) * 1000)::bigint,
    -- when each source was last refreshed (ms); docs rows carry `at` in ms
    'fresh', (select jsonb_object_agg(k, (extract(epoch from ts) * 1000)::bigint) from (
        select 'roster' k, (select to_timestamp((data->>'at')::bigint / 1000.0) from docs
                            where coll = 'guild' and id = 'roster' and data->>'at' ~ '^[0-9]+$') ts
        union all
        select c.k, (select to_timestamp(max((data->>'at')::bigint) / 1000.0) from docs where coll = c.coll and data->>'at' ~ '^[0-9]+$')
        from (values ('chars', 'gchars'), ('recipes', 'grecipes'), ('zones', 'gzones'), ('watch', 'wchars'),
                     ('talents', 'gtalents'), ('news', 'news'), ('levels', 'glevels')) c(k, coll)
        union all select 'ah113', (select max(at) from ah_hour where house = 113)
        union all select 'ah116', (select max(at) from ah_hour where house = 116)
        union all select 'ahday', (select max(at) from ah_day)
        union all select 'hist', (select max(last) from ah_hist_c)
        union all select 'dims', (select max(at) from dim_item)) f where ts is not null),
    -- when each source was last checked successfully (ms), see src_check
    'checked', src_checked(),
    'jobs', (select coalesce(jsonb_agg(jsonb_build_object('name', j.jobname, 'schedule', j.schedule, 'active', j.active,
        'last_at', (extract(epoch from l.start_time) * 1000)::bigint, 'last_status', l.status,
        'last_s', round(extract(epoch from l.end_time - l.start_time)::numeric, 1), 'last_msg', left(l.return_message, 300),
        'fails24', (select count(*) from cron.job_run_details f where f.jobid = j.jobid and f.status = 'failed'
                    and f.start_time > now() - interval '24 hours')) order by j.jobname), '[]'::jsonb)
      from cron.job j left join lateral (select * from cron.job_run_details r where r.jobid = j.jobid order by r.runid desc limit 1) l on true),
    -- the latest runs, plus failures of the last 7 days: [runid, job, start ms, seconds, status, message]
    'runs', (select coalesce(jsonb_agg(jsonb_build_array(r.runid, coalesce(j.jobname, '#' || r.jobid), (extract(epoch from r.start_time) * 1000)::bigint,
        round(extract(epoch from r.end_time - r.start_time)::numeric, 1), r.status, left(r.return_message, 300)) order by r.runid desc), '[]'::jsonb)
      from (select * from (select * from cron.job_run_details order by runid desc limit 50) a
            union
            select * from (select * from cron.job_run_details where status = 'failed' and start_time > now() - interval '7 days'
                           order by runid desc limit 50) b) r
      left join cron.job j using (jobid)),
    'gh', (select coalesce(jsonb_object_agg(k, (extract(epoch from v::timestamptz) * 1000)::bigint), '{}'::jsonb) from bnet_config
           where k like 'gh_started:%' or k like 'admin_run:%'),
    -- player edits: [hid, coll, id, by, at ms, a label from the previous version]
    'edits', (select coalesce(jsonb_agg(jsonb_build_array(h.hid, h.coll, h.id, h.by_player, (extract(epoch from h.changed_at) * 1000)::bigint,
        left(coalesce(h.data->>'name', h.data->>'title', h.data->>'q', h.data->>'text', h.data->>'item', ''), 80)) order by h.hid desc), '[]'::jsonb)
      from (select * from docs_history order by hid desc limit 40) h));
end $$;

-- The latest runs of the two GitHub workflows: [workflow, created ms, status, conclusion, event, seconds, url]. [] when GitHub fails.
create or replace function public.admin_gh_runs(p_token text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare s record; tok text; repo text; wf text; st int; body jsonb; out jsonb := '[]'::jsonb;
begin
  select * into s from auth_session(p_token);
  if not coalesce(s.admin, false) then raise exception 'admin only'; end if;
  select v into tok from bnet_config where k = 'gh_token';
  if coalesce(tok, '') = '' then return out; end if;
  repo := coalesce((select v from bnet_config where k = 'gh_repo'), 'KirillYoutopia/forever-planner');
  if repo !~ '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$' then return out; end if;
  perform http_set_curlopt('CURLOPT_TIMEOUT', '10');
  foreach wf in array array['ah.yml', 'dims.yml'] loop
    begin
      select h.status, h.content::jsonb into st, body from http(('GET',
        format('https://api.github.com/repos/%s/actions/workflows/%s/runs?per_page=8', repo, wf),
        array[http_header('Authorization', 'Bearer ' || tok), http_header('Accept', 'application/vnd.github+json'),
              http_header('User-Agent', 'forever-planner-admin')], null, null)::http_request) h;
      if st = 200 then
        out := out || coalesce((select jsonb_agg(jsonb_build_array(wf,
            (extract(epoch from (r->>'created_at')::timestamptz) * 1000)::bigint, r->>'status', r->>'conclusion', r->>'event',
            round(extract(epoch from (r->>'updated_at')::timestamptz - coalesce(r->>'run_started_at', r->>'created_at')::timestamptz))::int,
            r->>'html_url')) from jsonb_array_elements(body->'workflow_runs') r), '[]'::jsonb);
      end if;
    exception when others then raise warning 'admin_gh_runs %: %', wf, sqlerrm;
    end;
  end loop;
  return out;
end $$;

-- The one-shot job behind "Run now: guild" (guild_sync takes 70-115 s, longer than a page request may run).
-- It removes itself first, so a failing sync never repeats.
create or replace function public.admin_guild_job()
returns void language plpgsql security definer set search_path = public as $$
begin
  perform cron.unschedule('admin-run-guild');
  begin
    perform guild_sync();
  exception when query_canceled or others then raise warning 'admin guild run: %', sqlerrm;
  end;
end $$;
revoke execute on function public.admin_guild_job() from public, anon, authenticated;

create or replace function public.admin_run(p_token text, p_what text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare s record; st int; cool interval;
begin
  select * into s from auth_session(p_token);
  if not coalesce(s.admin, false) then raise exception 'admin only'; end if;
  if p_what = 'guild' then
    if exists (select 1 from cron.job where jobname = 'admin-run-guild') then raise exception 'already queued'; end if;
    if coalesce((select v::timestamptz from bnet_config where k = 'admin_run:guild'), '-infinity') > now() - interval '10 minutes' then
      raise exception 'cooldown';
    end if;
    perform cron.schedule('admin-run-guild', '* * * * *', 'select public.admin_guild_job()');
    insert into bnet_config (k, v) values ('admin_run:guild', now()::text) on conflict (k) do update set v = excluded.v;
    return jsonb_build_object('queued', true);
  elsif p_what in ('ah', 'dims') then
    cool := case p_what when 'ah' then interval '8 minutes' else interval '1 hour' end;  -- not inline: IF would stop at CASE's THEN
    if coalesce((select v::timestamptz from bnet_config where k = 'gh_started:' || p_what || '.yml'), '-infinity') > now() - cool then
      raise exception 'cooldown';
    end if;
    st := gh_dispatch(p_what || '.yml');
    if st <> 204 then raise exception 'GitHub answered HTTP %', st; end if;
    return jsonb_build_object('started', true);
  end if;
  raise exception 'unknown action';
end $$;

create or replace function public.admin_job(p_token text, p_job text, p_active boolean)
returns void language plpgsql security definer set search_path = public as $$
declare s record; jid bigint;
begin
  select * into s from auth_session(p_token);
  if not coalesce(s.admin, false) then raise exception 'admin only'; end if;
  if p_job not in ('guild-sync', 'guild-recipes', 'guild-zones', 'guild-ach', 'news-sync', 'ah-hist', 'ah-poll', 'cron-clean') then
    raise exception 'unknown job';
  end if;
  select jobid into jid from cron.job where jobname = p_job;
  if jid is null then raise exception 'unknown job'; end if;
  perform cron.alter_job(job_id := jid, active := p_active);
end $$;

-- Puts back the version a docs_history row kept (player data only); the undo itself is kept in the history too.
create or replace function public.admin_undo(p_token text, p_hid bigint)
returns void language plpgsql security definer set search_path = public as $$
declare s record; h record;
begin
  select * into s from auth_session(p_token);
  if not coalesce(s.admin, false) then raise exception 'admin only'; end if;
  select * into h from docs_history where hid = p_hid;
  if not found then raise exception 'unknown edit'; end if;
  if h.coll not in ('players', 'votes', 'meta', 'tasks', 'goals', 'wants', 'deaths', 'bets', 'fame', 'rolls', 'pays', 'orders')
     or h.data is null then
    raise exception 'cannot undo this';
  end if;
  perform set_config('wf.by', s.pid, true);
  insert into docs (coll, id, data) values (h.coll, h.id, h.data) on conflict (coll, id) do update set data = excluded.data;
end $$;

revoke execute on function public.admin_status(text), public.admin_gh_runs(text), public.admin_run(text, text),
  public.admin_job(text, text, boolean), public.admin_undo(text, bigint) from public;
grant execute on function public.admin_status(text), public.admin_gh_runs(text), public.admin_run(text, text),
  public.admin_job(text, text, boolean), public.admin_undo(text, bigint) to anon, authenticated;

-- Keep pg_cron's run log to 14 days (it grew to 27,700 rows in a month; admin_status reads it).
select cron.schedule('cron-clean', '17 3 * * *', $$delete from cron.job_run_details where end_time < now() - interval '14 days'$$);
-- 2026-12-15: Warcraft Logs reports for «Raids» (personal logs; the guild has no WCL page yet). scripts/wcl.py reads a
-- report from WCL's API and stores a small summary (fights, wipe %, per kill DPS/HPS and parse) as docs wlogs/{code}.
-- Read-only for the page (not in patch_doc's allow-list); written only here, guarded by the same secret as the auction job.
create or replace function public.wcl_put(p_secret text, p_code text, p_data jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare sec text;
begin
  select v into sec from bnet_config where k = 'ah_secret';
  if coalesce(sec, '') = '' or length(sec) < 24 or p_secret is distinct from sec then raise exception 'denied'; end if;
  if p_code !~ '^[A-Za-z0-9]{8,32}$' or jsonb_typeof(p_data) <> 'object' or jsonb_typeof(p_data->'fights') <> 'array'
     or pg_column_size(p_data) > 200000 then raise exception 'bad data'; end if;
  insert into docs (coll, id, data) values ('wlogs', p_code, p_data)
  on conflict (coll, id) do update set data = excluded.data, updated_at = now()
  where docs.data - 'at' is distinct from excluded.data - 'at';  -- unchanged report: no write, no realtime event
end $$;
revoke execute on function public.wcl_put(text, text, jsonb) from public;
grant execute on function public.wcl_put(text, text, jsonb) to anon, authenticated;

-- 2026-12-16: attunement checks on «Raids → Preparation». Which of the given quest ids each guild member has completed
-- (from bnet_char_quests, the armory's completed-quest list; public game data). At most 100 ids per call.
create or replace function public.quests_done(p_ids int[])
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_object_agg(c.char_slug, h.ids), '{}'::jsonb)
  from bnet_char_quests c
  cross join lateral (select jsonb_agg(x order by x) ids from (select (e #>> '{}')::int x from jsonb_array_elements(c.ids) e) q
                      where x = any(p_ids[1:100])) h
  where h.ids is not null
    and (select data->'members' from docs where coll = 'guild' and id = 'roster') ? c.char_slug;
$$;
revoke execute on function public.quests_done(int[]) from public;
grant execute on function public.quests_done(int[]) to anon, authenticated;

-- 2026-12-16: streamers and friends on Warcraft Logs (scripts/wcl.py --watch, Forever API): per watched character its raid
-- rankings and latest reports, as docs wranks/{region.slug} (the wchars id). Read-only for the page; written only here.
create or replace function public.wcl_char_put(p_secret text, p_id text, p_data jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare sec text;
begin
  select v into sec from bnet_config where k = 'ah_secret';
  if coalesce(sec, '') = '' or length(sec) < 24 or p_secret is distinct from sec then raise exception 'denied'; end if;
  if p_id !~ '^(eu|us|kr|tw)\.[^/\s]{1,80}$' or not exists (select 1 from docs where coll = 'wchars' and id = p_id)
     or jsonb_typeof(p_data) <> 'object' or jsonb_typeof(p_data->'z') <> 'object' or pg_column_size(p_data) > 50000 then raise exception 'bad data'; end if;
  insert into docs (coll, id, data) values ('wranks', p_id, p_data)
  on conflict (coll, id) do update set data = excluded.data, updated_at = now()
  where docs.data - 'at' is distinct from excluded.data - 'at';
end $$;
revoke execute on function public.wcl_char_put(text, text, jsonb) from public;
grant execute on function public.wcl_char_put(text, text, jsonb) to anon, authenticated;

-- 2026-12-20: guild event log for the V3 Activity feed (v3/core.js). The feed builds most events in the page from the daily
-- snapshots, achievements and raid logs; these four need a history the docs don't keep, so an hourly job compares each
-- character's current state with the last one it saw and logs what changed:
--   recipe   a recipe learned (grecipes); data {prof, rid, n, i, iq, il, icon}. Every new recipe is logged; the page shows
--            only "valuable" ones (crafted item RARE/EPIC/LEGENDARY or item level 50+), so the rule can change without SQL.
--   pvprank  a higher PvP rank (gchars.pvp.rank); data {rank, from}
--   attune   a new step of the Onyxia attunement (Horde chain, bnet_char_quests); data {raid, step, of, qid, done}
--   record   a new #1 in one of the 25 counters of the «Statistics» record cards (gchars.ast, the page's FUN list);
--            data {counter, v, prev, pv} (prev = the old holder, pv = their value now)
-- The first time a character (or a counter) is seen, its state is only stored, so nothing old floods the feed.
-- Guild characters level 10+ only. Hidden tables; the page reads through guild_events(). Events older than 180 days are dropped.
create table if not exists public.gevents (
  key text primary key,                 -- deterministic per event, so a re-run never logs it twice
  at timestamptz not null default now(),
  slug text not null,
  kind text not null check (kind in ('recipe', 'pvprank', 'attune', 'record')),
  data jsonb not null default '{}'::jsonb
);
create index if not exists gevents_at_idx on public.gevents (at desc);
alter table public.gevents enable row level security;
create table if not exists public.gevent_state (
  slug text not null,                   -- a character slug, or '*' for guild-wide state (record holders)
  k text not null,                      -- 'recipes' | 'rank' | 'ony' | 'rec:<counter>'
  v jsonb not null,
  at timestamptz not null default now(),
  primary key (slug, k)
);
alter table public.gevent_state enable row level security;
revoke all on public.gevents, public.gevent_state from anon, authenticated;

create or replace function public.guild_events_scan()
returns int language plpgsql security definer set search_path = public as $$
declare
  mem jsonb := (select data->'members' from docs where coll = 'guild' and id = 'roster');
  ony int[] := array[4903, 4941, 4974, 6566, 6567, 6568, 6569, 6570, 6582, 6583, 6584, 6585, 6601, 6602]; -- index.html ONY_CHAIN
  fun text[] := array['Total deaths', 'Total deaths from other players', 'Total raid and dungeon deaths', 'Deaths from drowning',
    'Total kills', 'Total Killing Blows', 'Critters killed', 'Quests completed', 'Quests abandoned', 'Total 5-player dungeons entered',
    'Beverages consumed', 'Food eaten', 'Mana potions consumed', 'Health potions consumed', 'Bandages used', 'Fish caught',
    'Items disenchanted', 'Need rolls made on loot', 'Greed rolls made on loot', 'Flight paths taken', 'Number of times hearthed',
    'Times camped', 'Duels won', 'Duels lost', 'Mounts owned'];                                          -- index.html FUN
  n int := 0; c int; steps int; r record; prev jsonb; cur jsonb; d jsonb; x text; f text; ls text; lv numeric; pv numeric;
begin
  if mem is null or jsonb_typeof(mem) <> 'object' then return 0; end if;
  -- recipes learned
  for r in select g.id slug, g.data->'r' rr from docs g
           where g.coll = 'grecipes' and mem ? g.id and coalesce((mem->g.id->>'level')::int, 0) >= 10 and jsonb_typeof(g.data->'r') = 'object' loop
    cur := coalesce((select jsonb_agg(distinct p.key || ':' || (e #>> '{}')) from jsonb_each(r.rr) p,
             jsonb_array_elements(case when jsonb_typeof(p.value) = 'array' then p.value else '[]'::jsonb end) e), '[]'::jsonb);
    select v into prev from gevent_state where slug = r.slug and k = 'recipes';
    if prev is not null then
      for x in select e #>> '{}' from jsonb_array_elements(cur) e except select e #>> '{}' from jsonb_array_elements(prev) e loop
        f := split_part(x, ':', 1);
        d := (select data->'r'->split_part(x, ':', 2) from docs where coll = 'gcat' and id = f);
        insert into gevents (key, slug, kind, data) values ('recipe:' || r.slug || ':' || x, r.slug, 'recipe',
          jsonb_strip_nulls(jsonb_build_object('prof', f, 'rid', split_part(x, ':', 2)::bigint, 'n', d->>'n', 'i', d->>'i', 'iq', d->>'iq',
            'il', case when d->>'il' ~ '^\d+$' then (d->>'il')::int end, 'icon', d->>'icon')))
        on conflict (key) do nothing;
        get diagnostics c = row_count; n := n + c;
      end loop;
    end if;
    insert into gevent_state (slug, k, v) values (r.slug, 'recipes', cur)
    on conflict (slug, k) do update set v = excluded.v, at = now() where gevent_state.v is distinct from excluded.v;
  end loop;
  -- PvP rank
  for r in select g.id slug, (g.data->'pvp'->>'rank')::int rk from docs g
           where g.coll = 'gchars' and mem ? g.id and coalesce((mem->g.id->>'level')::int, 0) >= 10 and g.data->'pvp'->>'rank' ~ '^\d+$' loop
    select v into prev from gevent_state where slug = r.slug and k = 'rank';
    if prev is not null and r.rk > (prev #>> '{}')::int then
      insert into gevents (key, slug, kind, data) values ('pvprank:' || r.slug || ':' || r.rk, r.slug, 'pvprank', jsonb_build_object('rank', r.rk, 'from', (prev #>> '{}')::int))
      on conflict (key) do nothing;
      get diagnostics c = row_count; n := n + c;
    end if;
    insert into gevent_state (slug, k, v) values (r.slug, 'rank', to_jsonb(r.rk))
    on conflict (slug, k) do update set v = excluded.v, at = now() where gevent_state.v is distinct from excluded.v;
  end loop;
  -- Onyxia attunement: steps done (all of them once the last quest is done)
  for r in select q.char_slug slug, (select array_agg(i) from unnest(ony) i where q.ids @> to_jsonb(i)) done from bnet_char_quests q
           where mem ? q.char_slug and coalesce((mem->q.char_slug->>'level')::int, 0) >= 10 loop
    steps := case when r.done @> array[6602] then array_length(ony, 1) else coalesce(array_length(r.done, 1), 0) end;
    select v into prev from gevent_state where slug = r.slug and k = 'ony';
    if prev is not null and steps > (prev #>> '{}')::int then
      insert into gevents (key, slug, kind, data) values ('attune:ony:' || r.slug || ':' || steps, r.slug, 'attune',
        jsonb_build_object('raid', 'Onyxia''s Lair', 'step', steps, 'of', array_length(ony, 1), 'done', steps = array_length(ony, 1),
          'qid', ony[(select max(array_position(ony, i)) from unnest(r.done) i)]))
      on conflict (key) do nothing;
      get diagnostics c = row_count; n := n + c;
    end if;
    insert into gevent_state (slug, k, v) values (r.slug, 'ony', to_jsonb(steps))
    on conflict (slug, k) do update set v = excluded.v, at = now() where gevent_state.v is distinct from excluded.v;
  end loop;
  -- statistics records: the holder of each counter (ties keep the current holder)
  foreach f in array fun loop
    select v into prev from gevent_state where slug = '*' and k = 'rec:' || f;
    ls := null; lv := null;
    select g.id, (e->>2)::numeric into ls, lv
    from docs g, jsonb_array_elements(case when jsonb_typeof(g.data->'ast') = 'array' then g.data->'ast' else '[]'::jsonb end) e
    where g.coll = 'gchars' and mem ? g.id and coalesce((mem->g.id->>'level')::int, 0) >= 10 and e->>1 = f and e->>2 ~ '^\d+(\.\d+)?$'
    order by (e->>2)::numeric desc, (g.id = prev->>'s') desc, g.id limit 1;
    if ls is null then continue; end if;
    if prev is not null and prev->>'s' is distinct from ls then
      pv := (select (e->>2)::numeric from docs g, jsonb_array_elements(g.data->'ast') e
             where g.coll = 'gchars' and g.id = prev->>'s' and e->>1 = f and e->>2 ~ '^\d+(\.\d+)?$' limit 1);
      if lv > coalesce(pv, 0) then
        insert into gevents (key, slug, kind, data) values ('record:' || f || ':' || ls || ':' || lv, ls, 'record',
          jsonb_strip_nulls(jsonb_build_object('counter', f, 'v', lv, 'prev', prev->>'s', 'pv', pv)))
        on conflict (key) do nothing;
        get diagnostics c = row_count; n := n + c;
      end if;
    end if;
    insert into gevent_state (slug, k, v) values ('*', 'rec:' || f, jsonb_build_object('s', ls, 'v', lv))
    on conflict (slug, k) do update set v = excluded.v, at = now() where gevent_state.v is distinct from excluded.v;
  end loop;
  delete from gevents where at < now() - interval '180 days';
  return n;
end $$;
revoke execute on function public.guild_events_scan() from public, anon, authenticated;
-- after the hourly guild sync (:07), which refreshes grecipes, gchars and bnet_char_quests
select cron.schedule('guild-events', '15 * * * *', 'select public.guild_events_scan()');

-- What the page reads: the last p_days days (1–90) of events, newest first, as [[ms, slug, kind, data], ...] (at most 500).
create or replace function public.guild_events(p_days int default 30)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_array((extract(epoch from at) * 1000)::bigint, slug, kind, data) order by at desc), '[]'::jsonb)
  from (select * from gevents where at > now() - make_interval(days => least(greatest(coalesce(p_days, 30), 1), 90)) order by at desc limit 500) e;
$$;
revoke execute on function public.guild_events(int) from public;
grant execute on function public.guild_events(int) to anon, authenticated;

-- 2027-01-02 (V4): site visit statistics. Counters only, no personal data: per Paris day, page (the view name) and device type
-- (phone = narrower than 900px, else desktop), the number of page views and of browsers that opened the site that day
-- (the page sends p_new = true once per day per browser, kept in its localStorage). Anon can't read the table; admins read it
-- through site_views_get(token, days) on the admin page of v4.html. Written only through site_view(); a bad page or device
-- name is ignored. Safe to re-run.
create table if not exists public.site_views (
  day      date    not null,
  page     text    not null,
  device   text    not null,
  views    integer not null default 0,
  visitors integer not null default 0,
  primary key (day, page, device)
);
alter table public.site_views enable row level security;   -- no policies: nothing is readable or writable directly
revoke all on public.site_views from anon, authenticated;

create or replace function public.site_view(p_page text, p_device text, p_new boolean default false)
returns void language plpgsql security definer set search_path = public as $$
begin
  if p_page is null or p_page !~ '^[a-z]{2,12}$' or p_device is null or p_device not in ('phone', 'desktop') then return; end if;
  insert into site_views as v (day, page, device, views, visitors)
  values ((now() at time zone 'Europe/Paris')::date, p_page, p_device, 1, case when p_new then 1 else 0 end)
  on conflict (day, page, device) do update set views = v.views + 1, visitors = v.visitors + case when p_new then 1 else 0 end;
end $$;
revoke execute on function public.site_view(text, text, boolean) from public;
grant execute on function public.site_view(text, text, boolean) to anon, authenticated;

create or replace function public.site_views_get(p_token text, p_days integer default 30)
returns jsonb language plpgsql security definer set search_path = public as $$
declare s record;
begin
  select * into s from auth_session(p_token);
  if not coalesce(s.admin, false) then raise exception 'admin only'; end if;
  return coalesce((select jsonb_agg(jsonb_build_array(day, page, device, views, visitors) order by day, page, device)
                   from site_views where day > (now() at time zone 'Europe/Paris')::date - least(greatest(coalesce(p_days, 30), 1), 366)), '[]'::jsonb);
end $$;
revoke execute on function public.site_views_get(text, integer) from public;
grant execute on function public.site_views_get(text, integer) to anon, authenticated;
