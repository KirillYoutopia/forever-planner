/* Homepage V3 (preview), read-only. Reads the same Supabase docs as index.html through store.js and never writes:
   no update/set/add/call here. Small helpers are mirrored from index.html (marked "mirror of index.html: <name>"),
   because index.html keeps its code in one inline script that another page can't import. */
(() => {
  "use strict";
  const $ = s => document.querySelector(s);
  // mirror of index.html: esc
  const esc = s => String(s ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
  const fmtN = n => (+n || 0).toLocaleString("en-GB");
  const MON = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
  const G_MIN = 10; // Blizzard gives a character profile (spec, professions, last login) from level 10

  // ---------- dates: daily snapshots (glevels/{YYYY-MM-DD}) are Paris days ----------
  const parisDay = (t = Date.now()) => { try { return new Intl.DateTimeFormat("en-CA", { timeZone: "Europe/Paris" }).format(new Date(t)); } catch { return new Date(t).toISOString().slice(0, 10); } };
  const dayNum = k => Date.UTC(+k.slice(0, 4), +k.slice(5, 7) - 1, +k.slice(8, 10)) / 864e5; // mirror of index.html: dayNum
  const dayKey = n => new Date(n * 864e5).toISOString().slice(0, 10);
  const dayShort = k => `${+k.slice(8, 10)} ${MON[+k.slice(5, 7) - 1]}`;
  const fmtWhen = t => { try { return new Intl.DateTimeFormat("en-GB", { day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" }).format(new Date(t)); } catch { return ""; } };
  const ago = t => {
    const m = Math.max(0, (Date.now() - t) / 6e4);
    if (m < 60) return m < 2 ? "just now" : `${Math.floor(m)} min ago`;
    const h = m / 60; if (h < 24) return `${Math.floor(h)} h ago`;
    const d = Math.floor(h / 24); return d === 1 ? "yesterday" : `${d} days ago`;
  };

  // ---------- state from store.js ----------
  const S = { players: [], roster: null, glevels: [], gchars: {}, got: new Set() };
  let drawnKey = "", raf = 0;
  const schedule = () => { if (!raf) raf = requestAnimationFrame(() => { raf = 0; render(); }); };

  // mirror of index.html: altsOf / ownerOf (players.char = main; players.alts = { slug: true | false })
  const altsOf = p => Object.keys(p?.alts || {}).filter(s => p.alts[s] && s !== p.char);
  const livePlayers = () => S.players.filter(p => !p.deleted);
  const ownerOf = s => { const ps = livePlayers(); const p = ps.find(x => x.char === s) || ps.find(x => altsOf(x).includes(s)); return p ? { name: p.name || "?", alt: p.char !== s, id: p.id } : null; };
  const members = () => S.roster?.members && typeof S.roster.members === "object" ? S.roster.members : {};
  const charName = (s, m = members()[s]) => m ? [m.name, m.surname].filter(Boolean).join(" ") : s;
  const days = () => S.glevels.filter(d => /^\d{4}-\d\d-\d\d$/.test(d.id) && d.lv && typeof d.lv === "object").sort((a, b) => a.id < b.id ? -1 : 1);

  // Levels gained over the last 7 COMPLETED Paris days. Each day counts only when that day's snapshot and the one before it
  // both exist; a character without a level the day before has no baseline and adds nothing. Today (still being
  // overwritten by the hourly sync) is never counted.
  function levels7d(slug) {
    const by = Object.fromEntries(days().map(d => [d.id, d.lv])), today = dayNum(parisDay());
    let sum = 0, covered = 0;
    for (let n = today - 7; n <= today - 1; n++) {
      const d = by[dayKey(n)], p = by[dayKey(n - 1)];
      if (!d || !p) continue;
      covered++;
      for (const s of slug ? [slug] : Object.keys(d)) { const a = +p[s], b = +d[s]; if (a > 0 && b > a) sum += b - a; }
    }
    return { sum, covered, from: dayKey(today - 7), to: dayKey(today - 1) };
  }

  // ---------- hero ----------
  function renderHero() {
    const mem = members(), slugs = Object.keys(mem), el = $("#v3-metrics");
    const metric = (t, v, s, tag = "") => `<div class="v3-metric"><dt>${t}</dt><dd><b>${v}</b><small>${s}${tag ? `<span class="v3-tag">${tag}</span>` : ""}</small></dd></div>`;
    if (!slugs.length) {
      if (!S.got.has("guild")) return; // still loading: keep the "Loading…" placeholders
      el.innerHTML = metric("Members", "—", "No roster data") + metric("Characters", "—", "No roster data") + metric("Levels gained · 7d", "—", "No snapshots");
      el.removeAttribute("aria-busy");
      return;
    }
    // Members: players linked to at least one character in the roster. If any character is unlinked, say so.
    const linked = new Set(), people = livePlayers().filter(p => { const own = [p.char, ...altsOf(p)].filter(s => s && mem[s]); own.forEach(s => linked.add(s)); return own.length; });
    const unl = slugs.length - linked.size;
    const memLabel = unl ? "Linked players" : "Members";
    const memSub = unl ? `${linked.size} of ${slugs.length} characters linked to a player` : "every character linked to a player";
    const n10 = slugs.filter(s => +mem[s].level >= G_MIN).length;
    const g = levels7d();
    let lv;
    if (!g.covered) lv = metric("Levels gained · 7d", "—", "No complete daily snapshots in the last 7 days");
    else lv = metric("Levels gained · 7d", g.sum ? `+${fmtN(g.sum)}` : "0",
      `${dayShort(g.from)}–${dayShort(g.to)}, completed days${g.covered < 7 ? ` · ${g.covered} of 7 days have snapshots` : ""}`, g.covered < 7 ? "Partial" : "");
    el.innerHTML = metric(memLabel, fmtN(people.length), memSub) + metric("Characters", fmtN(slugs.length), `${n10} at level ${G_MIN}+, alts included`) + lv;
    el.removeAttribute("aria-busy");
  }
  function renderSync() {
    const el = $("#v3-sync"), at = +S.roster?.at;
    if (!at) { el.textContent = S.got.has("guild") ? "No guild data yet." : "Loading guild data…"; return; }
    const stale = Date.now() - at > 3 * 36e5; // the sync runs hourly
    el.className = stale ? "v3-stale" : "";
    el.textContent = `Blizzard data synced ${fmtWhen(at)} (${ago(at)})${stale ? ": older than usual, the hourly sync may be late" : ""}.`;
  }

  // ---------- roster: one row per character, alts included ----------
  // mirror of index.html: BCLS / BRACE (Blizzard ids), CLASSES colours, ICON, PROFS order, IDLE_DAYS
  const BCLS = { 1: "Warrior", 2: "Paladin", 3: "Hunter", 4: "Rogue", 5: "Priest", 7: "Shaman", 8: "Mage", 9: "Warlock", 11: "Druid" };
  const BRACE = { 1: "Human", 2: "Orc", 3: "Dwarf", 4: "Night Elf", 5: "Undead", 6: "Tauren", 7: "Gnome", 8: "Troll", 95: "High Order Skyborne", 96: "Windshaper Skyborne" };
  const CCOL = { Druid: "#ff7d0a", Hunter: "#abd473", Mage: "#69ccf0", Paladin: "#f58cba", Priest: "#ffffff", Rogue: "#fff569", Shaman: "#0070de", Warlock: "#9482c9", Warrior: "#c79c6e" };
  const ICON = n => `https://render.worldofwarcraft.com/eu/icons/56/${encodeURIComponent(n)}.jpg`;
  const PROF_ICON = { Alchemy: "trade_alchemy", Blacksmithing: "trade_blacksmithing", Enchanting: "trade_engraving", Engineering: "trade_engineering",
    Leatherworking: "inv_misc_armorkit_17", Tailoring: "trade_tailoring", Herbalism: "trade_herbalism", Mining: "trade_mining", Skinning: "inv_misc_pelt_wolf_01",
    "First Aid": "spell_holy_sealofsacrifice", Fishing: "trade_fishing", Cooking: "inv_misc_food_15" };
  const PROF_ORDER = Object.keys(PROF_ICON); // primary professions first, then secondary
  const IDLE_DAYS = 14;
  // Talent trees with points, most points first ("Feral Combat 33 / Balance 9"); "" when the sheet has none
  const specList = sp => (Array.isArray(sp) ? sp : []).filter(t => Array.isArray(t) && +t[1] > 0).sort((a, b) => b[1] - a[1]);
  const specText = sp => specList(sp).map(t => `${t[0]} ${+t[1]}`).join(" / ");

  function rosterRows() {
    return Object.entries(members()).map(([slug, m]) => {
      const c = S.gchars[slug] || null, cls = BCLS[m.cls] || "", own = ownerOf(slug);
      const profs = c?.profs && typeof c.profs === "object"
        ? Object.entries(c.profs).filter(([n, p]) => p && +p.s > 0).sort((a, b) => PROF_ORDER.indexOf(a[0]) - PROF_ORDER.indexOf(b[0])) : null;
      return { slug, m, c, cls, name: charName(slug, m), level: +m.level || 0, race: BRACE[m.race] || "", own,
        spec: c ? specList(c.sp)[0]?.[0] || "" : null, profs, login: +c?.login || null };
    });
  }
  const F = { q: "", cls: "", sort: "level", own: "", lvl: "", seen: "" };
  const extraOn = () => ["own", "lvl", "seen"].filter(k => F[k]).length;
  function match(r) {
    if (F.q) { const q = F.q.toLowerCase(); if (!r.name.toLowerCase().includes(q) && !(r.own?.name || "").toLowerCase().includes(q)) return false; }
    if (F.cls && r.cls !== F.cls) return false;
    if (F.own === "linked" && !r.own) return false;
    if (F.own === "main" && !(r.own && !r.own.alt)) return false;
    if (F.own === "alt" && !r.own?.alt) return false;
    if (F.own === "none" && r.own) return false;
    if (F.lvl === "10" && r.level < G_MIN) return false;
    if (F.lvl === "60" && r.level < 60) return false;
    if (F.lvl === "low" && r.level >= G_MIN) return false;
    if (F.seen) {
      if (!r.login) return false;
      const d = (Date.now() - r.login) / 864e5;
      if (F.seen === "idle" ? d < IDLE_DAYS : d >= +F.seen) return false;
    }
    return true;
  }
  const byName = (a, b) => a.name.localeCompare(b.name);
  const SORTS = {
    level: (a, b) => b.level - a.level || byName(a, b),
    name: byName,
    seen: (a, b) => (b.login || 0) - (a.login || 0) || b.level - a.level || byName(a, b), // unknown last
    owner: (a, b) => (!a.own - !b.own) || (a.own && b.own ? a.own.name.localeCompare(b.own.name) || (a.own.alt - b.own.alt) : 0) || b.level - a.level || byName(a, b),
  };
  const unk = (t = "Unknown", why = "") => `<span class="v3-unk"${why ? ` title="${esc(why)}"` : ""}>${t}</span>`;
  const NO_PROFILE = "Blizzard gives a character profile from level 10";

  function renderRoster() {
    const all = rosterRows(), body = $("#v3-roster-body");
    // class filter options: only classes present, with counts (rebuilt only when they change, keeps the selection)
    const counts = {};
    for (const r of all) if (r.cls) counts[r.cls] = (counts[r.cls] || 0) + 1;
    const opts = `<option value="">All classes</option>` + Object.keys(counts).sort().map(c => `<option value="${esc(c)}">${esc(c)} (${counts[c]})</option>`).join("");
    const sel = $("#v3-cls");
    if (sel.dataset.k !== opts) { sel.innerHTML = opts; sel.dataset.k = opts; if (F.cls && !counts[F.cls]) F.cls = ""; sel.value = F.cls; }
    $("#v3-fn").textContent = extraOn() || "";
    if (!all.length) {
      $("#v3-count").textContent = "";
      body.innerHTML = `<p class="v3-empty">${S.got.has("guild") ? "No characters in the roster yet." : "Loading the roster…"}</p>`;
      return;
    }
    const rows = all.filter(match).sort(SORTS[F.sort] || SORTS.level);
    const filtered = F.q || F.cls || extraOn();
    $("#v3-roster-cap").textContent = `${all.length} characters`;
    $("#v3-count").innerHTML = filtered ? `Showing ${rows.length} of ${all.length} characters.` : `Select a character for details.`;
    if (!rows.length) { body.innerHTML = `<p class="v3-empty">No character matches. <button type="button" class="v3-link v3-clear" data-clear>Clear search and filters</button></p>`; return; }
    const tr = r => {
      const col = CCOL[r.cls] || "var(--v3-line)";
      const sub = [r.cls ? `<span class="v3-dot" style="--cc:${col}"></span>${esc(r.cls)}` : "Class unknown", r.spec ? esc(r.spec) : ""].filter(Boolean).join(" · ");
      const own = r.own ? `${esc(r.own.name)}${r.own.alt ? ` <small>· alt</small>` : ""}` : unk("—", "Not linked to a player on the site");
      const profs = r.profs == null ? unk("Unknown", NO_PROFILE) : r.profs.length
        ? `<span class="v3-profs">${r.profs.map(([n, p]) => { const t = `${n} ${+p.s}/${+p.max}`;
          return `<img class="v3-pi${+p.s >= +p.max ? " max" : ""}" src="${ICON(PROF_ICON[n] || "inv_misc_questionmark")}" alt="${esc(t)}" title="${esc(t)}" width="22" height="22" loading="lazy">`; }).join("")}</span>`
        : unk("None");
      const seenD = r.login ? (Date.now() - r.login) / 864e5 : null;
      const seen = r.login ? `<span class="v3-seen${seenD >= IDLE_DAYS ? " idle" : ""}" title="Last login ${esc(fmtWhen(r.login))}">${esc(ago(r.login))}</span>` : unk("Unknown", NO_PROFILE);
      return `<tr role="row" data-slug="${esc(r.slug)}">
        <td role="cell" class="c-ch"><div class="v3-ch">${r.cls ? `<img class="v3-ci" style="--cc:${col}" src="${ICON("classicon_" + r.cls.toLowerCase())}" alt="" width="28" height="28" loading="lazy">` : `<span class="v3-ci"></span>`}
          <span class="v3-chn"><button type="button" class="v3-name" data-open="${esc(r.slug)}" aria-haspopup="dialog">${esc(r.name)}</button><span class="v3-sub">${sub}</span></span></div></td>
        <td role="cell" class="c-lvl v3-num"><span class="v3-sr">Level </span><span class="v3-lvl">${r.level || "?"}</span></td>
        <td role="cell" class="c-race">${r.race ? esc(r.race) : unk()}</td>
        <td role="cell" class="c-own v3-own">${own}</td>
        <td role="cell" class="c-pr">${profs}</td>
        <td role="cell" class="c-seen">${seen}</td></tr>`;
    };
    const keep = document.activeElement?.dataset?.open; // a redraw (realtime update) keeps focus on the same character
    body.innerHTML = `<table class="v3-table" role="table" aria-labelledby="v3-h-roster"><thead role="rowgroup"><tr role="row">
        <th role="columnheader" scope="col">Character</th><th role="columnheader" scope="col" class="v3-num">Level</th><th role="columnheader" scope="col">Race</th>
        <th role="columnheader" scope="col">Owner</th><th role="columnheader" scope="col">Professions</th><th role="columnheader" scope="col" title="Blizzard's last login time, not the sync time">Last login</th></tr></thead>
      <tbody role="rowgroup">${rows.map(tr).join("")}</tbody></table>`;
    if (keep) body.querySelector(`[data-open="${CSS.escape(keep)}"]`)?.focus();
  }
  // toolbar: static markup, so typing is never interrupted by a redraw
  const redraw = () => { try { renderRoster(); } catch (e) { console.error(e); } };
  $("#v3-q").addEventListener("input", e => { F.q = e.target.value.trim(); redraw(); });
  for (const [id, k] of [["#v3-cls", "cls"], ["#v3-sort", "sort"], ["#v3-f-own", "own"], ["#v3-f-lvl", "lvl"], ["#v3-f-seen", "seen"]])
    $(id).addEventListener("change", e => { F[k] = e.target.value; redraw(); });
  $("#v3-more").addEventListener("click", e => {
    const open = e.currentTarget.getAttribute("aria-expanded") !== "true";
    e.currentTarget.setAttribute("aria-expanded", open); $("#v3-filters").hidden = !open;
  });
  const clearAll = () => {
    Object.assign(F, { q: "", cls: "", own: "", lvl: "", seen: "" });
    for (const id of ["#v3-q", "#v3-cls", "#v3-f-own", "#v3-f-lvl", "#v3-f-seen"]) $(id).value = "";
    redraw(); $("#v3-q").focus();
  };
  $("#v3-clear").addEventListener("click", clearAll);
  $("#v3-roster-body").addEventListener("click", e => {
    if (e.target.closest("[data-clear]")) return clearAll();
    const row = e.target.closest("tr[data-slug]");
    if (row) openDrawer(row.dataset.slug, row.querySelector("[data-open]"));
  });
  // ---------- character drawer: a summary, plus a link to the full card on the current site (index.html#char/<slug>) ----------
  const dlg = $("#v3-drawer");
  const bimg = u => /^https:\/\/render\.worldofwarcraft\.com\/[\w./-]+$/.test(u || "") ? u : ""; // mirror of index.html: bimg (Blizzard's image server only)
  const B_HORDE = new Set([2, 5, 6, 8, 96]), B_ALLY = new Set([1, 3, 4, 7, 95]); // mirror of index.html
  let drSlug = "", drOrigin = "";
  function renderDrawer() {
    const slug = drSlug, m = members()[slug], body = $("#v3-dr-body");
    if (!m) { body.innerHTML = `<h1 id="v3-dr-title" tabindex="-1">Character not found</h1><p class="v3-note">This character is no longer in the guild roster.</p>`; return; }
    const r = rosterRows().find(x => x.slug === slug), c = r.c, col = CCOL[r.cls] || "var(--v3-line)";
    const faction = B_HORDE.has(+m.race) ? "Horde" : B_ALLY.has(+m.race) ? "Alliance" : "";
    const pic = bimg(c?.avatar) || (r.cls ? ICON("classicon_" + r.cls.toLowerCase()) : "");
    // owner and the owner's other characters (main first), each opens here
    let own = `<p class="v3-dr__own">Not linked to a player on the site.</p>`;
    if (r.own) {
      const p = livePlayers().find(x => x.id === r.own.id), sibs = [p.char, ...altsOf(p)].filter(s => s && s !== slug && members()[s]);
      own = `<div class="v3-dr__own">${r.own.alt ? `Alt of <b>${esc(r.own.name)}</b>` : `Main character of <b>${esc(r.own.name)}</b>`}${sibs.length
        ? `<div class="v3-chips" aria-label="${esc(r.own.name)}'s other characters">${sibs.map(s => `<button type="button" class="v3-chip" data-open="${esc(s)}">${esc(charName(s))} · ${+members()[s].level || "?"}${s === p.char ? " · main" : ""}</button>`).join("")}</div>` : ""}</div>`;
    }
    const g = levels7d(slug);
    const fact = (t, v, s = "") => `<div><dt>${t}</dt><dd>${v}${s ? `<small>${s}</small>` : ""}</dd></div>`;
    const facts = [
      fact("Level", r.level || unk()),
      fact("Levels · 7 days", g.covered ? (g.sum ? `+${g.sum}` : "0") : unk("—"), g.covered ? `${dayShort(g.from)}–${dayShort(g.to)}${g.covered < 7 ? `, ${g.covered} of 7 days` : ""}` : "no complete snapshots"),
      fact("Item level", c?.ilvl ? fmtN(c.ilvl) : unk("Unknown", c ? "" : NO_PROFILE)),
      fact("Honorable kills", c?.pvp?.hk != null ? fmtN(c.pvp.hk) : unk("Unknown", c ? "" : NO_PROFILE)),
      fact("Guild rank", m.rank == null ? unk() : +m.rank === 0 ? "Guild Master" : `Rank ${+m.rank}`),
      fact("Last login", r.login ? esc(ago(r.login)) : unk("Unknown"), r.login ? esc(fmtWhen(r.login)) : c ? "" : "no profile below level 10"),
    ].join("");
    const sp1 = c ? specText(c.sp) : "", sp2 = c ? specText(c.sp2) : "";
    const talents = c ? `<dl class="v3-spec"><dt>Active talents</dt><dd>${sp1 ? esc(sp1) : unk("No talents spent")}</dd>${sp2 ? `<dt>Second set</dt><dd>${esc(sp2)}</dd>` : ""}</dl>` : `<p class="v3-note">${unk("Unknown")}: ${NO_PROFILE}.</p>`;
    const profs = r.profs == null ? `<p class="v3-note">${unk("Unknown")}: ${NO_PROFILE}.</p>` : r.profs.length
      ? `<ul class="v3-bars">${r.profs.map(([n, p]) => { const w = Math.min(100, Math.round(+p.s / (+p.max || 300) * 100));
          return `<li class="v3-bar"><img class="v3-pi" src="${ICON(PROF_ICON[n] || "inv_misc_questionmark")}" alt="" width="22" height="22" loading="lazy"><span>${esc(n)}</span><span>${+p.s} / ${+p.max}</span>
            <i role="presentation"><b class="${+p.s >= +p.max ? "max" : ""}" style="--w:${w}%"></b></i></li>`; }).join("")}</ul>` : `<p class="v3-note">No professions learned.</p>`;
    const synced = +c?.at || +S.roster?.at;
    body.innerHTML = `<div class="v3-dr__head">${pic ? `<img class="v3-av" style="--cc:${col}" src="${esc(pic)}" alt="" width="64" height="64">` : ""}
        <div><h1 id="v3-dr-title" tabindex="-1">${esc(r.name)}</h1><p><span class="v3-dot" style="--cc:${col}"></span>Level ${r.level || "?"} ${esc(r.race || "")} ${esc(r.cls || "")}${r.spec ? ` · ${esc(r.spec)}` : ""}${faction ? ` · ${faction}` : ""}</p></div></div>
      ${own}
      <h2>Summary</h2><dl class="v3-facts">${facts}</dl>
      <h2>Talents</h2>${talents}
      <h2>Professions</h2>${profs}
      ${c ? `<a class="v3-cta" href="./#char/${encodeURIComponent(slug)}">Open full character card</a>` : `<p class="v3-note">No full character card yet: ${NO_PROFILE}.</p>`}
      <p class="v3-note">${synced ? `Blizzard data synced ${esc(fmtWhen(synced))}. ` : ""}“Last login” is Blizzard's own login time, not the sync time. Levels · 7 days counts completed Paris days only.</p>`;
  }
  function openDrawer(slug) {
    if (!members()[slug]) return;
    drSlug = slug;
    renderDrawer();
    if (!dlg.open) {
      drOrigin = slug; dlg.showModal(); dlg.scrollTop = 0;
      history.pushState({ v3dr: 1 }, ""); // the back button / iPhone back swipe closes the drawer instead of leaving the page
    }
    else { dlg.scrollTop = 0; $("#v3-dr-title")?.focus(); } // switched to another of the owner's characters
  }
  $("#v3-dr-close").addEventListener("click", () => dlg.close());
  $("#v3-dr-body").addEventListener("click", e => { const b = e.target.closest("[data-open]"); if (b) openDrawer(b.dataset.open); });
  addEventListener("popstate", () => { if (dlg.open) dlg.close(); });
  dlg.addEventListener("close", () => {
    drSlug = "";
    if (history.state?.v3dr) history.back(); // closed by Esc, ✕ or a click outside: drop the entry pushed on open
    // the browser returns focus to the row that opened the drawer; if a realtime redraw replaced that row, focus its new copy
    requestAnimationFrame(() => { if (!document.activeElement || document.activeElement === document.body) $(`#v3-roster-body [data-open="${CSS.escape(drOrigin)}"]`)?.focus(); });
  });
  if (!("closedBy" in HTMLDialogElement.prototype)) { // click outside to close where closedby="any" isn't supported (Safari); Esc works everywhere
    const outside = e => { const r = dlg.getBoundingClientRect(); return e.clientX < r.left || e.clientX > r.right || e.clientY < r.top || e.clientY > r.bottom; };
    let pressedOutside = false;
    dlg.addEventListener("pointerdown", e => { pressedOutside = outside(e); });
    dlg.addEventListener("pointerup", e => { if (pressedOutside && outside(e)) dlg.close(); });
  }

  function render() {
    const key = [S.roster?.at, S.glevels.map(d => d.id + ":" + d.at).join(), Object.entries(S.gchars).map(([s, c]) => s + ":" + c.at).join(),
      JSON.stringify(S.players.map(p => [p.id, p.name, p.char, p.alts, p.deleted])), parisDay()].join("|");
    renderSync(); // relative time changes even when the data doesn't
    if (key === drawnKey) return;
    drawnKey = key;
    for (const f of [renderHero, renderRoster]) { try { f(); } catch (e) { console.error(e); } }
    if (dlg.open && drSlug) { // live update of the open drawer, keeping focus where it was
      const f = document.activeElement, sel = f?.dataset?.open ? `[data-open="${CSS.escape(f.dataset.open)}"]` : f?.id === "v3-dr-title" ? "#v3-dr-title" : "";
      try { renderDrawer(); } catch (e) { console.error(e); }
      if (sel) $("#v3-dr-body " + sel)?.focus();
    }
  }

  // ---------- mobile Roster / Activity switch (WAI-ARIA tabs; on desktop both panels show) ----------
  const tabs = [...document.querySelectorAll(".v3-switch [role=tab]")];
  function pick(tab, focus) {
    for (const t of tabs) {
      const on = t === tab;
      t.setAttribute("aria-selected", on); t.tabIndex = on ? 0 : -1;
      document.getElementById(t.getAttribute("aria-controls")).toggleAttribute("data-off", !on);
    }
    if (focus) tab.focus();
  }
  for (const t of tabs) {
    t.addEventListener("click", () => pick(t));
    t.addEventListener("keydown", e => {
      const i = tabs.indexOf(t), k = e.key;
      const j = k === "ArrowRight" ? (i + 1) % tabs.length : k === "ArrowLeft" ? (i - 1 + tabs.length) % tabs.length : k === "Home" ? 0 : k === "End" ? tabs.length - 1 : -1;
      if (j >= 0) { e.preventDefault(); pick(tabs[j], true); }
    });
  }

  document.addEventListener("error", e => { if (e.target instanceof HTMLImageElement) e.target.classList.add("v3-broken"); }, true);

  // ---------- boot ----------
  setInterval(renderSync, 60e3);
  (async () => {
    const db = window.WFStore ? await window.WFStore.db() : null;
    if (!db) {
      $("#v3-sync").textContent = "Can't reach the guild database right now. Try again later.";
      $("#v3-sync").className = "v3-stale";
      $("#v3-roster-body").innerHTML = `<p class="v3-empty">No connection to the guild database.</p>`;
      for (const b of document.querySelectorAll(".v3-metric small")) b.textContent = "Unavailable";
      return;
    }
    const docs = snap => snap.docs.map(d => ({ id: d.id, ...(d.data() || {}) }));
    db.collection("players").onSnapshot(s => { S.players = docs(s); S.got.add("players"); schedule(); });
    db.collection("glevels").onSnapshot(s => { S.glevels = docs(s); S.got.add("glevels"); schedule(); });
    db.collection("gchars").onSnapshot(s => { S.gchars = Object.fromEntries(s.docs.map(d => [d.id, d.data() || {}])); schedule(); });
    db.doc("guild/roster").onSnapshot(s => { S.roster = s.exists ? s.data() : null; S.got.add("guild"); schedule(); });
  })();

  // exposed for the local test script only (read-only values)
  window.__v3 = { levels7d, ownerOf };
})();
