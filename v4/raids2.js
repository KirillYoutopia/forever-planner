/* V4 «Raids 2» and «Raid lab»: a test take on the raid section, on the same Warcraft Logs data (wlogs) as «Raids».
   Loaded after v4.html's main script and uses its globals (wlogs, RAIDS, raidData, wlGuild, wlWho, players, CORE, ownerOf,
   lockoutOf, lockoutStart, nextReset, esc, fmtN, plural, mmss, parseCls, CLASSES, logCard, view, renderLater).
   Nothing here writes anything. Pages: #raids2 (overview), #raid2/<raid id>[/<tab>] (one raid), #raidlab (chart ideas). */
(() => {
  const MONS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
  const day = t => { const d = new Date(t); return `${d.getDate()} ${MONS[d.getMonth()]}`; };
  const hhmm = t => new Date(t).toLocaleTimeString("en-GB", { hour: "2-digit", minute: "2-digit" });
  const slug = n => String(n).toLowerCase().replace(/ /g, "-");
  const clsCol = c => CLASSES.find(x => x.id === c)?.color || "var(--muted)";
  const TABS = [["bosses", "Bosses"], ["nights", "Nights"], ["players", "Players"], ["records", "Records"]];
  const S = { raid: "", tab: "bosses", open: new Set(), drawn: {} };

  // ---------- data ----------
  const here = f => new Set([...Object.keys(f.dps || {}), ...Object.keys(f.hps || {}), ...Object.keys(f.c || {}), ...(f.p || []).map(x => x[0]), ...(f.dead || []).map(x => x[0])]);
  function clsOf(name) { for (const r of wlogs) if (r.cls?.[name]) return r.cls[name]; return ""; }
  const coreOf = name => { const o = ownerOf(slug(name)); return o && CORE.has(o.id) ? o : null; };
  function raid(R) {
    const d = raidData(R.name);
    for (const b of d.bosses) {
      b.kills = b.pulls.filter(f => f.kill); b.first = b.kills[0] || null;
      b.wipesToFirst = b.first ? b.pulls.indexOf(b.first) : b.pulls.length;
      b.best = b.kills.slice().sort((x, y) => x.d - y.d)[0] || null;
      b.closest = b.pulls.length ? Math.min(...b.pulls.map(f => f.kill ? 0 : +f.pct || 100)) : 100;
    }
    return d;
  }
  // per guild character: nights, pulls, kills, parses, deaths, consumables
  function people(d) {
    const P = {}, me = n => P[n] ??= { n, cls: clsOf(n), nights: new Set(), pulls: 0, kills: 0, parses: [], dead: 0, deadBy: {}, cons: 0, amt: [], role: "" };
    d.logs.forEach((r, ri) => { for (const f of r.fights) for (const n of here(f)) if (wlGuild(n)) me(n).nights.add(ri); });
    for (const f of d.pulls) {
      for (const n of here(f)) if (wlGuild(n)) {
        const x = me(n); x.pulls++; if (f.kill) x.kills++;
        const c = f.c?.[n] || []; if (c.some(k => /Flask|Elixir|Power|Mongoose|Arcane|Wisdom|Fortitude|Agility|Armor|Stoneshield|Brute/.test(k))) x.cons++;
      }
      for (const [n, , , role, amt, pct] of f.p || []) if (wlGuild(n)) { const x = me(n); if (pct != null) x.parses.push({ v: +pct, boss: f.name, at: f.at }); x.amt.push(+amt || 0); x.role ||= role; }
      for (const [n, , ab] of f.dead || []) if (wlGuild(n)) { const x = me(n); x.dead++; x.deadBy[ab || "Unknown"] = (x.deadBy[ab || "Unknown"] || 0) + 1; }
    }
    return Object.values(P).sort((a, b) => b.nights.size - a.nights.size || b.pulls - a.pulls);
  }
  const avg = a => a.length ? a.reduce((x, y) => x + y, 0) / a.length : null;

  // ---------- small SVG helpers ----------
  const ring = (v, n, size = 64) => { const r = size / 2 - 5, c = 2 * Math.PI * r, p = n ? v / n : 0;
    return `<svg class="r2-ring" viewBox="0 0 ${size} ${size}" width="${size}" height="${size}" aria-hidden="true"><circle cx="${size / 2}" cy="${size / 2}" r="${r}" fill="none" stroke="var(--track)" stroke-width="6"/>
      <circle cx="${size / 2}" cy="${size / 2}" r="${r}" fill="none" stroke="${p >= 1 ? "var(--healer)" : "var(--accent)"}" stroke-width="6" stroke-linecap="round" stroke-dasharray="${(c * p).toFixed(1)} ${c.toFixed(1)}" transform="rotate(-90 ${size / 2} ${size / 2})"/>
      <text x="50%" y="52%" text-anchor="middle" dominant-baseline="middle" fill="var(--fg)" font-size="${size / 4.2}" font-weight="700">${v}/${n}</text></svg>`; };
  const pcol = v => `var(--q-${["poor", "unc", "rare", "epic", "leg"][parseCls(v)]})`;
  const pill = v => `<b class="r2-pc" style="--pc:${pcol(v)}">${Math.round(v)}</b>`;

  // ---------- overview: #raids2 ----------
  function overview() {
    const el = document.getElementById("r2-box"); if (!el) return;
    const key = [wlogs.length, guild?.at, players.length, Math.floor(Date.now() / 6e4)].join("|"); if (S.drawn.ov === key) return; S.drawn.ov = key;
    if (!wlogs.length) { el.innerHTML = `<section class="panel"><p class="empty">Loading the raid logs…</p></section>`; return; }
    const cur = lockoutOf(Date.now()), from = lockoutStart(cur), to = lockoutStart(cur + 1), core = players.filter(p => CORE.has(p.id));
    const all = RAIDS.map(R => ({ R, d: raid(R) }));
    // 1. this lockout: each raid as a path of boss nodes, and the core five
    const board = all.map(({ R, d }) => {
      const nodes = d.bosses.length ? d.bosses : Array.from({ length: R.bosses || 1 }, (_, i) => ({ n: `Boss ${i + 1}`, pulls: [] }));
      const inL = b => b.pulls.filter(f => f.at >= from && f.at < to);
      const saved = new Set(); for (const b of nodes) for (const f of inL(b)) if (f.kill) for (const n of here(f)) { const o = coreOf(n); if (o) saved.add(o.id); }
      const down = nodes.filter(b => inL(b).some(f => f.kill)).length;
      return `<div class="r2-path"><div class="r2-ph"><a href="#raid2/${R.id}"><b>${esc(R.name)}</b></a><span class="cap">${down} / ${nodes.length} this lockout</span></div>
        <ol class="r2-nodes">${nodes.map(b => { const ps = inL(b), k = ps.some(f => f.kill), best = ps.length ? Math.min(...ps.map(f => f.kill ? 0 : +f.pct || 100)) : null;
          return `<li class="${k ? "k" : ps.length ? "t" : ""}" title="${esc(b.n)}${k ? ": killed" : ps.length ? `: best ${best.toFixed(1)}% left, ${ps.length} ${plural(ps.length, "pull", "pulls", "pulls")}` : ": not tried"}"><i>${k ? "✓" : ps.length ? Math.round(best) + "%" : ""}</i><span>${esc(b.n)}</span></li>`; }).join("")}</ol>
        <div class="r2-core">${core.map(p => `<span class="${saved.has(p.id) ? "on" : ""}">${esc(p.name)}</span>`).join("")}</div></div>`;
    }).join("");
    // 2. raid cards with an all-time progress ring
    const cards = all.map(({ R, d }) => {
      const n = d.bosses.length || R.bosses || 0, k = d.bosses.filter(b => b.first).length, ppl = people(d);
      const clear = n && k === n ? d.bosses.map(b => b.first.at).reduce((a, b) => Math.max(a, b), 0) : 0;
      const parses = ppl.flatMap(x => x.parses.map(p => p.v));
      return `<a class="r2-card" href="#raid2/${R.id}"><span class="r2-art"><img src="${esc(R.art)}" alt="" loading="lazy" onerror="this.remove()"></span>
        <span class="r2-cb">${ring(k, n || "?")}<span><b>${esc(R.name)}</b><small>${R.size} players</small>
        <small>${d.logs.length ? `${d.logs.length} ${plural(d.logs.length, "night", "nights", "nights")} · ${d.pulls.length} pulls` : "Not raided yet"}</small>
        <small>${clear ? `Full clear ${day(clear)}` : k ? `First kill ${day(Math.min(...d.bosses.filter(b => b.first).map(b => b.first.at)))}` : ""}${parses.length ? ` · best parse ${Math.round(Math.max(...parses))}` : ""}</small></span></span></a>`;
    }).join("");
    // 3. raid calendar: one column per lockout, one row per weekday (Wed first), a cell per day with a raid night
    const nights = wlogs.filter(r => RAIDS.some(R => R.name === r.zone)).sort((a, b) => a.start - b.start);
    const L0 = nights.length ? lockoutOf(nights[0].start) : cur, cols = [];
    for (let L = L0; L <= cur; L++) cols.push(L);
    const byDay = {}; for (const r of nights) { const k = Math.floor((r.start - lockoutStart(lockoutOf(r.start))) / 864e5); (byDay[lockoutOf(r.start) + ":" + k] ??= []).push(r); }
    const WD = ["Wed", "Thu", "Fri", "Sat", "Sun", "Mon", "Tue"];
    const cal = `<div class="r2-cal" style="--cols:${cols.length}"><span></span>${cols.map(L => `<b>L${L + 1}</b>`).join("")}${WD.map((w, i) => `<small>${w}</small>${cols.map(L => {
      const rs = byDay[L + ":" + i] || [], k = rs.reduce((a, r) => a + r.fights.filter(f => f.kill).length, 0);
      return `<i class="${rs.length ? "n" : ""}" style="--a:${rs.length ? Math.min(1, .35 + k * .15) : 0}" title="${rs.length ? rs.map(r => `${esc(r.zone)}, ${day(r.start)} ${hhmm(r.start)}`).join("; ") + ` · ${k} ${plural(k, "kill", "kills", "kills")}` : ""}">${rs.length ? `<a href="#run/${encodeURIComponent(rs[0].code)}" aria-label="${esc(rs[0].zone)} ${day(rs[0].start)}"></a>` : ""}</i>`; }).join("")}`).join("")}</div>`;
    // 4. parse board: every guild character's parses as dots on 0-100, the best one labelled
    const ppl = {}; for (const { d } of all) for (const x of people(d)) { const y = ppl[x.n] ??= { n: x.n, cls: x.cls, parses: [], kills: 0, nights: 0 }; y.parses.push(...x.parses); y.kills += x.kills; y.nights += x.nights.size; }
    const rows = Object.values(ppl).filter(x => x.parses.length).sort((a, b) => avg(b.parses.map(p => p.v)) - avg(a.parses.map(p => p.v)));
    const board2 = rows.length ? `<div class="r2-strip">${rows.map(x => { const vs = x.parses.map(p => p.v), b = Math.max(...vs), a = avg(vs);
      return `<div class="r2-sr"><span class="r2-sn" style="--c:${clsCol(x.cls)}">${wlWho(x.n)}</span><span class="r2-sa"><i class="r2-avg" style="left:${a}%"></i>${x.parses.map(p => `<i class="r2-dot" style="left:${p.v}%;--pc:${pcol(p.v)}" title="${esc(p.boss)} · ${Math.round(p.v)} · ${day(p.at)}"></i>`).join("")}</span><span class="r2-sv">${pill(b)} <small class="cap">avg ${Math.round(a)}</small></span></div>`; }).join("")}
      <div class="r2-sr r2-axis"><span></span><span class="r2-sa">${[0, 25, 50, 75, 95].map(v => `<small style="left:${v}%">${v}</small>`).join("")}</span><span></span></div></div>`
      : `<p class="empty">No parses yet.</p>`;
    el.innerHTML = `<section class="panel"><div class="panel-head"><h2>This lockout</h2><span class="cap">Lockout ${cur + 1} · resets in <b class="r2-cd">${cdTxt(to)}</b></span></div>${board}
        <p class="gnote">✓ killed · a number = the boss's health left on our best try · the names below are the core five, lit when saved to that raid.</p></section>
      <div class="r2-cards">${cards}</div>
      <div class="r2-two"><section class="panel"><div class="panel-head"><h2>Raid calendar</h2><span class="cap">A column per lockout, brighter = more kills</span></div>${cal}</section>
      <section class="panel"><div class="panel-head"><h2>Parse board</h2><span class="cap">Every kill parse of our characters, all raids</span></div>${board2}</section></div>`;
  }
  const cdTxt = t => { const ms = Math.max(0, t - Date.now()), d = Math.floor(ms / 864e5), h = Math.floor(ms / 36e5) % 24, m = Math.floor(ms / 6e4) % 60; return d ? `${d}d ${h}h` : `${h}h ${m}m`; };

  // ---------- one raid: #raid2/<id>/<tab> ----------
  function raidPage() {
    const el = document.getElementById("r2-raid"); if (!el) return;
    const R = RAIDS.find(r => r.id === S.raid);
    const key = [S.raid, S.tab, wlogs.length, guild?.at, [...S.open].join(",")].join("|"); if (S.drawn.raid === key) return; S.drawn.raid = key;
    if (!R) { el.innerHTML = `<section class="panel"><a class="dback" href="#raids2">← Raids 2</a><p class="empty">No such raid.</p></section>`; return; }
    document.title = R.name + " · Raids 2";
    const d = raid(R), n = d.bosses.length || R.bosses || 0, k = d.bosses.filter(b => b.first).length;
    const head = `<div class="r2-hero"><img src="${esc(R.art)}" alt="" onerror="this.remove()"><div><a class="dback" href="#raids2">← Raids 2</a><h2>${esc(R.name)}</h2>
      <p class="cap">${R.size} players · ${d.logs.length} ${plural(d.logs.length, "night", "nights", "nights")} · ${d.pulls.length} pulls · ${k} of ${n} bosses killed</p></div>${ring(k, n || "?", 76)}</div>
      <nav class="seg r2-tabs" aria-label="Raid sections">${TABS.map(([t, l]) => `<a href="#raid2/${R.id}/${t}" aria-current="${S.tab === t ? "page" : "false"}">${l}</a>`).join("")}</nav>`;
    if (!d.logs.length) { el.innerHTML = `<section class="panel">${head}<p class="empty">${wlogs.length ? "No logs for this raid yet." : "Loading…"}</p></section>`; return; }
    const body = { bosses, nights, players: playersTab, records }[S.tab]?.(d, R) || "";
    el.innerHTML = `<section class="panel">${head}${body}</section>`;
  }
  // Bosses: a card per boss with the attempt curve (health left on every pull, in order; a kill is 0)
  function bosses(d) {
    return `<div class="r2-bosses">${d.bosses.map((b, i) => {
      const ps = b.pulls, W = 260, H = 70, bw = ps.length ? Math.min(18, W / ps.length) : 0;
      const bars = ps.map((f, j) => { const v = f.kill ? 0 : Math.max(0, Math.min(100, +f.pct || 0)), h = Math.max(2, v / 100 * (H - 6));
        return f.kill ? `<rect x="${(j * bw + 1).toFixed(1)}" y="${H - 6}" width="${Math.max(2, bw - 2).toFixed(1)}" height="6" rx="1.5" fill="var(--healer)"><title>Kill ${mmss(f.d)} · ${day(f.at)}</title></rect>`
          : `<rect x="${(j * bw + 1).toFixed(1)}" y="${(H - h).toFixed(1)}" width="${Math.max(2, bw - 2).toFixed(1)}" height="${h.toFixed(1)}" rx="1.5" fill="var(--horde)" opacity=".75"><title>Wipe at ${v.toFixed(1)}% · ${mmss(f.d)} · ${day(f.at)}</title></rect>`; }).join("");
      const st = b.first ? "k" : ps.length ? "t" : "";
      return `<article class="r2-boss ${st}"><header><span class="r2-bn">${i + 1}</span><b>${esc(b.n)}</b><span class="r2-st">${b.first ? "Killed" : ps.length ? `Best: ${b.closest.toFixed(1)}% left` : "Not tried"}</span></header>
        ${ps.length ? `<svg viewBox="0 0 ${W} ${H}" class="r2-curve" preserveAspectRatio="none" role="img" aria-label="Health left on each pull">${bars}</svg>` : `<div class="r2-curve none"></div>`}
        <dl><div><dt>Kills</dt><dd>${b.kills.length}</dd></div><div><dt>Pulls</dt><dd>${ps.length}</dd></div><div><dt>First kill</dt><dd>${b.first ? day(b.first.at) : "—"}</dd></div>
        <div><dt>Wipes before it</dt><dd>${b.first ? b.wipesToFirst : "—"}</dd></div><div><dt>Fastest</dt><dd>${b.best ? mmss(b.best.d) : "—"}</dd></div>
        <div><dt>Our best parse</dt><dd>${(v => v == null ? "—" : pill(v))(b.kills.flatMap(f => (f.p || []).filter(x => wlGuild(x[0]) && x[5] != null).map(x => +x[5])).reduce((a, v) => a == null || v > a ? v : a, null))}</dd></div></dl></article>`;
    }).join("")}</div><p class="gnote">Bars: every pull in order, the height is the boss's health left when we wiped; green = kill.</p>`;
  }
  // Nights: grouped by lockout, each night opens in place (the full night card, as on the old raid page)
  function nights(d) {
    const by = {}; for (const r of d.logs) (by[lockoutOf(r.start)] ??= []).push(r);
    return Object.keys(by).sort((a, b) => b - a).map(L => `<h3 class="sub">Lockout ${+L + 1} <span class="cap">${day(lockoutStart(+L))} – ${day(lockoutStart(+L + 1) - 1)}</span></h3>${by[L].sort((a, b) => b.start - a.start).map(r => {
      const ks = r.fights.filter(f => f.kill).length, ours = new Set(r.fights.flatMap(f => [...here(f)]).filter(wlGuild)), open = S.open.has(r.code);
      const strip = r.fights.map(f => `<i class="${f.kill ? "k" : ""}" style="flex:${Math.max(1, f.d / 1e3)}" title="${esc(f.name)} · ${f.kill ? "kill" : (+f.pct).toFixed(1) + "% left"} · ${mmss(f.d)}"></i>`).join("");
      return `<div class="r2-night${open ? " open" : ""}"><button type="button" class="r2-nh" data-act="r2night" data-id="${esc(r.code)}" aria-expanded="${open}">
          <b>${day(r.start)}, ${hhmm(r.start)}</b><span class="cap">${ks} ${plural(ks, "kill", "kills", "kills")} · ${r.fights.length} pulls · ${Math.round((r.end - r.start) / 6e4)} min · ${ours.size} of us</span><span class="r2-strip2">${strip}</span><span class="r2-chev" aria-hidden="true">›</span></button>
        ${open ? `<div class="r2-nb">${logCard(r, false)}<p><a class="glink" href="#run/${encodeURIComponent(r.code)}">Full night page →</a></p></div>` : ""}</div>`; }).join("")}`).join("")
      + `<p class="gnote">The strip under each night: its pulls in order, the width is the pull's length, green = kill.</p>`;
  }
  // Players: attendance (a dot per night) and the numbers per character
  function playersTab(d) {
    const ppl = people(d), N = d.logs.length;
    const dots = x => d.logs.map((r, i) => `<i class="${x.nights.has(i) ? "on" : ""}" title="${day(r.start)}${x.nights.has(i) ? "" : ": not there"}"></i>`).join("");
    return `<div class="scroll"><table class="ptab r2-pt"><thead><tr><th>Character</th><th>Nights</th><th class="r2-att-h">Attendance</th><th>Kills</th><th>Avg parse</th><th>Best</th><th>Deaths</th><th>Died most to</th><th>Flask or elixir</th></tr></thead><tbody>${ppl.map(x => {
      const top = Object.entries(x.deadBy).sort((a, b) => b[1] - a[1])[0], a = avg(x.parses.map(p => p.v));
      return `<tr><td><span class="r2-sn" style="--c:${clsCol(x.cls)}">${wlWho(x.n)}</span>${coreOf(x.n) ? ` <small class="cap">core</small>` : ""}</td><td class="hk">${x.nights.size}/${N}</td><td><span class="r2-att">${dots(x)}</span></td><td class="hk">${x.kills}</td>
        <td>${a == null ? `<span class="z">—</span>` : pill(a)}</td><td>${x.parses.length ? pill(Math.max(...x.parses.map(p => p.v))) : `<span class="z">—</span>`}</td><td class="hk">${x.dead || ""}</td><td>${top ? `${esc(top[0])} <small class="cap">×${top[1]}</small>` : ""}</td>
        <td><span class="r2-bar"><i style="width:${x.pulls ? Math.round(x.cons / x.pulls * 100) : 0}%"></i></span> <small class="cap">${x.pulls ? Math.round(x.cons / x.pulls * 100) : 0}%</small></td></tr>`; }).join("")}</tbody></table></div>
      <p class="gnote">Only our guild's characters. Flask or elixir = share of their pulls with a battle or guardian elixir or a flask on.</p>`;
  }
  // Records: big number cards
  function records(d) {
    const kills = d.pulls.filter(f => f.kill), cards = [];
    const parses = kills.flatMap(f => (f.p || []).filter(x => wlGuild(x[0]) && x[5] != null).map(x => ({ n: x[0], v: +x[5], amt: +x[4], role: x[3], boss: f.name, at: f.at })));
    const top = parses.slice().sort((a, b) => b.v - a.v)[0]; if (top) cards.push(["Best parse", pill(top.v), `${wlWho(top.n)} · ${esc(top.boss)} · ${day(top.at)}`]);
    const dps = parses.filter(x => x.role !== "healers").sort((a, b) => b.amt - a.amt)[0]; if (dps) cards.push(["Highest DPS", fmtN(Math.round(dps.amt)), `${wlWho(dps.n)} · ${esc(dps.boss)}`]);
    const hps = parses.filter(x => x.role === "healers").sort((a, b) => b.amt - a.amt)[0]; if (hps) cards.push(["Highest HPS", fmtN(Math.round(hps.amt)), `${wlWho(hps.n)} · ${esc(hps.boss)}`]);
    const fast = kills.slice().sort((a, b) => a.d - b.d)[0]; if (fast) cards.push(["Fastest kill", mmss(fast.d), `${esc(fast.name)} · ${day(fast.at)}`]);
    const flaw = kills.filter(f => !(f.dead || []).some(x => wlGuild(x[0]))); cards.push(["Kills with none of us dead", `${flaw.length} / ${kills.length}`, flaw.length ? "clean kills" : "not yet"]);
    const ppl = people(d), dier = ppl.slice().sort((a, b) => b.dead - a.dead)[0]; if (dier?.dead) cards.push(["Most deaths", dier.dead, `${wlWho(dier.n)} · favourite: ${esc(Object.entries(dier.deadBy).sort((a, b) => b[1] - a[1])[0][0])}`]);
    const loyal = ppl[0]; if (loyal) cards.push(["Most nights", `${loyal.nights.size}`, wlWho(loyal.n)]);
    const longest = d.logs.slice().sort((a, b) => (b.end - b.start) - (a.end - a.start))[0]; if (longest) cards.push(["Longest night", `${Math.round((longest.end - longest.start) / 6e4)} min`, `${day(longest.start)} · ${longest.fights.length} pulls`]);
    const wall = d.bosses.slice().sort((a, b) => b.wipesToFirst - a.wipesToFirst)[0]; if (wall?.wipesToFirst) cards.push(["The wall", `${wall.wipesToFirst} wipes`, `${esc(wall.n)}${wall.first ? ", before the first kill" : ", still standing"}`]);
    return `<div class="r2-recs">${cards.map(([t, v, s]) => `<div class="r2-rec"><span>${t}</span><b>${v}</b><small>${s}</small></div>`).join("")}</div>`;
  }

  // ---------- Raid lab: #raidlab (test objects) ----------
  function lab() {
    const el = document.getElementById("r2-lab"); if (!el) return;
    const key = [wlogs.length, guild?.at].join("|"); if (S.drawn.lab === key) return; S.drawn.lab = key;
    if (!wlogs.length) { el.innerHTML = `<section class="panel"><p class="empty">Loading the raid logs…</p></section>`; return; }
    const all = RAIDS.map(R => ({ R, d: raid(R) })), pulls = all.flatMap(x => x.d.pulls), kills = pulls.filter(f => f.kill);
    const box = (t, cap, html) => `<section class="panel r2-lab"><div class="panel-head"><h2>${t}</h2><span class="cap">${cap}</span></div>${html}</section>`;
    const out = [];
    // A. kill time trend per boss
    {
      const W = 560, H = 180, P = 34, bs = [...new Set(kills.map(f => f.name))].filter(n => kills.filter(f => f.name === n).length >= 2);
      if (bs.length) {
        const t0 = Math.min(...kills.map(f => f.at)), t1 = Math.max(...kills.map(f => f.at)), dmax = Math.max(...kills.map(f => f.d));
        const x = t => P + (t1 > t0 ? (t - t0) / (t1 - t0) : .5) * (W - P - 10), y = ms => H - 20 - ms / dmax * (H - 34);
        const lines = bs.map((n, i) => { const ks = kills.filter(f => f.name === n), col = `var(--s${i % 8 + 1})`;
          return `<polyline fill="none" stroke="${col}" stroke-width="2" points="${ks.map(f => `${x(f.at).toFixed(1)},${y(f.d).toFixed(1)}`).join(" ")}"/>${ks.map(f => `<circle cx="${x(f.at).toFixed(1)}" cy="${y(f.d).toFixed(1)}" r="3.5" fill="${col}"><title>${esc(n)} · ${mmss(f.d)} · ${day(f.at)}</title></circle>`).join("")}`; }).join("");
        const grid = [0, .5, 1].map(p => `<line x1="${P}" x2="${W - 10}" y1="${y(dmax * p)}" y2="${y(dmax * p)}" stroke="var(--line)"/><text x="${P - 4}" y="${y(dmax * p) + 4}" text-anchor="end" font-size="10" fill="var(--muted)">${mmss(dmax * p)}</text>`).join("");
        out.push(box("Kill time trend", "Each boss killed twice or more: is it getting faster?", `<svg viewBox="0 0 ${W} ${H}" class="r2-svg">${grid}${lines}</svg><div class="r2-leg">${bs.map((n, i) => `<span><i style="--c:var(--s${i % 8 + 1})"></i>${esc(n)}</span>`).join("")}</div>`));
      }
    }
    // B. what kills us: abilities, guild deaths only
    {
      const by = {}; for (const f of pulls) for (const [n, , ab] of f.dead || []) if (wlGuild(n)) by[ab || "Unknown"] = (by[ab || "Unknown"] || 0) + 1;
      const top = Object.entries(by).sort((a, b) => b[1] - a[1]).slice(0, 12), m = top[0]?.[1] || 1;
      out.push(box("What kills us", "Our deaths by the ability that landed the killing blow, all raids", top.length ? `<ol class="r2-hbar">${top.map(([a, v]) => `<li><span>${esc(a)}</span><i style="width:${v / m * 100}%"></i><b>${v}</b></li>`).join("")}</ol>` : `<p class="empty">No deaths. Nice.</p>`));
    }
    // C. when in the pull we die: 10 buckets of the pull's length
    {
      const bk = Array(10).fill(0); for (const f of pulls) for (const [n, ms] of f.dead || []) if (wlGuild(n) && f.d) bk[Math.min(9, Math.floor(ms / f.d * 10))]++;
      const m = Math.max(1, ...bk);
      out.push(box("When we die", "Our deaths by how far into the pull they happened", `<div class="r2-hist">${bk.map((v, i) => `<div><i style="height:${v / m * 100}%" title="${v} deaths"></i><small>${i * 10}%</small></div>`).join("")}</div>`));
    }
    // D. consumables heatmap: our characters × nights (F flask, E elixir, food)
    {
      const nightsL = wlogs.slice().sort((a, b) => a.start - b.start).slice(-10), chars = [...new Set(nightsL.flatMap(r => r.fights.flatMap(f => Object.keys(f.c || {}))).filter(wlGuild))].sort();
      const cell = (r, n) => { const set = new Set(r.fights.flatMap(f => f.c?.[n] || [])); if (!r.fights.some(f => here(f).has(n))) return `<td class="r2-na"></td>`;
        const cat = k => r.cons?.[k] || (/Flask/.test(k) ? "flask" : /Elixir|Power|Mongoose|Wisdom|Fortitude|Agility|Armor|Stoneshield/.test(k) ? "elixir" : /Well Fed/.test(k) ? "food" : "other");
        const f = [...set].some(k => cat(k) === "flask"), e = [...set].some(k => cat(k) === "elixir"), fd = [...set].some(k => cat(k) === "food"), sc = f + e + fd;
        return `<td class="r2-hm" style="--a:${sc / 3}" title="${esc(n)}, ${day(r.start)}: ${[...set].map(esc).join(", ") || "nothing"}">${f ? "F" : ""}${e ? "E" : ""}${fd ? "•" : ""}</td>`; };
      out.push(box("Raid prep heatmap", "F = flask, E = elixir, • = food buff; the last 10 nights", chars.length ? `<div class="scroll"><table class="ptab r2-hmt"><thead><tr><th></th>${nightsL.map(r => `<th title="${esc(r.zone)}">${day(r.start)}</th>`).join("")}</tr></thead><tbody>${chars.map(n => `<tr><td>${wlWho(n)}</td>${nightsL.map(r => cell(r, n)).join("")}</tr>`).join("")}</tbody></table></div>` : `<p class="empty">No data.</p>`));
    }
    // E. item level vs parse
    {
      const pts = []; for (const { d } of all) for (const r of d.logs) for (const f of r.fights) if (f.kill) for (const [n, cls, , , , pct] of f.p || []) if (wlGuild(n) && pct != null && r.il?.[n]) pts.push({ n, cls, il: +r.il[n], v: +pct, boss: f.name });
      if (pts.length) {
        const W = 420, H = 200, P = 30, i0 = Math.min(...pts.map(p => p.il)) - 1, i1 = Math.max(...pts.map(p => p.il)) + 1;
        const x = v => P + (v - i0) / (i1 - i0) * (W - P - 10), y = v => H - 20 - v / 100 * (H - 30);
        out.push(box("Item level vs parse", "Each dot: one of us on one kill (spread sideways a little, item levels are whole numbers)", `<svg viewBox="0 0 ${W} ${H}" class="r2-svg">${[25, 50, 75].map(v => `<line x1="${P}" x2="${W - 10}" y1="${y(v)}" y2="${y(v)}" stroke="var(--line)"/><text x="${P - 4}" y="${y(v) + 4}" font-size="10" text-anchor="end" fill="var(--muted)">${v}</text>`).join("")}
          ${pts.map((p, i) => `<circle cx="${(x(p.il) + ((i * 37) % 17 - 8) * 1.6).toFixed(1)}" cy="${y(p.v).toFixed(1)}" r="5" fill="${clsCol(p.cls)}" opacity=".85"><title>${esc(p.n)} · ilvl ${p.il} · parse ${Math.round(p.v)} · ${esc(p.boss)}</title></circle>`).join("")}
          <text x="${W - 10}" y="${H - 4}" font-size="10" text-anchor="end" fill="var(--muted)">item level ${i0 + 1}–${i1 - 1} →</text></svg>`));
      }
    }
    // F. the last night as a timeline
    {
      const r = wlogs.slice().sort((a, b) => b.start - a.start)[0];
      if (r) { const T = Math.max(1, r.end - r.start);
        out.push(box("Last night, minute by minute", `${esc(r.zone)} · ${day(r.start)} · pulls on a time line, gaps are trash and breaks`, `<div class="r2-tl">${r.fights.map(f => `<i class="${f.kill ? "k" : ""}" style="left:${f.s / T * 100}%;width:${Math.max(.4, f.d / T * 100)}%" title="${esc(f.name)} · ${f.kill ? "kill" : (+f.pct).toFixed(1) + "% left"} · ${mmss(f.d)}"></i>`).join("")}</div>
          <div class="r2-tlx"><small>${hhmm(r.start)}</small><small>${hhmm(r.start + T / 2)}</small><small>${hhmm(r.end)}</small></div>`)); }
    }
    // G. our share of the raid's damage on each kill (PUG nights: how much of the work was ours)
    {
      const rows = kills.map(f => { const tot = Object.values(f.dps || {}).reduce((a, v) => a + (+v || 0), 0), ours = Object.entries(f.dps || {}).filter(([n]) => wlGuild(n)).reduce((a, [, v]) => a + (+v || 0), 0);
        const us = [...here(f)].filter(wlGuild).length; return { f, share: tot ? ours / tot : 0, us, size: here(f).size }; }).filter(x => x.us).sort((a, b) => b.f.at - a.f.at).slice(0, 12);
      out.push(box("Our share of the damage", "On each kill: the part of the raid's damage done by our characters vs our share of the raid", rows.length ? `<ol class="r2-share">${rows.map(x => `<li><span>${esc(x.f.name)} <small class="cap">${day(x.f.at)}</small></span><span class="r2-sb"><i style="width:${(x.share * 100).toFixed(1)}%"></i><u style="left:${(x.us / Math.max(1, x.size) * 100).toFixed(1)}%" title="fair share: ${x.us} of ${x.size} players"></u></span><b>${Math.round(x.share * 100)}%</b></li>`).join("")}</ol><p class="gnote">The thin mark is our fair share (our players ÷ raid size). Past the mark = we carried more than our seats.</p>` : `<p class="empty">No kills with damage data.</p>`));
    }
    // H. interrupts board
    {
      const by = {}; for (const f of pulls) for (const [n, v] of Object.entries(f.int || {})) if (wlGuild(n)) by[n] = (by[n] || 0) + (+v || 0);
      const top = Object.entries(by).sort((a, b) => b[1] - a[1]);
      out.push(box("Interrupts", "Interrupt casts by our characters, all raids", top.length ? `<ol class="r2-hbar">${top.map(([n, v]) => `<li><span>${wlWho(n)}</span><i style="width:${v / top[0][1] * 100}%"></i><b>${v}</b></li>`).join("")}</ol>` : `<p class="empty">No interrupts in the logs yet: Warcraft Logs only reports the casts, and none of our pulls have any so far.</p>`));
    }
    el.innerHTML = `<section class="panel"><div class="panel-head"><h2>Raid lab</h2><span class="cap">Test objects on our real logs: tell me which ones to keep</span></div><p class="gnote">Each block below is a try-out. Nothing here is final; the good ones move into Raids 2.</p></section><div class="r2-labgrid">${out.join("")}</div>`;
  }

  // ---------- wiring ----------
  function render() {
    if (view === "raids2") { overview(); const c = document.querySelector("#r2-box .r2-cd"); if (c) c.textContent = cdTxt(nextReset()); }
    else if (view === "raid2") raidPage();
    else if (view === "raidlab") lab();
  }
  function open(id, tab) { S.raid = id; S.tab = TABS.some(t => t[0] === tab) ? tab : "bosses"; S.drawn.raid = ""; }
  document.addEventListener("click", e => {
    const b = e.target.closest("[data-act=r2night]"); if (!b) return;
    const id = b.dataset.id; S.open.has(id) ? S.open.delete(id) : S.open.add(id); S.drawn.raid = ""; raidPage();
  });
  window.R2 = { render, open };
  { const m = /^#raid2\/([a-z]+)(?:\/([a-z]+))?$/.exec(location.hash); if (m) { open(m[1], m[2]); if (view !== "raid2") { view = "raid2"; applyView(); } } } // the page's own readHash ran before this file loaded
  render();
})();
