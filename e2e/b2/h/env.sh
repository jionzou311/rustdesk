D=$HOME/rd-b2; P=$D/p.sh; NET=nb2; SUB=10.89.227
SRV=$SUB.3; RELAY=$SRV; KEYFILE=$D/e2e/srv/id_ed25519.pub
# a server elsewhere: e2e/remote = rendezvous address, relay address; e2e/remote.key = its key
[ -s $D/e2e/remote ] && { SRV=$(sed -n 1p $D/e2e/remote); RELAY=$(sed -n 2p $D/e2e/remote); KEYFILE=$D/e2e/remote.key; }
[ -s $D/e2e/pw ] || (umask 077; head -c 9 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 12 > $D/e2e/pw)
PW=$(cat $D/e2e/pw)
app() { echo /work/app-$1/usr/share/rustdesk/rustdesk; }
# per-container environment for RustDesk processes (e.g. RD_REPLAY_WINDOW=8192, RUST_LOG=...): file e2e/env-<name>
penv() { cat $D/e2e/env-$1 2>/dev/null; }
disp() { cat $D/e2e/disp-$1 2>/dev/null || echo :99; }
X()  { local n=$1; shift; $P exec    --user 1000 -e HOME=/home/ubuntu -e DISPLAY=$(disp $n) -e LIBGL_ALWAYS_SOFTWARE=1 $n bash -c "$*"; }
XD() { local n=$1; shift; $P exec -d --user 1000 -e HOME=/home/ubuntu -e DISPLAY=$(disp $n) -e LIBGL_ALWAYS_SOFTWARE=1 $n bash -c "$*" >/dev/null; }
R()  { local n=$1; shift; $P exec $n bash -c "$*"; }
redact() { sed -E "s/$PW/<pw>/g"; }
CLOSEW='for w in $(xdotool search --onlyvisible --class rustdesk 2>/dev/null); do wmctrl -i -c $w 2>/dev/null; done'
now() { date -u '+%Y-%m-%d %H:%M:%S'; }
since() { $D/e2e/clog.sh "$1" "$2" | awk -v s="[$3" 'substr($0, 1, 1) == "[" && substr($0, 1, 20) >= s' | sort; }
live() { X $1 "ps -eo stat,comm | awk '\$2 == \"rustdesk\" && \$1 !~ /^Z/' | wc -l"; }
