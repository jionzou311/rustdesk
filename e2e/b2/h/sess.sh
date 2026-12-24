#!/bin/bash
# sess.sh TAG CTLVARIANT HOST SECS [EV_HZ=4]: a remote-desktop session ctl -> HOST for SECS seconds with the frame
#   counter / key and click sink on the host and the probe on the controller. One JSON line to run/sess.jsonl.
. $(dirname $0)/env.sh
TAG=$1; V=$2; HOST=$3; SECS=$4; HZ=${5:-4}
CTL=ctl; ID=$(cat $D/e2e/id-$HOST)
RUN=$D/run/$TAG; rm -rf $RUN; mkdir -p $RUN; chmod 777 $RUN
lost() { since $1 'Reset by the peer|Peer stopped answering|peer connection state: (disconnected|failed)' "$S0" | wc -l; }
for c in $CTL $HOST; do R $c "pkill -f probe.p[y]; pkill -f anim.p[y]; true"; done
X $CTL "pkill -9 -x rustdesk; true"
X $CTL "rm -f \$HOME/.config/rustdesk/peers/$ID.toml"
XD $HOST "exec python3 /work/e2e/anim.py /work/run/$TAG/anim.log 50 1"
sleep 1
S0=$(now); L0=0; LH0=0
LOG=$($D/e2e/ctl.sh $CTL $V connect $ID)
video=0
for i in $(seq 60); do [ "$(since $CTL 'Received first video frame' "$S0" | wc -l)" -gt 0 ] && { video=1; break; }; sleep 0.5; done
sleep 2
XD $CTL "exec python3 /work/e2e/probe.py /work/run/$TAG/probe.log $SECS $HZ"
sleep $((SECS + 6))
alive=0; [ "$(live $CTL)" != 0 ] && alive=1
[ -n "$SHOT" ] && X $CTL "import -window root /work/run/$TAG/end.png"
TR=$(since $CTL 'used to establish [A-Za-z]* connection' "$S0" | tail -n 1 | grep -o 'establish [A-Za-z]*' | cut -d' ' -f2)
X $CTL "$CLOSEW"
gone=0; for i in $(seq 30); do [ "$(live $CTL)" = 0 ] && { gone=1; break; }; sleep 0.5; done
X $CTL "pkill -9 -x rustdesk; true"
for c in $CTL $HOST; do R $c "pkill -f probe.p[y]; pkill -f anim.p[y]; true"; done
PS=$(awk '/^M .* start/{print $2}' $RUN/probe.log 2>/dev/null); PS=${PS:-0}
W=; t=${PS%.*}; m=0
if [ $SECS -ge 120 ]; then while [ $((m * 60)) -lt $SECS ]; do W="$W $((t + m * 60)) $((t + m * 60 + 60)) min$m"; m=$((m + 1)); done; fi
python3 $D/e2e/inter-analyze.py $RUN/anim.log $RUN/probe.log $W > $RUN/sess.json
python3 - $RUN $TAG $V $HOST $SECS "$video" "${TR:-none}" $alive $gone $(( $(lost $CTL) - L0 )) $(( $(lost $HOST) - LH0 )) "${NETEM_LABEL:-clean}" $(cut -d' ' -f1 /proc/loadavg) <<'PY' | tee -a $D/run/${RESULTS:-sess.jsonl}
import json, sys
a = sys.argv
i = json.load(open(a[1] + '/sess.json'))
x = dict(tag=a[2], variant=a[3], host=a[4], secs=int(a[5]), first_video=a[6] == '1', transport=a[7], ctl_alive_at_end=a[8] == '1',
         ctl_exits_on_close=a[9] == '1', lost_lines_ctl=int(a[10]), lost_lines_host=int(a[11]), net=a[12], load=float(a[13]))
for k in ('keys_sent', 'keys_seen', 'clicks_sent', 'clicks_seen', 'bad_decodes', 'error'):
    if k in i: x[k] = i[k]
for name, w in i.items():
    if isinstance(w, dict):
        x[name] = dict(fps=w.get('fps'), video_ms=w['video_ms'].get('med'), video_p90=w['video_ms'].get('p90'), key_ms=w['key_ms'].get('med'), key_p90=w['key_ms'].get('p90'), key_max=w['key_ms'].get('max'), key_n=w['key_ms'].get('n'), click_ms=w['click_ms'].get('med'), click_n=w['click_ms'].get('n'))
print(json.dumps(x))
PY
