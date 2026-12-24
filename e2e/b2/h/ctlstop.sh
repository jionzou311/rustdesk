#!/bin/bash
# ctlstop.sh NAME [kill] -> end the controller(s) in NAME: close the window (default) or SIGKILL
. $(dirname $0)/env.sh
NAME=$1
if [ "$2" = kill ]; then X $NAME "pkill -9 -x rustdesk; true"
else X $NAME "$CLOSEW; sleep 2; pkill -x rustdesk; sleep 1; pkill -9 -x rustdesk; true"; fi
