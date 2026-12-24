#!/bin/bash
# job.sh JOB PHASE SECRET WORK OUT: both peers in containers on this runner, the rendezvous server elsewhere, netem
# between them. Builds: b = the master commit, f = the same commit with the change, r155 = the 1.5.5 release.
set -uo pipefail
JOB=$1; PHASE=$2; S=$3; W=$4; OUT=$5; HERE=$(cd "$(dirname "$0")" && pwd)
D=$HOME/rd-b2; mkdir -p $D/e2e $D/run $D/data $OUT; chmod 777 $D/run
MB=${MB:-32}
up() { local n; n=$(e2e/hosts.sh "$@" | tee /dev/stderr | grep -c registered); [ "$n" = "$#" ] || { echo "a host did not register"; exit 1; }; }
if [ ! -s $D/e2e/remote ]; then
  cp -r $HERE/. $D/e2e/; chmod +x $D/e2e/*.sh $D/e2e/loginctl
  cp -f $HERE/p.sh $D/p.sh; chmod +x $D/p.sh
  (umask 077; printf '%s:47116\n%s:47117\n' "$(sed -n 1p $S)" "$(sed -n 1p $S)" > $D/e2e/remote; sed -n 2p $S > $D/e2e/remote.key)
  for v in r155 b f; do rm -rf $D/app-$v; cp -a $W/app-$v $D/app-$v; done
fi
. $D/e2e/env.sh
echo "::add-mask::$PW"
cd $D
export IDP=78${JOBN}0000
PA="clean20=delay 20ms;jit5=delay 20ms 5ms;re10ms1=delay 20ms + delay 10ms reorder 1%"
AB="b:-:host-b f:-:host-f"
IO="f:-:host-r r155:-:host-f2"
if [ $PHASE = first ]; then
  sudo modprobe sch_netem
  docker build -q -t rdb2 $D/e2e > /dev/null
  docker network inspect $NET > /dev/null 2>&1 || docker network create --subnet $SUB.0/24 $NET > /dev/null
  e2e/mkdata.sh $MB > /dev/null
fi
case $JOB-$PHASE in
ab-first)
  up host-b:31:b host-f:32:f
  e2e/rw.sh results.jsonl "$PA" "$AB" "down up" 1 $MB
  e2e/rw.sh sess.jsonl "clean20=delay 20ms" "$AB" "-" 1 $MB sess 25
  ;;
ab-rest)
  REP0=1 e2e/rw.sh results.jsonl "$PA" "$AB" "down up" $((${ROUNDS:-3} - 1)) $MB
  # not one of the three profiles under test: loss together with reordering, two rounds
  e2e/rw.sh results.jsonl "heavy=delay 50ms 10ms loss 3%" "$AB" "down up" 2 $MB
  ;;
interop-first)
  # the change on one side only: as the controller of a release host, and as the host of a release controller
  NO_CTL=1 up host-r:33:r155 host-f2:34:f
  e2e/rw.sh results.jsonl "clean20=delay 20ms;jit5=delay 20ms 5ms" "$IO" "down up" 1 $MB
  e2e/rw.sh sess.jsonl "clean20=delay 20ms" "$IO" "-" 1 $MB sess 25
  ;;
*) echo "unknown job"; exit 2;;
esac
cp -f $D/run/*.jsonl $OUT/ 2> /dev/null
mkdir -p $OUT/logs
for c in ctl host-b host-f host-r host-f2; do
  docker inspect $c > /dev/null 2>&1 || continue
  e2e/clog.sh $c 'used to establish|rendezvous server|WebRTC|webrtc|panicked|ERROR' 2> /dev/null | tail -n 400 > $OUT/logs/$c-$JOB-$PHASE.txt
done
# the later rounds run with the same two hosts as the first one
[ $JOB = interop ] && docker rm -f host-r host-f2 > /dev/null 2>&1
echo "job $JOB $PHASE done"
