#!/bin/bash
# server.sh NAME VARIANT -> (re)start `--server` of VARIANT in container NAME with the environment in e2e/env-NAME
. $(dirname $0)/env.sh
NAME=$1; B=$(app $2)
X $NAME "pkill -x rustdesk; sleep 1; pkill -9 -x rustdesk; sleep 1; true"
N=$(X $NAME 'ls $HOME/logs | grep -c "^server\."')
XD $NAME "cd \$HOME && $(penv $NAME) exec $B --server > \$HOME/logs/server.$N.log 2>&1"
for i in $(seq 40); do
  X $NAME "grep -q '^key_confirmed = true' \$HOME/.config/rustdesk/RustDesk.toml 2>/dev/null" && { echo "$NAME server($2) registered [$(penv $NAME)]"; exit 0; }
  sleep 1
done
echo "$NAME server($2) did NOT register"; exit 1
