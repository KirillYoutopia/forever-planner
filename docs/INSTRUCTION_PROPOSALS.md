# Instruction proposals

Proposed changes to CLAUDE.md files. Not active until approved.

## 2026-12-01: project CLAUDE.md, auction watchlist and alerts (APPLIED 2027-01-01, approved by the owner)

**Reason:** new stored field and RPC (applied live 2026-12-01 with the user's approval), plus page-side alerts.

**Affected file:** `CLAUDE.md` (project)

**Proposed wording:**
1. In the `players/{id}` list, add:
   ```
   - `ahw`: `{ [itemId]: { lo?, hi? } | false }`, the auction watchlist (`false` = removed, since patches only merge). `lo` / `hi` are alert limits in copper against the minimum buyout (null = none). `patch_doc` checks the shape and caps it at 100 watched items (300 keys) for the whole row.
   ```
2. In the Auction section, add:
   ```
   - Watchlist tab (`ahWatchHtml`, star `ahStar` / action `ahfav`, limits `ahlo` / `ahhi`). Alerts (`notify`, `notifyCheck` in `render()`, `ahAlertPoll` every 10 min via the RPC `ah_watch(house, ids)` on house 113) work only while the site is open; settings in localStorage `wf-notif`, crossed limits in `wf-nprice:<player>`. Push when the site is closed (Discord) is planned, not built.
   ```

## 2026-12-01: project CLAUDE.md, item levels (DROPPED 2027-01-01 by the owner: outdated, Wowhead fallback added 2026-12-14 and CLAUDE.md already describes it)

**Reason:** around 2026-11-25 Blizzard's API stopped returning `equipped_item_level` and each equipped item's `level`; the sync
now fills them from Blizzard's static item data (applied live 2026-12-01 with the user's approval). The user decided item
levels come from Blizzard only (no Wowhead fallback).

**Affected file:** `CLAUDE.md` (project)

**Proposed wording:** in the `gchars/{slug}` bullet, after "Icon URLs are cached in the hidden `bnet_icons` table.", add:
```
Item levels: Blizzard no longer sends them (since ~2026-11-25). `bnet_item_lvl_fill()` caches each item's level from Blizzard's static item data (`static-forever`, then `static-classic1x`; 0 = in neither, many new Forever items) in the hidden `bnet_item_lvl`; `ilvl` = `bnet_avg_ilvl(items)`, the average of the equipped items with a known level. Blizzard only, by the owner's choice (no Wowhead fallback).
```

## 2026-11-23: project CLAUDE.md, stricter write rules, lazy collections, English UI (APPROVED 2026-11-23; items 1–5 APPLIED 2026-11-23, item 6 SUPERSEDED: on 2026-11-23 the user chose English as the only UI language instead of a switch, applied directly to CLAUDE.md)

**Reason:** `patch_doc` rules changed (applied live 2026-11-23, approved by the user); `store.js` now loads `gcat` and
`gtalents` only on demand; the user chose an EN/RU interface switch with English as the default, which contradicts
"keep all user-facing text in Russian".

**Affected file:** `CLAUDE.md` (project)

**Proposed wording:**

1. In the `pays` bullet, replace "Either party (or the admin) can record one" with:
   ```
   Only the receiver (`to`, with `by` = themselves) or the admin records one
   ```
2. In the `rolls` bullet, after "`patch_doc` lets the page set only `deleted` on them.", add:
   ```
   A finished duel (`loser` set) is hidden only by an admin.
   ```
3. In the `bets` bullet, add:
   ```
   `q`, `opts`, `cat` and `by` are fixed after creation; anyone sets the first `result`, only the author or an admin changes it.
   ```
4. In the `patch_doc` bullet of "Stack and files", add:
   ```
   `players` rows accept only known keys with checked shapes (class, race, role and pick values from the lists).
   ```
5. In the `store.js` bullet, add:
   ```
   - Big collections (`LAZY`: `gcat`, `gtalents`) are not in the initial load; `db.want(coll)` fetches one and keeps it live. `wantLazy()` asks for them when a view that uses them opens; a new user of these collections must be covered there.
   ```
