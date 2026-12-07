#!/bin/bash
# The switch-over: a server asleep in a sleep window is woken by its own RTC
# alarm one idle-time before a shutdown window opens, so the ordinary
# countdown shuts it down on time. Nothing here is a new pipeline: one more
# alarm candidate, a hold inside the lead, and a wake that skips the settling
# inhibit. If the wake is misread the shutdown is later, never earlier.
source "$(dirname "$0")/harness.sh"
DAEMON="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake"
export SWM_RUN="$TMP/run" SWM_PROC="$TMP/proc" SWM_DISKS_INI="$TMP/disks.ini" SWM_SYS="$TMP/sys"
export SWM_SAVINGS="$TMP/savings.cfg" SWM_HISTORY="$TMP/history" SWM_LOCK="$TMP/lck"
mkdir -p "$SWM_RUN" "$SWM_PROC/net" "$SWM_SYS/power"
: >"$SWM_RUN/vms.paused"; : >"$SWM_RUN/vms.stopped"
SWM_LIB=1 source "$DAEMON"; swm_defaults
SWM_DAEMON=1
export TZ=UTC
for t in rtcwake ethtool virsh docker sdspin smbstatus lsof; do stub "$t" <<'EOF'
#!/bin/bash
exit 0
EOF
done
stub zpool <<'EOF'
#!/bin/bash
echo "all pools are healthy"
EOF
stub pgrep <<'EOF'
#!/bin/bash
exit 1
EOF
printf 'mdState=STARTED\nmdResync=0\n' >"$SWM_PROC/mdstat"

# A quiet world with the clock under our control, both evaluators reading it.
swm_checkArray=no; swm_checkPoolList=""; swm_netThresholdKB=""; swm_checkSSH=no; swm_checkTTY=no
swm_checkSMB=no; swm_checkMover=no; swm_vmMode=ignore; swm_gpuFix=no; swm_autoneg=no; swm_dhcpRenew=no
swm_healthCheck=no; swm_holdoff=10; swm_minSleep=15; swm_maxSleepHours=24; swm_service=1; swm_idleMinutes=30
swm_sleepDays="0,1,2,3,4,5,6"; swm_wakeTimes="09:00=morning"
swm_sleepWindows="06:00-23:00/idle15,23:00-06:00/shutdown/idle10"
at() { date -u -d "2026-08-12 $1:00" +%s 2>/dev/null || date -u -j -f '%Y-%m-%d %H:%M:%S' "2026-08-12 $1:00" +%s; }
hm() { date -u -d "@$1" +%H:%M 2>/dev/null || date -u -r "$1" +%H:%M; }
NOW=$(at 18:15)
swm_now() { echo $NOW; }
swm_localtime() { date -u -d "@$NOW" +'%w %H %M' 2>/dev/null || date -u -r "$NOW" +'%w %H %M'; }
NOTES=""; swm_notify() { NOTES="$NOTES|$1"; }
swm_restart_containers() { :; }
swm_health_check() { :; }
swm_wol_relay() { :; }
swm_set_wol() { :; }

# --- 1: the alarm candidate --------------------------------------------------
swm_window_now
read -r when label <<<"$(SWM_EXEC_ACTION=sleep swm_wake_deadline)"
assert_eq "22:50 ,switchover" "$(hm "$when") $label" "suspending at 18:15 arms 22:50: the boundary minus the shutdown window's 10 min idle"
read -r when label <<<"$(SWM_EXEC_ACTION=shutdown swm_wake_deadline)"
assert_eq "09:00 morning" "$(hm "$when") $label" "a power-off arms the 9am wake time instead, never the switch-over"
read -r when label <<<"$(swm_wake_deadline)"
assert_eq "22:50 ,switchover" "$(hm "$when") $label" "with no action given, the window in force (sleep) decides: the status line shows the switch-over"
NOW=$(at 22:55)
read -r when label <<<"$(SWM_EXEC_ACTION=sleep swm_wake_deadline)"
assert_eq "23:00 ,switchover" "$(hm "$when") $label" "inside the lead the boundary itself is the moment to be awake"
NOW=$(at 23:30); swm_window_now
read -r when label <<<"$(swm_wake_deadline)"
assert_eq "09:00 morning" "$(hm "$when") $label" "inside the shutdown window nothing sleeps, so no switch-over is offered"

