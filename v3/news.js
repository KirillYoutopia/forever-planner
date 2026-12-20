/* Trial layout 2, "Guild Chronicle" (v3-news.html): a newspaper. The biggest recent event is the top story, the feed is the
   main column, countdowns / this week / the party sit in the right rail, PvE vs PvP are the "sports pages". Read-only. */
(() => {
  "use strict";
  const V = window.V3, $ = V.$, esc = V.esc;
  const RELEASE = Date.UTC(2026, 10, 4); // WoW Forever opened on 4 Nov 2026 (first day of the site's calendar)
  V.feedWidget($("#nw-feed"));
  const left = t => { const d = V.dhms(t - Date.now()); return t <= Date.now() ? "Now" : d.d ? `${d.d}d ${d.h}h ${d.m}m` : `${d.h}h ${d.m}m`; };
  const RANK = { raid: 5, dungeon: 3, level: 4, prof: 2, pvp: 2, ach: 1, roster: 0 };
  V.on(() => {
    const S = V.S, now = new Date();
    $("#nw-date").textContent = new Intl.DateTimeFormat("en-GB", { weekday: "long", day: "numeric", month: "long", year: "numeric" }).format(now);
    $("#nw-ed").textContent = `Edition № ${Math.max(1, Math.floor((Date.now() - RELEASE) / 864e5) + 1)}`;
    $("#nw-status").textContent = S.offline ? "No connection to the guild database" : S.roster?.at ? `Latest dispatch from Blizzard ${V.ago(+S.roster.at)}` : "Loading…";
    // countdowns
    $("#nw-cds").innerHTML = [["Raid reset", V.nextReset(), "every Wednesday 05:00 CET (assumed)"], ["Hardcore opens", V.HC_AT, "5 Feb 2027, 00:00 CET (official)"]]
      .map(([t, at, s]) => `<div class="w-cd"><span>${t}</span><b>${left(at)}</b><small>${s}</small></div>`).join("");
    if (!S.got.has("guild")) return;
    // top story: the most important big event of the last 3 days
    const ev = V.feed(), since = Date.now() - 3 * 864e5;
    const lead = ev.filter(e => e.big && e.t >= since).sort((a, b) => (RANK[b.kind] - RANK[a.kind]) + (/hit level 60/.test(b.title) - /hit level 60/.test(a.title)) * 3 || b.t - a.t)[0];
    $("#nw-lead").innerHTML = lead ? `<div class="nw-story"${lead.art ? ` style="--art:url('${esc(lead.art)}')"` : ""}>
        <p class="nw-kicker">${esc({ raid: "Raid report", dungeon: "Dungeons", level: "Levelling", prof: "Crafting", pvp: "Battlefront", ach: "Achievements", roster: "Guild" }[lead.kind] || "News")} · ${esc(V.dayLabel(lead.day))}</p>
        <h2 class="nw-head">${lead.title}</h2>${lead.sub ? `<p class="nw-deck">${lead.sub}</p>` : ""}
        ${lead.href ? `<a href="${esc(lead.href)}">Read the full report</a>` : lead.slug && S.gchars[lead.slug] ? `<a href="./#char/${encodeURIComponent(lead.slug)}">See the character</a>` : ""}</div>`
      : `<div class="nw-story"><p class="nw-kicker">Top story</p><h2 class="nw-head">A quiet few days in Azeroth</h2><p class="nw-deck">No big news in the last three days.</p></div>`;
    // this week
    const g = V.gained(7), top = Object.entries(g.lv).sort((a, b) => b[1] - a[1]).slice(0, 3), lk = V.lockoutRaids();
    const q = Object.values(g.q).reduce((a, b) => a + b, 0), lv = Object.values(g.lv).reduce((a, b) => a + b, 0);
    $("#nw-week").innerHTML = `<div class="w-tiles"><div class="w-tile"><span>Levels</span><b>+${V.fmtN(lv)}</b><small>last 7 days</small></div><div class="w-tile"><span>Quests</span><b>${V.fmtN(q)}</b><small>last 7 days</small></div></div>
      ${top.length ? `<ol class="nw-top">${top.map(([s, n]) => `<li><b class="w-who" style="--cc:${V.colOf(s)}">${esc(V.charName(s))}</b> +${n} <small>→ ${V.lvlOf(s)}</small></li>`).join("")}</ol>` : ""}
      <h3 class="nw-sub-h">Raid lockout ${lk.L || ""}</h3><div class="w-prog">${lk.raids.map(x => `<div class="w-raid"><img src="${esc(x.R.art)}" alt="" width="56" height="36" loading="lazy">
        <div><b>${esc(x.R.name)}</b><small>${x.nights ? V.plural(x.nights, "night", "nights") : "not this week"}</small><span class="w-bar"><i style="--w:${x.total ? x.kills.size / x.total * 100 : 0}%"></i></span></div><em>${x.kills.size}${x.total ? `/${x.total}` : ""}</em></div>`).join("")}</div>`;
    $("#nw-who").innerHTML = V.core().filter(p => p.char && V.members()[p.char]).map(p => V.unitFrame(p.char, { mini: true, player: p.name })).join("") || `<p class="w-empty">No mains linked.</p>`;
    $("#nw-effort").innerHTML = V.effortSection();
  });
})();