6. Replace the first paragraph's "The UI text is in Russian, so keep all user-facing text in Russian (game names stay in English)." with (only once the switch exists):
   ```
   The UI has English (default) and Russian, switched next to the theme; every user-facing string goes through `tx()` (Russian text as the key, English in `i18n.js`). Game names stay in English.
   ```

## 2026-11-18: project CLAUDE.md, after v2 became the main page (APPLIED 2026-11-20, approved by the user)

**Reason:** the redesigned site moved from `v2.html` to `index.html`; the old page is now `old.html`. The data model also gained
the full recipe catalogue in `gcat`, craft orders and favourites, none of which CLAUDE.md describes.

**Affected file:** `CLAUDE.md` (project)

**Proposed wording:**

1. In "Stack and files", after the `index.html` line:
   ```
   - `old.html`: the previous version of the site, kept unchanged. `v2.html` only redirects old links to `index.html` (keeping the `#...` part).
   - `supabase/functions/modelviewer`: Edge Function that proxies Wowhead's 3D model viewer files for the character card.
   ```
2. In the "Рецепты" bullet, replace "(only recipes someone in the guild knows)" with:
   ```
   (the recipes someone in the guild knows plus, since 2026-11-18, the rest of the catalogue of the guild's professions; the page tells them apart with `grecipes` and shows them as «Неизученные». `iid` = the crafted item's id, linked to Wowhead)
   ```
3. New bullet under the data model:
   ```
   - `orders/{id}`: `{ by, prof, rid, n, note, st: "open" | "taken" | "done", taker, doneAt, at, deleted }`, craft orders on the "Профессии" page. `patch_doc` lets the author create, comment and cancel; a player whose main or twink knows the recipe takes it and marks it done. `players/{id}.fav` `{ "Profession:recipeId": true | false }` holds favourite recipes. The menu badge (`renderOrderBadge()`) counts orders waiting for the logged-in player.
   ```

## 2026-11-20: project CLAUDE.md, dungeon page and the restyle (APPLIED 2026-11-22, approved by the user)

**Reason:** a new view (`#dg/<name>`) and new design tokens exist that CLAUDE.md does not describe; the old fonts are gone.

**Affected file:** `CLAUDE.md` (project)

**Proposed wording:**