# --- 2: the countdown near the boundary --------------------------------------
NOW=$(at 22:35); SWM_TIMER=0; swm_cycle
assert_eq sleep "$SWM_ACTION" "idle at 22:35: still worth a 15 minute sleep before the 22:50 alarm"
NOW=$(at 22:45); SWM_TIMER=0; swm_cycle
assert_eq wait "$SWM_ACTION" "idle at 22:45: the alarm is 5 minutes off, under the minimum useful sleep"
NOW=$(at 22:52); SWM_TIMER=0; swm_cycle
assert_eq wait "$SWM_ACTION" "inside the lead the countdown ending does not suspend"
assert_eq "shutting down at 23:00 instead of sleeping now" "$SWM_HOLD" "and the hold says why"
grep -q '"hold":"shutting down at 23:00' "$SWM_RUN/status.json"; assert_rc 0 "status.json carries the hold" test $? -eq 0
grep -q '"nextWakeLabel":",switchover"' "$SWM_RUN/status.json"; assert_rc 0 "and names the switch-over as the next wake" test $? -eq 0
NOW=$(at 23:00); SWM_TIMER=0; swm_cycle
assert_eq "sleep|shutdown" "$SWM_ACTION|$SWM_WIN_ACTION" "at 23:00 the go signal fires and the window's action is shutdown"

# --- 3: the wake that skips the settling period -----------------------------
NOW=$(at 22:50)
printf '%s %s\n' "$NOW" "$SWM_SWITCHOVER_LABEL" >"$SWM_RUN/last.alarm"
rm -f "$SWM_RUN/inhibit"; NOTES=""
swm_post_wake
assert_eq 1 "$SWM_SWITCHOVER_WAKE" "the switch-over alarm is recognised"
assert_eq 10 "$SWM_SWITCHOVER_TIMER" "and the countdown is the ten minutes until the window opens"
assert_rc 1 "no settling inhibit was set" test -f "$SWM_RUN/inhibit"
assert_eq "|Woke to shut down" "$NOTES" "the notification says what this wake is"
assert_rc 0 "history says so too" grep -q 'wake (to shut down)' "$SWM_RUN/history.log"
swm_timer_after_wake
assert_eq 10 "$SWM_TIMER" "the main loop takes the switch-over countdown"
assert_eq "" "$SWM_SWITCHOVER_WAKE" "and the flag is spent"
swm_timer_after_wake
assert_eq 15 "$SWM_TIMER" "an ordinary wake at 22:50 gets the sleep window's own idle"

printf '%s %s\n' "$NOW" "$SWM_SAFETY_LABEL" >"$SWM_RUN/last.alarm"; NOTES=""
swm_post_wake
assert_eq "" "$SWM_SWITCHOVER_WAKE" "the safety net is not a switch-over"
assert_rc 0 "so the settling inhibit is set as always" test -f "$SWM_RUN/inhibit"
assert_eq "|Server woke up" "$NOTES" "and the ordinary notification goes out"
rm -f "$SWM_RUN/inhibit"

rm -f "$SWM_RUN/last.alarm"; NOTES=""
swm_post_wake
assert_eq "" "$SWM_SWITCHOVER_WAKE" "a power-button wake is not a switch-over"
assert_rc 0 "and gets its settling inhibit" test -f "$SWM_RUN/inhibit"
rm -f "$SWM_RUN/inhibit"

NOW=$(at 23:00); printf '%s %s\n' "$NOW" "$SWM_SWITCHOVER_LABEL" >"$SWM_RUN/last.alarm"
swm_post_wake
assert_eq "1|0" "$SWM_SWITCHOVER_WAKE|$SWM_SWITCHOVER_TIMER" "woken as the window opens: the countdown is already over"
SWM_SWITCHOVER_WAKE=""

