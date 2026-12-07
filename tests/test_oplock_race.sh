#!/bin/bash
# Operation-lock mutations are serial even while a writer or reclaimer pauses.
source "$(dirname "$0")/harness.sh"
DAEMON=${SWM_TEST_DAEMON:-"$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake"}
DAEMON=$(cd "$(dirname "$DAEMON")" && pwd)/$(basename "$DAEMON")
export DAEMON
export SWM_RUN="$TMP/run" SWM_OP_LOCK="$TMP/run/op.lck" SWM_CFG="$TMP/cfg"
mkdir -p "$SWM_RUN"
SWM_LIB=1 source "$DAEMON"

# Real child shells, not (...) with Bash 3.2's inherited $$, own the records.
# A bounded rendezvous makes the race deterministic without a timing guess.
cat >"$TMP/actor" <<'ACTOR'
#!/bin/bash
SWM_LIB=1 source "$DAEMON"
barrier() {
  : >"$CASE/paused"
  local n=0
  until [[ -e $CASE/go ]]; do
    sleep .01
    n=$((n+1)); [[ $n -lt 500 ]] || exit 91
  done
}
printf() {
  if [[ $MODE == writer && $1 == '%s %s\n' ]]; then barrier; fi
  builtin printf "$@"
}
# Pause an echo-based write at exactly the same boundary, so the race holds
# whichever builtin writes the record.
echo() {
  if [[ $MODE == writer && $1 == *' first' ]]; then barrier; fi
  builtin echo "$@"
}
kill() {
  if [[ $MODE == stale && $1 == -0 && $2 == 99999999 ]]; then barrier; fi
  builtin kill "$@"
}
swm_op_acquire first
builtin printf '%s\n' "$?" >"$CASE/rc"
: >"$CASE/acquired"
n=0
until [[ -e $CASE/release ]]; do
  sleep .01
  n=$((n+1)); [[ $n -lt 500 ]] || exit 92
done
swm_op_release
ACTOR

wait_file() {
  local n=0
  until [[ -e $1 ]]; do
    sleep .01
    n=$((n+1)); [[ $n -lt 500 ]] || return 1
  done
}

for mode in writer stale; do
  export CASE="$TMP/$mode" MODE="$mode"
  mkdir -p "$CASE"
  # These paths belong only to this suite's fresh scratch directory.
  [[ $SWM_OP_LOCK == "$TMP/run/op.lck" ]] || exit 1
  rm -f "$SWM_OP_LOCK"
  [[ $mode != stale ]] || printf '99999999 old\n' >"$SWM_OP_LOCK"
  "$BASH" "$TMP/actor" & actor=$!
  assert_rc 0 "$mode reaches controlled mutation boundary" wait_file "$CASE/paused"
  if [[ $mode == writer ]]; then
    assert_eq 0 "$(wc -c <"$SWM_OP_LOCK" | tr -d ' ')" 'writer is paused with an empty record'
  fi
  assert_rc 1 "$mode contender cannot acquire during mutation" swm_op_acquire second
  assert_rc 1 "$mode non-owner cannot release during mutation" \
    "$BASH" -c 'SWM_LIB=1 source "$DAEMON"; swm_op_release'
  : >"$CASE/go"
  assert_rc 0 "$mode owner finishes acquisition" wait_file "$CASE/acquired"
  assert_eq 0 "$(<"$CASE/rc")" "$mode first owner acquires"
  assert_eq "$actor first" "$(<"$SWM_OP_LOCK")" "$mode publishes the real shell PID and original label"
  assert_rc 1 "$mode live owner excludes a later contender" swm_op_acquire third
  assert_rc 1 "$mode non-owner release refuses" swm_op_release
  assert_eq "$actor first" "$(<"$SWM_OP_LOCK")" "$mode non-owner preserves owner record"
  : >"$CASE/release"
  wait "$actor"
  assert_eq 0 "$?" "$mode owner releases successfully"
  assert_rc 1 "$mode owner removed its record" test -e "$SWM_OP_LOCK"
  assert_rc 1 "$mode guard removed after mutations" test -d "${SWM_OP_LOCK}.guard"
done

# Unknown records and abandoned mutation guards are never guessed stale.
for record in '' 'unknown owner' '0 owner' '-1 owner'; do
  printf '%s\n' "$record" >"$SWM_OP_LOCK"
  assert_rc 1 'uncertain owner refuses acquisition' swm_op_acquire uncertain
  assert_eq "$record" "$(<"$SWM_OP_LOCK")" 'uncertain record remains intact'
done
rm -f "$SWM_OP_LOCK"
mkdir "${SWM_OP_LOCK}.guard"
assert_rc 1 'abandoned guard refuses acquisition' swm_op_acquire abandoned
assert_rc 1 'abandoned guard refuses release' swm_op_release
assert_rc 0 'abandoned guard is not reclaimed' test -d "${SWM_OP_LOCK}.guard"
rmdir "${SWM_OP_LOCK}.guard"
assert_rc 0 'ordinary acquisition after guard removal' swm_op_acquire normal
assert_eq "${BASHPID:-$$} normal" "$(<"$SWM_OP_LOCK")" 'inline owner identity retained'
assert_rc 0 'ordinary owner release' swm_op_release

# Model a contender holding the guard while the live owner starts release.
# Drop it only once release has actually tried and entered its bounded wait.
assert_rc 0 'release-race owner acquires' swm_op_acquire release-race
mkdir "${SWM_OP_LOCK}.guard"
sleep() {
  : >"$TMP/release-waited"
  rmdir "${SWM_OP_LOCK}.guard"
}
assert_rc 0 'owner retries a transiently busy mutation guard' swm_op_release
unset -f sleep
assert_rc 0 'release actually encountered contention' test -e "$TMP/release-waited"
assert_rc 1 'contended release does not strand live owner record' test -e "$SWM_OP_LOCK"
assert_rc 1 'contended release removes its mutation guard' test -d "${SWM_OP_LOCK}.guard"
finish
