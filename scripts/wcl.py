"""Warcraft Logs reports for the «Raids» tab (personal logs until the guild has its own WCL page).

    py scripts/wcl.py --env ..\\wow-guild-backend\\.env JtmKz4H38xqfGcWZ      # add / refresh one report
    py scripts/wcl.py                                                        # refresh every stored report
    py scripts/wcl.py --out x.json CODE                                      # only print, no Supabase write
    py scripts/wcl.py --watch                                                # streamers and friends: raid rankings per character
    py scripts/wcl.py --find                                                 # new raid reports of our level 60s (daily job)

A report is stored as docs wlogs/{code} through wcl_put (supabase.sql, guarded by AH_SECRET): fights, wipe percentages,
and per kill each player's DPS (HPS for healers) with the WCL parse. Raw events are never stored.
WoW Forever reports are read through www.warcraftlogs.com: forever.warcraftlogs.com's API refuses keys that are not
opted into its new rate limits, so --watch (character lookups, which only the Forever API has) uses WCLF; the key is opted in since 2026-12-16. Credentials: WCL_CLIENT_ID / WCL_CLIENT_SECRET (+ AH_SECRET) from the environment or --env.
"""
import argparse, base64, json, os, re, sys, time, urllib.error, urllib.request

sys.path.insert(0, os.path.dirname(__file__))
from ah import setting, rpc  # same .env reading and Supabase RPC as the auction job

WCL = 'https://www.warcraftlogs.com'
WCLF = 'https://forever.warcraftlogs.com'
CODE = re.compile(r'^[A-Za-z0-9]{8,32}$')
ROLES = ('tanks', 'healers', 'dps')


def token(cid, sec, host=WCL):
    auth = base64.b64encode(f'{cid}:{sec}'.encode()).decode()
    req = urllib.request.Request(host + '/oauth/token', data=b'grant_type=client_credentials', headers={'Authorization': 'Basic ' + auth})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.load(r)['access_token']


def gql(tok, query, host=WCL, **var):
    req = urllib.request.Request(host + '/api/v2/client', data=json.dumps({'query': query, 'variables': var}).encode(),
                                 headers={'Authorization': 'Bearer ' + tok, 'Content-Type': 'application/json'})
    with urllib.request.urlopen(req, timeout=60) as r:
        d = json.load(r)
    if d.get('errors'):
        sys.exit(f'WCL: {d["errors"]}')
    return d['data']


Q = '''query($c: String!) { reportData { report(code: $c) {
  title startTime endTime owner { name } zone { id name encounters { id name } }
  fights(killType: Encounters) { id name encounterID kill startTime endTime size fightPercentage friendlyPlayers }
  masterData { actors(type: "Player") { id name subType } }
  dps: rankings(playerMetric: dps) hps: rankings(playerMetric: hps) } } }'''


# Per pull: deaths, damage, healing, casts (interrupt attempts, potions). Per player, over all pulls: buffs (consumables).
QF = '''query($c: String!, $f: [Int]!) { reportData { report(code: $c) {
  d: table(fightIDs: $f, dataType: Deaths) dm: table(fightIDs: $f, dataType: DamageDone)
  h: table(fightIDs: $f, dataType: Healing) c: table(fightIDs: $f, dataType: Casts) } } }'''
QB = '''query($c: String!, $f: [Int]!, $t: Int!) { reportData { report(code: $c) {
  b: table(fightIDs: $f, dataType: Buffs, targetID: $t) } } }'''

