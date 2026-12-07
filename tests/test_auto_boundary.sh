#!/bin/bash
# Final automatic decisions must still hold after synchronous preparation.
# No real hardware operations: only library functions and isolated stubs run.
ROOT=$(cd "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d /tmp/swm-auto-boundary.XXXXXX) || exit 1
PASS=0 FAIL=0
printf 'Isolated fixtures: %s\n' "$TMP"
SWM_PLUGIN_DIR="$ROOT/source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager"
for key in SWM_CFG SWM_RUN SWM_PROC SWM_SYS SWM_DISKS_INI SWM_BY_ID SWM_EXEC SWM_ACPI_WAKEUP SWM_DISK_CFG SWM_SAVINGS SWM_IDENT SWM_SCRIPTS SWM_LOCK SWM_FLASH_LOG_DIR SWM_NOTIFY SWM_HISTORY; do
  printf -v "$key" '%s/%s' "$TMP" "$key"
done
SWM_LIB=1 . "$SWM_PLUGIN_DIR/scripts/sleepwake"
swm_localtime() { head -1 "$SWM_RUN/clock"; }
swm_now() { echo 1790000000; }
swm_vms_prepare() { echo "prepare:$SWM_EXEC_ACTION" >>"$SWM_RUN/events"; }
swm_vms_restore() { echo restore >>"$SWM_RUN/events"; }
swm_set_wol() { :; }
swm_wol_relay() { :; }
swm_wake_deadline() { echo '1790100000 fixture'; }
rtcwake() { echo alarm >>"$SWM_RUN/events"; }
swm_materialize_script() { echo fixture; }
swm_run_user_script() {
  printf '%s\n' "$AFTER" >"$SWM_RUN/clock"
  [[ $ADD_INHIBIT == yes ]] && echo '0 fixture' >"$SWM_RUN/inhibit"
  echo script-finished >>"$SWM_RUN/events"
  return 0
}
swm_gate_parity() { return 0; }
swm_gate_pools() { return 0; }
swm_gate_vms() { return 0; }
swm_do_suspend() { echo "power:$1" >>"$SWM_RUN/events"; return 0; }
swm_post_wake() { :; }
swm_log() { :; }
swm_history() { :; }
swm_req_update() { :; }
swm_req_done() { :; }
swm_req_field() { echo fixture; }
sleep() { :; }
assert_eq() {
  if [[ $1 == "$2" ]]; then PASS=$((PASS+1)); else
    FAIL=$((FAIL+1)); printf 'FAIL %s: expected [%s], got [%s]\n' "$3" "$1" "$2"
  fi
}
run_case() {
  local name=$1 windows=$2 before=$3 after=$4 inhibit=$5 kind=$6 expected=$7
  SWM_RUN="$TMP/$name"; mkdir -p "$SWM_RUN"
  swm_defaults; swm_service=1 swm_notify=off swm_gpuFix=no
  swm_sleepWindows=$windows swm_preScript=fixture swm_preFailMode=cancel
  AFTER=$after ADD_INHIBIT=$inhibit
  printf '%s\n' "$before" >"$SWM_RUN/clock"
  : >"$SWM_RUN/events"
  swm_window_now
  local action=$SWM_WIN_ACTION rid='' context='' rc power initial="$SWM_WIN_OPEN/$SWM_WIN_ACTION"
  case $kind in
    auto) context=auto; assert_eq yes "$SWM_WIN_OPEN" "$name begins allowed" ;;
    integration) rid=fixture; action=sleep ;;
    manual) action=sleep ;;
  esac
  # Snapshot the action as the main loop does; the third argument identifies
  # automatic requests separately from manual and integration requests.
  swm_execute_sleep "$action" "$rid" "$context"; rc=$?
  power=$(sed -n 's/^power://p' "$SWM_RUN/events")
  swm_window_now
  printf '%s: before=%s after=%s/%s requested=%s actual=%s rc=%s inhibit=%s\n' "$name" "$initial" "$SWM_WIN_OPEN" "$SWM_WIN_ACTION" "$action" "${power:-none}" "$rc" "$inhibit"
  assert_eq "$expected" "${power:-none}" "$name power boundary"
  if [[ $expected == none ]]; then
    assert_eq 1 "$rc" "$name aborted"
    assert_eq restore "$(sed -n '/^restore$/p' "$SWM_RUN/events")" "$name restores prepared VMs"
  fi
}
run_case closed '08:00-09:00/sleep' '3 08 59' '3 09 00' no auto none
run_case shutdown-to-sleep '08:00-09:00/shutdown,09:00-10:00/sleep' '3 08 59' '3 09 00' no auto none
run_case sleep-to-shutdown '08:00-09:00/sleep,09:00-10:00/shutdown' '3 08 59' '3 09 00' no auto none
run_case inhibited '08:00-10:00/sleep' '3 08 59' '3 09 00' yes auto none
run_case unchanged '08:00-10:00/sleep' '3 08 59' '3 09 00' no auto sleep
run_case manual-closed '08:00-09:00/shutdown' '3 08 59' '3 09 00' yes manual sleep
run_case integration-closed '08:00-09:00/shutdown' '3 08 59' '3 09 00' no integration sleep
run_case integration-inhibited '08:00-10:00/sleep' '3 08 59' '3 09 00' yes integration none
printf 'test_auto_boundary.sh: %s passed, %s failed\n' "$PASS" "$FAIL"
# Fixtures intentionally retained for inspection; no recursive cleanup.
[[ $FAIL -eq 0 ]]
