/* Trial layout 1, "Party frames" (v3-frames.html): the five of us as WoW unit frames, twinks under each, then the feed,
   the rest of the guild and the PvE / PvP blocks. Read-only; all data and widgets come from v3/core.js. */
(() => {
  "use strict";
  const V = window.V3, $ = V.$, esc = V.esc;
  V.feedWidget($("#fr-feed"));
  function status() {
    const S = V.S, at = +S.roster?.at, on = V.onlineIds().size, g = V.guests();
    if (S.offline) return "Can't reach the guild database right now.";
    if (!at) return "Loading guild data…";
    return [on ? `${V.plural(on, "player", "players")} on the site now` : "", g ? `${V.plural(g, "guest", "guests")}` : "", `Blizzard data synced ${V.ago(at)}`].filter(Boolean).join(" · ");
  }
  V.on(() => {
    const S = V.S, mem = V.members();
    $("#fr-status").textContent = status();
    if (!S.got.has("guild") || !S.got.has("players")) return;
    const owned = new Set();
    $("#fr-party").innerHTML = V.core().map(p => {
      const main = p.char && mem[p.char] ? p.char : "", alts = V.altsOf(p).filter(s => mem[s]).sort((a, b) => V.lvlOf(b) - V.lvlOf(a));
      [main, ...alts].forEach(s => s && owned.add(s));
      const big = main ? V.unitFrame(main, { player: p.name }) : `<div class="w-uf fr-none"><span class="w-uf-pic"></span><span class="w-uf-body"><span class="w-uf-pl">${esc(p.name)}</span><span class="w-uf-sub">No main character linked yet</span></span></div>`;
      const up = alts.filter(s => V.lvlOf(s) >= V.G_MIN), low = alts.length - up.length;
      return `<div class="fr-member">${big}${up.length || low ? `<div class="fr-alts" aria-label="${esc(p.name)}'s twinks">${up.map(s => V.unitFrame(s, { mini: true })).join("")}${low ? `<span class="fr-low">+${low} below level ${V.G_MIN}</span>` : ""}</div>` : ""}</div>`;
    }).join("") || `<p class="w-empty">No players yet.</p>`;
    const rest = Object.keys(mem).filter(s => !owned.has(s) && V.lvlOf(s) >= V.G_MIN).sort((a, b) => V.lvlOf(b) - V.lvlOf(a) || V.charName(a).localeCompare(V.charName(b)));
    $("#fr-guild-n").textContent = rest.length ? `${rest.length} at level ${V.G_MIN}+` : "";
    $("#fr-guild").innerHTML = rest.map(s => V.unitFrame(s, { mini: true })).join("") || `<p class="w-empty">Everyone level ${V.G_MIN}+ belongs to the five of us.</p>`;
    $("#fr-effort").innerHTML = V.effortSection();
  });
})();