# Consumables by buff name (WCL doesn't tag them). shortcut: classic-era names only, extend when Forever adds its own.
CONS = {
    'flask': ['Flask of the Titans', 'Distilled Wisdom', 'Supreme Power', 'Chromatic Resistance', 'Flask of Petrification'],
    'elixir': ['Elixir of the Mongoose', 'Elixir of the Giants', 'Elixir of Giants', 'Elixir of Brute Force', 'Greater Arcane Elixir',
               'Arcane Elixir', 'Elixir of Shadow Power', 'Shadow Power', 'Greater Firepower', 'Fire Power', 'Frost Power',
               'Elixir of Fortitude', 'Health II', 'Greater Armor', 'Elixir of Superior Defense', 'Elixir of Greater Defense',
               'Greater Agility', 'Elixir of Agility', 'Elixir of the Sages', 'Greater Intellect', 'Mana Regeneration',
               'Regeneration', 'Gift of Arthas', 'Elixir of Demonslaying', 'Elixir of Poison Resistance'],
    'food': ['Well Fed', 'Increased Stamina', 'Increased Agility', 'Increased Intellect', 'Increased Spirit', 'Mana Regeneration (food)',
             'Rumsey Rum Black Label', 'Gordok Green Grog', 'Nightfin Soup', 'Runn Tum Tuber Surprise', 'Dragonbreath Chili'],
    'other': ['Winterfall Firewater', 'Spirit of Zanza', 'Swiftness of Zanza', 'Sheen of Zanza', 'Juju Power', 'Juju Might',
              'Juju Flurry', 'Juju Guile', 'Juju Ember', 'Juju Chill', 'Juju Escape', 'Strike of the Scorpok', 'Rage of Ages',
              'Spirit of the Boar', 'Infallible Mind', 'Spiritual Domination', 'Greater Stoneshield', 'Stoneshield', 'Fire Protection', 'Frost Protection',
              'Nature Protection', 'Arcane Protection', 'Holy Protection', 'Free Action', 'Invulnerability', 'Fury of the Bogling'],
}
CONS_OF = {n: k for k, ns in CONS.items() for n in ns}
POTION = re.compile(r'Potion|Healthstone|Restore Mana|Mighty Rage|Demonic Rune|Dark Rune')  # used potions show up as casts
# Interrupt spells by cast name: attempts, not confirmed interrupts (Earth Shock left out: shamans also cast it for damage).
KICKS = {'Kick', 'Pummel', 'Shield Bash', 'Counterspell', 'Silence', 'Feral Charge', 'Feral Charge - Bear', 'Wind Shear',
         'Rebuke', 'Skull Bash', 'Spell Lock', 'Mind Freeze'}


def details(tok, code, r):
    """The extra WCL tables for every boss pull and every player in them."""
    ids = [f['id'] for f in r['fights']]
    per = {i: gql(tok, QF, c=code, f=[i])['reportData']['report'] for i in ids}
    who = {p for f in r['fights'] for p in f.get('friendlyPlayers') or []}
    buffs = {t: gql(tok, QB, c=code, f=ids, t=t)['reportData']['report']['b'] for t in sorted(who)} if ids else {}
    return per, buffs


def add_details(s, r, per, buffs):
    """Adds to each pull: dead [[name, ms into the pull, killing ability]], dps / hps {name: per second},
    int {name: interrupt casts}, c {name: [consumables]}; and to the report il {name: item level}, cls {name: class}."""
    names = {a['id']: a['name'] for a in (r.get('masterData') or {}).get('actors') or []}
    cls = {a['name']: a['subType'] for a in (r.get('masterData') or {}).get('actors') or []}
    win = {f['id']: (f['startTime'], f['endTime']) for f in r['fights']}
    il, seen = {}, set()
    for f in s['fights']:
        t = per.get(f['id']) or {}
        sec = max(f['d'], 1) / 1000
        inn = {names.get(i) for i in next((x.get('friendlyPlayers') or [] for x in r['fights'] if x['id'] == f['id']), [])} - {None}
        seen |= inn
        tab = lambda k: ((t.get(k) or {}).get('data') or {}).get('entries') or []
        f['dead'] = [[e['name'], e['timestamp'] - win[f['id']][0], (e.get('killingBlow') or {}).get('name') or ''] for e in tab('d') if e.get('name') in inn]
        f['dps'] = {e['name']: round(e['total'] / sec, 1) for e in tab('dm') if e.get('name') in inn and e.get('total')}
        f['hps'] = {e['name']: round(e['total'] / sec, 1) for e in tab('h') if e.get('name') in inn and e.get('total')}
        f['int'], f['c'] = {}, {}
        for e in tab('c'):
            if e.get('name') not in inn:
                continue
            k = sum(a['total'] for a in e.get('abilities') or [] if a['name'] in KICKS)
            if k:
                f['int'][e['name']] = k
            pots = sorted({a['name'] for a in e.get('abilities') or [] if POTION.search(a['name'])})
            if pots:
                f['c'][e['name']] = pots
            if e.get('itemLevel'):
                il[e['name']] = max(il.get(e['name'], 0), e['itemLevel'])
    for tid, b in buffs.items():
        n = names.get(tid)
        for a in ((b or {}).get('data') or {}).get('auras') or []:
            if a['name'] not in CONS_OF:
                continue
            for f in s['fights']:
                lo, hi = win[f['id']]
                if n and any(x['startTime'] < hi and x['endTime'] > lo for x in a.get('bands') or []):
                    lst = f['c'].setdefault(n, [])
                    if a['name'] not in lst:
                        lst.append(a['name'])
    s['il'] = il
    s['cls'] = {n: cls[n] for n in sorted(seen) if n in cls}
    s['cons'] = {n: k for n, k in CONS_OF.items() if any(n in v for f in s['fights'] for v in f['c'].values())}
    return s


