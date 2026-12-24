#!/usr/bin/env python3
import json, os, sys
tag, ctl, host, dc, cv, d, mb, done, sha, want, tr, kill = sys.argv[1:13]
D = os.path.expanduser('~/rd-b2/run/' + tag)
def load(c):
    rows = []
    for l in open(f'{D}/{c}.samp'):
        f = l.split()
        if len(f) >= 7:
            rows.append((float(f[0]), int(f[1]), int(f[2]), int(f[3]), int(f[4]), int(f[5]), int(f[6])))
    return rows
r = {c: load(c) for c in (ctl, host)}
dst = r[dc]
t0 = next((x[0] for x in dst if x[5] >= 0 or x[6] >= 0), None)
t1 = next((x[0] for x in dst if x[6] >= 0), None)
res = dict(tag=tag, variant=cv, dir=d, mb=int(mb), done=done == '1', sha_ok=(sha == want), transport=tr, kill=kill)
if t0 is not None:
    te = t1 if t1 is not None else dst[-1][0]
    res['secs'] = round(te - t0, 2)
    res['t0'] = round(t0, 3); res['t1'] = round(te, 3)
    if t1 is not None and te > t0:
        res['mbps'] = round(int(mb) * 1.048576 / (te - t0), 2)
    for c, name in ((ctl, 'ctl'), (host, 'host')):
        rows = r[c]
        a = min(rows, key=lambda x: abs(x[0] - t0)); b = min(rows, key=lambda x: abs(x[0] - te))
        res[f'cpu_{name}'] = round((b[1] - a[1]) / 100.0, 2)
        seg = [x for x in rows if t0 <= x[0] <= te] or [b]
        res[f'rss_{name}_mb'] = round(max(x[2] for x in seg) / 1024.0, 1)
        res[f'rss_{name}_before_mb'] = round(a[2] / 1024.0, 1)
    if 'cpu_ctl' in res and 'cpu_host' in res and t1 is not None:
        res['cpu_ms_per_mb'] = round((res['cpu_ctl'] + res['cpu_host']) * 1000 / (int(mb) * 1.048576), 1)
for kv in sys.argv[13:]:
    k, _, v = kv.partition('=')
    try: res[k] = int(v)
    except ValueError:
        try: res[k] = float(v)
        except ValueError: res[k] = v
print(json.dumps(res))
