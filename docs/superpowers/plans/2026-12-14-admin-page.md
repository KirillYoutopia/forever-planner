# Admin page Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** an admin-only `#admin` view showing data freshness, job and workflow runs, manual runs, job pause/resume, recent edits with undo, and accounts.

**Architecture:** admin-only security-definer RPCs in `supabase.sql` (session checked via `auth_session`), read on demand by a new `admin` view in `index.html`. No new data in `docs`.

**Tech Stack:** Postgres (pg_cron 1.6.4, `http`), vanilla JS.

**Spec:** `docs/superpowers/specs/2026-12-14-admin-page-design.md`

## Global Constraints
- No secrets on the page, not even "set / not set"; only `gh_started:*` from `bnet_config` may be returned.
- Every new RPC: `security definer set search_path = public[, extensions]`, first line checks `auth_session(p_token).admin`, raises `'admin only'`.
- `supabase.sql` stays re-runnable; English UI; colours from tokens; `esc()` on all text; clicks via `data-act`.
- Live apply only after the owner's OK; `get_advisors` afterwards.

## Review Focus
- A non-admin (or logged-out) call to any `admin_*` RPC → `admin only`, no data. Test in Task 1.
- "Run guild" pressed twice quickly → second call refused (job exists / cooldown), only one `guild_sync()`. Test in Task 2.
- Undo of a row from a collection outside `patch_doc`'s allow-list (e.g. `gchars`) or an unknown hid → refused. Test in Task 2.
- GitHub API down or token missing → `admin_gh_runs` returns `[]`, page still draws the rest. Test in Task 1 (no token in tx).
- Non-admin opening `#admin` sees "Admins only." and no RPC is called. Test in Task 3.

---

### Task 1: read RPCs (`admin_status`, `admin_gh_runs`) + history author

**Files:** Modify `supabase.sql` (after `ah_poll` section: new "Admin page" section; `docs_history` column + trigger; `patch_doc` `set_config`).

**Interfaces — Produces:**
- `admin_status(p_token text) returns jsonb` → `{ now, fresh: {key: ts}, jobs: [{name, schedule, active, last_at, last_status, last_s, last_msg, fails24}], runs: [[job, start, secs, status, msg]], gh: {"ah.yml": ts, "dims.yml": ts}, edits: [[hid, coll, id, by, at]] }`.
- `admin_gh_runs(p_token text) returns jsonb` → `[[wf, created_at, status, conclusion, event, secs, html_url]]`.

- [ ] Step 1: in a rolled-back transaction, create the functions and check: with a fake non-admin token → error `admin only`; with an admin session (insert one in the tx) → `fresh` has keys `roster chars recipes zones watch talents news ah113 ah116 ahday hist dims`, `runs` ≤ 60, `edits` ≤ 40, no key named like `secret|token|client`.
- [ ] Step 2: `patch_doc` gets `perform set_config('wf.by', s.pid, true);`; trigger inserts `by_player`. In tx: patch a `tasks` row as admin → newest history row has `by_player` = that player.
- [ ] Step 3: commit.

### Task 2: action RPCs (`gh_dispatch`, `admin_run`, `admin_job`, `admin_undo`) + `cron-clean`

**Interfaces — Produces:** `gh_dispatch(wf text) returns int` (HTTP status; internal, revoked from anon); `admin_run(p_token, p_what text) returns jsonb` (`{ok:true}` or raises `'cooldown'`/`'already queued'`/`'unknown'`); `admin_job(p_token, p_job text, p_active bool) returns void` (job names: guild-sync, guild-recipes, guild-zones, guild-ach, news-sync, ah-hist, ah-poll); `admin_undo(p_token, p_hid bigint) returns void`. `ah_poll()` uses `gh_dispatch`.

- [ ] Step 1: tx test: `admin_run(tok,'guild')` twice → second raises; `cron.job` has `admin-run-guild` with command starting `select cron.unschedule('admin-run-guild')`. `admin_undo` on a `gchars`-coll or missing hid → raises. `admin_job(tok,'news-sync',false)` → job inactive. Rollback.
- [ ] Step 2: commit.

### Task 3: page view

**Files:** Modify `index.html` (nav button `data-nav="admin"` hidden unless admin; `VIEWS` + `applyView`; sections `data-view="admin"`; `ADM_SRC` thresholds; `renderAdmin()`, `loadAdmin()`; actions `admrefresh`, `admrun`, `admjob`, `admundo`, `admfail`; "Manage" → `#admin`; accounts list rendered inline reusing `admrole`/`admreset`).

- [ ] Step 1: Playwright with the fake supabase (rpc mock returning fixture admin data, `whoami` admin): 375 px and 1280 px, no console errors, five panels drawn, "Run now: Guild" calls `admin_run` with `p_what:"guild"`, undo asks confirm.
- [ ] Step 2: same page with a non-admin `whoami` → menu item hidden, `#admin` shows "Admins only.", no `admin_*` RPC called.
- [ ] Step 3: commit; update CLAUDE.md (admin page bullet) and PHASE_HANDOFF.