def shape(code, r):
    """WCL report -> the stored summary. Kill rows: [name, class, spec, role, amount per second, parse %]."""
    ranks = {}
    for metric in ('dps', 'hps'):
        for f in (r.get(metric) or {}).get('data') or []:
            for role in ROLES:
                if (role == 'healers') != (metric == 'hps'):  # healers by HPS, tanks and dps by DPS, as WCL parses them
                    continue
                for c in f['roles'].get(role, {}).get('characters', []):
                    ranks.setdefault(f['fightID'], []).append(
                        [c['name'], c['class'], c['spec'], role, round(c['amount'], 1), c.get('rankPercent')])
    z = r.get('zone') or {}
    return {
        'code': code, 'at': int(time.time() * 1000), 'title': r['title'], 'start': r['startTime'], 'end': r['endTime'],
        'owner': (r.get('owner') or {}).get('name', ''), 'zone': z.get('name', ''),
        'bosses': [[e['id'], e['name']] for e in z.get('encounters') or []],
        'fights': [{'id': f['id'], 'enc': f['encounterID'], 'name': f['name'], 'kill': bool(f['kill']), 's': f['startTime'],
                    'd': f['endTime'] - f['startTime'], 'pct': f['fightPercentage'], 'size': f['size'],
                    'p': sorted(ranks.get(f['id'], []), key=lambda x: (ROLES.index(x[3]), -x[4]))} for f in r['fights']],
    }


def ours(s, members):
    """Keeps only the pulls with at least one guild member (a PUG night logged by strangers: the pulls before we joined
    are not ours) and narrows the night to them. None when no pull has a guild member."""
    slug = lambda n: str(n).lower().replace(' ', '-')
    who = lambda f: set(f.get('dps') or {}) | set(f.get('hps') or {}) | {x[0] for x in f.get('p') or []}
    keep = [f for f in s['fights'] if any(slug(n) in members for n in who(f))]
    if not keep:
        return None
    if len(keep) < len(s['fights']):
        s0 = keep[0]['s']
        for f in keep:
            f['s'] -= s0
        s['start'] += s0
        s['end'] = s['start'] + max(f['s'] + f['d'] for f in keep)
        s['fights'] = keep
        here = set().union(*map(who, keep))
        s['il'] = {n: v for n, v in s['il'].items() if n in here}
        s['cls'] = {n: v for n, v in s['cls'].items() if n in here}
    return s


