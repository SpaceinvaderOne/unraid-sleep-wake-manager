#!/bin/bash
# Isolated lifecycle checks: no real suspend, shutdown, service or hardware calls.
ROOT=$(cd "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d /tmp/swm-lifecycle.XXXXXX) || exit 1
PASS=0 FAIL=0
printf 'Isolated fixtures: %s\n' "$TMP"
SWM_PLUGIN_DIR="$ROOT/source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager"
for key in SWM_CFG SWM_RUN SWM_PROC SWM_SYS SWM_DISKS_INI SWM_BY_ID SWM_EXEC SWM_ACPI_WAKEUP SWM_DISK_CFG SWM_SAVINGS SWM_IDENT SWM_SCRIPTS SWM_LOCK SWM_FLASH_LOG_DIR SWM_NOTIFY SWM_HISTORY; do
  printf -v "$key" '%s/%s' "$TMP" "$key"
done
SWM_LIB=1 . "$SWM_PLUGIN_DIR/scripts/sleepwake"
REAL_SUSPEND=$(declare -f swm_do_suspend)
assert_eq() {
  if [[ $1 == "$2" ]]; then PASS=$((PASS+1)); else
    FAIL=$((FAIL+1)); printf 'FAIL %s: expected [%s], got [%s]\n' "$3" "$1" "$2"
  fi
}
swm_log() { :; }
swm_history() { :; }
swm_trace_flush() { :; }
swm_us_running() { return 1; }
swm_us_abandon() { :; }
swm_gate_parity() {
  [[ $STOP_WHEN == check ]] && kill -TERM "$COORDINATOR"
  return 0
}
swm_gate_pools() { return 0; }
swm_gate_vms() { return 0; }
swm_gate_inhibit() { return 0; }
swm_window_now() { SWM_WIN_OPEN=yes SWM_WIN_ACTION=$ACTION SWM_WIN_IDLE=10; }
swm_pre_sleep() {
  echo prepare >>"$SWM_RUN/events"
  # Preparation runs in a command substitution: signal the coordinator, not
  # this subshell. Its trap must defer cancellation until restoration is safe.
  [[ $STOP_WHEN == prepare ]] && kill -TERM "$COORDINATOR"
  [[ $STOP_WHEN == replaced ]] && echo 99999999 >"$SWM_LOCK"
  return 0
}
swm_vms_restore() { echo vm-restore >>"$SWM_RUN/events"; }
swm_post_wake() { echo post-wake >>"$SWM_RUN/events"; }
swm_do_suspend() { echo "power:$1" >>"$SWM_RUN/events"; return 0; }
sleep() { :; }
mkdir -p "$SWM_SCRIPTS"
printf '#!/bin/bash\necho gpu-restore >>"$SWM_RUN/events"\n' >"$SWM_SCRIPTS/gpu-postwake.sh"
chmod +x "$SWM_SCRIPTS/gpu-postwake.sh"
export SWM_RUN
run_boundary() {
  local kind=$1 timing=$2 expected=$3 rc rid='' context=''
  SWM_RUN="$TMP/$kind-$timing"; mkdir -p "$SWM_RUN"
  SWM_REQ_DIR="$SWM_RUN/requests"; mkdir -p "$SWM_REQ_DIR"
  SWM_OP_LOCK="$SWM_RUN/op.lck" SWM_LOCK="$SWM_RUN/daemon.lck"
  swm_defaults; swm_notify=off swm_gpuFix=yes swm_service=2
  SWM_STOP=0 SWM_DAEMON=0 STOP_WHEN=$timing ACTION=sleep
  COORDINATOR=${BASHPID:-$$}
  echo "$COORDINATOR" >"$SWM_LOCK"
  case $kind in
    auto) context=auto; SWM_DAEMON=1 ;;
    shutdown) context=auto; ACTION=shutdown; SWM_DAEMON=1 ;;
    integration) rid=swm-1790000000-abcd; echo "$rid" >"$SWM_REQ_DIR/.active" ;;
  esac
  [[ $SWM_DAEMON == 1 ]] && echo "$BASHPID" >"$SWM_LOCK"
  : >"$SWM_RUN/events"
  swm_op_acquire "$kind"
  trap swm_request_stop TERM INT
  [[ $timing == before ]] && swm_request_stop
  swm_execute_sleep "$ACTION" "$rid" "$context"; rc=$?
  trap - TERM INT
  assert_eq "$expected" "$(sed -n 's/^power://p' "$SWM_RUN/events")" "$kind/$timing power boundary"
  if [[ -z $expected ]]; then
    assert_eq 1 "$rc" "$kind/$timing aborted"
    assert_eq vm-restore "$(sed -n '/^vm-restore$/p' "$SWM_RUN/events")" "$kind/$timing restores VMs once"
    # A shutdown never unloads the driver, so there is nothing to reload.
    gpu_expect=gpu-restore; [[ $ACTION == shutdown ]] && gpu_expect=''
    assert_eq "$gpu_expect" "$(sed -n '/^gpu-restore$/p' "$SWM_RUN/events")" "$kind/$timing GPU restore matches the action"
    if [[ -n $rid ]]; then
      assert_eq failed "$(swm_req_field "$rid" state)" 'stopped request terminal state'
      assert_eq boundary "$(swm_req_field "$rid" stage)" 'stopped request boundary stage'
      assert_eq stopping "$(swm_req_field "$rid" code)" 'stopped request reason'
      assert_eq no "$( [[ -e $SWM_REQ_DIR/.active ]] && echo yes || echo no )" 'stopped request releases active record'
    fi
  else
    assert_eq 0 "$rc" "$kind remains S3 in configured shutdown mode"
  fi
  swm_op_release
  assert_eq no "$( [[ -e $SWM_OP_LOCK ]] && echo yes || echo no )" "$kind/$timing owner releases lock"
}
for kind in auto shutdown manual integration; do
  run_boundary "$kind" before ''
  run_boundary "$kind" prepare ''
  run_boundary "$kind" check ''
