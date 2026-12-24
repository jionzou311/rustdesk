#!/bin/bash
# xfer.sh TAG CTL HOST CTLVARIANT DIR SIZE_MB [CUT_AFTER_SECS [kill|close|killhost]] [extra controller args]
#   One file through a file-transfer session CTL -> HOST (DIR = down: host -> controller, up: controller -> host).
#   With CUT_AFTER_SECS the session is ended that long after the first data arrived: the controller is killed,
#   its window is closed, or the host's processes are killed. Appends one JSON line to run/results.jsonl.
#   Environment: NETEM_LABEL (recorded), RESULTS (file name under run/).
. $(dirname $0)/env.sh
TAG=$1; CTL=$2; HOST=$3; CV=$4; DIR=$5; MB=$6; KILL=${7:-0}; HOW=${8:-kill}; EXTRA=${9:-}
ID=$(cat $D/e2e/id-$HOST)
SRC=/work/data/f$MB.bin; DST=/home/ubuntu/recv/$TAG.bin
RUN=$D/run/$TAG; rm -rf $RUN; mkdir -p $RUN; chmod 777 $RUN
if [ $DIR = down ]; then DC=$CTL; JOBS=write_jobs; JSON="{\"id\":1,\"remote\":\"$SRC\",\"to\":\"$DST\",\"show_hidden\":false,\"file_num\":0,\"is_remote\":true,\"auto_start\":true}"
else DC=$HOST; JOBS=read_jobs; JSON="{\"id\":1,\"remote\":\"$DST\",\"to\":\"$SRC\",\"show_hidden\":false,\"file_num\":0,\"is_remote\":false,\"auto_start\":true}"; fi
udp() { R $1 "awk '/^Udp:/{n++; if (n==2) print \$6}' /proc/net/snmp"; }
warns() { since $1 'failed to write packets on net_conn' "$S0" | wc -l; }
for c in $CTL $HOST; do R $c "pkill -f samp.p[y]; true"; done
X $CTL "pkill -9 -x rustdesk; true"
X $DC "rm -f $DST $DST.download"
printf "[info]\nusername = 'ubuntu'\nhostname = 'host'\nplatform = 'Linux'\n\n[transfer]\n%s = ['%s']\n" "$JOBS" "$JSON" | $P exec -i --user 1000 -e HOME=/home/ubuntu $CTL bash -c "mkdir -p \$HOME/.config/rustdesk/peers; cat > \$HOME/.config/rustdesk/peers/$ID.toml"
for c in $CTL $HOST; do XD $c "exec python3 /work/e2e/samp.py /work/run/$TAG/$c.samp $DST.download $DST"; done
UC0=$(udp $CTL); UH0=$(udp $HOST); S0=$(now); WC0=0; WH0=0
sleep 0.5
T0=$(date +%s)
LOG=$($D/e2e/ctl.sh $CTL $CV file-transfer $ID $EXTRA)
done=0
for i in $(seq 2000); do
  if X $DC "test -f $DST"; then done=1; break; fi
  if [ $KILL != 0 ] && X $DC "test -f $DST.download"; then sleep $KILL; break; fi
  [ $(( $(date +%s) - T0 )) -gt ${MAXWAIT:-900} ] && break
  sleep 0.3
done
EXTRAJSON=
[ $done = 0 ] && [ $KILL = 0 ] && EXTRAJSON="gave_up_after_s=$(( $(date +%s) - T0 )) arrived_mb=$(( $(X $DC "stat -c %s $DST.download 2>/dev/null || echo 0") / 1048576 ))"
if [ $KILL != 0 ]; then
  PART=$(X $DC "stat -c %s $DST.download 2>/dev/null || echo 0")
  case $HOW in
  kill) $D/e2e/ctlstop.sh $CTL kill ;;
  close)
    X $CTL "$CLOSEW"
    gone=0; for i in $(seq 40); do [ "$(live $CTL)" = 0 ] && { gone=1; break; }; sleep 0.5; done
    EXTRAJSON="ctl_gone_in_20s=$gone"
    $D/e2e/ctlstop.sh $CTL kill ;;
  killhost)
    X $HOST "pkill -9 -x rustdesk; true"
    sleep 12
    alive=0; [ "$(live $CTL)" != 0 ] && alive=1
    EXTRAJSON="ctl_alive_after_host_kill=$alive"
    $D/e2e/ctlstop.sh $CTL kill
    $D/e2e/server.sh $HOST ${HOST#host-} > /dev/null ;;
  esac
  sleep 6
  ha=0; [ "$(live $HOST)" != 0 ] && ha=1
  c1=$(X $HOST "cat /proc/[0-9]*/stat 2>/dev/null | awk '\$2==\"(rustdesk)\"{s+=\$14+\$15} END{print s+0}'"); sleep 5
  c2=$(X $HOST "cat /proc/[0-9]*/stat 2>/dev/null | awk '\$2==\"(rustdesk)\"{s+=\$14+\$15} END{print s+0}'")
  EXTRAJSON="$EXTRAJSON host_alive=$ha host_cpu_ticks_5s=$((c2 - c1)) part_mb=$((PART / 1048576)) how=$HOW"
else
  sleep 1.5; $D/e2e/ctlstop.sh $CTL
fi
sleep 1
for c in $CTL $HOST; do R $c "pkill -f samp.p[y]; true"; done
date +%s > $D/run/.lastend-$HOST
SHA=$(X $DC "sha256sum $DST 2>/dev/null | cut -d' ' -f1")
TR=$(since $CTL 'used to establish [A-Za-z]* connection' "$S0" | tail -n 1 | grep -o 'establish [A-Za-z]*' | cut -d' ' -f2)
X $DC "rm -f $DST $DST.download"
EXTRAJSON="$EXTRAJSON rcvbuf_errs_ctl=$(( $(udp $CTL) - UC0 )) rcvbuf_errs_host=$(( $(udp $HOST) - UH0 )) send_warns_ctl=$(( $(warns $CTL) - WC0 )) send_warns_host=$(( $(warns $HOST) - WH0 )) net=${NETEM_LABEL:-clean} host=$HOST load=$(cut -d' ' -f1 /proc/loadavg)"
python3 $D/e2e/xfer-analyze.py $TAG $CTL $HOST $DC $CV $DIR $MB "$done" "$SHA" "$(cat $D/data/f$MB.bin.sha256)" "${TR:-none}" "$KILL" $EXTRAJSON | tee -a $D/run/${RESULTS:-results.jsonl}
