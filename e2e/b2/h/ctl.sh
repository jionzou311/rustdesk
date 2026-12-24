#!/bin/bash
# ctl.sh NAME VARIANT MODE ID [extra args] -> start a controller detached (MODE = connect | file-transfer); prints the stdout log name
. $(dirname $0)/env.sh
NAME=$1; B=$(app $2); MODE=$3; ID=$4; shift 4
N=$(X $NAME 'ls $HOME/logs | grep -c "^ctl\."')
XD $NAME "cd \$HOME && $(penv $NAME) exec $B --$MODE $ID --password $PW $* > \$HOME/logs/ctl.$N.log 2>&1"
echo ctl.$N.log