done
run_boundary auto replaced ''
run_boundary auto running sleep
run_boundary manual running sleep
run_boundary integration running sleep

# Startup must not erase a live detached worker's lock, nor decide that an
# empty (newly created, not yet written) lock or old PID belongs to this daemon.
swm_load_config() { :; }
swm_set_wol() { :; }
for owner in live empty dead; do
  SWM_RUN="$TMP/start-$owner"; mkdir -p "$SWM_RUN"
  SWM_OP_LOCK="$SWM_RUN/op.lck" SWM_LOCK="$SWM_RUN/daemon.lck"
  case $owner in
    live)
      command sleep 30 & worker=$!
      printf '%s manual\n' "$worker" >"$SWM_OP_LOCK"
      ;;
    empty) : >"$SWM_OP_LOCK" ;;
    dead) echo '99999999 request' >"$SWM_OP_LOCK" ;;
  esac
  before=$(<"$SWM_OP_LOCK")
  SWM_STOP=1
  swm_main_loop
  trap - TERM INT USR1
  assert_eq yes "$( [[ -e $SWM_OP_LOCK ]] && echo yes || echo no )" "startup preserves $owner lock"
  assert_eq "$before" "$(<"$SWM_OP_LOCK")" "startup leaves $owner ownership untouched"
  if [[ $owner == live ]]; then
    swm_op_acquire contender; rc=$?
    assert_eq 1 "$rc" 'second pipeline cannot acquire live worker lock after startup'
    swm_op_release
    assert_eq "$before" "$(<"$SWM_OP_LOCK")" 'non-owner cannot release worker lock'
    kill "$worker" 2>/dev/null
    wait "$worker" 2>/dev/null || :
  fi
done
# Exercise the real power-edge function, with only a scratch sysfs file and a
# poweroff stub. These stops occur AFTER the coordinator's first final check.
eval "$REAL_SUSPEND"
poweroff() { echo poweroff >>"$SWM_RUN/events"; }
swm_notify() { [[ $1 == 'Going to sleep' && $STOP_WHEN == notify ]] && swm_request_stop; return 0; }
swm_trace_flush() { [[ $STOP_WHEN == flush && $SWM_STOP == 0 ]] && swm_request_stop; return 0; }
swm_history() { [[ $STOP_WHEN == history && $1 == sleep* && $SWM_STOP == 0 ]] && swm_request_stop; return 0; }
for timing in notify flush history; do
  SWM_RUN="$TMP/edge-$timing"; mkdir -p "$SWM_RUN"
  SWM_SYS="$SWM_RUN/sys"; mkdir -p "$SWM_SYS/power"
  echo awake >"$SWM_SYS/power/state"
  SWM_REQ_DIR="$SWM_RUN/requests"; mkdir -p "$SWM_REQ_DIR"
  SWM_STOP=0 SWM_DAEMON=0 STOP_WHEN=$timing ACTION=sleep
  swm_notify=both swm_gpuFix=yes
  [[ $timing == flush ]] && ACTION=shutdown
  : >"$SWM_RUN/events"
  rid=swm-1790000000-abcd
  echo "$rid" >"$SWM_REQ_DIR/.active"
  swm_execute_sleep "$ACTION" "$rid" ''; rc=$?
  assert_eq 1 "$rc" "$timing late stop aborts"
  assert_eq awake "$(<"$SWM_SYS/power/state")" "$timing never writes mem"
  assert_eq '' "$(sed -n '/^poweroff$/p' "$SWM_RUN/events")" "$timing never powers off"
  assert_eq vm-restore "$(sed -n '/^vm-restore$/p' "$SWM_RUN/events")" "$timing restores VMs"
  gpu_expect=gpu-restore; [[ $ACTION == shutdown ]] && gpu_expect=''
  assert_eq "$gpu_expect" "$(sed -n '/^gpu-restore$/p' "$SWM_RUN/events")" "$timing GPU restore matches the action"
  assert_eq stopping "$(swm_req_field "$rid" code)" "$timing has stopping not kernel failure"
  assert_eq no "$( [[ -e $SWM_RUN/inhibit ]] && echo yes || echo no )" "$timing does not impose kernel-failure inhibit"
done
printf 'test_lifecycle_safety.sh: %s passed, %s failed\n' "$PASS" "$FAIL"
# Fixtures retained for inspection; no recursive cleanup.
[[ $FAIL -eq 0 ]]
