#!/bin/bash
source "$(dirname "$0")/harness.sh"
DAEMON="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake"
export SWM_PROC="$TMP/proc"; mkdir -p "$SWM_PROC"
SWM_LIB=1 source "$DAEMON"; swm_defaults

printf 'mdState=STARTED\nmdResync=0\nmdResyncPos=0\n' >"$SWM_PROC/mdstat"
assert_rc 0 "idle array -> no parity gate" swm_gate_parity
printf 'mdState=STARTED\nmdResync=17578328012\nmdResyncPos=123456\n' >"$SWM_PROC/mdstat"
assert_rc 1 "active resync blocks" swm_gate_parity
rm -f "$SWM_PROC/mdstat"
assert_rc 0 "missing mdstat (array stopped) -> open" swm_gate_parity

stub pgrep <<'EOF'
#!/bin/bash
# emulate: mover running; rclone running; nothing else
case "$3" in
  *mover*) echo 1; exit 0 ;;
  rclone) echo 1; exit 0 ;;
  *) echo 0; exit 1 ;;
esac
EOF
assert_rc 1 "mover blocks when enabled" swm_gate_mover
swm_checkMover=no
assert_rc 0 "mover ignored when disabled" swm_gate_mover
swm_processList="rclone, HandBrakeCLI"
assert_rc 1 "matching process blocks" swm_gate_process
swm_processList="HandBrakeCLI"
assert_rc 0 "no match -> open" swm_gate_process
assert_eq 1 "$(swm_process_matches rclone)" "match count helper"
assert_eq 0 "$(swm_process_matches nonexistentproc)" "no match prints exactly one 0"
finish
