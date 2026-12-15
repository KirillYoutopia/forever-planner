"""Warcraft Logs reports for the «Raids» tab (personal logs until the guild has its own WCL page).

    py scripts/wcl.py --env ..\\wow-guild-backend\\.env JtmKz4H38xqfGcWZ      # add / refresh one report
    py scripts/wcl.py                                                        # refresh every stored report
    py scripts/wcl.py --out x.json CODE                                      # only print, no Supabase write

A report is stored as docs wlogs/{code} through wcl_put (supabase.sql, guarded by AH_SECRET): fights, wipe percentages,
and per kill each player's DPS (HPS for healers) with the WCL parse. Raw events are never stored.
WoW Forever reports are read through www.warcraftlogs.com: forever.warcraftlogs.com's API refuses keys that are not
opted into its new rate limits. Credentials: WCL_CLIENT_ID / WCL_CLIENT_SECRET (+ AH_SECRET) from the environment or --env.
"""
import argparse, base64, json, os, re, sys, time, urllib.request

sys.path.insert(0, os.path.dirname(__file__))
from ah import setting, rpc  # same .env reading and Supabase RPC as the auction job

WCL = 'https://www.warcraftlogs.com'
CODE = re.compile(r'^[A-Za-z0-9]{8,32}$')
ROLES = ('tanks', 'healers', 'dps')


def token(cid, sec):
    auth = base64.b64encode(f'{cid}:{sec}'.encode()).decode()
    req = urllib.request.Request(WCL + '/oauth/token', data=b'grant_type=client_credentials', headers={'Authorization': 'Basic ' + auth})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.load(r)['access_token']


def gql(tok, query, **var):
    req = urllib.request.Request(WCL + '/api/v2/client', data=json.dumps({'query': query, 'variables': var}).encode(),
                                 headers={'Authorization': 'Bearer ' + tok, 'Content-Type': 'application/json'})
    with urllib.request.urlopen(req, timeout=60) as r:
        d = json.load(r)
    if d.get('errors'):
        sys.exit(f'WCL: {d["errors"]}')
    return d['data']


Q = '''query($c: String!) { reportData { report(code: $c) {
  title startTime endTime owner { name } zone { id name encounters { id name } }
  fights(killType: Encounters) { id name encounterID kill startTime endTime size fightPercentage }
  dps: rankings(playerMetric: dps) hps: rankings(playerMetric: hps) } } }'''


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


def selftest():
    r = {'title': 'T', 'startTime': 1, 'endTime': 9, 'owner': None, 'zone': {'name': 'Z', 'encounters': [{'id': 5, 'name': 'B'}]},
         'fights': [{'id': 2, 'name': 'B', 'encounterID': 5, 'kill': True, 'startTime': 10, 'endTime': 40, 'size': 10, 'fightPercentage': 0}],
         'dps': {'data': [{'fightID': 2, 'roles': {'dps': {'characters': [{'name': 'A', 'class': 'Mage', 'spec': 'Fire', 'amount': 10.04, 'rankPercent': 50}]},
                                                  'healers': {'characters': [{'name': 'H', 'class': 'Priest', 'spec': 'Holy', 'amount': 1, 'rankPercent': 1}]}}}]},
         'hps': {'data': [{'fightID': 2, 'roles': {'healers': {'characters': [{'name': 'H', 'class': 'Priest', 'spec': 'Holy', 'amount': 300, 'rankPercent': 90}]}}}]}}
    s = shape('abcdefgh', r)
    assert s['fights'][0]['d'] == 30 and s['bosses'] == [[5, 'B']]
    assert s['fights'][0]['p'] == [['H', 'Priest', 'Holy', 'healers', 300, 90], ['A', 'Mage', 'Fire', 'dps', 10.0, 50]], s['fights'][0]['p']
    print('selftest ok')


def stored():
    """Codes already on the site (anon can read docs)."""
    cfg = open(os.path.join(os.path.dirname(__file__), '..', 'config.js'), encoding='utf-8').read()
    url = re.search(r'supabaseUrl:\s*"([^"]+)"', cfg).group(1)
    key = re.search(r'supabaseAnonKey:\s*"([^"]+)"', cfg).group(1)
    req = urllib.request.Request(url + '/rest/v1/docs?coll=eq.wlogs&select=id', headers={'apikey': key, 'Authorization': 'Bearer ' + key})
    with urllib.request.urlopen(req, timeout=30) as r:
        return [d['id'] for d in json.load(r)]


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('codes', nargs='*', help='report codes or links; none = refresh every stored report')
    ap.add_argument('--env', help='.env file with the credentials (local runs)')
    ap.add_argument('--out', help='write the summaries to this JSON file instead of Supabase')
    ap.add_argument('--selftest', action='store_true')
    a = ap.parse_args()
    if a.selftest:
        return selftest()
    codes = [re.sub(r'.*/reports/', '', c).split('#')[0].split('?')[0].strip('/') for c in ' '.join(a.codes).replace(',', ' ').split()]
    bad = [c for c in codes if not CODE.match(c)]
    if bad:
        sys.exit(f'not a report code: {bad}')
    secret = None if a.out else setting('AH_SECRET', a.env)
    if not a.out and not secret:
        sys.exit('AH_SECRET is not set')
    codes = list(dict.fromkeys(codes + ([] if a.out else stored())))
    cid, sec = setting('WCL_CLIENT_ID', a.env), setting('WCL_CLIENT_SECRET', a.env)
    if not cid or not sec:
        sys.exit('WCL_CLIENT_ID / WCL_CLIENT_SECRET are not set')
    tok, out = token(cid, sec), {}
    for c in codes:
        r = gql(tok, Q, c=c)['reportData']['report']
        if not r:
            print(c, 'not found (private or deleted)'); continue
        out[c] = s = shape(c, r)
        print(c, s['zone'], len(s['fights']), 'pulls,', sum(f['kill'] for f in s['fights']), 'kills')
        if not a.out:
            rpc('wcl_put', {'p_secret': secret, 'p_code': c, 'p_data': s})
    if a.out:
        json.dump(out, open(a.out, 'w', encoding='utf-8'), ensure_ascii=False)


if __name__ == '__main__':
    main()