def selftest():
    r = {'title': 'T', 'startTime': 1, 'endTime': 9, 'owner': None, 'zone': {'name': 'Z', 'encounters': [{'id': 5, 'name': 'B'}]},
         'fights': [{'id': 2, 'name': 'B', 'encounterID': 5, 'kill': True, 'startTime': 10, 'endTime': 40, 'size': 10, 'fightPercentage': 0}],
         'dps': {'data': [{'fightID': 2, 'roles': {'dps': {'characters': [{'name': 'A', 'class': 'Mage', 'spec': 'Fire', 'amount': 10.04, 'rankPercent': 50}]},
                                                  'healers': {'characters': [{'name': 'H', 'class': 'Priest', 'spec': 'Holy', 'amount': 1, 'rankPercent': 1}]}}}]},
         'hps': {'data': [{'fightID': 2, 'roles': {'healers': {'characters': [{'name': 'H', 'class': 'Priest', 'spec': 'Holy', 'amount': 300, 'rankPercent': 90}]}}}]}}
    s = shape('abcdefgh', r)
    assert s['fights'][0]['d'] == 30 and s['bosses'] == [[5, 'B']]
    r['masterData'] = {'actors': [{'id': 1, 'name': 'A', 'subType': 'Mage'}, {'id': 2, 'name': 'H', 'subType': 'Priest'}]}
    r['fights'][0]['friendlyPlayers'] = [1, 2]
    per = {2: {'d': {'data': {'entries': [{'name': 'H', 'timestamp': 25, 'killingBlow': {'name': 'Cleave'}}, {'name': 'X', 'timestamp': 1}]}},
               'dm': {'data': {'entries': [{'name': 'A', 'total': 300}]}}, 'h': {'data': {'entries': [{'name': 'H', 'total': 60}]}},
               'c': {'data': {'entries': [{'name': 'A', 'itemLevel': 61, 'abilities': [{'name': 'Counterspell', 'total': 2},
                                                                                         {'name': 'Major Mana Potion', 'total': 1}]}]}}}}
    buffs = {1: {'data': {'auras': [{'name': 'Well Fed', 'bands': [{'startTime': 0, 'endTime': 15}]},
                                    {'name': 'Arcane Intellect', 'bands': [{'startTime': 0, 'endTime': 99}]}]}},
             2: {'data': {'auras': [{'name': 'Flask of the Titans', 'bands': [{'startTime': 41, 'endTime': 99}]}]}}}  # after the pull
    f = add_details(s, r, per, buffs)['fights'][0]
    assert f['dead'] == [['H', 15, 'Cleave']] and f['dps'] == {'A': 10000.0} and f['hps'] == {'H': 2000.0}, f  # 30 ms pull
    assert f['int'] == {'A': 2} and f['c'] == {'A': ['Major Mana Potion', 'Well Fed']}, f
    assert s['il'] == {'A': 61} and s['cls'] == {'A': 'Mage', 'H': 'Priest'} and s['cons'] == {'Well Fed': 'food'}, s
    assert s['fights'][0]['p'] == [['H', 'Priest', 'Holy', 'healers', 300, 90], ['A', 'Mage', 'Fire', 'dps', 10.0, 50]], s['fights'][0]['p']
    k = lambda n, p: {'encounter': {'name': n}, 'totalKills': 1 if p else 0, 'rankPercent': p, 'fastestKill': 1000, 'bestAmount': 5}
    w = wshape({'id': 7, 'classID': 5, 'z3003dps': {'bestPerformanceAverage': 20, 'rankings': [k('A', 20), k('B', None)]},
                'z3003hps': {'bestPerformanceAverage': 80, 'medianPerformanceAverage': 70, 'rankings': [k('A', 80), k('B', None)]},
                'z3001dps': {'rankings': [k('O', None)]}, 'recentReports': {'data': [{'code': 'x', 'title': 'T', 'startTime': 3, 'zone': {'id': 3003}}]}})
    assert w['z'] == {'Barrow Deeps': {'m': 'hps', 'best': 80, 'med': 70, 'b': [['A', 1, 80, 1000, 5], ['B', 0, None, 1000, 5]]}}, w['z']  # healer: HPS wins, Onyxia: no kill
    assert w['rep'] == [['x', 'T', 'Barrow Deeps', 3]], w['rep']
    logs = [{'id': 'a', 'zone': 'Z', 'start': 100, 'end': 200}, {'id': 'b', 'zone': 'Y', 'start': 100, 'end': 200}]
    assert dup_of({'zone': {'name': 'Z'}, 'startTime': 150, 'endTime': 300}, logs) == 'a'
    assert dup_of({'zone': {'name': 'Z'}, 'startTime': 200, 'endTime': 300}, logs) is None  # the next night
    logs[1]['bosses'] = [[7, 'B']]
    assert dup_of({'zone': {'name': 'X'}, 'startTime': 150, 'endTime': 300, 'fights': [{'encounterID': 7}]}, logs) == 'b'  # filed under the wrong zone
    assert dup_of({'zone': {'name': 'X'}, 'startTime': 150, 'endTime': 300, 'fights': [{'encounterID': 8}]}, logs) is None  # another raid at the same time
    n = {'start': 1000, 'end': 9000, 'il': {'Us X': 60, 'Pug': 58}, 'cls': {'Us X': 'Mage', 'Pug': 'Rogue'},
         'fights': [{'s': 100, 'd': 50, 'dps': {'Pug': 1}, 'p': []}, {'s': 500, 'd': 200, 'dps': {'Us X': 2, 'Pug': 1}, 'p': []}]}
    n = ours(n, {'us-x': {}})
    assert (n['start'], n['end'], [f['s'] for f in n['fights']], n['il']) == (1500, 1700, [0], {'Us X': 60, 'Pug': 58}), n  # we joined at the 2nd pull
    assert ours({'fights': [{'s': 0, 'd': 1, 'dps': {'Pug': 1}}]}, {'us-x': {}}) is None
    rb = {'masterData': {'actors': [{'id': 1, 'name': 'Us X'}, {'id': 2, 'name': 'Pug'}]}, 'fights': [{'friendlyPlayers': [2]}]}
    assert not boss_pull_ours(rb, {'us-x': {}})
    rb['fights'].append({'friendlyPlayers': [2, 1]})
    assert boss_pull_ours(rb, {'us-x': {}})
    assert 'c1: character(name: "Us X"' in QR(['Pug', 'Us X'])
    print('selftest ok')


