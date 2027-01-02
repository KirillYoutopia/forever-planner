# Phase handoff

## 2027-01-02: docs catch-up (branch `claude/project-thread-ad8g2c`)
- Raid reset: Wednesday 05:00 CET (`RESET_0`) was confirmed in game by the owner on 2027-01-01. The page and v4.html no longer say "assumed"; the widget Edge Function only had its comment changed (not redeployed, code identical).
- Warcraft Logs on GitHub works: secrets `WCL_CLIENT_ID` / `WCL_CLIENT_SECRET` added 2027-01-01, manual dispatches ran, and the first daily run of pg_cron `wcl-daily` (04:40 UTC, 2 Jan) succeeded. Logs no longer need to be loaded from the owner's PC, though that still works.
- Still open: bets on boss kills (postponed by the owner, lowest priority); v3.html not checked on live data.

## 2026-12-20: homepage V3 trial layouts + Activity feed (branch `claude/project-thread-bdtdy9`)
- Three read-only trial pages beside v3.html: `v3-frames.html` (party unit frames), `v3-news.html` (guild newspaper), `v3-now.html` (context-aware blocks sorted by a score). Shared code `v3/core.js` (data, `feed()`, `feedWidget()`, `unitFrame()`, `effortSection()` = PvE / gauge / PvP), theme `v3/wow.css`, heading font Cinzel self-hosted in `v3/fonts/` (OFL; owner allowed one web font for V3 only). index.html untouched.
- Feed is built in the page from existing data only: glevels diffs (levels, milestones 10…60, profession 75/150/225/300, HK milestones, first dungeon clear from `bk`, joins/leaves), `gchars.ach` (merged per player within 15 min, since achievements are account-wide), fame `w*` rows and `wlogs` raid nights. Characters 10+ only, 30 days.
- Not possible yet without a server-side event log (owner wants these): recipes learned (valuable = crafted item rare/epic or high ilvl, owner's pick), PvP rank-ups, attunement steps with a time, statistics records (#1 changes, all 25 FUN categories). Owner said no to equipped-gear events.
- Server event log (SQL at the end of supabase.sql; applied live 2026-12-20 by the owner in the SQL Editor, first scan stored the baseline: 15 characters, 23 of 25 counters): hidden `gevents` + `gevent_state`, `guild_events_scan()` (pg_cron `guild-events`, :15 hourly) diffs grecipes / gchars.pvp.rank / bnet_char_quests (Onyxia) / gchars.ast (the 25 FUN counters) against the last state; first sight of a character only stores state. Page reads `guild_events(p_days)`; until it exists the call 404s and the feed goes without. Tested on a local Postgres 16 (re-run twice, anon can't read the tables); scan queries dry-run read-only on live data.
- PvP↔PvE gauge weights are guesses (HK 1.5 min, PvP death 2 min, dungeon 40 min, raid boss 25 min), shown on the page.
- Verified: headless Chromium against the live database at 1280 and 375 px, no console errors except blocked wow.zamimg.com images in the cloud sandbox.

## 2026-12-20: catch-up review, Guild roster panel fix (branch `claude/project-thread-vvhj79`)
- Bug since PR #67: the Overview page added a second `function renderOverview()` that replaced the Guild page's `renderOverview(g)` (JS keeps the last declaration), so «Главная → Guild roster» (classes/races/levels bars, filters, guild size, roster changes) stayed empty. The page one is now `renderOverviewPage()`; its heading id is `h-ovp` (was a duplicate `h-ov`). Checked with Playwright at 375 px with a stubbed roster: before empty, after drawn, #overview unchanged, no console errors.
- CLAUDE.md brought up to date: menu (14 items, Raids tab bar), raid pages, wlogs / wranks, raid fame, Overview, CHANGELOG rule (the two PROPOSED entries are marked applied).
- Still open (as of 2026-12-20; the WCL and `RESET_0` items are done, see 2027-01-02): Warcraft Logs workflow never ran on GitHub; `RESET_0` unconfirmed in game; bets on boss kills not started; v3.html not checked on live data; stale remote branches (alerts-trim, claude/project-thread-7066gc, -exfztm, homepage-v3-prototype-43g2sg, inspiring-hopper-3090pm) hold nothing that isn't in main.

## 2026-12-16: streamers on Warcraft Logs, PUGs folded (branch `wcl-watch`, built on `watch-3d` / PR #65)
- WCL key opted into the new rate limits (owner, 2026-12-16): the Forever API (forever.warcraftlogs.com) now answers; limits 1000 request points and 250 "database" points an hour. Character lookups use server slug `pvp` and the full "Name Surname".
- `scripts/wcl.py --watch`: per wchars character, zoneRankings for zones 3001/3002/3003 (DPS; also HPS for classes that can heal), latest 10 reports → `wcl_char_put` → docs `wranks/{wchars id}`. ~4 database points per zoneRankings, so one run covers ~12 characters; it stops cleanly at the limit and the next run starts with the oldest. Workflow: Actions → Warcraft Logs → `watch` checkbox (GitHub secrets WCL_CLIENT_ID / WCL_CLIENT_SECRET added 2027-01-01).
- Page: `wRaidLine()` on streamer cards, `cardRaidsW()` card tab. Raid page: `rdPugs` / `wlGuild()` / `pugBtn()` fold PUGs (not in the roster) in the player table and the kill tables.
- Verified: selftest; a real dry run of 10 characters (then the database points ran out); headless Chrome 375px with fake wranks and the stored logs, no console errors. Not verified: the live write (needs the SQL and AH_SECRET).
- Duplicate logs (two members logging one night): wcl.py skips a new report whose zone and times overlap a stored one (`dup_of`); the page keeps the one with more pulls (`wlDedupe`, in the wlogs listener). `kaJ9KVFfrmdn4pyc` is such a duplicate of nBrNtW3JgPHZ1yVG (49 s apart) and is deliberately not loaded.

## 2026-12-16: raid fame and the card «Raids» tab (branch `raid-fame`)
- `raidFame(add)` (called from `fameCands()`): ids `wfk_<encounter>` first kill, `wfl_<encounter>` flawless (pull with empty `dead`), `wkill1_<pid>`, `wpar50_<pid>` / `wpar75_<pid>` (WCL colour boundaries; the owner said 90+ is unrealistic), `wclear_<raidId>`. Only characters owned by a player (`logOwner()`: p.char / alts), so PUGs never get entries. `raidCatalog()` feeds "Can be earned". Written once by `syncFame()` like the other auto entries.
- Card tab «Raids» (`cardRaids()`, guild characters only, not watched ones): matched by character name in `wlogs`.
- «Raids» tabs: `raids` (Progress: reset countdown, `renderRaidCds()` lockouts) and `raidprep` (Preparation: `renderAttune()` + `renderRaidReady()`). Reset Wednesday 05:00 CET (`RESET_0`, `lockoutOf`, `nextReset`), confirmed in game by the owner 2027-01-01; first lockout runs from `RAIDS_AT`.
- Onyxia attunement: new read-only RPC `quests_done(p_ids int[])` (supabase.sql, end) returns `{slug: [completed ids]}` for guild members from `bnet_char_quests`. Horde chain only (`ONY_CHAIN`, 4903 … 6602). Query body tested live read-only; the function itself must be created by running the SQL (until then the block says "Not available yet").
- Verified: headless Chrome at 375 and 1280 px with the two Barrow Deeps logs injected, no console errors; fame candidates and card numbers checked by hand. Not verified: the actual `fame` writes (need a logged-in session on the live site).

## 2026-12-16: What's new page (merged, PR #61)

- `#changes` (view "changes", `renderChanges()`), logged-in only (menu item `#nav-changes` with a badge of entries new since
  the last visit, localStorage `wf-seen-changes`; link in the account bar). Renders CHANGELOG.md fetched from the site itself,
  so CHANGELOG.md is now user-facing: keep entries short and high-level, newest first, `## YYYY-MM-DD (title)` headings.
- Data status: same sources / thresholds as the admin page (`ADM_SRC`), computed from loaded docs + `ah_totals(113)`; no new SQL.
- CHANGELOG.md backfilled: 22 Oct, 23 Oct, 13–15 Nov (from git log) and 2 / 14–15 Dec (web-session work).
- Checked in headless Chrome with a fake logged-in state (local only): #changes at 375 px, badge on #home, hidden when logged out.
- The old Streamlit dashboard is the predecessor of this site (user, 2026-12-16): check it for raid ideas (memory: wow-guild-dashboard).

## 2026-12-16: Raid Hall (merged, PR #60)

- Built from the old Streamlit dashboard (private repo KirillYoutopia/wow-guild-dashboard, `streamlit_app.py` "Hall of Fame"):
  same 6 halls / 18 titles, period filter, runner-up. `rhStats()` / `renderRaidHall()`, section `#rhall` on view "fame";
  guild characters only (matched by "name surname" against guild/roster). Live leaders, nothing stored.
- Checked with headless Chrome (CDP script): #fame at 375 / 1280 px; 8 main pages at 375 px with no console errors or overflow.
  Lesson: on Windows kill the headless Chrome with `taskkill /T`, or a later run attaches to the old browser and shows a stale page.
- Not done yet: permanent Hall of Fame entries from logs (first kill per boss, parse 95+), bets on boss kills, phase 3.

## 2026-12-16: raid page (#raid/<id>), phase 2 of the raids plan (merged, PR #60; detailed data loaded live by the user)

- **Plan agreed with the user:** (1) data: deaths, consumables, interrupts, ilvl per pull: done; (2) raid page: done;
  (3) individual raid progress (card tab «Raids»: parses per boss, DPS trend, ilvl, deaths, consumables): next;
  then Hall of Fame entries from logs (the user liked the old Hall of Fame in old.html as the base: ask what exactly),
  and fun bets on boss kills. Since 2027-01-01 new reports are found daily (`wcl.py --find`, pg_cron `wcl-daily`); logs can still be loaded by hand.
- **Done (branch `raids-page`):** `wcl.py` `details()` / `add_details()` (+ selftest), `wlogs` lazy in store.js, `renderRaidTiles()`,
  `renderRaid()`, `logCard()`. Fixed `plural()` calls with 2 forms ("undefined" on the live site).
- **Checked:** headless Chrome via a small CDP script (playwright-cli is not installed): #raid/barrow at 375 and 1280 px,
  #raids, #char, #home at 375 px: no console errors, no horizontal overflow at 375 px; data injected from a local fetch.
- **WCL facts:** Interrupts table empty for Barrow Deeps; interrupt *casts* counted from the Casts table (Earth Shock excluded).
  Consumables are buff names matched against `CONS` in wcl.py (classic-era list; Forever-only consumables missing).
  combatantInfo has gear but no auras in these logs.
- **Data load:** the detailed data needs the SQL file from this session (wcl_put with the secret read inside SQL), run by the user.

## 2026-12-15: Warcraft Logs on «Raids»

- **Done (branch `wcl-logs`, merged to `main`):** `scripts/wcl.py` (+ `--selftest`), `.github/workflows/wcl.yml`
  (manual run with report codes), `wcl_put` + `'wlogs'` in the `docs_history` skip list in supabase.sql, `renderLogs()` on «Raids».
- **Live:** the user ran the SQL in the SQL Editor (the connector's write was declined twice); verified: `wcl_put` body md5 equals
  supabase.sql, trigger skips `wlogs`, 2 reports stored (JtmKz4H38xqfGcWZ: 3 pulls; nBrNtW3JgPHZ1yVG: 9 pulls, Chillhowl kill).
  Security advisors: only the expected "anon can execute wcl_put" (secret-guarded, like ah_publish).
- **WCL API:** `forever.warcraftlogs.com/api/v2/client` answers 401 (key must be opted into the new rate limits on the WCL profile);
  `www.` serves the Forever reports and rankings. Healers need `rankings(playerMetric: hps)`; default metric is DPS for everyone.
- **Not verified:** the page in a browser (playwright-cli is not installed on this machine); `renderLogs()` was run in Node on the
  real data and the page script passes `node --check`. GitHub secrets `WCL_CLIENT_ID` / `WCL_CLIENT_SECRET` were added 2027-01-01 (see the 2027-01-02 entry).
- **Not stored:** per-player numbers on wipes (WCL `table(dataType: DamageDone)` per fight could add them).

## NEXT SESSION — start here (written 2026-11-23)

**2026-12-14, admin page** (branch `claude/practical-volta-w03pp2`; SQL tested in a rolled-back transaction (24 checks), then APPLIED LIVE 2026-12-15 with the owner's OK; advisors: nothing new; ah-poll still succeeds):
- `#admin` for admins: data health, run now, jobs (pause/resume), recent runs (pg_cron + GitHub), edits with undo, accounts. Spec `docs/superpowers/specs/2026-12-14-admin-page-design.md`, plan `docs/superpowers/plans/2026-12-14-admin-page.md`.
- Owner's decision: no keys or secrets on the page, not even "set / not set"; keys stay with Claude.

**2026-12-14, auction delay** (SQL APPLIED LIVE with the user's OK; advisors: nothing new):
- `ah_poll()` (pg_cron `ah-poll`, every 5 min) replaces `ah_watchdog()` (job `ah-watchdog` removed). It asks Blizzard's commodities endpoint with If-Modified-Since = our newest `ah_hour.at`; 304 = nothing new, 200 = dispatch ah.yml (8-minute cooldown in `bnet_config` `gh_started:ah.yml`). It also dispatches dims.yml when `dim_item` is over 26 h old (at most every 6 h).
- Before: data were up to ~45 min behind Blizzard (Blizzard publishes at :03-:06, we read at :35/:50). Now ~3-6 min plus the job's run time. First run: 22:04 snapshot published at ~22:46.
- ah.yml's `schedule` was removed: GitHub ran it 2 times out of the last 30 (the other 28 came from the watchdog). dims.yml keeps its daily schedule (runs, but 9-16 h late); ah_poll is its backup.
- NOT changed, on the user's explicit wish: the sales / "gone" estimate formula (BBB-style split is only an idea).

**2026-12-14, later** (merged in PR #54; SQL APPLIED LIVE with the user's OK: ah_hist_c built 7720 + 7186 items, job ah-hist, ah-spark/ah_spark_c dropped; ah_item + ah_spark as anon 285 ms together; advisors: nothing new):
- `ah_hist_c` replaces `ah_spark_c`: whole values per point, read by `ah_spark` and `ah_item`. Rolled-back live test:
  `ah_item` 32 ms (was ~870 ms; 747 of it the hourly part), output identical for 4 items; `ah_spark` 200 items 141 ms;
  build 16 s; 27 MB. supabase.sql drops `ah_spark_c`, `ah_spark_refresh` and job 'ah-spark', schedules 'ah-hist'.
- Renders: store.js emits per collection, page data callbacks use `renderLater()` (microtask). Fake-Supabase Playwright
  test (375 px): one gchars realtime event = 1 render (old code: 22), docs loaded once on open (old: twice). No console errors.
- Auction «new / gone» (open item 3): lot ids are real and persistent (current commodity lots span ids 621M-638M, hours
  old); 7 days of t/g show no outliers: new 20-29 % of lots per hour, gone 25-38 % of units. The daily wave of lots
  (~220k at 08:00 → ~417k at 21:00 UTC, house 113) is real: evening listing, overnight expiry. «Gone» is mostly
  EXPIRED lots, not sales: commodities had 220k units with time_left SHORT (<30 min) and 960k MEDIUM (30 min-2 h).
  The 856k/857k hour is older than 7 days, can't be rechecked. Idea (not done): count units in SHORT lots per item in
  `g` and show «expired (at least)» vs «bought or cancelled».

**2026-12-14** (branch `claude/practical-volta-w03pp2`; SQL APPLIED LIVE with the user's OK: `bnet_item_lvl.src`,
`bnet_item_lvl_fill`, `ah_spark_c` (built: 7718 + 7196 items), `ah_spark_refresh`, `ah_spark`, pg_cron `ah-spark` */5.
`ah_spark` as anon: 33 ms. Security advisors: nothing new. Page changes are on the branch, not merged):
- Blizzard re-checked: static-forever item catalogue is INCOMPLETE (works for e.g. Thunderfury, has ids up to 293714, but
  7000-8000 has 366 search pages vs 566 in classic1x; 272411/276744 missing everywhere, media exists). Profile equipment has
  no `level`. Almost all cached levels actually come from classic1x. wago.tools has the Forever client (`wowf`
  1.60.1.71346): ItemSparse would be a first-hand source (option B, not done; reading it via the db `http` gave an empty body).
  armorywowforever.com answers 403 to automated requests.
- GearScore too low (Swift 719, armory 787): formula is right; two new Forever items (Arcanoweave Cloak 272411 = ilvl 65,
  Zarla's Snack Pouch 276744 = ilvl 55) are not in Blizzard's item API (404 in static-forever / classic1x / classic), so
  `bnet_item_lvl` held 0. Fix: `bnet_item_lvl_fill` falls back to Wowhead's tooltip, adds `src`, retries 0 after a day.
  96 cached zeros, 40 equipped items on 16 characters were affected. With 65/55 the formula gives exactly 787.
- Speed: `ah_spark` cache (`ah_spark_c` + `ah_spark_refresh()`, pg_cron `ah-spark` */5): rolled-back live test 31 ms for
  200 items (was 1.3 s average, up to 3 s); append ~3 s per house per snapshot; full build ~10-15 s once.
  Page: `wchars` (~500 KB) lazy; docs no longer loaded twice on open (first SUBSCRIBED); tab-visible reload only after 60 s
  hidden; roadmap 1.4 MB PNG → 93 KB WebP, lazy. Not measured end to end (this container can't reach Supabase).
- Still slow: `ah_item` (0.65 s avg, up to 2.7 s), `ah_flow24` (0.36 s). `glevels` grows ~10 KB/day in the initial load.

**State**: work of 2026-11-23 is in the working tree of `redesign/v2`, NOT committed (the user commits / merges on request).
`patch_doc` with the new rules IS live in the database (applied 2026-11-23 with the user's approval, checked with a rolled-back
test: 9/9 cases as expected). Until the page is merged, the live site still shows «Рассчитались» to the payer too, and that write
now fails with an error toast.

**Done 2026-11-23 (tested locally, Playwright at 375 px and 1280 px, no console errors):**
- `patch_doc`: player rows only known keys and shapes; bets q/opts/cat/by fixed, a set result changed only by author/admin;
  finished duel hidden only by admin; pays recorded only by the receiver. Page mirrors these and `render()` runs each section
  in try/catch; players are sanitised on load.
- `store.js` LAZY (`gcat`, `gtalents`) + `db.want()`; `wantLazy()` in index.html. Initial docs load 512 KB (was ~1.9 MB).
- Auction KPI strip `.kstrip` (variant B chosen by the user from a mockup): Обновлено, Лотов, Штук, Стоимость всех лотов
  («по средней цене дешёвых 10%»), Предметов, Дешевле торговца. «Ушло за час» removed until the estimate is fixed.
- «Готовность к рейду» on «Рейды» (`renderRaidReady`, `eta60`, `LVL_MIN` from Kivrus's calculator script) and «Вчера» on home
  (`renderYday`, only when the last two finished glevels days are adjacent).

**English UI (2026-11-23)**: the user dropped the EN/RU switch and chose English as the only UI language. All of index.html was
translated in place (static markup by a dictionary, JS by three agents in sequence, checked: every view at 375 px, no console
errors, no Cyrillic left except stored data). Kept in Russian on purpose: `BET_CATS` values (stored in `bets.cat`, shown via
`BET_CAT_EN`); old Hall of Fame titles are shown through `fameTitle()` (regex map `FAME_RU`); players' own text (bets, goals, tasks).
`plural()` now takes English forms (one / many). CLAUDE.md updated accordingly.

**2026-12-01**: item level / GearScore fixed (Blizzard dropped `equipped_item_level` and item `level` ~25 Nov): `bnet_item_lvl`
cache + `bnet_item_lvl_fill()` + `bnet_avg_ilvl()`, wired into `guild_sync` and `watch_fetch`; applied live by string
replacement on the live definitions, whitespace-stripped md5 of both functions equals supabase.sql. Cache prefilled (287 item
ids, ~60 not in Blizzard's data -> lvl 0). User chose Blizzard only, no Wowhead fallback. Security advisors: nothing new.
GitHub Actions: dims.yml runs on schedule daily (9-12 h late); ah.yml scheduled runs only 2-3 a day, the `ah-watchdog` pg_cron
job dispatches the rest (24 snapshots / 24 h): suggest keeping the watchdog for good (not yet decided by the user).
All 5 accounts changed the start password. Sidebar account controls are now the sidebar's bottom bar (desktop).

**2026-12-01 (later)**: auction watchlist + alerts (option A, site open only). `players.ahw` validated by `patch_doc`
(12/12 cases in a rolled-back live test, row cap included), RPC `ah_watch` (~110 ms). Applied live (patch_doc by string
replacement, comment-stripped md5 equals supabase.sql). Discord delivery (option C) is planned for a later session.
**Next performance task**: `ah_spark` takes ~2.7 s against anon's 3 s statement_timeout, so 7-day sparklines (Items list and
Watchlist) often fail with HTTP 500 when several people have the site open (`ah_flow24` ~0.4 s, fine). A rewrite with per-key
access was much slower (36 s); it needs a precomputed narrow store (e.g. per item and hour, or a sparkline cache refreshed by
`ah_publish`).

**Open, in the user's order:**
1. (done: English UI, see above)
2. (done: menu option C, see CLAUDE.md "Menu"; 17 → 12 items, tabs for merged pages, phone tab bar)
3. Auction «new / gone» estimate looks wrong: one hour had 856k new and 857k gone units (27% of all units). Likely commodity
   lots get new ids each hour, so `flow()` in scripts/ah.py counts relisted units as gone. The item list's «Ушло 24 ч» /
   «Уходит» columns use the same data. Investigate before showing «Ушло за час» again.
4. Remaining review findings (not done): login token wiped on any network error (`whoami` catch → setAuth(null));
   `emit()` calls every listener on any change (~25 renders per event); supabase-js from CDN without SRI and the 3D viewer
   iframe without sandbox; `ah.py` falls back to a reduced publish on any error; no size cap on a merged row; `docs_history`
   has no retention; one account still has the public start password «Forever» (ask that player to change it).
5. Older checks from 2026-11-22 (dims.yml / scheduled ah.yml → remove `ah-watchdog`; Zul'Farrak count; reference refresh
   from ~22:00 UTC 23 Nov) were not re-run in this session.
6. Task 2 of 2026-11-22 (recipe sources from Wowhead item XML) not started.

Last updated: 2026-11-23. Only verified facts; "not verified" says so explicitly.

## Current state

- Live site: https://kirillyoutopia.github.io/forever-planner/ (GitHub Pages from `main`). `index.html` is the site, `old.html` the
  previous one, `v2.html` only redirects.
- Everything is merged: last PR #34 (`0c7734b`). Branch `redesign/v2` has nothing beyond `main`; working tree was clean at 2026-11-22.
  The user merges only on «влей» / «вливай», via the GitHub API (no `gh` here; token from `git credential fill`).
- Supabase: all server code is in `supabase.sql` (re-runnable); the user runs it by hand in the SQL Editor. He has run it, plus
  `talents_import()` (467 talents saved) and `watch_fetch('us.xaryu-forever')`. Cron was NOT changed (his instruction since 2026-11-18).
- 2026-11-20 shipped (PRs #30–#34): Apple-style restyle (system font, borderless rounded surfaces, `--radius-*`, `--shadow-*`,
  `--material`, `--bar`); «Профессии» bars 0–300; dungeon tiles with art + dungeon page `#dg/<name>`; news cards with text/picture;
  character comparison `#cmp/<a>/<b>`; talents tab; «Стримеры и друзья» `#streamers`; `#ah` auction placeholder.

## Talents (what is verified)

- Layout comes from Wowhead's calculator file (`https://nether.wowhead.com/forever/data/talents-classic`), saved weekly by
  `talents_import()` into `gtalents/forever` (467 talents, 180 KB). Blizzard has no talent layout API for Classic-era.
- Blizzard's `/specializations` confirmed on real data (Xaryu): per talent `talent.id`, `talent_rank`, `spell_tooltip.spell.id`,
  `spell_tooltip.description` (text of the learned rank). Its talent ids (134xxx–135xxx) differ from Wowhead's (104xxx–113xxx), so
  `bnet_talents()` stores `[id, rank, spell id]` and the page matches by spell id against each talent's rank spells (`talIndex()`).
  Result for Xaryu: 16 of 16 learned talents matched. `tlx` keeps one raw talent entry per sheet for checking the shape.
- Dual spec: `tl` (active) / `tl2`; the other streamers already have a second set (e.g. Jokerd 20 talents).
- NOT yet seen: guild characters (`gchars`) have no `tl` until the next hourly `guild_sync` (check:
  `select id, data->'tl' from docs where coll = 'gchars' limit 3;`). The 9 other streamers were synced before the spell-id fix:
  their `tl` has no spell ids until the next sync; refresh one by one with `select public.watch_fetch('<id>');`
  (`watch_sync()` of all 10 makes >100 Blizzard requests and times out in the SQL Editor, although it does finish on the server).
- Idea: for learned talents show Blizzard's own `spell_tooltip.description` instead of Wowhead's text.

## Streamers («Стримеры и друзья»)

- Hidden `bnet_watch` (id `<region>.<slug>`), `watch_fetch(p_id, p_tok, p_icons, p_full)`, `watch_sync()` (called by `guild_sync`),
  admin RPCs `watch_add` (light fetch: profile + pictures only) / `watch_del`; page reads `wchars/{id}` incl. `hist` per day.
- Seeded 10: Xaryu Forever, Shobek Forever, Grubtor Steelheart (EU), Pshero Brickasso (EU), Black Lizard, Esfand Television,
  Savix Ashwalker, Pikaboo Themove, Asmongold Thereal, Jokerd Prime (EU). Names checked on forever.raider.io. US characters work.
- Their cards open as normal character cards (`#char/us.xaryu-forever`) and can be compared with guild characters.

## Auction («Аукцион», `#ah`, placeholder only)

User's answers (2026-11-22): Horde + neutral (Blackwater) houses, all items, history 30 days (Blizzard API terms: max 30-day TTL),
OK to add a new component (Edge Function or GitHub Actions) for parsing snapshots.
Research: Blizzard Game Data API `connected-realm/{id}/auctions/{2 Alliance | 6 Horde | 7 neutral}` in namespace `dynamic-forever-eu`
(NOT yet called by us; goblinkassa.vmikhailov.dev proves it works: EU PvP Horde ≈ 326k lots, hourly). No seller in data. Their own API
must not be used (their terms forbid it). One snapshot ≈ 30 MB JSON: too big to parse in free-tier Postgres (`http` extension).
Risks of the new component (to discuss before building):
- GitHub Actions: scheduled runs can lag by minutes and are paused after 60 days without repo activity; Blizzard secret goes into
  Actions secrets; writing back needs an RPC guarded by a shared secret (`ah_publish`), never the anon key. Plenty of memory.
- Edge Function: tight memory/time limits for a 30 MB response (not checked); secrets in Supabase.
- "All items" needs names/icons/quality for ~5–10k items: load in slices into a hidden cache table (like `bnet_recipes`).
- Storage: keep only aggregates per item (min buyout per unit, median, quantity, lots); ≈0.3–1 MB/day; delete after 30 days.
Recon DONE 2026-11-22 (node script with the creds from `../wow-guild-backend/.env`, values never printed; raw files only in the
session scratchpad):
- Forever has NO realms / connected realms (`connected-realm/index` in `dynamic-forever-eu` = 404; characters and guilds carry no
  realm). Instead: `ruleset/index` → 1 PvP, 2 Normal, 3 Roleplay, 15 Roleplay PvP. Our characters: `ruleset` = 1 (PvP).
- Houses: `ruleset/1/auctions/index` lists 15 ids: Alliance 110 111 112 119 123, Horde 113 114 115 120 124, Blackwater
  116 117 118 121 125. 112/115/118 are empty. Disjoint lot ids and very different prices (Peacebloom 2.40s in 113 vs 0.38s in 114)
  → each triple is a separate server economy. The API does NOT say which one is ours: identify with an in-game price check.
  SOLVED: the ruleset in the path is ignored (`ruleset/2|3|15/auctions/index` list the same ids; `ruleset/2/auctions/113` = same
  data). The 12 non-empty ids are ALL houses of the region: 4 rulesets × (Alliance, Horde, Blackwater), as wowfah.com describes
  ("no realms; everyone on your ruleset and faction in your region shares one house"; Blizzard doesn't say which ruleset is which).
  So 110/113/116 and 111/114/117 (big) = PvP and Normal, 119-121 and 123-125 (small) = RP / RP-PvP, 112/115/118 empty.
  Regions are split by host, not by id: us/kr/tw list the same 15 ids, but US 113 shares 0 lot ids with EU 113. So the 4 non-empty
  EU PvP economies (110/113/116, 111/114/117, 119/120/121, 123/124/125) are inside EU (guess, not verified: language servers).
  OURS = Horde 113 (user's in-game check 2026-11-22: Peacebloom min 2s40 = 113's price). Blackwater: probably 116 (id pattern
  110/113/116; prices only weakly closer to 113 than 117's are: median |log ratio| 0.51 vs 0.56), NOT confirmed in game.
  Lots incl. commodities: 113 = 308k, 114 = 284k, 120 = 34k, 124 = 40k (Goblin Kassa's "EU PvP Horde ≈ 326k" fits 113 or 114).
- Two endpoints per house: `ruleset/1/auctions/{id}` = non-stackables, every lot `quantity` 1, `buyout`/`bid` (copper), item
  `{id, context?, modifiers?, bonus_lists?}`, `time_left`; `ruleset/1/auctions/{id}/commodities` = stackables with `unit_price`.
  No seller. Top keys: `_links, auctions, id, name, commodities, ruleset`.
- Sizes (gzip on the wire, <0.6 s each): big Horde 113: 16.5 MB / 166k lots / 5.6k items + commodities 12.4 MB / 1.36k items /
  2.6M units; 114 similar; small houses (120, 124) ≈ 1.5–1.8 MB each. Last-Modified ≈ hourly. ~300 of 1360 commodity ids are > 200000
  (new Forever items, need names from the item API).
Decisions (2026-11-22): GitHub Actions + Python (stdlib only). Site: hourly per-item aggregates for 7 days + daily for 30 days.
Local: raw gzipped snapshots kept LONGER than 30 days in `D:\PythonProject\wow-ah-data` (user's choice, aware of the Blizzard terms
note above); run by hand for now (no Task Scheduler).
Done: `scripts/ah.py` (uncommitted at time of writing): fetches 113/116 items + commodities, archives raw gz as
`YYYY/MM/DD/HHMM_<house>_<kind>.json.gz` (time = Last-Modified UTC, no duplicates), prints [min, market (avg of cheapest 10% units),
qty, lots]. Verified: `--selftest`, a live run, a repeat run. Snapshot Last-Modified stayed 13:23 UTC for >1 h → roughly hourly.
Built (uncommitted, SQL NOT run yet): `supabase.sql` section "auction prices": hidden `ah_hour(house, at, d)` (7 days) and
`ah_day(house, day, at, d)` (30 days, Paris day: min of mins, avg of the rest, recomputed on every publish), `d` =
`{item id: [min, market, qty, lots]}`; `ah_publish(secret, house, at, d)` (anon-callable, guarded by `bnet_config` k='ah_secret',
houses 113/116 only, also deletes old rows), page reads `ah_latest(house)`, `ah_item(house, item)`. Kept out of `docs` because
the page loads all of `docs` + realtime. `scripts/ah.py --publish` (Supabase URL/anon key read from config.js);
`.github/workflows/ah.yml` hourly at :35 + manual run. Body ≈ 180 KB (113) / 104 KB (116). Reviewed by an independent agent:
no blocking issues. Verified: selftest; publish request reaches Supabase (404 = function not created yet).
LIVE since 2026-11-22: SQL run, `ah_secret` + GitHub secrets set by the user, merged as PR #35 (`40b3ad0`). Manual
workflow run succeeded; `ah_latest` returned 7003 items for 113 and 4226 for 116 (snapshot 14:23 UTC), `ah_item` returned one
hourly + one daily point. Anon can't read `ah_hour` directly (401); wrong secret → `denied`.
Page `#ah` LIVE 2026-11-22 (PR #36, `0e16b77`; names filled by the first run: 7083 ids, all named; checked on the live site): house switch (113/116, localStorage `wf-ah-house`), KPIs, search
(English names) + type filter + sortable list (100 rows, «Показать ещё»), item card `#ah/<id>` with price/quantity charts
(`ahChart`, same hover as `lineChart`; hourly 7 d / daily 30 d). Goblin Kassa note removed. Item names: hidden `ah_meta`
('items' / 'classes'), filled by `scripts/ah.py --publish` for ids it hasn't seen: Blizzard search in `static-forever-eu`, then
`static-classic1x-eu` (Forever's catalogue lacks lots of plain Classic gear), then Wowhead tooltip (`dataEnv=16`, max 400/run);
on live data all 7058 ids got names. New Forever icons (Skyborne) are not on Blizzard's image server: those show no icon.
Reads: `ah_names()`, `ah_before(house, at)` (24 h comparison). Verified in headless Chrome 1400/375 px with live snapshots and
names built by the same code; charts only with injected fake history (one real snapshot at the time). Reviewed by an independent
agent; its 3 findings fixed (Wowhead limit marked ids unknown forever; "no snapshots" state stuck on «Загружаю…»; a failed name
lookup failed the hourly run).
«Крафт гильдии» tab (2026-11-22, page-only, no data changes): `ahCraftRows` / `ahCraftHtml`. Recipes known by guild members
(`grec`), reagents matched by English NAME to ids via `ah_names` (`gcat.r[id].re` has names only), cost = Σ market × qty, sale =
product min × `q` (crafted quantity) × (1 − 5%, or 15% for Blackwater 116). Live check: 602 recipes, 2 with an unpriced reagent
(Raw Summer Bass unknown, SAF-T Casing not listed), 69 enchants without a product, 49 products not listed, 483 fully priced,
144 profitable. Known gap: NPC-vendor reagents (thread, vials, flux) are priced at the auction (shortcut comment in code);
rare reagents with few lots skew the cost (e.g. Refined Deeprock Salt ≈ 70g in one snapshot).
Vendor reagents + «Сырьё» (2026-11-22): `ah_meta.items` entries got a 9th field = vendor buy price per unit
(`purchase_price / purchase_quantity`); `scripts/ah.py` re-looks up once every Blizzard-sourced entry with < 9 fields. Blizzard's
API doesn't say WHICH items vendors sell, so `AH_VENDOR` (31 ids: thread, vials, dyes, flux, spices, salt, rods, wood, milk,
water, flour, bleach) is hand-made (inferred, flagged in the page note); such reagents count at min(vendor, auction).
Local check with the new catalogue: 15 vendor reagents used in 208 places, profitable recipes 144 → 147. «Сырьё» tab = item
list filtered by Trade Goods subclass (`AH_RAW`: 7.9 herbs, 7.7 metal & stone, 7.6 leather, 7.5 cloth, 7.8 cooking,
7.10 elemental, 7.12 enchanting). Until the first run after deploy the live catalogue has no vendor prices (page falls back to
the auction price).
LIVE: PR #38 (`f5ce89f`) + #39 (search retries). On GitHub's runner Blizzard's search answered HTTP 500 twice in a row (locally
the same lookups passed), so `search()` now retries 5xx twice and logs the failing query; the next run backfilled 6920 entries
(vendor price present on 6920 of 7130; the rest are Wowhead-sourced or unknown). Live check: 15 vendor reagents, «Сырьё» 40 herbs.
«Вендор флип» (2026-11-22, stage 1 of the user's 4-stage plan): `scripts/ah.py` reads vendor sell prices (ah_names field 7) at the
start and appends [units below vendor price, their buyout cost] to an item's array when such lots exist (no SQL change; daily
aggregates use indices 0..3 only). Page `ahFlipHtml`: max buy price = vendor price, units, invest, profit, margin; filters
«Реагенты профессий гильдии» (`ahGuildRecipes` + `ahIdOf`, shared with «Крафт гильдии») and minimum margin. Snapshot 18:23:
231 items, ~1559g to invest for ~1.9g profit (mostly crafted gear listed 2–10c below vendor), a few real finds (Thick Leather +175%).
Stages 2 + 3 (2026-11-22, built, SQL + script + page): `ah_hour.t` / `ah_day.t` snapshot totals ({items, lots, units, max lot
id, new, gone}; day: averages + sums), `ah_publish(..., p_t, p_ladder)` (old 4-arg version dropped; defaults keep 4-arg calls
working), price ladder of stackables in `ah_meta` 'ladder:<house>' (latest only, cheapest 12 price steps, ~123 KB), RPCs
`ah_totals`, `ah_ladder`, `ah_craft_items` (gcat iids → script adds recipe products' vendor prices to the catalogue: 2301 iids,
1068 were new). Tabs «Обзор» (`ahOverviewHtml`) and «Крафт → NPC» (`ahNpcHtml`: main reagent = priciest non-vendor one; max price
= (revenue − other reagents at market − target) / qty; units/crafts from the ladder; transmutes capped at 1/day, other cooldown
crafts are not — shortcut comment). Checked locally with injected ladder/totals/catalogue (real ladder, synthetic totals).
Review fixes: ah.py falls back to a prices-only publish if the 6-arg ah_publish is missing; new/gone only when the previous
snapshot is ≤ 90 min older; «Итого» costs only the units actually used (cheapest first).
LIVE: PR #42. Stage 4 «Тренды» (`ahTrendsHtml`, page-only): latest snapshot vs `ah_before(now − 1/6/24 h)`; price moves only with
≥ 3 lots on both sides and market ≥ 10c; "Скупают"/"Завалили" by unit count (≥ 20 units); "Новые флипы" hidden when the older
snapshot predates flip numbers. Reviewed; 3 minor findings fixed.
Next (agreed 2026-11-22): redesign the «Предметы» tab after wowfah.com (user's screenshot): coloured g/s/c prices, 1H column,
market price explained, «Ушло за 24 ч (оценка)» + sell-through from per-item flow (new column `ah_hour.g`, RPCs `ah_prev_g`,
`ah_flow24`, `ah_spark`), 7-day sparklines, left filter panel (categories with counts, sorts, quick views, rarity/level/price),
hover card with the Wowhead tooltip as text. Step 1 = data (SQL written in supabase.sql, script next), step 2 = list, step 3 = hover.
Step 1 LIVE (PR #44, SQL run by the user): money `12g 34s 5c` (`fmtCu` returns HTML, `fmtCuT` plain for SVG axes; tokens
`--coin-g/s/c` in all three theme blocks), `ah_hour.g` per-item flow from `scripts/ah.py` (`flow()`), RPCs `ah_prev_g`,
`ah_flow24`, `ah_spark`. The job skips a snapshot it already published. First flow rows after deploy have units only; "gone"
needs two consecutive snapshots with g.
Steps 2 + 3 (built, reviewed separately): `ahItemsRender` (static filter markup #ah-items/#ah-filt; `ahGet` cache per key +
snapshot; categories, sorts `AH_SORTS`, quick views `AH_QUICK`, columns 1 ч / Ушло 24 ч / Уходит / 7 дней), KPI «Ушло за час»;
hover card `ahTipShow` (`gTipPlace` shared with gear tooltips). Review fixes: sparkline cache per item with a 400 ms debounce
(`ahSparkNeed`), paging reset, 250 ms hover intent, ahGet errors retried after 30 s, flow-based quick views explain missing data.
Architecture decision 2026-11-22 (docs/DECISIONS.md, user's request): dimension tables in the DB refreshed daily, facts hourly,
Blizzard first, Wowhead marked, the page calls no game API. First applied to items: hidden `dim_item` (tooltip lines + src),
`dim_item_put` (Blizzard previews formatted by `bnet_item_tip`), `dim_item_ids`, `dim_item_get`; `scripts/ah.py --dims` +
`.github/workflows/dims.yml` (daily 04:10 UTC); hourly job adds new ids (≤ 2000/run). Speed check: 200 ids in 4.8 s (143
Blizzard, 57 Wowhead). Other one-off caches (recipes, achievements, quests, icons) still to move to the daily refresh.
LIVE: PR #45 (2026-11-22). First dims.yml run took 14 min: 8260 ids, dim_item = 4901 blizzard / 3108 wowhead / 251 none; hover
card on the live site reads it. GitHub's scheduler skipped every scheduled ah.yml run on day one: TEMPORARY pg_cron job
`ah-watchdog` (:50 hourly, `ah_watchdog()`) dispatches ah.yml / dims.yml when data is stale; GitHub token in
`bnet_config.gh_token` (fine-grained, Actions only, set by the user). Remove with `select cron.unschedule('ah-watchdog');` once
GitHub's schedule runs on its own. The Supabase connector now works in Claude Code (project `hgqjimpyxfcaaflapcnw`).
2026-11-22 later (built, not merged when written; SQL already applied live via the connector): «Рейды» view (#raids: big
countdown #rd-*, cards from RAIDS with art: Blizzard zone art for Onyxia / Hyjal, Wowhead screenshot 1300020 for Barrow Deeps);
«Состав гильдии» on «Гильдия» (`renderMembers`: joins / leaves from glevels day snapshots, first day = baseline); daily refresh of
bnet_recipes (at, item_at), bnet_ach_info (at), bnet_quest_areas (at) inside the existing 5-minute fill jobs: missing rows first,
stale rows at most half the time budget, a failed / 404 refresh keeps stored data, failures retried after ~1 h. Verified live by
marking 3 recipes / 2 achievements / 2 zones stale and running the fill functions. Reviewed; 3 SQL findings fixed before applying.
Open question from the user: Hele Pirozochek's Zul'Farrak = 22 in the API vs 31 in game; profile's last login 17:17 UTC, so most
likely API lag after logout. Re-check the next day.
Other ideas: craft profit on the recipe cards in «Профессии»; stack size per item for gatherers.

## Pending decisions

- `docs/INSTRUCTION_PROPOSALS.md`: proposals for project `CLAUDE.md` NOT applied (dungeon page + design tokens; comparison + `wchars`;
  talents, `#streamers`, `#ah`). Apply only on the user's approval.

## Open ideas (need a go-ahead)

1. Discord notifications for craft orders (webhook via `pg_net`, URL in a hidden table; open question: @mentions need Discord ids).
2. Raider.IO population stats (no public API; server-side scrape of forever.raider.io/population/eu/pvp, needs a new cron job).
3. Picture for Shaper's Terrace (Wowhead has no guide yet); dungeon art is `DG_ART` (Blizzard zones) / `DG_WH` (Wowhead guide covers).
4. Recipe sources (trainer/vendor/drop) parsed from Wowhead; cron-load tidy-ups (not allowed for now); Cloudflare cache for `modelviewer`.

## Not verified / known gaps

- News pictures and descriptions on the live page (SQL was re-run; `news_sync` runs every 30 min): not looked at.
- Talents for guild characters on the live page; `patch_doc` rules for `orders` with two real accounts.
- Everything was checked in headless Chrome with live data; the user's own phone screenshots are the only real-device check.

## Working notes for the next session

- Python 3.13.9 IS installed: run it as `py` (plain `python` hits the Microsoft Store stub). `gh` CLI not found in PATH (checked
  2026-11-22). Node 24 is also there. Old note: served with a tiny node static server on port 8000; screenshots via Chrome headless + DevTools (scripts
  lived in the session scratchpad and may be gone).
- Editing `supabase.sql` / `index.html` from scripts: NEVER use `String.replace` with text containing `$$` or `$'` (it corrupted the SQL
  once; caught by review). Use plain splices (`indexOf` + `slice`). Line endings (checked 2026-11-22): git stores LF; the working
  copy of `supabase.sql` is CRLF, `index.html` / `CHANGELOG.md` / docs are LF. Keep whatever the file already has.
- Send risky or SQL changes past an independent reviewer agent; report only what was actually run.
