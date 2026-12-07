#!/bin/bash
# Isolated admission/removal races. No real daemon or power pipeline is run.
cd "$(dirname "$0")/.." || exit 1
. tests/harness.sh
SCRIPT="$PWD/source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake"
export SWM_RUN="$TMP/run" SWM_LOCK="$TMP/daemon.lck" SWM_SYS="$TMP/sys"
export SWM_CFG="$TMP/settings.cfg" SWM_HISTORY="$TMP/history" SWM_SAVINGS="$TMP/savings"
export SWM_EXEC="$TMP/exec" SWM_ADMISSION_DIR="$TMP/admission"
export SWM_PLUGIN_DIR="$TMP/plugin" SWM_SCRIPTS="$TMP/scripts"
export SCRIPT BARRIER="$TMP"
SWM_LIB=1 . "$SCRIPT"

# Closing first rejects every external state-producing entry before any writes.
assert_rc 0 'close admission' swm_maintenance begin "$$"
for verb in 'start' 'sleep-now' 'integration request-sleep' '__integration-worker swm-1234567890-abcd' 'inhibit hold'; do
  bash "$SCRIPT" $verb >"$TMP/reply" 2>&1
  rc=$?
  if [[ $verb == 'integration request-sleep' ]]; then expected=4; else expected=1; fi
  assert_eq "$expected" "$rc" "closed: $verb"
done
assert_rc 1 'closed calls never create working state' test -e "$SWM_RUN"
assert_rc 1 'closed calls never create config' test -e "$SWM_CFG"
assert_rc 0 'same owner can retry' swm_maintenance begin "$$"
assert_rc 1 'other owner cannot inspect readiness' swm_maintenance ready 1
assert_rc 1 'installation cannot reopen live removal' swm_maintenance install-open
assert_rc 0 'empty closed admission ready' swm_maintenance ready "$$"
assert_rc 1 'closed automatic operation refused' swm_op_acquire auto
assert_rc 1 'closed operation never creates run' test -e "$SWM_RUN"

# A completed remover leaves closure for delayed commands, until reinstall.
export SWM_ADMISSION_DIR="$TMP/reinstall"
bash "$SCRIPT" maintenance begin 2147483647
assert_rc 0 'installation reopens after dead remover' swm_maintenance install-open
assert_rc 0 'admit after installation' swm_admit

# An admitted command remains visible throughout restoration, without holding
# the mutation gate. FIFOs fix the ordering; no timing-sensitive sleeps.
export SWM_ADMISSION_DIR="$TMP/restore"
mkfifo "$TMP/entered" "$TMP/release"
bash -c '
  SWM_LIB=1 . "$SCRIPT"
  swm_admit || exit 10
  echo ready >"$BARRIER/entered"
  read -r token <"$BARRIER/release"
  echo restored >"$BARRIER/restored"
' &
reader=$!
read -r token <"$TMP/entered"
assert_eq ready "$token" 'reader admitted before closure'
assert_rc 0 'close while reader restoring' swm_maintenance begin "$$"
assert_rc 1 'reader prevents removal cleanup' swm_maintenance ready "$$"
assert_rc 1 'new arrival refused while restoring' swm_admit
printf 'continue\n' >"$TMP/release"
wait "$reader"
assert_eq 0 "$?" 'admitted helper restores without deadlock'
assert_rc 0 'restoration completed before readiness' test -f "$TMP/restored"
assert_rc 0 'ready after reader exits' swm_maintenance ready "$$"
assert_rc 1 'delayed worker rejected after readiness' bash "$SCRIPT" __integration-worker swm-1234567890-abcd
assert_rc 1 'delayed worker cannot recreate run dir' test -e "$SWM_RUN"

# Hold the shared gate across operation publication. A removal waits behind it,
# then closes admission before any subsequent operation can publish a lock.
export SWM_ADMISSION_DIR="$TMP/op-race"
mkfifo "$TMP/op-entered" "$TMP/op-release"
bash -c '
  SWM_LIB=1 . "$SCRIPT"
  swm_op_acquire_open() {
    echo ready >"$BARRIER/op-entered"
    read -r token <"$BARRIER/op-release"
    echo published >"$BARRIER/op-published"
  }
  swm_op_acquire auto
' &
operator=$!
read -r token <"$TMP/op-entered"
assert_eq ready "$token" 'operation inside shared gate'
assert_rc 0 'operation holds same maintenance guard' test -d "$SWM_ADMISSION_DIR/guard"
bash "$SCRIPT" maintenance begin "$$" &
closer=$!
printf 'continue\n' >"$TMP/op-release"
wait "$operator"; assert_eq 0 "$?" 'operation completes publication'
wait "$closer"; assert_eq 0 "$?" 'removal closes after publication'
assert_rc 1 'next operation refused' swm_op_acquire auto
assert_rc 0 'publication occurred before closure' test -f "$TMP/op-published"

# Uncertain process inventory and abandoned mutation gates must fail closed.
export SWM_ADMISSION_DIR="$TMP/uncertain"
assert_rc 0 'close uncertain fixture' swm_maintenance begin "$$"
printf '2147483647\n' >"$SWM_ADMISSION_DIR/reader.2147483647"
ps() { return 2; }
assert_rc 1 'inventory failure does not reclaim reader' swm_maintenance ready "$$"
unset -f ps
assert_rc 0 'positive absence permits cleanup' swm_maintenance ready "$$"
mkdir "$SWM_ADMISSION_DIR/guard"
assert_rc 1 'abandoned guard blocks reopen' swm_maintenance install-open
assert_rc 0 'abandoned guard retained' test -d "$SWM_ADMISSION_DIR/guard"
finish