def docs(coll, select='id'):
    """Rows of one collection on the site (anon can read docs)."""
    cfg = open(os.path.join(os.path.dirname(__file__), '..', 'config.js'), encoding='utf-8').read()
    url = re.search(r'supabaseUrl:\s*"([^"]+)"', cfg).group(1)
    key = re.search(r'supabaseAnonKey:\s*"([^"]+)"', cfg).group(1)
    req = urllib.request.Request(f'{url}/rest/v1/docs?coll=eq.{coll}&select={select}', headers={'apikey': key, 'Authorization': 'Bearer ' + key})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.load(r)


def boss_pull_ours(r, members):
    """True when a guild member is among the players of at least one boss pull (from the report's own actor list)."""
    slug = lambda n: str(n).lower().replace(' ', '-')
    names = {a['id']: a['name'] for a in (r.get('masterData') or {}).get('actors') or []}
    return any(slug(names.get(i, '')) in members for f in r.get('fights') or [] for i in f.get('friendlyPlayers') or [])


def dup_of(r, logs):
    """The stored report of the same raid night (overlapping times, and the same zone or one of its bosses pulled), if any:
    two members logging one raid. The boss check catches a recording that WCL filed under the wrong zone."""
    z = (r.get('zone') or {}).get('name', '')
    enc = {f.get('encounterID') for f in r.get('fights') or []}
    same = lambda d: d.get('zone') == z or bool(enc & {b[0] for b in d.get('bosses') or []})
    return next((d['id'] for d in logs if same(d) and (d.get('start') or 0) < r['endTime'] and r['startTime'] < (d.get('end') or 0)), None)


# Streamers and friends (wchars): what WCL knows about each one. Per raid zone, by DPS and by HPS (the page shows the
# metric with the better average, so healers read right): per boss kills, best parse, fastest kill; and the latest reports.
ZONES = {3001: "Onyxia's Lair", 3002: 'Hyjal Summit', 3003: 'Barrow Deeps'}  # WCL Forever zone ids (worldData.zones)
HEAL = {2, 5, 7, 11}  # Blizzard class ids that can heal (paladin, priest, shaman, druid): only they are also asked by HPS
# Every zoneRankings costs ~4 of WCL's 250 "database" points an hour, so a run may stop early; the next one starts with the oldest.
QW = lambda heal: ('query($n: String!, $r: String!) { characterData { character(name: $n, serverSlug: "pvp", serverRegion: $r) { id classID ' + ' '.join(
    f'z{z}{m}: zoneRankings(zoneID: {z}, metric: {m})' for z in ZONES for m in (('dps', 'hps') if heal else ('dps',))) +
    ' recentReports(limit: 10) { data { code title startTime zone { id } } } } } }')