# --- 5: no daemon, no switch-over ----------------------------------------
# A one-shot sleep (the web button or a desktop request with the daemon
# stopped) runs in a process that exits after the wake. Waking it early would
# leave the server on all night with nobody to shut it down.
SWM_DAEMON=""; rm -f "$SWM_LOCK"
NOW=$(at 18:15); swm_window_now
read -r when label <<<"$(SWM_EXEC_ACTION=sleep swm_wake_deadline)"
assert_eq "09:00 morning" "$(hm "$when") $label" "with no daemon the switch-over is not armed"
NOW=$(at 22:50); printf '%s %s\n' "$NOW" "$SWM_SWITCHOVER_LABEL" >"$SWM_RUN/last.alarm"; rm -f "$SWM_RUN/inhibit"; NOTES=""
swm_post_wake
assert_eq "" "$SWM_SWITCHOVER_WAKE" "a one-shot process never treats a wake as a switch-over"
assert_rc 0 "and keeps the settling inhibit" test -f "$SWM_RUN/inhibit"
assert_eq "|Server woke up" "$NOTES" "with the ordinary notification"
rm -f "$SWM_RUN/inhibit"
echo $$ >"$SWM_LOCK"     # a live daemon elsewhere: a manual sleep still arms it
NOW=$(at 18:15); swm_window_now
read -r when label <<<"$(SWM_EXEC_ACTION=sleep swm_wake_deadline)"
assert_eq "22:50 ,switchover" "$(hm "$when") $label" "with a daemon running, a manual sleep arms the switch-over for it"
rm -f "$SWM_LOCK"; SWM_DAEMON=1

# --- status.json names the action, the idle in force and what comes next ----
NOW=$(at 18:15); SWM_TIMER=3; swm_cycle
grep -q '"action":"sleep"' "$SWM_RUN/status.json"; assert_rc 0 "status.json: action in force" test $? -eq 0
grep -q '"windowIdle":15' "$SWM_RUN/status.json"; assert_rc 0 "status.json: the window's idle" test $? -eq 0
grep -q '"windowNextAction":"shutdown"' "$SWM_RUN/status.json"; assert_rc 0 "status.json: what the next boundary brings" test $? -eq 0
NOW=$(at 23:30); SWM_TIMER=3; swm_cycle
grep -q '"action":"shutdown"' "$SWM_RUN/status.json"; assert_rc 0 "inside the shutdown window the action is shutdown" test $? -eq 0
grep -q '"windowNextAction":"sleep"' "$SWM_RUN/status.json"; assert_rc 0 "and the sleep window is what comes next" test $? -eq 0
swm_sleepWindows="06:00-22:00,23:00-06:00/shutdown"; NOW=$(at 22:30); SWM_TIMER=3; swm_cycle
grep -q '"action":"none"' "$SWM_RUN/status.json"; assert_rc 0 "in a gap the action is none" test $? -eq 0
swm_sleepWindows="06:00-23:00/idle15,23:00-06:00/shutdown/idle10"

# --- the "best" quiet stretch is measured against the window's own idle -----
# A window that sets its own idle (here /idle15) must not have its progress
# measured against the global 30. blockers.csv's "best" field is reset first
# so an earlier cycle's higher progress in this same run cannot mask a wrong
# result: measured against the global idle, progress would land on 18, not 3.
rm -f "$SWM_RUN/blockers.csv"
NOW=$(at 18:15); SWM_TIMER=13; swm_cycle
best=$(grep -oE '(^| )best=[0-9]+' "$SWM_RUN/blockers.csv" | tail -1 | sed 's/.*=//')
assert_eq 3 "$best" "progress is measured against the window's own 15 min idle (12 min counted down = 3 done), not the global 30"

# --- 4: structural -----------------------------------------------------------
assert_eq 1 "$(grep -c '^SWM_SWITCHOVER_LABEL=' "$DAEMON")" "the switch-over label is defined once"
assert_eq 0 "$(grep -c 'swm_pre_sleep)' "$DAEMON")" "swm_pre_sleep is never called without its action"
assert_eq 1 "$(grep -c '^  SWM_DAEMON=1$' "$DAEMON")" "the main loop, and only the main loop, declares itself the daemon"

