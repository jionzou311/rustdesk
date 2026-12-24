#!/usr/bin/env python3
# inter-analyze.py ANIM.log PROBE.log [T0 T1 LABEL]...: video latency / frame rate and key / click latency per time window
import bisect, json, statistics as st, sys
anim, probe = sys.argv[1], sys.argv[2]
F = {}; K = []; B = []
for l in open(anim):
    f = l.split()
    if len(f) < 3: continue
    if f[0] == 'F': F.setdefault(int(f[2]), []).append(float(f[1]))
    elif f[0] == 'K': K.append((float(f[1]), int(f[2])))
    elif f[0] == 'B': B.append((float(f[1]), int(f[2])))
KEYCODE = dict(zip('asdfghjkl', range(38, 47)))  # X keycodes of the home row
S = []; k = []; b = []; start = end = None
for l in open(probe):
    f = l.split()
    if len(f) < 2: continue
    if f[0] == 'S' and len(f) >= 3: S.append((float(f[1]), int(f[2])))
    elif f[0] == 'k': k.append((float(f[1]), KEYCODE[f[2]]))
    elif f[0] == 'b': b.append((float(f[1]), int(f[2])))
    elif f[0] == 'M' and f[2] == 'start': start = float(f[1])
    elif f[0] == 'M' and f[2] == 'end': end = float(f[1])
if start is None:
    print(json.dumps(dict(error='probe did not start'))); sys.exit(0)
end = end or (S[-1][0] if S else start)
K = [e for e in K if e[0] >= start]; B = [e for e in B if e[0] >= start]
def pct(v, p):
    v = sorted(v); return v[min(len(v) - 1, int(len(v) * p))] if v else None
def summ(v):
    return dict(n=len(v), med=round(st.median(v) * 1000, 1), p90=round(pct(v, .9) * 1000, 1), max=round(max(v) * 1000, 1)) if v else dict(n=0)
# video: counter n seen at t; drawn at the latest F time <= t
vid = []; bad = 0
for t, n in S:
    ts = F.get(n)
    if not ts: bad += 1; continue
    i = bisect.bisect_right(ts, t) - 1
    if i < 0 or t - ts[i] > 20: bad += 1; continue
    vid.append((t, t - ts[i]))
# an event at the sink belongs to the latest unmatched event of the same key / button sent before it; one sent while
# another window had the focus never arrives and stays unmatched
def pair(sent, seen):
    out = []; used = set()
    for T, c in seen:
        j = None
        for i in range(len(sent) - 1, -1, -1):
            if sent[i][0] <= T + 0.005 and sent[i][1] == c:
                if i not in used: j = i
                break
        if j is not None:
            used.add(j); out.append((sent[j][0], T - sent[j][0]))
    return out
key = pair(k, K); clk = pair(b, B)
wins = [(start, end, 'all')]
a = sys.argv[3:]
for i in range(0, len(a) - 2, 3):
    wins.append((float(a[i]), float(a[i + 1]), a[i + 2]))
out = dict(keys_sent=len(k), keys_seen=len(key), clicks_sent=len(b), clicks_seen=len(clk), bad_decodes=bad)
for t0, t1, name in wins:
    v = [x for t, x in vid if t0 <= t <= t1]
    out[name] = dict(secs=round(t1 - t0, 1), fps=round(len(v) / (t1 - t0), 1) if t1 > t0 else None,
                     video_ms=summ(v), key_ms=summ([x for t, x in key if t0 <= t <= t1]),
                     click_ms=summ([x for t, x in clk if t0 <= t <= t1]))
print(json.dumps(out))
