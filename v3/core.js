/* V3 trial pages (v3-frames.html, v3-news.html, v3-now.html): shared data, the activity feed and small WoW-style widgets.
   Read-only like v3.html: it reads the same Supabase docs through store.js and never writes (no update/set/add here; the only
   RPCs called are whoami, to show you as online, quests_done, for the Onyxia attunement, and guild_events, the event log). Helpers copied from index.html
   are marked "mirror of index.html: <name>", because index.html keeps its code in one inline script that can't be imported.

   The feed is built in the page from data that already exists:
   - daily snapshots glevels/{day} (lv, qd, hk, pr, bk): level ups, level and profession milestones, honorable-kill milestones,
     first dungeon clears, joins and leaves. A day's events carry the day only, not the hour.
   - gchars/{slug}.ach: achievements with their exact time (account-wide, so a twink repeats its main's: deduplicated).
   - fame/{id} rows from the raid logs (ids starting with "w") and wlogs/{code}: raid first kills, flawless kills, parses, raid nights.
   - the server's event log guild_events() (supabase.sql, guild_events_scan hourly): recipes learned, PvP rank-ups, Onyxia attunement
     steps and new statistics records. */
(() => {
  "use strict";
  const $ = s => document.querySelector(s);
  const esc = s => String(s ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c])); // mirror of index.html: esc
  const fmtN = n => (+n || 0).toLocaleString("en-GB");
  const MON = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
  const WD = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
  const G_MIN = 10;          // Blizzard gives a character profile from level 10; the feed shows characters 10+
  const HORIZON = Math.min(365, +window.V3_HOST?.horizon || 30); // days of feed history (v4.html asks for more, for its Activity page)
  const IDLE_DAYS = 14;

  // ---------- dates (daily snapshots are Paris days) ----------
  const parisDay = (t = Date.now()) => { try { return new Intl.DateTimeFormat("en-CA", { timeZone: "Europe/Paris" }).format(new Date(t)); } catch { return new Date(t).toISOString().slice(0, 10); } };
  const dayNum = k => Date.UTC(+k.slice(0, 4), +k.slice(5, 7) - 1, +k.slice(8, 10)) / 864e5; // mirror of index.html: dayNum
  const dayKey = n => new Date(n * 864e5).toISOString().slice(0, 10);
  const dayShort = k => `${+k.slice(8, 10)} ${MON[+k.slice(5, 7) - 1]}`;
  const dayLabel = k => { const d = dayNum(parisDay()) - dayNum(k); if (d === 0) return "Today"; if (d === 1) return "Yesterday";
    return `${WD[new Date(dayNum(k) * 864e5).getUTCDay()]}, ${dayShort(k)}`; };
  const hm = t => { try { return new Intl.DateTimeFormat("en-GB", { hour: "2-digit", minute: "2-digit" }).format(new Date(t)); } catch { return ""; } };
  const fmtWhen = t => { try { return new Intl.DateTimeFormat("en-GB", { day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" }).format(new Date(t)); } catch { return ""; } };
  const ago = t => {
    const m = Math.max(0, (Date.now() - t) / 6e4);
    if (m < 60) return m < 2 ? "just now" : `${Math.floor(m)} min ago`;
    const h = m / 60; if (h < 24) return `${Math.floor(h)} h ago`;
    const d = Math.floor(h / 24); return d === 1 ? "yesterday" : `${d} days ago`;
  };
  const plural = (n, one, many) => `${fmtN(n)} ${+n === 1 ? one : many}`;
  const dhms = ms => { ms = Math.max(0, ms); const d = Math.floor(ms / 864e5), h = Math.floor(ms / 36e5) % 24, m = Math.floor(ms / 6e4) % 60, s = Math.floor(ms / 1e3) % 60; return { d, h, m, s }; };

  // ---------- game constants (mirror of index.html) ----------
  const BCLS = { 1: "Warrior", 2: "Paladin", 3: "Hunter", 4: "Rogue", 5: "Priest", 7: "Shaman", 8: "Mage", 9: "Warlock", 11: "Druid" };
  const BRACE = { 1: "Human", 2: "Orc", 3: "Dwarf", 4: "Night Elf", 5: "Undead", 6: "Tauren", 7: "Gnome", 8: "Troll", 95: "High Order Skyborne", 96: "Windshaper Skyborne" };
  const CCOL = { Druid: "#ff7d0a", Hunter: "#abd473", Mage: "#69ccf0", Paladin: "#f58cba", Priest: "#ffffff", Rogue: "#fff569", Shaman: "#0070de", Warlock: "#9482c9", Warrior: "#c79c6e" };
  const ICON = n => `https://render.worldofwarcraft.com/eu/icons/56/${encodeURIComponent(n)}.jpg`;
  const PROF_ICON = { Alchemy: "trade_alchemy", Blacksmithing: "trade_blacksmithing", Enchanting: "trade_engraving", Engineering: "trade_engineering",
    Leatherworking: "inv_misc_armorkit_17", Tailoring: "trade_tailoring", Herbalism: "trade_herbalism", Mining: "trade_mining", Skinning: "inv_misc_pelt_wolf_01",
    "First Aid": "spell_holy_sealofsacrifice", Fishing: "trade_fishing", Cooking: "inv_misc_food_15" };
  const bimg = u => /^https:\/\/render\.worldofwarcraft\.com\/[\w./-]+$/.test(u || "") ? u : ""; // mirror of index.html: bimg
  const CORE = ["p_denis", "p_kirill", "p_olesya", "p_yan", "p_alexey"];
  const RAIDS_AT = Date.UTC(2026, 11, 9, 23, 0), HC_AT = Date.UTC(2027, 1, 4, 23, 0); // mirror of index.html
  const RESET_0 = Date.UTC(2026, 11, 16, 4, 0), WEEK = 7 * 864e5; // mirror of index.html (assumed: Wednesday 05:00 CET)
  const lockoutOf = t => t < RESET_0 ? 0 : Math.floor((t - RESET_0) / WEEK) + 1;
  const lockoutStart = i => i ? RESET_0 + (i - 1) * WEEK : RAIDS_AT;
  const nextReset = (t = Date.now()) => lockoutStart(lockoutOf(t) + 1);
  const RAIDS = [ // mirror of index.html: RAIDS
    { id: "barrow", name: "Barrow Deeps", size: 10, bosses: 8, art: "https://wow.zamimg.com/uploads/screenshots/normal/1300020.jpg" },
    { id: "hyjal", name: "Hyjal Summit", size: 20, art: "https://render.worldofwarcraft.com/eu/zones/the-battle-for-mount-hyjal-small.jpg" },
    { id: "ony", name: "Onyxia's Lair", size: 40, art: "https://render.worldofwarcraft.com/eu/zones/onyxias-lair-small.jpg" },
  ];
  // Dungeon art by the dungeon name used in the game's statistics ("Baron Rivendare kills (Stratholme)"): Blizzard's zone art,
  // Wowhead guide covers for the new Forever dungeons (mirror of index.html: DG_ART / DG_WH, keyed by name here).
  const DG_ZONE = { "Sunken Temple": "the-temple-of-atalhakkar", "Deadmines": "deadmines", "The Deadmines": "deadmines", "The Stockade": "the-stockade" };
  const DG_WH = { "Ruins of Lordaeron": 34931, "Hall of Thanes": 34887, "Excavation Site": 34967, "City of Dalaran": 34964, "The Drowned City": 35328,
    "Krol'dok Stronghold": 35346, "Alcaz Prison": 35355, "Blackmaw Hold": 35373 };
  const NEW_DG = new Set(["Shaper's Terrace", ...Object.keys(DG_WH)]);
  const dgArt = name => DG_WH[name] ? `https://wow.zamimg.com/uploads/guide/seo/${DG_WH[name]}.jpg` : NEW_DG.has(name) ? ""
    : `https://render.worldofwarcraft.com/eu/zones/${DG_ZONE[name] || name.toLowerCase().replace(/['’]/g, "").replace(/[^a-z0-9]+/g, "-")}-small.jpg`;
  const raidOf = zone => RAIDS.find(r => r.name === zone || (zone || "").startsWith(r.name.replace(/'s Lair$/, ""))) || null;
  const ONY_CHAIN = [4903, 4941, 4974, 6566, 6567, 6568, 6569, 6570, 6582, 6583, 6584, 6585, 6601, 6602]; // mirror of index.html: ONY_CHAIN ids

  // ---------- state ----------
  const S = { players: [], roster: null, glevels: [], gchars: {}, fame: [], wlogs: [], gev: [], online: [], me: "", att: null, got: new Set() };
  const subs = new Set();
  let raf = 0, version = 0;
  const changed = () => { version++; if (!raf) raf = requestAnimationFrame(() => { raf = 0; for (const f of subs) { try { f(); } catch (e) { console.error(e); } } }); };

  const altsOf = p => Object.keys(p?.alts || {}).filter(s => p.alts[s] && s !== p.char); // mirror of index.html: altsOf
  const livePlayers = () => S.players.filter(p => !p.deleted);
  const members = () => S.roster?.members && typeof S.roster.members === "object" ? S.roster.members : {};
  const charName = (s, m = members()[s]) => m ? [m.name, m.surname].filter(Boolean).join(" ") : String(s).split("-").map(w => w.charAt(0).toUpperCase() + w.slice(1)).join(" ");
  const ownerOf = s => { const ps = livePlayers(); const p = ps.find(x => x.char === s) || ps.find(x => altsOf(x).includes(s)); return p ? { name: p.name || "?", alt: p.char !== s, id: p.id } : null; };
  const clsOf = s => BCLS[members()[s]?.cls] || "";
  const colOf = s => CCOL[clsOf(s)] || "var(--w-muted)";
  const lvlOf = s => +members()[s]?.level || 0;
  const days = () => S.glevels.filter(d => /^\d{4}-\d\d-\d\d$/.test(d.id) && d.lv && typeof d.lv === "object").sort((a, b) => a.id < b.id ? -1 : 1);
  const portrait = s => bimg(S.gchars[s]?.avatar) || (clsOf(s) ? ICON("classicon_" + clsOf(s).toLowerCase()) : "");
  const core = () => CORE.map(id => livePlayers().find(p => p.id === id)).filter(Boolean);
  // characters a player is online on (site presence is per player, not per character)
  const onlineIds = () => new Set(S.online.map(m => m.player).filter(Boolean));
  const guests = () => S.online.filter(m => !m.player).length;

  // ---------- the activity feed ----------
  // event: { id, t (ms, for order), day, timed (the hour is real), kind, big, slug, pid, title (html), sub (html), icon (url), art (url) }
  const KINDS = [["", "All"], ["level", "Levels"], ["raid", "Raids"], ["dungeon", "Dungeons"], ["ach", "Achievements"], ["prof", "Professions"], ["pvp", "PvP"], ["record", "Records"], ["roster", "Roster"]];
  const LV_MILE = [10, 20, 30, 40, 50, 60];
  const PROF_MILE = [[75, "Apprentice"], [150, "Journeyman"], [225, "Expert"], [300, "Artisan"]];
  const HK_MILE = [100, 250, 500, 1000, 2500, 5000, 10000, 25000];
  const crossed = (list, a, b) => list.filter(m => a < m && b >= m).pop();
  const nm = s => `<b class="w-who" style="--cc:${colOf(s)}">${esc(charName(s))}</b>`;
  const ACH_ICON = [[/^Explore|Explorer/, "inv_misc_map_01"], [/Level \d+/, "achievement_level_10"], [/Exalted|Honored|Revered|reputation/i, "achievement_reputation_01"],
    [/Fish/, "trade_fishing"], [/Cook/, "inv_misc_food_15"], [/First Aid/, "spell_holy_sealofsacrifice"], [/Kills?\b|Slayer|Defeat/, "achievement_boss_ragnaros"],
    ...Object.keys(PROF_ICON).map(p => [new RegExp(p.replace(/ing$/, "")), PROF_ICON[p]])];
  const achIcon = n => ICON((ACH_ICON.find(([re]) => re.test(n)) || [, "achievement_general"])[1]);
  let feedMemo = { v: -1, ev: [] };
  const VALUABLE = new Set(["RARE", "EPIC", "LEGENDARY"]);
  const RANK_H = { 1: "Scout", 2: "Grunt", 3: "Sergeant", 4: "Senior Sergeant", 5: "First Sergeant", 6: "Stone Guard", 7: "Blood Guard", 8: "Legionnaire",
    9: "Centurion", 10: "Champion", 11: "Lieutenant General", 12: "General", 13: "Warlord", 14: "High Warlord" }; // Horde honor ranks
  const FUN = [ // mirror of index.html: FUN ([counter, title, what is counted]); the same 25 names are in supabase.sql guild_events_scan()
    ["Total deaths", "Died the most", "deaths in total"], ["Total deaths from other players", "Favourite victim", "deaths from players"],
    ["Total raid and dungeon deaths", "Wipe master", "deaths in dungeons"], ["Deaths from drowning", "Fish food", "times drowned"],
    ["Total kills", "Killing machine", "kills in total"], ["Total Killing Blows", "Final blow", "killing blows"], ["Critters killed", "Critter menace", "critters killed"],
    ["Quests completed", "Quest addict", "quests completed"], ["Quests abandoned", "Quitter", "quests abandoned"],
    ["Total 5-player dungeons entered", "Dungeon crawler", "dungeon entries"],
    ["Beverages consumed", "Thirsty", "drinks consumed"], ["Food eaten", "Glutton", "food eaten"],
    ["Mana potions consumed", "Mana junkie", "mana potions"], ["Health potions consumed", "Potion junkie", "health potions"], ["Bandages used", "Medic", "bandages used"],
    ["Fish caught", "Angler", "fish caught"], ["Items disenchanted", "Disenchanter", "items disenchanted"],
    ["Need rolls made on loot", "I need it more", "Need rolls"], ["Greed rolls made on loot", "Won't say no", "Greed rolls"],
    ["Flight paths taken", "Traveller", "flights"], ["Number of times hearthed", "Homebody", "hearthstones"], ["Times camped", "Camper", "camps"],
    ["Duels won", "Duellist", "duels won"], ["Duels lost", "Punching bag", "duels lost"], ["Mounts owned", "Collector", "mounts"],
  ];

  function feed() {
    if (feedMemo.v === version) return feedMemo.ev;
    const ev = [], mem = members(), D = days(), today = parisDay(), from = dayKey(dayNum(today) - HORIZON);
    const push = e => { if (e.day >= from) ev.push(e); };
    // 1. daily snapshots: compare each day with the previous snapshot (a missed day folds into the next one)
    for (let i = 1; i < D.length; i++) {
      const P = D[i - 1], Y = D[i];
      if (Y.id < from) continue;
      const t = Math.min(+Y.at || dayNum(Y.id) * 864e5 + 12 * 36e5, dayNum(Y.id) * 864e5 + 86399e3), base = { day: Y.id, t, timed: false };
      const partial = Y.id === today ? " so far" : "";
      for (const s of Object.keys(Y.lv)) {
        const b = +Y.lv[s] || 0;
        if (!(s in P.lv)) { if (b >= G_MIN) push({ ...base, id: `join:${s}:${Y.id}`, kind: "roster", slug: s, title: `${nm(s)} joined the guild`, sub: `Level ${b} ${esc(clsOf(s))}`, icon: portrait(s) }); continue; }
        const a = +P.lv[s] || 0;
        if (b < G_MIN && a < G_MIN) continue;
        const m = crossed(LV_MILE, a, b);
        if (m) push({ ...base, id: `lvm:${s}:${m}`, kind: "level", big: true, slug: s, title: m === 60 ? `${nm(s)} hit level 60!` : `${nm(s)} reached level ${m}`,
          sub: m === 60 ? "Max level. Welcome to the endgame." : `${esc(clsOf(s))}${ownerOf(s) ? ` · ${esc(ownerOf(s).name)}${ownerOf(s).alt ? "'s alt" : ""}` : ""}`, icon: portrait(s), badge: m });
        // the day in one line: levels, quests, dungeon bosses, honorable kills, profession skill
        const d = k => (+Y[k]?.[s] || 0) - (+P[k]?.[s] || 0), sumO = o => Object.values(o || {}).reduce((x, v) => x + (+v || 0), 0);
        const q = P.qd?.[s] != null ? d("qd") : 0, hk = P.hk?.[s] != null ? d("hk") : 0;
        const bk = P.bk?.[s] && Y.bk?.[s] ? sumO(Y.bk[s]) - sumO(P.bk[s]) : 0, pr = P.pr?.[s] && Y.pr?.[s] ? sumO(Y.pr[s]) - sumO(P.pr[s]) : 0;
        const parts = [b > a && `<b>${a} → ${b}</b>`, q > 0 && plural(q, "quest", "quests"), bk > 0 && plural(bk, "dungeon boss", "dungeon bosses"),
          hk > 0 && `${fmtN(hk)} HK`, pr > 0 && `+${fmtN(pr)} profession skill`].filter(Boolean);
        if (parts.length && b >= G_MIN) push({ ...base, id: `day:${s}:${Y.id}`, kind: "level", slug: s, title: `${nm(s)}${partial ? " today" : ""}`, sub: parts.join(" · ") + (partial ? " <i>(so far)</i>" : ""), icon: portrait(s), lv: b - a, q, hk });
        if (b < G_MIN) continue;
        // profession milestones (the highest one crossed per profession)
        if (P.pr?.[s] && Y.pr?.[s]) for (const [prof, v] of Object.entries(Y.pr[s])) {
          const was = +P.pr[s][prof] || 0, mm = PROF_MILE.filter(([x]) => was < x && +v >= x).pop();
          if (mm) push({ ...base, id: `prm:${s}:${prof}:${mm[0]}`, kind: "prof", big: mm[0] === 300, slug: s, title: `${nm(s)} reached ${mm[0]} in ${esc(prof)}`,
            sub: mm[0] === 300 ? `${esc(prof)} maxed out` : `${mm[1]} cap`, icon: ICON(PROF_ICON[prof] || "inv_misc_questionmark") });
        }
        // honorable-kill milestones
        if (P.hk?.[s] != null && Y.hk?.[s] != null) { const mk = crossed(HK_MILE, +P.hk[s], +Y.hk[s]);
          if (mk) push({ ...base, id: `hkm:${s}:${mk}`, kind: "pvp", big: mk >= 1000, slug: s, title: `${nm(s)}: ${fmtN(mk)} honorable kills`, sub: `${fmtN(+Y.hk[s])} in total`, icon: ICON("achievement_pvp_h_01") }); }
        // first clear of a dungeon: an end-boss counter that was 0 or missing the day before (needs counters on both days)
        if (P.bk?.[s] && Y.bk?.[s]) {
          const firsts = Object.entries(Y.bk[s]).filter(([k, v]) => +v > 0 && !(+P.bk[s][k] > 0)).map(([k]) => { const m2 = /^(.*?) kills \((.+)\)\s*$/i.exec(k); return m2 ? [m2[2], m2[1]] : [k, ""]; });
          const uniq = [...new Map(firsts.map(f => [f[0], f])).values()];
          if (uniq.length) push({ ...base, id: `dg1:${s}:${Y.id}`, kind: "dungeon", big: true, slug: s, title: `${nm(s)} cleared ${uniq.map(f => esc(f[0])).join(", ")} for the first time`,
            sub: uniq.map(f => f[1] && `${esc(f[1])} down`).filter(Boolean).join(" · "), icon: portrait(s), art: dgArt(uniq[0][0]) });
        }
      }
      for (const s of Object.keys(P.lv)) if (!(s in Y.lv) && +P.lv[s] >= G_MIN)
        push({ ...base, id: `left:${s}:${Y.id}`, kind: "roster", slug: s, title: `${esc(charName(s))} left the guild`, sub: `Level ${+P.lv[s]}`, icon: ICON("inv_misc_questionmark") });
    }
    // 2. achievements are account-wide: a twink repeats its main's, with the time a few seconds or minutes off. Entries of the same
    //    name merge when the time is identical, or when both characters belong to the same player and are within 15 minutes.
    const fromMs = dayNum(from) * 864e5, byName = new Map(), achs = [];
    for (const [s, c] of Object.entries(S.gchars)) {
      if (!mem[s] || lvlOf(s) < G_MIN || !Array.isArray(c.ach)) continue;
      for (const a of c.ach) if (Array.isArray(a) && +a[1] >= fromMs) (byName.get(String(a[0])) || byName.set(String(a[0]), []).get(String(a[0]))).push({ s, t: +a[1] });
    }
    for (const [n, list] of byName) {
      const cl = [];
      for (const e of list.sort((x, y) => x.t - y.t)) {
        const o = ownerOf(e.s)?.id || "";
        const hit = cl.find(c => c.t === e.t || (o && c.o === o && Math.abs(e.t - c.t) <= 15 * 6e4));
        if (hit) hit.who.add(e.s); else cl.push({ n, t: e.t, o, who: new Set([e.s]) });
      }
      achs.push(...cl);
    }
    const pickWho = set => { const l = [...set]; return l.find(s => ownerOf(s) && !ownerOf(s).alt) || l.sort((x, y) => lvlOf(y) - lvlOf(x))[0]; };
    let batch = null;
    const flush = () => { if (!batch) return; const s = pickWho(batch.who), n = batch.names, t = batch.t1;
      push({ id: `ach:${s}:${batch.t0}`, t, day: parisDay(t), timed: true, kind: "ach", slug: s, big: n.length >= 3 || n.some(x => /Level 60|Exalted/.test(x)),
        title: n.length === 1 ? `${nm(s)} earned <q class="w-ach">${esc(n[0])}</q>` : `${nm(s)} earned ${n.length} achievements`,
        sub: n.length === 1 ? "" : n.slice(0, 4).map(x => `<q class="w-ach">${esc(x)}</q>`).join(" ") + (n.length > 4 ? ` and ${n.length - 4} more` : ""), icon: achIcon(n[0]) });
      batch = null; };
    for (const a of achs.sort((x, y) => x.t - y.t)) {
      const acct = a.o || [...a.who].sort().join(",");
      if (batch && batch.acct === acct && a.t - batch.t0 <= 30 * 6e4) { if (!batch.names.includes(a.n)) batch.names.push(a.n); for (const x of a.who) batch.who.add(x); batch.t1 = a.t; continue; }
      flush(); batch = { acct, who: a.who, names: [a.n], t0: a.t, t1: a.t };
    }
    flush();
    // 3. raids: Hall of Fame entries made from the logs (first kills, flawless, parses, clears) and the raid nights themselves
    const mainOf = pid => livePlayers().find(p => p.id === pid)?.char || "";
    for (const f of S.fame) {
      if (f.deleted || !/^w(fk|fl|kill1|par\d+|clear)_/.test(f.id) || !(+f.at >= fromMs)) continue;
      const s = f.who ? mainOf(f.who) : "", who = f.who ? (livePlayers().find(p => p.id === f.who)?.name || "") : "";
      const big = /^w(fk|clear)_/.test(f.id);
      push({ id: "fame:" + f.id, t: +f.at, day: parisDay(+f.at), timed: true, kind: "raid", big, slug: s, pid: f.who || "",
        title: esc(f.title || ""), sub: who ? `${esc(who)}${s ? ` · ${esc(charName(s))}` : ""}` : "The guild", icon: ICON(f.icon || "achievement_boss_ragnaros") });
    }
    const rosterByName = new Map(Object.keys(mem).map(s => [charName(s).toLowerCase(), s]));
    for (const r of S.wlogs) {
      if (r.dup_of || !Array.isArray(r.fights) || !(+r.start >= fromMs)) continue;
      const fights = r.fights.filter(f => f && f.enc), kills = new Set(fights.filter(f => f.kill).map(f => f.enc)), wipes = fights.filter(f => !f.kill).length;
      const ours = [...new Set(Object.keys(r.cls || {}).map(n => rosterByName.get(n.toLowerCase())).filter(Boolean))];
      const R = raidOf(r.zone), total = Array.isArray(r.bosses) ? r.bosses.length : R?.bosses || 0, t = +r.end || +r.start;
      const best = fights.filter(f => f.kill).flatMap(f => (f.p || []).map(p => [rosterByName.get(String(p[0]).toLowerCase()), +p[5], f.name])).filter(x => x[0] && x[1] > 0).sort((x, y) => y[1] - x[1])[0];
      push({ id: "night:" + r.id, t, day: parisDay(t), timed: true, kind: "raid", big: true, art: R?.art || "",
        title: `Raid night: ${esc(r.zone || r.title || "raid")}`,
        sub: [`${kills.size}${total ? ` / ${total}` : ""} ${kills.size === 1 ? "boss" : "bosses"} down`, wipes && plural(wipes, "wipe", "wipes"), ours.length && `${ours.length} of us`,
          best && `best parse ${Math.round(best[1])} (${esc(charName(best[0]))}, ${esc(best[2])})`].filter(Boolean).join(" · "), icon: ICON("achievement_dungeon_gloryoftheraider"), href: `./#run/${encodeURIComponent(r.id)}` });
    }
    // 4. the server's event log (guild_events_scan in supabase.sql): recipes, PvP ranks, attunement steps, statistics records
    for (const [t, s, kind, d] of S.gev) {
      if (!(t >= fromMs) || !d || !mem[s]) continue;
      const base = { t, day: parisDay(t), timed: true, slug: s };
      if (kind === "recipe") {
        const q = String(d.iq || "").toUpperCase(), il = +d.il || 0;
        if (!VALUABLE.has(q) && il < 50) continue; // only valuable crafts: a rare/epic item or item level 50+
        push({ ...base, id: `rc:${s}:${d.prof}:${d.rid}`, kind: "prof", big: q === "EPIC" || q === "LEGENDARY", title: `${nm(s)} learned <q class="w-ach q-${esc(q.toLowerCase())}">${esc(d.n || d.i || "a recipe")}</q>`,
          sub: `${esc(d.prof || "")} · ${esc(q ? q[0] + q.slice(1).toLowerCase() : "")}${il ? `, item level ${il}` : ""}`, icon: bimg(d.icon) || ICON(PROF_ICON[d.prof] || "inv_misc_questionmark") });
      } else if (kind === "pvprank") {
        push({ ...base, id: `rk:${s}:${d.rank}`, kind: "pvp", big: true, title: `${nm(s)} reached PvP rank ${+d.rank}${RANK_H[d.rank] ? `: ${RANK_H[d.rank]}` : ""}`,
          sub: d.from ? `up from rank ${+d.from}` : "first PvP rank", icon: ICON(`achievement_pvp_h_${String(Math.min(14, Math.max(1, +d.rank))).padStart(2, "0")}`) });
      } else if (kind === "attune") {
        push({ ...base, id: `at:${s}:${d.step}`, kind: "raid", big: !!d.done, title: d.done ? `${nm(s)} is attuned to ${esc(d.raid || "Onyxia's Lair")}!` : `${nm(s)}: ${esc(d.raid || "Onyxia's Lair")} attunement, step ${+d.step} of ${+d.of}`,
          sub: d.done ? "Ready for the dragon" : "", icon: ICON(d.done ? "inv_misc_head_dragon_01" : "inv_misc_book_09"), art: d.done ? RAIDS.find(r => r.id === "ony")?.art : "" });
      } else if (kind === "record") {
        const f = FUN.find(x => x[0] === d.counter) || [d.counter, d.counter, ""];
        push({ ...base, id: `rec:${d.counter}:${s}:${d.v}`, kind: "record", big: true, title: `${nm(s)} is the new «${esc(f[1])}»`,
          sub: `${fmtN(d.v)} ${esc(f[2])}${d.prev ? `, ahead of ${esc(charName(d.prev))}${d.pv != null ? ` (${fmtN(d.pv)})` : ""}` : ""}`, icon: ICON("achievement_general"), href: "./#stats" });
      }
    }
    ev.sort((x, y) => y.t - x.t || (y.big ? 1 : 0) - (x.big ? 1 : 0));
    feedMemo = { v: version, ev };
    return ev;
  }

  // "New since your last visit": the time of the previous visit is kept in this browser only
  const SEEN_KEY = "wf-v3-seen";
  let lastSeen = 0;
  try { lastSeen = +localStorage.getItem(SEEN_KEY) || 0; } catch {}
  addEventListener("pagehide", () => { try { localStorage.setItem(SEEN_KEY, String(Date.now())); } catch {} });

  // One feed widget: chips + day groups + "Show more". opts: { limit, chips, compact, title }
  function feedWidget(el, opts = {}) {
    const st = { kind: "", n: opts.limit || 40, drawn: "" };
    el.addEventListener("click", e => {
      const k = e.target.closest("[data-kind]"); if (k) { st.kind = k.dataset.kind; st.n = opts.limit || 40; draw(true); return; }
      if (e.target.closest("[data-more]")) { st.n += 40; draw(true); }
    });
    function row(e) {
      const isNew = lastSeen && e.t > lastSeen, when = e.timed ? hm(e.t) : "";
      const img = e.icon ? `<img class="w-ico" src="${esc(e.icon)}" alt="" width="36" height="36" loading="lazy" style="--cc:${e.slug ? colOf(e.slug) : "var(--w-gold)"}">` : "";
      const meta = `${isNew ? `<span class="w-new">New</span>` : ""}${when ? `<time>${when}</time>` : ""}`;
      const link = e.href ? ` <a class="w-more" href="${esc(e.href)}">Details</a>` : e.slug && S.gchars[e.slug] ? ` <a class="w-more" href="./#char/${encodeURIComponent(e.slug)}">Card</a>` : "";
      if (e.big && !opts.compact) return `<li class="w-ev big k-${e.kind}"${e.art ? ` style="--art:url('${esc(e.art)}')"` : ""}>${img}<div class="w-evt"><p class="w-evh">${e.title}</p>${e.sub ? `<p class="w-evs">${e.sub}${link}</p>` : link ? `<p class="w-evs">${link}</p>` : ""}</div><div class="w-evm">${meta}</div>${e.badge ? `<span class="w-badge">${e.badge}</span>` : ""}</li>`;
      return `<li class="w-ev k-${e.kind}">${img}<div class="w-evt"><p class="w-evh">${e.title}${e.sub ? ` <span class="w-evs">${e.sub}</span>` : ""}</p></div><div class="w-evm">${meta}</div></li>`;
    }
    function draw(force) {
      const all = feed(), list = all.filter(e => !st.kind || e.kind === st.kind), key = [version, st.kind, st.n, lastSeen, parisDay()].join("|");
      if (!force && key === st.drawn) return; st.drawn = key;
      const chips = opts.chips === false ? "" : `<div class="w-chips" role="group" aria-label="Show">${KINDS.map(([k, t]) => {
        const n = k ? all.filter(e => e.kind === k).length : all.length;
        return `<button type="button" class="w-chip" data-kind="${k}" aria-pressed="${st.kind === k}"${!n && k ? " disabled" : ""}>${t}${n ? ` <small>${n}</small>` : ""}</button>`; }).join("")}</div>`;
      if (!all.length) { el.innerHTML = chips + `<p class="w-empty">${S.got.has("glevels") ? "Nothing happened in the last 30 days." : "Loading the activity…"}</p>`; return; }
      const shown = list.slice(0, st.n), groups = [];
      for (const e of shown) { const g = groups.at(-1); if (g && g.day === e.day) g.ev.push(e); else groups.push({ day: e.day, ev: [e] }); }
      const newN = lastSeen ? all.filter(e => e.t > lastSeen).length : 0;
      el.innerHTML = chips + (newN ? `<p class="w-since">${plural(newN, "event", "events")} since your last visit (${esc(fmtWhen(lastSeen))})</p>` : "")
        + groups.map(g => `<section class="w-day"><h3 class="w-dayh">${dayLabel(g.day)}</h3><ol class="w-evs-list">${g.ev.map(row).join("")}</ol></section>`).join("")
        + (list.length > st.n ? `<button type="button" class="w-btn" data-more>Show more (${list.length - st.n})</button>` : "")
        + (list.length ? "" : `<p class="w-empty">No such events in the last 30 days.</p>`)
        + `<p class="w-fine">Levels, quests, dungeons and professions come from Blizzard's daily snapshots (Paris days, no exact hour). Achievements are account-wide, shown once per account. Raids come from Warcraft Logs. Recipes, PvP ranks, attunement steps and records come from the hourly event log.</p>`;
    }
    subs.add(draw);
    return { draw };
  }

  // ---------- WoW-style unit frame (portrait, level badge, two bars) ----------
  function unitFrame(s, o = {}) {
    const m = members()[s]; if (!m) return "";
    const c = S.gchars[s], cls = clsOf(s), col = colOf(s), lv = +m.level || 0, il = +c?.ilvl || 0, pic = portrait(s);
    const own = ownerOf(s), on = own && onlineIds().has(own.id), login = +c?.login || 0, idle = login && Date.now() - login > IDLE_DAYS * 864e5;
    const spec = Array.isArray(c?.sp) ? c.sp.filter(t => Array.isArray(t) && +t[1] > 0).sort((a, b) => b[1] - a[1])[0]?.[0] || "" : "";
    const status = on ? `<span class="w-on">On the site now</span>` : login ? `<span class="${idle ? "w-idle" : ""}">In game ${esc(ago(login))}</span>` : "";
    return `<a class="w-uf${o.mini ? " mini" : ""}${on ? " on" : ""}" href="./#char/${encodeURIComponent(s)}" style="--cc:${col}">
      <span class="w-uf-pic">${pic ? `<img src="${esc(pic)}" alt="" width="64" height="64" loading="lazy">` : ""}<b class="w-uf-lv" aria-label="Level ${lv}">${lv || "?"}</b></span>
      <span class="w-uf-body">
        ${o.player ? `<span class="w-uf-pl">${esc(o.player)}${on ? ` <i class="w-dot" title="On the site now"></i>` : ""}</span>` : ""}
        <span class="w-uf-name">${esc(charName(s))}</span>
        <span class="w-bar hp" title="Level ${lv} of 60"><i style="--w:${Math.min(100, lv / 60 * 100)}%"></i><em>${lv >= 60 ? "Level 60" : `Level ${lv}`}</em></span>
        ${o.mini ? "" : `<span class="w-bar mp" title="${il ? `Average item level ${il}` : "No item level yet"}"><i style="--w:${Math.min(100, il / 66 * 100)}%"></i><em>${il ? `iLvl ${il}` : "iLvl —"}</em></span>`}
        <span class="w-uf-sub">${esc([spec, cls].filter(Boolean).join(" "))}${status ? ` · ${status}` : ""}</span>
      </span></a>`;
  }

  // ---------- raids this lockout (from the logs) ----------
  function lockoutRaids(t = Date.now()) {
    const L = lockoutOf(t), from = lockoutStart(L), res = {};
    for (const R of RAIDS) res[R.name] = { R, kills: new Set(), total: R.bosses || 0, nights: 0 };
    for (const r of S.wlogs) {
      if (r.dup_of || !Array.isArray(r.fights)) continue;
      const R = raidOf(r.zone); if (!R) continue;
      const x = res[R.name]; if (Array.isArray(r.bosses) && r.bosses.length) x.total = Math.max(x.total, r.bosses.length);
      if (+r.start < from) continue;
      x.nights++; for (const f of r.fights) if (f?.kill) x.kills.add(f.enc);
    }
    return { L, from, next: lockoutStart(L + 1), raids: Object.values(res) };
  }
  // levels gained over the last n completed days, per character (both days' snapshots needed)
  function gained(n = 7) {
    const by = Object.fromEntries(days().map(d => [d.id, d])), today = dayNum(parisDay()), out = { lv: {}, hk: {}, q: {} };
    for (let k = today - n; k <= today; k++) {
      const d = by[dayKey(k)], p = by[dayKey(k - 1)]; if (!d || !p) continue;
      for (const s of Object.keys(d.lv)) {
        const a = +p.lv[s], b = +d.lv[s]; if (a > 0 && b > a) out.lv[s] = (out.lv[s] || 0) + b - a;
        for (const [k2, key] of [["hk", "hk"], ["q", "qd"]]) { const x = +p[key]?.[s], y = +d[key]?.[s]; if (x >= 0 && y > x) out[k2][s] = (out[k2][s] || 0) + y - x; }
      }
    }
    return out;
  }
  // ---------- guild PvP / PvE effort by day ----------
  // Per completed-or-current Paris day and character: the difference between that day's snapshot and the previous one.
  // hk = honorable kills, pd = deaths from other players, bk = dungeon end-boss kills (≈ dungeon runs), qd = quests.
  // Raid boss kills come from the logs: every guild character in a raid night gets that night's kills.
  function daily(metric, n = 30) {
    const D = days(), today = dayNum(parisDay()), out = [];
    const sumO = o => o && typeof o === "object" ? Object.values(o).reduce((a, v) => a + (+v || 0), 0) : null;
    const val = (row, s) => metric === "bk" ? sumO(row.bk?.[s]) : row[metric]?.[s] != null ? +row[metric][s] : null;
    const by = Object.fromEntries(D.map(d => [d.id, d]));
    for (let k = today - n + 1; k <= today; k++) {
      const id = dayKey(k), d = by[id], p = by[dayKey(k - 1)], row = { day: id, by: {}, has: false };
      if (metric === "raid") {
        row.has = true;
        const rosterByName = new Map(Object.keys(members()).map(s => [charName(s).toLowerCase(), s]));
        for (const r of S.wlogs) {
          if (r.dup_of || !Array.isArray(r.fights) || parisDay(+r.start) !== id) continue;
          const kills = new Set(r.fights.filter(f => f?.kill).map(f => f.enc)).size; if (!kills) continue;
          for (const nm2 of Object.keys(r.cls || {})) { const s = rosterByName.get(nm2.toLowerCase()); if (s) row.by[s] = (row.by[s] || 0) + kills; }
          row.total = (row.total || 0) + kills;
        }
      } else if (d && p) {
        row.has = true;
        for (const s of Object.keys(d.lv)) { const a = val(p, s), b = val(d, s); if (a != null && b != null && b > a) row.by[s] = b - a; }
      }
      if (row.total == null) row.total = Object.values(row.by).reduce((a, v) => a + v, 0);
      out.push(row);
    }
    return out;
  }
  // stacked bars, one colour per character (class colour); every segment and bar has a native tooltip
  function barChart(rows, unit, o = {}) {
    const W = 600, H = o.h || 120, pad = 18, max = Math.max(1, ...rows.map(r => r.total)), bw = (W - 4) / rows.length;
    const nice = Math.pow(10, Math.floor(Math.log10(max))), top = Math.ceil(max / nice) * nice;
    const y = v => (H - pad) * (1 - v / top);
    let svg = `<line x1="0" x2="${W}" y1="${H - pad}" y2="${H - pad}" class="w-ax"/><line x1="0" x2="${W}" y1="${y(top)}" y2="${y(top)}" class="w-grid"/><text x="2" y="${y(top) + 11}" class="w-tick">${fmtN(top)}</text>`;
    rows.forEach((r, i) => {
      const x = 2 + i * bw, segs = Object.entries(r.by).sort((a, b) => b[1] - a[1]);
      let acc = 0;
      const tip = `${dayShort(r.day)}: ${r.has ? `${fmtN(r.total)} ${unit}` : "no snapshot"}${segs.length ? "\n" + segs.slice(0, 6).map(([s, v]) => `${charName(s)} ${fmtN(v)}`).join("\n") : ""}`;
      svg += `<g><title>${esc(tip)}</title><rect x="${x}" y="0" width="${bw}" height="${H - pad}" class="w-hit"/>`;
      for (const [s, v] of segs) { const y0 = y(acc + v), h = y(acc) - y0; acc += v; svg += `<rect x="${x + 1}" y="${y0}" width="${Math.max(1, bw - 2)}" height="${Math.max(.5, h)}" fill="${colOf(s)}" rx="1"/>`; }
      if (!r.has) svg += `<rect x="${x + 1}" y="${H - pad - 2}" width="${Math.max(1, bw - 2)}" height="2" class="w-nodata"/>`;
      svg += `</g>`;
      const dn = +r.day.slice(8, 10); if (i === rows.length - 1 || (rows.length - 1 - i) % 7 === 0) svg += `<text x="${x + bw / 2}" y="${H - 4}" class="w-tick" text-anchor="middle">${i === rows.length - 1 ? "today" : dn + " " + MON[+r.day.slice(5, 7) - 1]}</text>`;
    });
    return `<svg class="w-chart" viewBox="0 0 ${W} ${H}" role="img" aria-label="${esc(o.label || unit)} per day, last ${rows.length} days">${svg}</svg>`;
  }
  // one block: "pvp" or "pve". Tiles for the last 7 days, the leader, then one chart per metric.
  function effortBlock(kind) {
    const M = kind === "pvp"
      ? [["hk", "honorable kills", "Honorable kills per day"], ["pd", "deaths from players", "Deaths from other players per day"]]
      : [["bk", "dungeon bosses", "Dungeon end bosses per day"], ["raid", "raid bosses", "Raid bosses per day (Warcraft Logs)"], ["qd", "quests", "Quests per day"]];
    const series = M.map(([m]) => daily(m)), wk = rows => rows.slice(-7).reduce((a, r) => a + r.total, 0);
    const lead = rows => { const t = {}; for (const r of rows.slice(-7)) for (const [s, v] of Object.entries(r.by)) t[s] = (t[s] || 0) + v; return Object.entries(t).sort((a, b) => b[1] - a[1])[0]; };
    const tile = (t, v, s) => `<div class="w-tile"><span>${t}</span><b>${v}</b><small>${s}</small></div>`;
    const tiles = M.map(([, unit], i) => { const l = lead(series[i]); return tile(`${unit[0].toUpperCase() + unit.slice(1)} · 7 days`, fmtN(wk(series[i])), l ? `top: ${esc(charName(l[0]))} (${fmtN(l[1])})` : "nobody yet"); });
    if (kind === "pvp") { const k = wk(series[0]), d = wk(series[1]); tiles.push(tile("Kills per death · 7 days", d ? (k / d).toFixed(1) : k ? "∞" : "—", d ? `${fmtN(k)} HK, ${fmtN(d)} deaths` : "no PvP deaths")); }
    const active = new Set(series.flatMap(r => r.slice(-7).flatMap(x => Object.keys(x.by))));
    tiles.push(tile("Took part · 7 days", fmtN(active.size), active.size ? [...active].sort((a, b) => lvlOf(b) - lvlOf(a)).slice(0, 3).map(s => esc(charName(s))).join(", ") + (active.size > 3 ? "…" : "") : "no one"));
    const charts = M.map(([, unit, label], i) => `<figure class="w-fig"><figcaption>${label}</figcaption>${barChart(series[i], unit, { label })}</figure>`).join("");
    return `<div class="w-tiles">${tiles.join("")}</div>${charts}<p class="w-fine">Each colour is one character (class colour); hover a bar for who did what. ${kind === "pvp" ? "From the game's own counters in Blizzard's daily snapshots." : "Dungeon runs are counted by end-boss kills from the game's statistics; raids from the logs we upload."}</p>`;
  }

  // PvP ↔ PvE gauge: estimated minutes spent on each side over the last n days. The weights are rough guesses, shown on the page:
  // an honorable kill ≈ 1.5 min of PvP, a death from a player ≈ 2 min; a dungeon run (end boss) ≈ 40 min, a raid boss ≈ 25 min. Quests are levelling, left out.
  const GAUGE_W = { hk: 1.5, pd: 2, bk: 40, raid: 25 };
  function leaning(n = 7) {
    const sum = m => daily(m, n).reduce((a, r) => a + r.total, 0);
    const v = { hk: sum("hk"), pd: sum("pd"), bk: sum("bk"), raid: sum("raid") };
    const pvp = v.hk * GAUGE_W.hk + v.pd * GAUGE_W.pd, pve = v.bk * GAUGE_W.bk + v.raid * GAUGE_W.raid;
    return { ...v, pvp, pve, share: pvp + pve ? pvp / (pvp + pve) : null }; // share = 0 all PvE … 1 all PvP
  }
  function gauge(n = 7) {
    const g = leaning(n), sh = g.share ?? .5, ang = -90 + sh * 180; // -90° = PvE (left), +90° = PvP (right)
    const lbl = g.share == null ? "No PvP or PvE yet" : sh > .65 ? "Bloodthirsty: mostly PvP" : sh > .55 ? "Leaning PvP" : sh >= .45 ? "Balanced" : sh >= .35 ? "Leaning PvE" : "Dungeon crawlers: mostly PvE";
    const arc = (a0, a1, cls) => { const p = a => [100 + 80 * Math.cos((a - 90) * Math.PI / 180), 100 + 80 * Math.sin((a - 90) * Math.PI / 180)], [x0, y0] = p(a0), [x1, y1] = p(a1);
      return `<path d="M${x0.toFixed(1)} ${y0.toFixed(1)} A80 80 0 0 1 ${x1.toFixed(1)} ${y1.toFixed(1)}" class="${cls}"/>`; };
    const ticks = Array.from({ length: 11 }, (_, i) => { const a = (-90 + i * 18 - 90) * Math.PI / 180, r0 = i % 5 ? 66 : 60;
      return `<line x1="${(100 + r0 * Math.cos(a)).toFixed(1)}" y1="${(100 + r0 * Math.sin(a)).toFixed(1)}" x2="${(100 + 72 * Math.cos(a)).toFixed(1)}" y2="${(100 + 72 * Math.sin(a)).toFixed(1)}" class="w-gt"/>`; }).join("");
    const h = m => `${fmtN(Math.round(m / 60))} h`;
    return `<figure class="w-gauge"><figcaption>How PvP is the guild? · ${n} days</figcaption>
      <svg viewBox="0 0 200 118" role="img" aria-label="${esc(lbl)}: ${g.share == null ? "no data" : Math.round(sh * 100) + "% PvP"}">
        ${arc(-90, -30, "w-g-pve")}${arc(-30, 30, "w-g-mid")}${arc(30, 90, "w-g-pvp")}${ticks}
        <g class="w-needle" style="transform:rotate(${ang.toFixed(1)}deg)"><path d="M100 100 L97 98 L100 30 L103 98 Z"/></g><circle cx="100" cy="100" r="7" class="w-hub"/>
        <text x="16" y="114" class="w-gl">PvE</text><text x="184" y="114" class="w-gl" text-anchor="end">PvP</text></svg>
      <p class="w-gv"><b>${esc(lbl)}</b>${g.share == null ? "" : ` · ${Math.round(sh * 100)}% PvP`}</p>
      <p class="w-gs">PvE ≈ ${h(g.pve)} (${plural(g.bk, "dungeon", "dungeons")}, ${plural(g.raid, "raid boss", "raid bosses")}) · PvP ≈ ${h(g.pvp)} (${fmtN(g.hk)} HK, ${plural(g.pd, "death", "deaths")})</p>
      <p class="w-fine">Rough estimate of time spent: an honorable kill ≈ ${GAUGE_W.hk} min, a death from a player ≈ ${GAUGE_W.pd} min, a dungeon run ≈ ${GAUGE_W.bk} min, a raid boss ≈ ${GAUGE_W.raid} min. Quests are left out.</p></figure>`;
  }

  // the three together: PvE block | gauge | PvP block (stacks on a phone)
  const effortSection = () => `<div class="w-effort"><section class="w-panel w-pve" aria-labelledby="w-h-pve"><h2 id="w-h-pve" class="w-h">PvE</h2>${effortBlock("pve")}</section>
    <div class="w-panel w-mid">${gauge(7)}</div>
    <section class="w-panel w-pvp" aria-labelledby="w-h-pvp"><h2 id="w-h-pvp" class="w-h">PvP</h2>${effortBlock("pvp")}</section></div>`;

  // Onyxia attunement: quests_done (completed quest ids per character), fetched once per page load
  async function attunement() {
    if (S.att || !db?.call) return S.att;
    try { const d = await db.call("quests_done", { p_ids: ONY_CHAIN }) || {}; S.att = Object.fromEntries(Object.entries(d).map(([s, ids]) => [s, (ids || []).includes(6602) ? ONY_CHAIN.length : ONY_CHAIN.filter(q => (ids || []).includes(q)).length])); }
    catch { S.att = {}; }
    changed(); return S.att;
  }

  // ---------- boot ----------
  let db = null;
  document.addEventListener("error", e => { if (e.target instanceof HTMLImageElement) e.target.classList.add("w-broken"); }, true);
  const ready = (async () => {
    // v4.html shares its own connection (window.V3_HOST = { db: Promise, onOnline }) instead of opening a second one
    const host = window.V3_HOST;
    db = host ? await host.db : window.WFStore ? await window.WFStore.db() : null;
    if (!db) { S.offline = true; changed(); return null; }
    const docs = snap => snap.docs.map(d => ({ id: d.id, ...(d.data() || {}) }));
    db.collection("players").onSnapshot(s => { S.players = docs(s); S.got.add("players"); changed(); });
    db.collection("glevels").onSnapshot(s => { S.glevels = docs(s); S.got.add("glevels"); changed(); });
    db.collection("gchars").onSnapshot(s => { S.gchars = Object.fromEntries(s.docs.map(d => [d.id, d.data() || {}])); S.got.add("gchars"); changed(); });
    db.collection("fame").onSnapshot(s => { S.fame = docs(s); S.got.add("fame"); changed(); });
    db.collection("wlogs").onSnapshot(s => { S.wlogs = docs(s); if (s.docs.length) S.got.add("wlogs"); changed(); });
    db.doc("guild/roster").onSnapshot(s => { S.roster = s.exists ? s.data() : null; S.got.add("guild"); changed(); });
    db.want("wlogs").catch(() => {});
    // the server's event log; until guild_events() exists in the database the feed simply goes without these events
    const gev = async () => { try { const d = await db.call("guild_events", { p_days: 30 }); if (Array.isArray(d)) { S.gev = d.filter(Array.isArray); changed(); } } catch {} };
    gev(); setInterval(gev, 10 * 6e4);
    // who has the site open; if you're logged in on the main site, you show up as yourself (the token is only read here)
    if (host) { host.onOnline = list => { S.online = list || []; changed(); }; return db; } // the host page tracks presence and the login
    const pres = db.presence(list => { S.online = list; changed(); });
    try { const t = localStorage.getItem("wf-token"); if (t) { const r = await db.call("whoami", { p_token: t }); if (r?.player) { S.me = r.player; pres.set({ player: r.player }); changed(); } } } catch {}
    return db;
  })();
  setInterval(changed, 60e3); // relative times and countdowns

  window.V3 = { S, $, esc, fmtN, plural, ago, fmtWhen, hm, dhms, dayShort, dayLabel, parisDay, members, charName, ownerOf, clsOf, colOf, lvlOf, portrait, livePlayers, altsOf,
    core, onlineIds, guests, feed, feedWidget, unitFrame, lockoutRaids, daily, barChart, effortBlock, effortSection, gauge, leaning, gained, attunement, nextReset, RAIDS, RAIDS_AT, HC_AT, ICON, G_MIN, ONY_N: ONY_CHAIN.length,
    on: f => { subs.add(f); f(); }, ready, get version() { return version; } };
})();
