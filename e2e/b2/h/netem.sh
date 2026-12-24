#!/bin/bash
# netem.sh "SPEC or off" NAME...: netem on eth0 (egress) of the named containers.
#   SPEC may be "A + B": A on the root, B as its child (e.g. a fixed delay, then a small reordering stage).
. $(dirname $0)/env.sh
SPEC=$1; shift
for c in "$@"; do
  R $c "tc qdisc del dev eth0 root 2>/dev/null; true"
  [ "$SPEC" = off ] && continue
  if [[ "$SPEC" == *" + "* ]]; then
    R $c "tc qdisc add dev eth0 root handle 1: netem ${SPEC%% + *} && tc qdisc add dev eth0 parent 1:1 handle 10: netem ${SPEC##* + } && tc qdisc show dev eth0 | head -2 | tr '\n' ' '; echo"
  else
    R $c "tc qdisc add dev eth0 root netem $SPEC && tc qdisc show dev eth0 | head -1"
  fi
done