def wshape(c):
    """WCL character -> wranks/{id}: {at, wid, cls, z: {zone: {m, best, med, b: [[boss, kills, best %, fastest ms, best per second]]}},
    rep: [[code, title, zone, start]]}. Zones with no kill are left out."""
    z = {}
    for zid, zn in ZONES.items():
        best = None
        for m in ('dps', 'hps'):
            r = c.get(f'z{zid}{m}') or {}
            b = [[x['encounter']['name'], x.get('totalKills') or 0, None if x.get('rankPercent') is None else round(x['rankPercent'], 1),
                  x.get('fastestKill') or 0, round(x.get('bestAmount') or 0, 1)] for x in r.get('rankings') or []]
            if not any(x[1] for x in b):
                continue
            row = {'m': m, 'best': round(r['bestPerformanceAverage'], 1) if r.get('bestPerformanceAverage') is not None else None,
                   'med': round(r['medianPerformanceAverage'], 1) if r.get('medianPerformanceAverage') is not None else None, 'b': b}
            if best is None or (row['best'] or 0) > (best['best'] or 0):
                best = row
        if best:
            z[zn] = best
    rep = [[x['code'], x['title'], ZONES.get((x.get('zone') or {}).get('id'), ''), x['startTime']] for x in (c.get('recentReports') or {}).get('data') or []]
    return {'at': int(time.time() * 1000), 'wid': c['id'], 'cls': c.get('classID'), 'z': z, 'rep': rep}


# --find: the latest reports of every guild member at level 60 (Forever API, one request for all of them). New raid
# reports from the last FIND_DAYS days are loaded by the normal rules: a second recording of a stored night, a report that
# WCL can't read, and a night with no guild member in any boss pull are skipped. Stored reports are not refreshed.
FIND_DAYS = 7
QR = lambda names: '{ characterData { ' + ' '.join(
    f'c{i}: character(name: {json.dumps(n)}, serverSlug: "pvp", serverRegion: "eu") {{ recentReports(limit: 10) {{ data {{ code startTime zone {{ id }} }} }} }}'
    for i, n in enumerate(names)) + ' } }'


def find(tok, members, have, now_ms):
    """Codes of raid reports (ZONES) by our 60s from the last FIND_DAYS days that are not stored yet, oldest first."""
    names = sorted(f"{m['name']} {m['surname']}".strip() if m.get('surname') else m['name']
                   for m in members.values() if (m.get('level') or 0) >= 60 and m.get('name'))
    if not names:
        return []
    d = gql(tok, QR(names), host=WCLF)['characterData']
    seen = {}
    for c in d.values():
        for x in ((c or {}).get('recentReports') or {}).get('data') or []:
            if (x.get('zone') or {}).get('id') in ZONES and x['startTime'] >= now_ms - FIND_DAYS * 86400000 and x['code'] not in have:
                seen[x['code']] = x['startTime']
    print('find:', len(names), 'characters at 60,', len(seen), 'new raid reports')
    return sorted(seen, key=seen.get)


