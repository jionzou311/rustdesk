#!/bin/bash
# Throwaway: dtls, ice and sctp unit tests of the fork at four revisions.
set +e -uo pipefail
BASE=4d90f48a4531dbb78a05709949c1377422c9b83f
B=369caceb
A=1c397d4a
OS=$1
W=$PWD/w; mkdir -p "$W"; cd "$W"
git clone -q https://github.com/rustdesk-org/webrtc fork
cd fork
git fetch -q origin fix/port-upstream-921-978-clock test/sctp-no-cwnd-bridge-timing
B=$(git rev-parse "$B"); A=$(git rev-parse "$A")
echo "revisions: base=${BASE:0:8} B=${B:0:8} A=${A:0:8}"
git worktree add -q "$W/wt-b" "$B"
git worktree add -q "$W/wt-a" "$A"
git worktree add -q "$W/wt-base" "$BASE"
git worktree add -q "$W/wt-ba" "$B"
( cd "$W/wt-ba" && git -c user.name=t -c user.email=t@example.invalid merge -q --no-edit "$A" > /dev/null 2>&1; echo "merge of A into B: exit=$? head=$(git rev-parse --short HEAD) files=$(git diff --name-only "$B" HEAD | tr '\n' ' ')" )
cd "$W"
if ! command -v timeout > /dev/null; then
  timeout() { shift 2; local t=$1; shift
    perl -e 'my $t = shift; my $pid = fork; if (!$pid) { setpgrp(0, 0); exec @ARGV; exit 127 }
      $SIG{ALRM} = sub { kill "KILL", -$pid; waitpid($pid, 0); exit 124 }; alarm $t; waitpid($pid, 0); exit($? >> 8)' "$t" "$@"
  }
fi
echo "== machine"; rustc --version; uname -sm
: > "$W/fail.txt"
# build <worktree> <crate>: builds the crate's lib tests, prints the path of the test binary
build() {
  local wt=$1 crate=$2 log="$W/build-$1-$2.txt"
  ( cd "$W/$wt" && CARGO_TARGET_DIR="$W/target-$wt" cargo test --locked -p "webrtc-$crate" --lib --no-run > "$log" 2>&1 )
  local rc=$?
  local bin; bin=$(grep -E '^ +Executable' "$log" | sed -E 's/.*\((.*)\)$/\1/' | head -n 1)
  [ "$OS" = windows ] && [ -n "$bin" ] && bin=$(cygpath -u "$bin")
  echo "BUILD $wt $crate exit=$rc binary=$([ -n "$bin" ] && [ -x "$bin" ] && echo yes || echo no)" >&2
  [ $rc != 0 ] && tail -n 15 "$log" >&2
  echo "$bin"
}
# rounds <label> <worktree> <crate> <binary> <n>
rounds() {
  local label=$1 wt=$2 crate=$3 bin=$4 n=$5 ok=0 bad=0 hung=0
  cd "$W/$wt/$crate"
  for i in $(seq 1 "$n"); do
    timeout -k 5 300 "$bin" > "$W/out.txt" 2>&1; rc=$?
    echo "RESULT $label round $i exit=$rc $(grep -E '^test result' "$W/out.txt" | head -n 1)"
    grep -E '^test .* FAILED' "$W/out.txt" | sed 's/^/  /'
    grep -A7 -E "panicked at" "$W/out.txt" | grep -v -E '^(--|note: |stack backtrace)' | sed -E 's/\([0-9]+\) panicked/panicked/' >> "$W/fail.txt"
    if [ $rc = 0 ]; then ok=$((ok+1)); elif [ $rc = 124 ] || [ $rc = 137 ]; then hung=$((hung+1));
      grep -E '^test .* \.\.\. ' "$W/out.txt" | awk '{print $2}' | sort > "$W/done.txt"
      "$bin" --list 2> /dev/null | sed -n 's/: test$//p' | sort > "$W/all.txt"
      echo "HUNG $label round $i: no result for: $(comm -23 "$W/all.txt" "$W/done.txt" | tr '\n' ' ')"
    else bad=$((bad+1)); fi
  done
  echo "SUMMARY $label: ok=$ok failed=$bad hung=$hung of $n"
  cd "$W"
}
# single <label> <worktree> <binary> <n> <test>
single() {
  local label=$1 wt=$2 bin=$3 n=$4 t=$5 pass=0 fail=0 hung=0
  cd "$W/$wt/sctp"
  for i in $(seq 1 "$n"); do
    timeout -k 3 20 "$bin" --exact "association::association_test::$t" > "$W/one.txt" 2>&1; rc=$?
    if [ $rc = 0 ]; then pass=$((pass+1)); elif [ $rc = 124 ] || [ $rc = 137 ]; then hung=$((hung+1)); else fail=$((fail+1));
      grep -A7 -E "panicked at" "$W/one.txt" | grep -v -E '^(--|note: |stack backtrace)' | sed -E 's/\([0-9]+\) panicked/panicked/' >> "$W/fail.txt"; fi
  done
  echo "SINGLE $label $t: pass=$pass fail=$fail hung=$hung of $n"
  cd "$W"
}
echo "== B head"
for c in dtls ice sctp; do bin=$(build wt-b $c); [ -n "$bin" ] && rounds "B-$c" wt-b $c "$bin" 5; done
echo "== B with A merged"
bin=$(build wt-ba sctp); [ -n "$bin" ] && rounds "BA-sctp" wt-ba sctp "$bin" 20
echo "== A head"
binA=$(build wt-a sctp); [ -n "$binA" ] && rounds "A-sctp" wt-a sctp "$binA" 20
CAPS=test_assoc_no_congestion_control_caps_fast_retransmissions
[ -n "$binA" ] && single "A" wt-a "$binA" 200 $CAPS
echo "== base"
bin0=$(build wt-base sctp); [ -n "$bin0" ] && single "base" wt-base "$bin0" 200 $CAPS
[ -n "$bin0" ] && rounds "base-sctp" wt-base sctp "$bin0" 3
echo "== failure messages, counted"
grep -v "^$" "$W/fail.txt" | sed -E 's/^ +//' | sort | uniq -c | sort -rn | head -40
echo "== done"
