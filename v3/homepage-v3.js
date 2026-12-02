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
      el.innerHTML = metric("Members", "—", "No roster data") + metric("Characters", "—", "No roster data") + metric("Levels gained · 7d", "—", "No snapshots");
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

  // ---------- roster (Phase 2) ----------
  function renderRoster() {
    const n = Object.keys(members()).length;
    $("#v3-roster-body").innerHTML = n ? `<p class="v3-empty">${n} characters loaded.</p>` : `<p class="v3-empty">${S.got.has("guild") ? "No characters in the roster yet." : "Loading the roster…"}</p>`;
  }

  function render() {
    const key = [S.roster?.at, S.glevels.map(d => d.id + ":" + d.at).join(), Object.entries(S.gchars).map(([s, c]) => s + ":" + c.at).join(),
      JSON.stringify(S.players.map(p => [p.id, p.name, p.char, p.alts, p.deleted])), parisDay()].join("|");
    renderSync(); // relative time changes even when the data doesn't
    if (key === drawnKey) return;
    drawnKey = key;
    for (const f of [renderHero, renderRoster]) { try { f(); } catch (e) { console.error(e); } }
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
