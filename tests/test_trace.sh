#!/bin/bash
# A per-minute record of what the server was doing and what stopped it.
#
# The report, attribution, monitor and export consume these records to explain
# countdown progress, blocking conditions and network activity.
source "$(dirname "$0")/harness.sh"
DAEMON="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake"
export SWM_RUN="$TMP/run" SWM_PROC="$TMP/proc" SWM_DISKS_INI="$TMP/disks.ini" SWM_SYS="$TMP/sys"
export SWM_CFG="$TMP/cfg" SWM_HISTORY="$TMP/history"
mkdir -p "$SWM_RUN" "$SWM_PROC/net" "$SWM_SYS/power"
printf 'service="1"\n' >"$SWM_CFG"
SWM_LIB=1 source "$DAEMON"; swm_defaults
export TZ=UTC
NOW=1786600000
swm_now() { echo $NOW; }
swm_localtime() { echo "3 02 00"; }

swm_checkArray=no; swm_checkPoolList=""; swm_checkSSH=no; swm_checkTTY=no
swm_checkSMB=no; swm_checkMover=no; swm_vmMode=ignore; swm_idleMinutes=10
swm_netInterface=eth0
printf 'mdState=STARTED\nmdResync=0\n' >"$SWM_PROC/mdstat"
T="$SWM_RUN/trace"

B=0
tick() { NOW=$((NOW+60)); B=$(( B + ${1:-0} * 1024 * 60 )); printf 'eth0: %s 0 0 0 0 0 0 0 0 0\n' "$B" >"$SWM_PROC/net/dev"; }

# --- one line per cycle, carrying what the report needs -------------------
tick 0;  swm_cycle
tick 20; swm_cycle
assert_rc 0 "a trace file is written" test -f "$T"
assert_eq 2 "$(wc -l <"$T" | tr -d ' ')" "one line per cycle"

read -r ts state timer kbs win blockers <<<"$(tail -1 "$T")"
assert_eq "$NOW" "$ts" "the line is stamped with the time"
assert_eq counting "$state" "it records the state"
assert_rc 0 "it records the countdown" test "$timer" -ge 0
assert_eq 20 "$kbs" "it records the network reading"
assert_eq 1 "$win" "and whether the sleep window was open"
assert_eq - "$blockers" "nothing was blocking"

# --- what blocked, by name ------------------------------------------------
swm_netThresholdKB=5
tick 400; swm_cycle
read -r ts state timer kbs win blockers <<<"$(tail -1 "$T")"
assert_eq blocked "$state" "a busy network shows as blocked"
assert_eq network "$blockers" "and is named, so the report can rank causes"
swm_netThresholdKB=""

# --- outside the window is recorded, not discarded ------------------------
# The best suggestion the report can make is "your window is in the wrong
# place", and that is only computable from data outside the window. Recording
# in-window only would blind it permanently.
swm_sleepWindows="23:00-01:00"        # harness local time is 02:00
tick 10; swm_cycle
read -r ts state timer kbs win blockers <<<"$(tail -1 "$T")"
assert_eq 0 "$win" "a cycle outside the sleep window is still recorded"
assert_eq schedule "$blockers" "with the schedule named as the reason"
swm_sleepWindows=""

# --- the buffer is bounded ------------------------------------------------
: >"$T"
for i in $(seq 40 -1 1); do printf '%s counting 5 10 1 -\n' $((NOW - i * 60)); done >>"$T"   # oldest first, as a real trace appends
SWM_TRACE_MAX=20 swm_trace_trim
assert_rc 0 "the ring buffer is trimmed to its bound" test "$(wc -l <"$T" | tr -d ' ')" -le 21
assert_rc 0 "and keeps the newest entries" grep -q "^$((NOW - 60)) " "$T"