def watch(tok, secret, out):
    done = {d['id']: d.get('at') or 0 for d in docs('wranks', 'id,at:data->at')}
    for d in sorted(docs('wchars', 'id,name:data->name,surname:data->surname,region:data->region,deleted:data->deleted,cls:data->cls'),
                    key=lambda d: done.get(d['id'], 0)):
        if d.get('deleted') or not d.get('name'):
            continue
        name = f"{d['name']} {d['surname']}".strip() if d.get('surname') else d['name']
        try:
            c = gql(tok, QW(int(d.get('cls') or 0) in HEAL), host=WCLF, n=name, r=d.get('region') or d['id'].split('.')[0])['characterData']['character']
        except SystemExit as e:
            if 'points' not in str(e):
                raise
            print('WCL hourly limit reached; the rest next run'); break
        except urllib.error.HTTPError as e:
            if e.code != 429:
                raise
            print('WCL hourly limit reached (HTTP 429); the rest next run'); break
        if not c:
            print(d['id'], 'not on Warcraft Logs'); continue
        s = wshape(c)
        print(d['id'], ', '.join(f"{k} {sum(1 for b in v['b'] if b[1])}/{len(v['b'])}" for k, v in s['z'].items()) or 'no kills', '·', len(s['rep']), 'reports')
        if out is not None:
            out[d['id']] = s
        else:
            rpc('wcl_char_put', {'p_secret': secret, 'p_id': d['id'], 'p_data': s})


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('codes', nargs='*', help='report codes or links; none = refresh every stored report')
    ap.add_argument('--env', help='.env file with the credentials (local runs)')
    ap.add_argument('--out', help='write the summaries to this JSON file instead of Supabase')
    ap.add_argument('--watch', action='store_true', help='streamers and friends: raid rankings per character (Forever API)')
    ap.add_argument('--find', action='store_true', help='also look for new raid reports of our 60s; stored reports are not refreshed')
    ap.add_argument('--selftest', action='store_true')
    a = ap.parse_args()
    if a.selftest:
        return selftest()
    if a.watch:
        secret = None if a.out else setting('AH_SECRET', a.env)
        if not a.out and not secret:
            sys.exit('AH_SECRET is not set')
        out = {} if a.out else None
        watch(token(setting('WCL_CLIENT_ID', a.env), setting('WCL_CLIENT_SECRET', a.env), WCLF), secret, out)
        if a.out:
            json.dump(out, open(a.out, 'w', encoding='utf-8'), ensure_ascii=False)
        return
    codes = [re.sub(r'.*/reports/', '', c).split('#')[0].split('?')[0].strip('/') for c in ' '.join(a.codes).replace(',', ' ').split()]
    bad = [c for c in codes if not CODE.match(c)]
    if bad:
        sys.exit(f'not a report code: {bad}')
    secret = None if a.out else setting('AH_SECRET', a.env)
    if not a.out and not secret:
        sys.exit('AH_SECRET is not set')
    have = {d['id']: d for d in docs('wlogs', 'id,zone:data->zone,start:data->start,end:data->end,bosses:data->bosses')}
    cid, sec = setting('WCL_CLIENT_ID', a.env), setting('WCL_CLIENT_SECRET', a.env)
    if not cid or not sec:
        sys.exit('WCL_CLIENT_ID / WCL_CLIENT_SECRET are not set')
    roster = next((d['m'] for d in docs('guild', 'id,m:data->members') if d['id'] == 'roster'), None) or {}
    if not roster:
        sys.exit('guild roster not found')
    tok, out = token(cid, sec), {}
    if a.find:
        codes = list(dict.fromkeys(codes + find(token(cid, sec, WCLF), roster, have, int(time.time() * 1000))))
    elif not a.out:
        codes = list(dict.fromkeys(codes + list(have)))
    for c in codes:
        try:
            r = gql(tok, Q, c=c)['reportData']['report']
        except SystemExit as e:  # a report WCL can't read stops only itself in a --find run
            if not a.find:
                raise
            print(c, 'WCL error, skipped:', str(e)[:200]); continue
        if not r:
            print(c, 'not found (private or deleted)'); continue
        dup = None if c in have else dup_of(r, have.values())
        if dup:
            print(c, f'same raid as {dup} (another member logged it): skipped'); continue
        if c not in have and not boss_pull_ours(r, roster):  # cheap check before the detail requests
            print(c, 'no guild member in any boss pull: skipped'); continue
        try:
            s = ours(add_details(shape(c, r), r, *details(tok, c, r)), roster)
        except SystemExit as e:
            if not a.find:
                raise
            print(c, 'WCL error, skipped:', str(e)[:200]); continue
        if not s:
            print(c, 'no guild member in any pull: skipped'); continue
        out[c] = s
        have[c] = {'id': c, 'zone': s['zone'], 'start': s['start'], 'end': s['end'], 'bosses': s['bosses']}  # a second recording later in this run is a duplicate
        print(c, s['zone'], len(s['fights']), 'pulls,', sum(f['kill'] for f in s['fights']), 'kills,', len(json.dumps(s)) // 1024, 'KB')
        if not a.out:
            rpc('wcl_put', {'p_secret': secret, 'p_code': c, 'p_data': s})
    if a.out:
        json.dump(out, open(a.out, 'w', encoding='utf-8'), ensure_ascii=False)


if __name__ == '__main__':
    main()
