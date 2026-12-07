#!/bin/bash
# Monitor mode: run everything, act on nothing, and keep the evidence.
#
# Monitor runs the normal activity checks and countdown without suspending or
# shutting down. It records the decisions for the report and ends its bounded
# observation period with one notification.
source "$(dirname "$0")/harness.sh"
DAEMON="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake"
RC="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/rc.sleepwake"
export SWM_RUN="$TMP/run" SWM_PROC="$TMP/proc" SWM_DISKS_INI="$TMP/disks.ini" SWM_SYS="$TMP/sys"
export SWM_CFG="$TMP/cfg" SWM_HISTORY="$TMP/history"
mkdir -p "$SWM_RUN" "$SWM_PROC/net" "$SWM_SYS/power"
printf 'service="3"\n' >"$SWM_CFG"
SWM_LIB=1 source "$DAEMON"; swm_defaults
export TZ=UTC
NOW=1786600000
swm_now() { echo $NOW; }
swm_localtime() { echo "3 02 00"; }
swm_checkArray=no; swm_checkPoolList=""; swm_checkSSH=no; swm_checkTTY=no
swm_checkSMB=no; swm_checkMover=no; swm_vmMode=ignore; swm_idleMinutes=1
printf 'mdState=STARTED\nmdResync=0\n' >"$SWM_PROC/mdstat"

SUSPENDED=0
swm_do_suspend() { SUSPENDED=1; return 0; }
NOTES=""
swm_notify() { NOTES="$NOTES|$1"; }

# --- the service runs in monitor mode, unlike Off -------------------------
# Run in this shell rather than through `bash -c`: a new shell brings none of
# the harness with it, and the resulting "command not found" reads as a real
# failure while telling you nothing.
# `true` by name, not /bin/true: it lives in /usr/bin on the Mac this suite
# runs on and /bin on the server it ships to, and hardcoding either gives a
# "command not found" that looks like a failure of the thing under test.
rc_start() { SWM_BIN=true bash "$RC" start >/dev/null 2>&1; }
for s in 0 1 2 3; do
  printf 'service="%s"\n' "$s" >"$SWM_CFG"
  case $s in
    0) assert_rc 1 "Off does not start the service" rc_start ;;
    1) assert_rc 0 "Sleep starts the service" rc_start ;;
    2) assert_rc 0 "Shutdown starts the service" rc_start ;;
    3) assert_rc 0 "Monitor starts it too - it runs everything and acts on nothing" rc_start ;;
  esac
done
printf 'service="3"\n' >"$SWM_CFG"

# --- it runs every check and acts on none of them -------------------------
swm_service=3
swm_monitorUntil=$((NOW + 86400))
SWM_TIMER=1
swm_cycle                       # counts down
swm_cycle                       # would sleep here
assert_eq sleep "$SWM_ACTION" "the decision to sleep is still reached"
swm_main_loop_once() { :; }
assert_eq 0 "$SUSPENDED" "but nothing suspends the machine"

# --- and it says what it would have done ----------------------------------
swm_monitor_act
assert_rc 0 "the moment is recorded rather than acted on" \
  grep -q 'would have slept' "$SWM_RUN/history.log"
assert_eq 0 "$SUSPENDED" "still nothing suspended"

swm_sleepWindows="00:00-23:59/shutdown"; swm_window_now
swm_monitor_act
assert_rc 0 "in a shutdown window monitor says what it would have done" grep -q 'would have shut down' "$SWM_RUN/history.log"
swm_sleepWindows=""; swm_window_now

# --- the period ends by itself, and says so once --------------------------
NOTES=""
swm_monitorUntil=$((NOW - 60))          # already past
swm_monitor_check
case "$NOTES" in *[Mm]onitor*) hit=yes ;; *) hit=no ;; esac
assert_eq yes "$hit" "finishing sends one notification"
assert_rc 0 "and is marked finished so the page can say so" test -f "$SWM_RUN/monitor.done"

NOTES=""
swm_monitor_check
assert_eq "" "$NOTES" "it does not nag every minute afterwards"

# --- a bounded period cannot be forgotten ---------------------------------
# 1 to 7 days, so leaving it on is self-limiting rather than something the
# plugin has to nag about.
assert_eq 2 "$(swm_monitor_days 2)" "the default period is two days"
assert_eq 1 "$(swm_monitor_days 0)" "shorter than a day is clamped up"
assert_eq 7 "$(swm_monitor_days 99)" "longer than a week is clamped down"
assert_eq 3 "$(swm_monitor_days 3)" "a sensible choice is honoured"

finish
