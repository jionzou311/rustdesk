#!/bin/bash
# hosts.sh NAME:OCTET:VARIANT[:ENV] ...  -> host containers, WebRTC as the only direct transport; plus `ctl` unless NO_CTL
. $(dirname $0)/env.sh
cd $D
for spec in "$@"; do
  IFS=: read n o v e <<< "$spec"
  e2e/peer.sh $n $o ${IDP:-7710000}$o
  e2e/lopt.sh $n webrtc > /dev/null
  echo "$e" | tr ',' ' ' > e2e/env-$n
  e2e/server.sh $n $v
done
[ -n "$NO_CTL" ] || { e2e/peer.sh ctl 12 ${IDP:-7710000}12; e2e/lopt.sh ctl webrtc; }