1. At the end of the "Подземелья" bullet:
   ```
   Each tile opens a dungeon page (`#dg/<dungeon name>`, view "dungeon", `renderDg()`; shared data from `dgData()`): records, who went how often, characters in the level range now, kills per day from `glevels/{day}.bk`. Official art comes from `render.worldofwarcraft.com/<region>/zones/<slug>-small|large.jpg` (map `DG_ART`); the new Forever dungeons have none.
   ```
2. In "Code conventions", replace the Colors line with:
   ```
   - Colors, radii, shadows and the sidebar material are CSS custom properties on `:root` (`--radius-lg/md/sm`, `--shadow-1/2`, `--material`, `--bar` for neutral data bars), dark theme by default plus a light theme. Use the tokens, never hardcoded colors. The font is the system font (no web fonts). Gold (`--accent`) marks the current choice, not ordinary data.
   ```

## 2026-11-20: project CLAUDE.md, character comparison and watched characters (APPLIED 2026-11-22, approved by the user)

**Reason:** two new views/data the file does not describe.

**Affected file:** `CLAUDE.md` (project)

**Proposed wording** (new bullets under the "Гильдия" tab section):
```
- Comparison (`#cmp/<id>/<id>`, view "cmp", `renderCmp()`): two characters as mirrored bars plus two-line day-by-day charts; opened from «Сравнить с» on the character card. An id is a guild slug or `<region>.<slug>` for a watched character.
- `wchars/{region}.{slug}`: characters outside the guild (streamers, friends) `{ at, label, region, name, surname, level, cls, race, ilvl, avatar, items, st, pvp, profs, ast, achn, q, hist: { day: { lv, il, qd, hk, dt } }, deleted }`. The list lives in the hidden `bnet_watch` table; admins add and remove via `watch_add` / `watch_del` on the comparison page; `watch_sync()` (called by `guild_sync()`) refreshes them hourly. Read-only for the page.
```

## 2026-11-22: project CLAUDE.md, talents, streamers page, auction stub (APPLIED 2026-11-22, approved by the user; the auction part superseded by the new «Auction» section)

**Reason:** new data and views that the file does not describe.

**Affected file:** `CLAUDE.md` (project)

**Proposed wording** (new bullets under the "Гильдия" tab section):
```
- `gtalents/forever`: `{ at, t: { [treeId]: [[talentId, row, col, icon, maxRank, requiredTalentId, itsRank, treePointsNeeded, name, [description per rank], [spell id per rank]]] } }`, the talent trees of all classes, loaded weekly by `talents_import()` from Wowhead's WoW Forever talent calculator (Blizzard has no layout API). `gchars/{slug}.tl` / `.tl2` = learned talents `[[blizzardTalentId, rank, spellId]]` of the active / second set (from `bnet_talents()`); the page matches them to the trees by spell id (`talIndex()`), because Blizzard's talent ids differ from Wowhead's. Shown on the card tab «Таланты» (`cardTalents()`, tree ids per class in `TAL_TREES`).
- «Стримеры и друзья» (`#streamers`, `renderStreamers()`): cards for `wchars`; a watched character opens the normal character card (`#char/<region>.<slug>`).
- «Аукцион» (`#ah`): hourly prices of houses 113 (PvP Horde) and 116 (PvP Blackwater) from Blizzard's `ruleset/1/auctions/{id}` (+ `/commodities`). GitHub Actions (`.github/workflows/ah.yml`, `scripts/ah.py`) sends per-item aggregates `{ [itemId]: [min, market, qty, lots] }` (copper) to `ah_publish` (shared secret `bnet_config.ah_secret`) into the hidden tables `ah_hour` (7 days) and `ah_day` (30 days), kept out of `docs` because the page loads all of `docs`. The page reads them with `db.call('ah_latest', { p_house })` and `db.call('ah_item', { p_house, p_item })`.
```

## 2026-12-15: project CLAUDE.md, Warcraft Logs reports (APPLIED 2026-12-20 with the raid pages, wranks and raid fame; asked by the owner: "finish the update")

**Reason:** a new collection, script, workflow and RPC that the file does not describe.

**Affected file:** `CLAUDE.md` (project)

**Proposed wording** (new bullet under the "Гильдия" tab section, after «Рейды»):
```
  - Warcraft Logs: `wlogs/{reportCode}`: `{ code, at, title, start, end, owner, zone, bosses: [[encounterId, name]], fights: [{ id, enc, name, kill, s, d (ms), pct (boss health left), size, p: [[name, class, spec, role, per second, parse %]] (kills only; healers by HPS) }] }`, plus per pull `dead: [[name, ms into the pull, killing ability]]`, `dps` / `hps: { name: per second }`, `int: { name: interrupt casts }`, `c: { name: [consumable names] }` and per report `il: { name: item level }`, `cls: { name: class }`, `cons: { consumable name: flask | elixir | food | other }` (anything else in `c` is a potion cast). Lazy collection (store.js `LAZY`). «Рейды» shows a tile per raid (`renderRaidTiles()`); the raid page `#raid/<RAIDS id>` (view "raid", `renderRaid()`, `raidData()`) shows bosses, players, deaths and nights (`logCard()`). Written only by `scripts/wcl.py` through `wcl_put` (secret `ah_secret`); run by hand (`.github/workflows/wcl.yml`, secrets `WCL_CLIENT_ID` / `WCL_CLIENT_SECRET`, or locally with `--env ..\wow-guild-backend\.env`); no codes = refresh the stored reports. WoW Forever reports are read through `www.warcraftlogs.com`: the `forever.` API refuses keys not opted into its new rate limits.
```

## 2026-12-16: project CLAUDE.md, What's new page and the user-facing changelog (APPLIED 2026-12-20)

**Reason:** CHANGELOG.md is now shown on the site, so its style is a rule; and a new view.

**Affected file:** `CLAUDE.md` (project)

**Proposed wording** (new bullet under "Code conventions"):
```
- `CHANGELOG.md` is shown to logged-in players on «What's new» (`#changes`, `renderChanges()`): entries are short, high-level, in the players' words, newest first, headed `## YYYY-MM-DD (title)`. The same page has a data status built from loaded data with the admin page's thresholds (`ADM_SRC`).
```

