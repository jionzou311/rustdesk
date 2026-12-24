#!/usr/bin/env python3
# samp.py OUT [PATH...]: every 0.1 s append "t cpu_ticks rss_kb hwm_kb nproc size..." for all processes named rustdesk
import os, sys, time
out = open(sys.argv[1], 'a', buffering=1)
paths = sys.argv[2:]
def procs():
    cpu = rss = hwm = n = 0
    for p in os.listdir('/proc'):
        if not p.isdigit():
            continue
        try:
            s = open(f'/proc/{p}/stat').read()
            comm = s[s.index('(') + 1:s.rindex(')')]
            if comm != 'rustdesk':
                continue
            f = s[s.rindex(')') + 2:].split()
            cpu += int(f[11]) + int(f[12])
            for l in open(f'/proc/{p}/status'):
                if l.startswith('VmRSS:'):
                    rss += int(l.split()[1])
                elif l.startswith('VmHWM:'):
                    hwm = max(hwm, int(l.split()[1]))
            n += 1
        except (OSError, ValueError):
            pass
    return cpu, rss, hwm, n
while True:
    c, r, h, n = procs()
    sz = []
    for p in paths:
        try:
            sz.append(os.path.getsize(p))
        except OSError:
            sz.append(-1)
    out.write('%.3f %d %d %d %d %s\n' % (time.time(), c, r, h, n, ' '.join(map(str, sz))))
    time.sleep(0.1)
