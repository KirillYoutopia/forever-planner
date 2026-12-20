/* Trial layout 3, "Right now" (v3-now.html): a context-aware page. Each block gets a score from what's happening now
   (who's online, today's activity, the raid week, the Hardcore countdown, levelling), and the blocks are shown best first;
   the top block also sets the page title. Read-only. */
(() => {
  "use strict";
  const V = window.V3, $ = V.$, esc = V.esc;
  const left = t => { const d = V.dhms(t - Date.now()); return t <= Date.now() ? "now" : d.d ? `${d.d}d ${d.h}h ${d.m}m` : `${d.h}h ${d.m}m`; };
  const panel = (id, title, html, wide) => `<section class="w-panel nn-b${wide ? " wide" : ""}" aria-labelledby="nn-h-${id}"><h2 id="nn-h-${id}" class="w-h">${title}</h2>${html}</section>`;
  const row = e => `<li class="nn-ev"><img class="w-ico" src="${esc(e.icon || "")}" alt="" width="28" height="28" loading="lazy" style="--cc:${e.slug ? V.colOf(e.slug) : "var(--w-gold)"}"><span>${e.title}${e.sub ? ` <small>${e.sub}</small>` : ""}</span>${e.timed ? `<time>${V.hm(e.t)}</time>` : ""}</li>`;
  let attAsked = false;

  function blocks() {
    const S = V.S, mem = V.members(), now = Date.now(), out = [], ev = V.feed(), today = V.parisDay();
    // who's around: on the site (presence) and in game recently (Blizzard's last login, synced hourly)
    const site = V.core().filter(p => V.onlineIds().has(p.id));
    const game = Object.keys(mem).filter(s => +S.gchars[s]?.login > now - 90 * 6e4).sort((a, b) => +S.gchars[b].login - +S.gchars[a].login);
    out.push({ id: "on", score: site.length || game.length ? 100 : 10, mode: "The party is gathering",
      why: [site.length && `${V.plural(site.length, "of us", "of us")} on the site`, game.length && `${V.plural(game.length, "character", "characters")} in game in the last 90 min`].filter(Boolean).join(", "),
      html: panel("on", "Who's around", `${site.length ? `<p class="nn-lab">On the site now</p><div class="nn-uf">${site.map(p => p.char && mem[p.char] ? V.unitFrame(p.char, { mini: true, player: p.name }) : `<span>${esc(p.name)}</span>`).join("")}</div>` : ""}
        ${game.length ? `<p class="nn-lab">Logged into the game in the last 90 minutes</p><div class="nn-uf">${game.map(s => V.unitFrame(s, { mini: true })).join("")}</div>` : ""}
        ${!site.length && !game.length ? `<p class="w-empty">Nobody's around right now. ${V.guests() ? V.plural(V.guests(), "guest is", "guests are") + " looking at the site." : ""}</p>` : ""}`) });
    // today so far
    const td = ev.filter(e => e.day === today);
    out.push({ id: "today", score: td.length ? 90 : 15, mode: "Busy day in Azeroth", why: td.length ? `${V.plural(td.length, "thing", "things")} happened today` : "",
      html: panel("today", "Today so far", td.length ? `<ol class="nn-list">${td.slice(0, 14).map(row).join("")}</ol>${td.length > 14 ? `<p class="w-fine">And ${td.length - 14} more in the feed below.</p>` : ""}` : `<p class="w-empty">Nothing yet today.</p>`) });
    // the raid week
    const lk = V.lockoutRaids(), toReset = lk.next - now, lastNight = Math.max(0, ...S.wlogs.map(r => +r.end || +r.start || 0));
    if (!attAsked) { attAsked = true; V.attunement(); }
    const att = S.att, cand = Object.keys(mem).filter(s => V.lvlOf(s) >= 50), done = att ? cand.filter(s => att[s] >= V.ONY_N) : [];
    out.push({ id: "raid", score: now - lastNight < 864e5 ? 88 : toReset < 2 * 864e5 ? 80 : 55, mode: "Raid week", why: `the lockout resets in ${left(lk.next)}`,
      html: panel("raid", `Raid lockout ${lk.L || ""} <small>resets in ${left(lk.next)}</small>`, `<div class="w-prog">${lk.raids.map(x => `<div class="w-raid"><img src="${esc(x.R.art)}" alt="" width="56" height="36" loading="lazy">
        <div><b>${esc(x.R.name)}</b><small>${x.R.size}-player · ${x.nights ? V.plural(x.nights, "night", "nights") + " this week" : "not raided this week"}</small><span class="w-bar"><i style="--w:${x.total ? x.kills.size / x.total * 100 : 0}%"></i></span></div><em>${x.kills.size}${x.total ? `/${x.total}` : ""}</em></div>`).join("")}</div>
        <p class="nn-lab">Onyxia attunement (level 50+)</p>${att ? cand.length ? `<p class="nn-att"><b>${done.length} of ${cand.length}</b> attuned${cand.filter(s => !done.includes(s) && att[s] > 0).length ? ` · on the way: ${cand.filter(s => !done.includes(s) && att[s] > 0).map(s => `${esc(V.charName(s))} ${att[s]}/${V.ONY_N}`).join(", ")}` : ""}</p>` : `<p class="w-empty">No one is level 50 yet.</p>` : `<p class="w-empty">Loading…</p>`}
        <p class="w-fine">Kills from the Warcraft Logs reports we upload. Reset assumed Wednesday 05:00 CET.</p>`) });
    // Hardcore countdown
    const hc = V.HC_AT - now;
    out.push({ id: "hc", score: hc < 0 ? 0 : hc < 7 * 864e5 ? 95 : hc < 21 * 864e5 ? 70 : 25, mode: "Hardcore is coming", why: hc > 0 ? `Hardcore opens in ${left(V.HC_AT)}` : "",
      html: panel("hc", "Hardcore", `<div class="nn-hc"><b>${hc > 0 ? left(V.HC_AT) : "Open"}</b><small>${hc > 0 ? "until Hardcore opens · 5 Feb 2027, 00:00 CET (official)" : "Hardcore realms are open"}</small></div>`) });
    // levelling
    const g = V.gained(7), lv = Object.keys(mem).filter(s => V.lvlOf(s) >= V.G_MIN && V.lvlOf(s) < 60).sort((a, b) => (g.lv[b] || 0) - (g.lv[a] || 0) || V.lvlOf(b) - V.lvlOf(a));
    const coreLow = V.core().some(p => p.char && mem[p.char] && V.lvlOf(p.char) < 60);
    out.push({ id: "lvl", score: coreLow ? 60 : lv.length ? 35 : 5, mode: "Levelling season", why: lv.length ? `${V.plural(lv.length, "character", "characters")} still levelling` : "",
      html: panel("lvl", "On the way to 60", lv.length ? `<ol class="nn-lv">${lv.slice(0, 10).map(s => `<li><b class="w-who" style="--cc:${V.colOf(s)}">${esc(V.charName(s))}</b><span class="w-bar hp"><i style="--w:${V.lvlOf(s) / 60 * 100}%"></i><em>${V.lvlOf(s)}</em></span><small>${g.lv[s] ? `+${g.lv[s]} this week` : "no levels this week"}</small></li>`).join("")}</ol>` : `<p class="w-empty">Everyone level ${V.G_MIN}+ is 60.</p>`) });
    out.push({ id: "effort", score: 40, wide: true, html: V.effortSection() });
    out.push({ id: "feed", score: 30, wide: true, html: panel("feed", "Latest activity <small><a href=\"v3-news.html\">full feed in the Chronicle</a></small>", `<ol class="nn-list">${ev.slice(0, 15).map(row).join("")}</ol>`, true) });
    return out.sort((a, b) => b.score - a.score);
  }
  V.on(() => {
    const S = V.S;
    $("#nn-clock").textContent = new Intl.DateTimeFormat("en-GB", { weekday: "long", hour: "2-digit", minute: "2-digit" }).format(new Date()) + " · Kute Expats";
    if (S.offline) { $("#nn-why").textContent = "Can't reach the guild database right now."; return; }
    if (!S.got.has("guild") || !S.got.has("glevels")) return;
    const b = blocks(), top = b.find(x => x.mode && x.score >= 50);
    $("#nn-title").textContent = top ? top.mode : "Quiet in Azeroth";
    $("#nn-why").textContent = top?.why ? top.why[0].toUpperCase() + top.why.slice(1) + "." : "Nothing urgent. Here's the state of the guild.";
    $("#w-main").innerHTML = b.map(x => x.wide && x.id === "effort" ? `<div class="nn-b wide">${x.html}</div>` : x.html).join("");
  });
})();
