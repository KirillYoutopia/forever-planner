# Admin page (`#admin`): design

Date: 2026-12-14. Approved by the owner in chat ("Скорее настройки, ключи пока через тебя… в остальном я согласен с твоим планом").

## Why
The site runs on jobs nobody sees: 7 pg_cron jobs and 2 GitHub workflows. Today only Claude can tell whether they work
(by querying `cron.job_run_details`). The admin wants to see at a glance that the data are fresh, see what failed, and
restart an update without Claude.

## Goals
1. **Data health:** one row per data source with the time of its last update, green / amber / red by age.
2. **Run log:** the latest pg_cron runs and GitHub workflow runs, with status, duration and error; failures stand out.
3. **Run now:** buttons for the guild sync, the auction job and item descriptions, with server-side cooldowns.
4. **Settings:** the jobs with their schedules; an admin can pause and resume one (the owner's "change some variables";
   pausing is Claude's call, since keys are excluded and nothing else is editable today).
5. **Edits:** the latest player edits from `docs_history` (who, what, when), with "Undo" to restore the previous version.
6. Accounts (password reset, admin role) and "Streamers and friends: add or remove" are reachable from the page.

## Non-goals / anti-goals
- **No keys or secrets on the page, not even "set / not set"** (owner's decision). `bnet_config` rows other than the
  `gh_started:*` timestamps never leave the database.
- No editing of schedules (cron expressions) from the page: pause / resume only.
- No new data in `docs` (the page loads all of `docs`; admin data are read through RPCs on demand).
- Non-admins never get the data: every RPC checks the session token (`auth_session(...).admin`), like `admin_accounts`.
  The page hiding the menu item is cosmetic.

## Approaches considered
- **A. RPCs + a page view (chosen).** Admin-only security-definer RPCs read `cron.*`, `docs_history`, the hidden tables
  and GitHub's API; the page draws them on open. Fits the project's rule "every write and every hidden read goes
  through a security-definer RPC".
- B. A separate `admin.html`. Rejected: duplicates login, styles and the store; the site is one file by design.
- C. Publish status into `docs` (e.g. `meta/status`) from the jobs. Rejected: every run would push a realtime change to
  every open page, and the run log is big.

## How it works

### Server (`supabase.sql`, re-runnable)
- `docs_history.by_player text` (new column). `patch_doc` does `set_config('wf.by', <player>, true)`; the history
  trigger stores `nullif(current_setting('wf.by', true), '')`. Older rows show "unknown".
- `admin_status(p_token)` → `{ now, fresh: [[key, at]], jobs: [{ name, schedule, active, last_at, last_status, last_s,
  last_msg, fails24 }], runs: [[job, start, seconds, status, msg]] (latest 60, msg trimmed), gh: { "ah.yml": at,
  "dims.yml": at } (last dispatch), edits: [[hid, coll, id, by, at, cur]] (latest 40) }`.
  Freshness keys: `roster` (guild/roster.at), `chars` (max gchars.at), `recipes`, `zones`, `watch`, `talents`,
  `news`, `ah113`, `ah116` (max ah_hour.at), `ahday`, `hist` (max ah_hist_c.last), `dims` (max dim_item.at).
- `admin_gh_runs(p_token)` → the latest 8 runs of `ah.yml` and of `dims.yml` from GitHub's API (token from
  `bnet_config`, never returned): `[[workflow, created_at, status, conclusion, event, seconds, html_url]]`.
- `gh_dispatch(wf)` (internal, not callable by anon): the dispatch + `gh_started:<wf>` bookkeeping, now shared by
  `ah_poll()` and `admin_run`.
- `admin_run(p_token, p_what)`:
  - `'guild'`: `guild_sync()` takes 70-115 s, longer than an RPC may run, so it schedules a one-shot pg_cron job
    `admin-run-guild` that unschedules itself first and then runs `guild_sync()` (starts within a minute).
    Refused while that job exists or if the last manual run was under 10 minutes ago.
  - `'ah'`: dispatches ah.yml unless one was started under 8 minutes ago (the same cooldown as `ah_poll`).
  - `'dims'`: dispatches dims.yml unless one was started under 1 hour ago.
- `admin_job(p_token, p_job, p_active)`: `cron.alter_job(..., active => p_active)` for our job names only.
- `admin_undo(p_token, p_hid)`: puts `docs_history.data` of that row back into `docs` (collections in `patch_doc`'s
  allow-list only); the undo itself lands in the history, by the admin.
- Housekeeping (Claude's call): daily pg_cron job `cron-clean` deletes `cron.job_run_details` older than 14 days
  (27,700 rows since November now; the admin queries stay fast).

### Page (`index.html`)
- View `admin` (`#admin`), menu item "Admin" at the bottom of the sidebar, shown only to an admin. A non-admin who opens
  `#admin` sees "Admins only."
- Loads `admin_status` and `admin_gh_runs` when the view opens, and again with a "Refresh" button and after each action.
  No auto-refresh.
- Panels: Data health (table: source, last update "12 min ago", dot), Run now (3 buttons, result line), Jobs (table
  with Pause / Resume), Recent runs (pg_cron and GitHub merged by time; filter "failures only"), Edits (with Undo +
  confirm), Accounts (the existing list moved from the small dialog; "Manage" in the corner now opens `#admin`),
  Streamers (`watchAdminHtml`).
- Age thresholds live in one page constant (`ADM_SRC`: label, amber after, red after).
- English UI text, tokens for colours, `esc()` on all text, delegated `data-act` handlers.

## Left to the builder
Exact layout and wording, the thresholds' values, the grouping of runs.
