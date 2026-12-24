#!/bin/bash
# rw.sh RESULTS "PROFILES(;-separated label=spec)" "VARIANTS (space separated ctlbuild:ctlwin:host)" "DIRS" REPS MB [sess SECS]
#   REP0 offsets the round numbers of a later call. Interleaved rounds: for each rep, each profile, each variant, each direction: one transfer (or one session with `sess`).
. $(dirname $0)/env.sh
RES=$1; PROFILES=$2; VARIANTS=$3; DIRS=$4; REPS=$5; MB=$6; MODE=${7:-xfer}; SECS=${8:-25}
HOSTS=$(for v in $VARIANTS; do echo ${v##*:}; done | sort -u | tr '\n' ' ')
cd $D
IFS=';' read -ra PL <<< "$PROFILES"
for rep in $(seq $((1 + ${REP0:-0})) $((REPS + ${REP0:-0}))); do
  for p in "${PL[@]}"; do
    label=${p%%=*}; spec=${p#*=}
    e2e/netem.sh "$spec" ctl $HOSTS > /dev/null 2>&1
    for v in $VARIANTS; do
      IFS=: read cb cw host <<< "$v"
      if [ "$cw" = - ]; then : > e2e/env-ctl; else echo "RD_REPLAY_WINDOW=$cw" > e2e/env-ctl; fi
      [ -n "$CTL_LOG" ] && echo "$(cat e2e/env-ctl) RUST_LOG=$CTL_LOG" > e2e/env-ctl
      if [ $MODE = sess ]; then
        NETEM_LABEL=$label RESULTS=$RES e2e/sess.sh s-$label-$cb$cw-$host-$rep $cb $host $SECS 2>&1 | tail -1 | cut -c1-400
      else
        for dir in $DIRS; do
          NETEM_LABEL=$label RESULTS=$RES MAXWAIT=${MAXWAIT:-240} e2e/xfer.sh x-$label-$cb$cw-$host-$dir-$rep ctl $host $cb $dir $MB 2>&1 | tail -1 | python3 -c "
import json,sys
l=sys.stdin.read().strip()
try:
    r=json.loads(l); print('$label', '$cb$cw', '$host', r['dir'], 'secs', r.get('secs'), 'mbps', r.get('mbps'), 'done', r['done'], 'sha', r['sha_ok'], r['transport'], 'load', r.get('load'))
except Exception as e: print('PARSE', l[:200])"
        done
      fi
    done
  done
done
e2e/netem.sh off ctl $HOSTS > /dev/null 2>&1
echo "rw done $(date -u +%T)"