# The buffer is only flushed when the daemon stops, so anything trimmed before
# then is lost. It must therefore hold the longest period the Report tab can
# show, or a server that runs for days shows nights it slept through as gaps.
# Both limits are read from their defaults, not from this test's environment.
max=$(env -u SWM_TRACE_MAX bash -c 'SWM_LIB=1 source "$1"; echo "$SWM_TRACE_MAX"' _ "$DAEMON")
keep=$(env -u SWM_TRACE_KEEP bash -c 'SWM_LIB=1 source "$1"; echo "$SWM_TRACE_KEEP"' _ "$DAEMON")
RDATA="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/include/reportdata.php"
days=$(sed -n 's/.*if (\$days > \([0-9][0-9]*\)) \$days = .*/\1/p' "$RDATA")
assert_rc 0 "the report's longest period is found" test -n "$days"
assert_rc 0 "the RAM buffer holds the report's longest period plus a day ($max lines, $days days)" \
  test "$max" -ge $(( (days + 1) * 1440 ))
assert_rc 0 "and flash keeps at least that period too" test "$keep" -ge $(( days * 86400 ))

# --- flushing to flash, without duplicating -------------------------------
: >"$T"
printf '%s counting 5 10 1 -\n' 1786600100 1786600160 >>"$T"
swm_trace_flush
F="$SWM_HISTORY/trace.log"
assert_rc 0 "the trace is flushed to persistent storage" test -f "$F"
assert_eq 2 "$(wc -l <"$F" | tr -d ' ')" "every line is written once"
swm_trace_flush
assert_eq 2 "$(wc -l <"$F" | tr -d ' ')" "flushing again does not duplicate what was already saved"

printf '%s counting 4 10 1 -\n' 1786600220 >>"$T"
swm_trace_flush
assert_eq 3 "$(wc -l <"$F" | tr -d ' ')" "only what is new gets appended"

# --- old history is rotated out -------------------------------------------
printf '%s counting 5 10 1 -\n' 1000000000 >>"$F"     # far in the past
NOW=1786600300 swm_trace_flush
assert_rc 1 "entries older than the retention window are dropped" grep -q "^1000000000 " "$F"

# --- the two moments the buffer would otherwise be lost --------------------
# A suspend keeps RAM, so sleeping is safe. A stop or a shutdown is not: the
# stop path allows the daemon a couple of minutes to finish a pre-sleep
# pipeline, and a machine being powered off may not wait that long.
rm -rf "$SWM_HISTORY"; : >"$T"
printf '%s counting 5 10 1 -\n' 1786700000 >>"$T"
SWM_SLEEP_PID= swm_request_stop >/dev/null 2>&1
assert_rc 0 "stopping the daemon persists the history first" grep -q '^1786700000 ' "$SWM_HISTORY/trace.log"

rm -rf "$SWM_HISTORY"; : >"$T"; : >"$SWM_RUN/.flushmark"
printf '%s counting 5 10 1 -\n' 1786700100 >>"$T"
SWM_STOP=0                         # independent shutdown scenario
swm_service=2
stub poweroff <<'EOF'
#!/bin/bash
exit 0
EOF
swm_do_suspend >/dev/null 2>&1
assert_rc 0 "shutting down persists it before the power goes" grep -q '^1786700100 ' "$SWM_HISTORY/trace.log"
swm_service=1

# --- a sleep is a hole in the trace, so it has to be marked ----------------
# No cycles run while suspended. A stopped daemon, a reboot, a crash and a
# perfect night's sleep all leave the same shaped hole, and those are exactly
# the readings somebody most needs told apart.
swm_notify() { :; }
rm -rf "$SWM_HISTORY"; : >"$T"
swm_service=1
NOW=1786800000
swm_do_suspend >/dev/null 2>&1
assert_rc 0 "a completed sleep is marked where the cycles stop" grep -q ' slept ' "$T"
assert_rc 0 "and again where they start" grep -q ' woke ' "$T"
assert_eq "$NOW" "$(awk '/ slept /{print $1}' "$T")" "the sleep is stamped when it began, not when it ended"

# A refused suspend must leave neither mark. One without the other reads as a
# sleep that never ended, and the report would draw it as one.
: >"$T"
SWM_SYS="$TMP/no-such-sys" swm_do_suspend >/dev/null 2>&1
assert_eq 0 "$(grep -c ' slept ' "$T" | tr -d ' ')" "a suspend the kernel refused is not recorded as sleep"

finish
