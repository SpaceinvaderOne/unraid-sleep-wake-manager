#!/bin/bash
# The `check` subcommand backs the webGUI pre-flight: it must evaluate every
# gate and monitor, report whether anything blocks, and change no state.
source "$(dirname "$0")/harness.sh"
BIN="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake"
export SWM_CFG="$TMP/cfg" SWM_RUN="$TMP/run" SWM_PROC="$TMP/proc" SWM_DISKS_INI="$TMP/disks.ini" SWM_SYS="$TMP/sys" SWM_LOCK="$TMP/lck"
mkdir -p "$SWM_RUN" "$SWM_PROC/net" "$SWM_SYS"
printf 'mdState=STARTED\nmdResync=0\n' >"$SWM_PROC/mdstat"
: >"$SWM_DISKS_INI"

# a quiet world: nothing configured, so nothing should block
cat >"$SWM_CFG" <<'EOF'
service="1"
checkArray="no"
checkMover="no"
checkSSH="no"
checkTTY="no"
checkSMB="no"
vmMode="ignore"
EOF
out=$(bash "$BIN" check)
echo "$out" | grep -q '"blocked":false'; assert_rc 0 "quiet system reports blocked:false" test $? -eq 0
echo "$out" | grep -q '"name":"schedule"'; assert_rc 0 "every check is listed" test $? -eq 0
echo "$out" | grep -q '"name":"media"'; assert_rc 0 "media gate included" test $? -eq 0

# a closed gate must be reported with its reason
printf 'sleepDays=""\n' >>"$SWM_CFG"
out=$(bash "$BIN" check)
echo "$out" | grep -q '"blocked":true'; assert_rc 0 "day exclusion reports blocked:true" test $? -eq 0
echo "$out" | grep -q 'sleep not enabled on this day'; assert_rc 0 "reason is reported" test $? -eq 0

# and it must not have written state or slept
assert_rc 1 "check writes no status file" test -f "$SWM_RUN/status.json"
assert_rc 1 "check leaves no lockfile" test -f "$SWM_LOCK"
assert_rc 1 "check did not touch power state" test -f "$SWM_SYS/power/state"
finish
