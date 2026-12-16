/* Supabase-backed document store for the page.
   Exposes the same shape the page already used: db.collection(...).onSnapshot/add,
   db.doc("coll/id").update/set/delete/onSnapshot, plus a per-browser user id. */
(function () {
  const cfg = window.WF_CONFIG || {};
  const isObj = v => v && typeof v === "object" && !Array.isArray(v);
  const merge = (a, b) => {
    if (!isObj(a) || !isObj(b)) return b;
    const out = { ...a };
    for (const k of Object.keys(b)) out[k] = k in a ? merge(a[k], b[k]) : b[k];
    return out;
  };
  const rid = () => (crypto.randomUUID ? crypto.randomUUID() : Date.now().toString(36) + Math.random().toString(36).slice(2)).replace(/-/g, "");

  function browserId() {
    let id = null;
    try { id = localStorage.getItem("wf-uid"); } catch {}
    if (!id) { id = "b_" + rid().slice(0, 22); try { localStorage.setItem("wf-uid", id); } catch {} }
    return id;
  }

  // Login token: every write carries it, and the database checks what this player may change.
  let token = "";

  async function createDb() {
    if (!cfg.supabaseUrl || !cfg.supabaseAnonKey || !window.supabase) return null;
    const sb = window.supabase.createClient(cfg.supabaseUrl, cfg.supabaseAnonKey);
    const cache = new Map();          // "coll/id" -> data
    const listeners = new Map();      // () => void -> the collection it watches
    const key = (c, i) => c + "/" + i;
    // Calls the listeners of the collections that changed (all of them after a full load): a change to one character
    // used to call every listener, ~25 page renders per event.
    const emit = (...colls) => listeners.forEach((c, fn) => {
      if (colls.length && !colls.includes(c)) return;
      try { fn(); } catch (e) { console.error(e); }
    });

    // Big collections only some pages need (gcat ~1.2 MB, wchars ~0.5 MB): loaded on the first want(coll), then kept live like the rest.
    const LAZY = ["gcat", "gtalents", "wchars", "wlogs"], wanted = new Set();
    const skip = c => LAZY.includes(c) && !wanted.has(c);
    async function loadAll() {
      const off = LAZY.filter(skip);
      let q = sb.from("docs").select("coll,id,data");
      if (off.length) q = q.not("coll", "in", `(${off.join(",")})`);
      const { data, error } = await q;
      if (error) throw error;
      cache.clear();
      for (const r of data) cache.set(key(r.coll, r.id), r.data || {});
      loadedAt = Date.now();
      emit();
    }
    let loadedAt = 0, subscribed = false, hiddenAt = 0;
    await loadAll();

    // Live sync: apply each change straight from the realtime payload.
    sb.channel("docs-sync")
      .on("postgres_changes", { event: "*", schema: "public", table: "docs" }, p => {
        if (skip(p.new?.coll || p.old?.coll)) return;
        if (p.eventType === "DELETE") { if (p.old?.coll) cache.delete(key(p.old.coll, p.old.id)); }
        else if (p.new?.coll) cache.set(key(p.new.coll, p.new.id), p.new.data || {});
        const c = p.new?.coll || p.old?.coll;
        if (c) emit(c); else emit();
      })
      // A re-subscribe (after a dropped connection) reloads everything; the first one doesn't when the initial load finished less
      // than 5 s before, so opening the page no longer downloads all of docs twice.
      .subscribe(status => {
        if (status !== "SUBSCRIBED") return;
        const again = subscribed || Date.now() - loadedAt > 5000; subscribed = true;
        if (again) loadAll().catch(() => {});
      });
    // Safety net if a realtime event is missed (laptop sleep, flaky Wi-Fi): reload when the tab comes back after a minute or more.
    document.addEventListener("visibilitychange", () => {
      if (document.hidden) { hiddenAt = Date.now(); return; }
      if (Date.now() - hiddenAt > 60000) loadAll().catch(() => {});
    });

    const fail = error => { if (error) { const e = new Error(error.message); e.code = error.code; throw e; } };
    const ref = (coll, id) => ({
      async update(patch) {
        cache.set(key(coll, id), merge(cache.get(key(coll, id)) || {}, patch)); emit(coll);
        const { error } = await sb.rpc("patch_doc", { p_token: token, p_coll: coll, p_id: id, p_patch: patch });
        if (error) { await loadAll().catch(() => {}); fail(error); }
      },
      // The database only accepts merges through patch_doc (no direct writes, no deletes),
      // so set() merges too: callers always pass the same keys, which makes it a replace in practice.
      async set(data) {
        cache.set(key(coll, id), merge(cache.get(key(coll, id)) || {}, data)); emit(coll);
        const { error } = await sb.rpc("patch_doc", { p_token: token, p_coll: coll, p_id: id, p_patch: data });
        if (error) { await loadAll().catch(() => {}); fail(error); }
      },
      onSnapshot(cb) {
        const fn = () => { const d = cache.get(key(coll, id)); cb({ exists: d !== undefined, data: () => d }); };
        listeners.set(fn, coll); fn();
        return () => listeners.delete(fn);
      },
    });

    return {
      // Server-side function (e.g. deathroll_roll). If it returns a doc's new data, show it right away.
      async call(fn, args, coll, id) {
        const { data, error } = await sb.rpc(fn, args);
        if (error) fail(error);
        if (coll && id && data && typeof data === "object") { cache.set(key(coll, id), data); emit(coll); }
        return data;
      },
      doc(path) { const [c, i] = path.split("/"); return ref(c, i); },
      async want(coll) {
        if (!skip(coll)) return;
        wanted.add(coll);
        const { data, error } = await sb.from("docs").select("coll,id,data").eq("coll", coll);
        if (error) { wanted.delete(coll); return; }
        for (const r of data) cache.set(key(r.coll, r.id), r.data || {});
        emit(coll);
      },
      collection(coll) {
        return {
          doc: id => ref(coll, id),
          async add(data) { const id = (coll === "players" ? "p_" : "") + rid().slice(0, 12); await ref(coll, id).set(data); return { id }; },
          onSnapshot(cb) {
            const fn = () => {
              const docs = [];
              for (const [k, d] of cache) if (k.startsWith(coll + "/")) docs.push({ id: k.slice(coll.length + 1), data: () => d });
              cb({ docs });
            };
            listeners.set(fn, coll); fn();
            return () => listeners.delete(fn);
          },
        };
      },
      // Who has the site open right now (Supabase Realtime presence, nothing stored). One entry per browser tab.
      presence(onChange) {
        let meta = { player: "" };
        const ch = sb.channel("online", { config: { presence: { key: browserId() + "-" + rid().slice(0, 6) } } });
        ch.on("presence", { event: "sync" }, () => onChange(Object.values(ch.presenceState()).flat()))
          .subscribe(st => { if (st === "SUBSCRIBED") ch.track(meta).catch(() => {}); });
        return { set(m) { meta = m; ch.track(meta).catch(() => {}); } };
      },
    };
  }

  window.WFStore = {
    db: () => createDb().catch(e => { console.error("Supabase:", e); return null; }),
    userId: browserId,
    setToken: t => { token = t || ""; },
  };
})();