# --- DST changes must not move the evening shutdown or its alarm -------------
export TZ=Europe/London
local_epoch() { date -d "$1:00" +%s 2>/dev/null || date -j -f '%Y-%m-%d %H:%M:%S' "$1:00" +%s; }
swm_localtime() { date -d "@$NOW" +'%w %H %M' 2>/dev/null || date -r "$NOW" +'%w %H %M'; }
swm_sleepWindows="06:00-23:00/sleep/idle15,23:00-06:00/shutdown/idle10"
swm_wakeTimes=""; swm_maxSleepHours=0
for day in 2026-03-29 2026-10-25; do
  NOW=$(local_epoch "$day 21:30"); swm_window_now
  read -r so lead <<<"$(swm_switchover_next)"
  assert_eq "$(local_epoch "$day 23:00")|10" "$so|$lead" "$day: switch-over uses local 23:00"
  read -r when label <<<"$(SWM_EXEC_ACTION=sleep swm_wake_deadline)"
  assert_eq "$(local_epoch "$day 22:50")|,switchover" "$when|$label" "$day: alarm is ten real minutes before shutdown"
  NOW=$(local_epoch "$day 22:50")
  printf '%s %s\n' "$NOW" "$SWM_SWITCHOVER_LABEL" >"$SWM_RUN/last.alarm"
  swm_post_wake
  assert_eq "1|10" "$SWM_SWITCHOVER_WAKE|$SWM_SWITCHOVER_TIMER" "$day: wake retains ten minutes, not an early zero countdown"
  swm_timer_after_wake
  assert_eq 10 "$SWM_TIMER" "$day: countdown after wake is ten minutes"
done
# Both occurrences of a repeated shutdown window are real boundaries.
utc_epoch() { date -u -d "$1:00" +%s 2>/dev/null || date -u -j -f '%Y-%m-%d %H:%M:%S' "$1:00" +%s; }
swm_sleepWindows="00:00-01:15/sleep,01:15-01:45/shutdown/idle10,01:45-23:00/sleep"
for before in '2026-10-25 00:00' '2026-10-25 01:00'; do
  NOW=$(utc_epoch "$before")
  read -r so lead <<<"$(swm_switchover_next)"
  assert_eq "$((NOW + 900))|10" "$so|$lead" "fold $before: next shutdown is this occurrence's 01:15"
  swm_window_now
  read -r when label <<<"$(SWM_EXEC_ACTION=sleep swm_wake_deadline)"
  assert_eq "$((NOW + 300))|,switchover" "$when|$label" "fold $before: alarm precedes the correct occurrence"
done
# A start inside the missing hour becomes open at the actual clock jump.
swm_sleepWindows="00:00-01:15/sleep,01:15-03:00/shutdown/idle10"
NOW=$(utc_epoch '2026-03-29 00:30')
read -r so lead <<<"$(swm_switchover_next)"
assert_eq "$(utc_epoch '2026-03-29 01:00')|10" "$so|$lead" "gap: switch-over is the jump, not a normalised 02:15"
swm_window_now
read -r when label <<<"$(SWM_EXEC_ACTION=sleep swm_wake_deadline)"
assert_eq "$(utc_epoch '2026-03-29 00:50')|,switchover" "$when|$label" "gap: alarm is ten elapsed minutes before jump"
export TZ=UTC

# At midnight an earlier configured window controls overlapping overnight
# shutdown idle/wake options, including when a conflicting span precedes it.
NOW=$(utc_epoch '2026-11-16 22:30')
swm_sleepWindows="00:00-03:00/shutdown/idle60/nowake,23:00-02:00/shutdown/idle5,22:00-00:00/sleep"
assert_eq "" "$(swm_switchover_next)" "first configured midnight window opts out despite overnight wake flag"
swm_sleepWindows="00:00-03:00/shutdown/idle60,23:00-02:00/shutdown/idle5,22:00-00:00/sleep"
assert_eq "$(utc_epoch '2026-11-17 00:00') 60" "$(swm_switchover_next)" "switch-over lead takes first configured midnight idle"

finish
