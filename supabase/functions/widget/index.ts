// Small read-only summary for the iPhone widget (Claude app widget "Raid lockout"): this lockout's raid progress
// and the core group's main characters. Deploy with JWT verification OFF: the widget sends no key or token.
// It reads only what anon can already read (public.docs) with the project's anon key from the function's environment,
// and returns a few KB of JSON, cached 5 minutes. Same rules as index.html: weekly reset Wednesday 05:00 CET (confirmed in game)
// (RESET_0 / lockoutOf there), raid list RAIDS, duplicate nights dropped like wlDedupe().
const RESET_0 = Date.UTC(2026, 11, 16, 4, 0), WEEK = 7 * 864e5, RAIDS_AT = Date.UTC(2026, 11, 9, 23, 0);
const RAIDS = [
  { id: "barrow", name: "Barrow Deeps", short: "Barrow", size: 10, bosses: 9 },
  { id: "hyjal", name: "Hyjal Summit", short: "Hyjal", size: 20, bosses: 13 },
  { id: "ony", name: "Onyxia's Lair", short: "Onyxia", size: 40, bosses: 1 },
];
const CORE = ["p_alexey", "p_denis", "p_kirill", "p_olesya", "p_yan"];
const BCLS: Record<number, string> = { 1: "Warrior", 2: "Paladin", 3: "Hunter", 4: "Rogue", 5: "Priest", 7: "Shaman", 8: "Mage", 9: "Warlock", 11: "Druid" };
const CORS = { "Access-Control-Allow-Origin": "*" };

const lockoutOf = (t: number) => t < RESET_0 ? 0 : Math.floor((t - RESET_0) / WEEK) + 1;
const lockoutStart = (i: number) => i ? RESET_0 + (i - 1) * WEEK : RAIDS_AT; // index 0 = the first lockout, from the opening
const slugOf = (n: string) => String(n).toLowerCase().replace(/ /g, "-");

// deno-lint-ignore no-explicit-any
type Any = any;
function dedupe(list: Any[]) {
  const out: Any[] = [];
  for (const r of [...list].sort((a, b) => (b.fights?.length || 0) - (a.fights?.length || 0)))
    if (!out.some(o => o.zone === r.zone && o.start < r.end && r.start < o.end)) out.push(r);
  return out;
}

// players: core rows ({id, data}); members: guild roster members; chars: {slug: {ilvl, login, avatar}}; logs: wlogs data.
export function summary(now: number, players: Any[], members: Any, chars: Any, logsIn: Any[]) {
  const cur = lockoutOf(now), from = lockoutStart(cur), to = lockoutStart(cur + 1);
  const logs = dedupe(logsIn.filter(r => Array.isArray(r.fights)));
  const pulls = logs.flatMap(r => r.fights.map((f: Any) => ({ ...f, zone: r.zone, at: r.start + (f.s || 0), who: (f.p || []).map((x: Any) => slugOf(typeof x === "string" ? x : x[0])) })));
  const raids = RAIDS.map(R => {
    const last = logs.filter(r => r.zone === R.name).sort((a, b) => b.start - a.start)[0];
    const list: [number, string][] = last?.bosses?.length ? last.bosses : [];
    const mine = pulls.filter(f => f.zone === R.name && f.at >= from && f.at < to);
    const bosses = list.map(([id, n]) => { const ps = mine.filter(f => f.enc === id);
      return { n, k: ps.some(f => f.kill) ? 1 : 0, p: ps.length, pct: ps.length ? Math.round(Math.min(...ps.map(f => +f.pct || 0))) : null }; });
    return { id: R.id, name: R.name, short: R.short, size: R.size, total: list.length || R.bosses, killed: bosses.filter(b => b.k).length,
      pulls: mine.length, nights: logs.filter(r => r.zone === R.name && r.start >= from && r.start < to).length, bosses };
  });
  const hist = [];
  for (let i = 0; i <= cur; i++) { const a = lockoutStart(i), b = lockoutStart(i + 1);
    hist.push([i + 1, new Set(pulls.filter(f => f.kill && f.at >= a && f.at < b).map(f => f.zone + ":" + f.enc)).size]); }
  const core = players.filter(p => p && CORE.includes(p.id)).map(p => {
    const d = p.data || {}, s = d.char, m = members?.[s] || {}, c = chars?.[s] || {};
    const own = new Set([s, ...Object.keys(d.alts || {}).filter(k => d.alts[k])]);
    const kills = new Set(pulls.filter(f => f.kill && f.at >= from && f.at < to && f.who.some((w: string) => own.has(w))).map(f => f.zone + ":" + f.enc)).size;
    return { player: d.name || "", name: m.name || s || "", slug: s || "", cls: BCLS[+m.cls] || d.main?.cls || "", level: +m.level || 0,
      ilvl: +c.ilvl || 0, seen: +c.login || 0, kills, img: typeof c.avatar === "string" && c.avatar.startsWith("https://render.worldofwarcraft.com/") ? c.avatar : "" };
  }).sort((a, b) => a.player.localeCompare(b.player));
  const lastLog = Math.max(0, ...logs.map(r => +r.start || 0));
  return { at: now, lockout: { n: cur + 1, from, to }, lastLog, raids, hist, core };
}

if (typeof Deno !== "undefined") Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: { ...CORS, "Access-Control-Allow-Methods": "GET", "Access-Control-Allow-Headers": "*" } });
  if (req.method !== "GET") return new Response("GET only", { status: 405, headers: CORS });
  const base = Deno.env.get("SUPABASE_URL") + "/rest/v1/docs?", key = Deno.env.get("SUPABASE_ANON_KEY") ?? "";
  const get = async (q: string) => { const r = await fetch(base + q, { headers: key.startsWith("eyJ") ? { apikey: key, Authorization: "Bearer " + key } : { apikey: key } });
    if (!r.ok) throw new Error("docs " + r.status); return await r.json(); };
  try {
    const [players, roster, logs] = await Promise.all([
      get(`coll=eq.players&id=in.(${CORE.join(",")})&select=id,data`),
      get("coll=eq.guild&id=eq.roster&select=members:data->members"),
      get("coll=eq.wlogs&select=zone:data->>zone,start:data->start,end:data->end,bosses:data->bosses,fights:data->fights"),
    ]);
    const slugs = players.map((p: Any) => p.data?.char).filter((s: Any) => typeof s === "string" && /^[^,()"]+$/.test(s));
    const rows = slugs.length ? await get(`coll=eq.gchars&id=in.(${slugs.map(encodeURIComponent).join(",")})&select=id,ilvl:data->ilvl,login:data->login,avatar:data->>avatar`) : [];
    const chars = Object.fromEntries(rows.map((r: Any) => [r.id, r]));
    const body = summary(Date.now(), players, roster[0]?.members || {}, chars, logs.map((r: Any) => ({ ...r, start: +r.start, end: +r.end })));
    return new Response(JSON.stringify(body), { headers: { ...CORS, "Content-Type": "application/json", "Cache-Control": "public, max-age=300" } });
  } catch (e) {
    return new Response(JSON.stringify({ error: String((e as Error).message || e) }), { status: 502, headers: { ...CORS, "Content-Type": "application/json" } });
  }
});
