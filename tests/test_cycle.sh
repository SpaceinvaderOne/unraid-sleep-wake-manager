#!/bin/bash
source "$(dirname "$0")/harness.sh"
DAEMON="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake"
export SWM_RUN="$TMP/run" SWM_PROC="$TMP/proc" SWM_DISKS_INI="$TMP/disks.ini" SWM_SYS="$TMP/sys"
mkdir -p "$SWM_RUN" "$SWM_PROC/net" "$SWM_SYS/power"
SWM_LIB=1 source "$DAEMON"; swm_defaults
export TZ=UTC
swm_now() { echo 200000; }
swm_localtime() { echo "3 02 00"; }

# Minimal quiet world: no disks configured, all monitors off/quiet, no VMs
swm_checkArray=no; swm_checkPoolList=""; swm_netThresholdKB=""; swm_checkSSH=no; swm_checkTTY=no
swm_checkSMB=no; swm_checkMover=no; swm_vmMode=ignore; swm_idleMinutes=2
echo 'mdState=STARTED
mdResync=0' >"$SWM_PROC/mdstat"

SWM_TIMER=2
swm_cycle; assert_eq wait "$SWM_ACTION" "cycle 1: counting"; assert_eq 1 "$SWM_TIMER" "timer decremented"
swm_cycle; assert_eq wait "$SWM_ACTION" "cycle 2: counting"
swm_cycle; assert_eq sleep "$SWM_ACTION" "timer expired -> sleep"

grep -q '"state":"counting"' "$SWM_RUN/status.json"; assert_rc 0 "status has state" test $? -eq 0
grep -q '"name":"parity"' "$SWM_RUN/status.json"; assert_rc 0 "status lists checks" test $? -eq 0

# a closed gate freezes (not resets) the timer
SWM_TIMER=1
swm_inhibit_set 0
swm_cycle; assert_eq wait "$SWM_ACTION" "gate blocks"; assert_eq 1 "$SWM_TIMER" "timer frozen"
grep -q '"state":"blocked"' "$SWM_RUN/status.json"; assert_rc 0 "blocked state reported" test $? -eq 0
swm_inhibit_release

# activity resets the timer
swm_processList="rclone"
stub pgrep <<'EOF'
#!/bin/bash
echo 1; exit 0
EOF
SWM_TIMER=0
swm_cycle; assert_eq wait "$SWM_ACTION" "gate from process"; assert_eq 0 "$SWM_TIMER" "frozen by process gate"
swm_processList=""
stub pgrep <<'EOF'
#!/bin/bash
exit 1
EOF

# min useful sleep: wake in 10 min < minSleep 15 -> stay awake. swm_now=200000
# is 07:33:20 UTC, so 07:43 is 10 minutes away (swm_next_wake works in real
# calendar time - see the DST cases in test_schedule.sh)
swm_wakeTimes="07:43="; swm_minSleep=15; SWM_TIMER=0
swm_cycle; assert_eq wait "$SWM_ACTION" "too close to wake -> no sleep"
swm_minSleep=5
SWM_TIMER=0
swm_cycle; assert_eq sleep "$SWM_ACTION" "far enough -> sleep"

# a quote in a wake label must not break status.json (nextWakeLabel is JSON-escaped)
swm_wakeTimes='07:00=my"label'; SWM_TIMER=0
swm_cycle
grep -q 'my\\"label' "$SWM_RUN/status.json"; assert_rc 0 "status.json escapes a quoted wake label" test $? -eq 0

# with no user wake time, status must still report the safety-net deadline
# (swm_write_status sources nextWake from swm_wake_deadline, not swm_next_wake)
# so the Status tab has something to show even when nothing is scheduled
swm_wakeTimes=""; swm_maxSleepHours=24; SWM_TIMER=0
swm_cycle
grep -q '"nextWake":"'"$((200000 + 24*3600))"'"' "$SWM_RUN/status.json"; assert_rc 0 "status.json reports the safety-net wake time" test $? -eq 0
grep -q '"nextWakeLabel":",safety"' "$SWM_RUN/status.json"; assert_rc 0 "status.json labels it with the internal safety sentinel" test $? -eq 0

# a user's own wake time literally labelled "safety" must never be mistaken
# for the internal fallback sentinel above (SWM_SAFETY_LABEL embeds a "," a
# real wake-label entry can never contain)
swm_wakeTimes="02:05=safety"; swm_maxSleepHours=24; SWM_TIMER=0
swm_cycle
grep -q '"nextWakeLabel":"safety"' "$SWM_RUN/status.json"; assert_rc 0 "a user's own 'safety' label is reported exactly as typed" test $? -eq 0
grep -q '"nextWakeLabel":",safety"' "$SWM_RUN/status.json"; assert_rc 1 "a user's own 'safety' label never reads as the internal sentinel" test $? -eq 0
swm_wakeTimes=""

# the plugin should be able to answer "why didn't it sleep?"
rm -f "$SWM_RUN/blockers.csv"
swm_processList="rclone"
stub pgrep <<'EOF'
#!/bin/bash
echo 1; exit 0
EOF
swm_cycle; swm_cycle
c=$(grep -o 'process=[0-9]*' "$SWM_RUN/blockers.csv" | cut -d= -f2)
assert_eq 2 "$c" "a blocking gate is counted each cycle"
# "eligible" is the denominator: minutes when sleep was actually POSSIBLE.
# Being outside the schedule, or inhibited by hand, is the user saying "not
# yet" rather than something keeping the server awake.
cyc=$(grep -o 'eligible=[0-9]*' "$SWM_RUN/blockers.csv" | cut -d= -f2)
assert_eq 2 "$cyc" "minutes when sleep was permitted are counted"
swm_processList=""
stub pgrep <<'EOF'
#!/bin/bash
exit 1
EOF
swm_cycle
c=$(grep -o 'process=[0-9]*' "$SWM_RUN/blockers.csv" | cut -d= -f2)
assert_eq 2 "$c" "a check that stops blocking stops being counted"

# octal guard: a hand-edited blockers.csv can carry a
# leading-zero value; bare arithmetic on "08"/"09" is a fatal bash error
# ("value too great for base"), not just an odd parse
printf 'start=%s cfg=%s eligible=08 hosts=09\n' "$(swm_now)" "$(swm_stats_stamp)" >"$SWM_RUN/blockers.csv"
SWM_BLOCKING_NAMES=""
assert_rc 0 "swm_record_blockers survives a leading-zero csv value" swm_record_blockers
cyc=$(grep -o 'eligible=[0-9]*' "$SWM_RUN/blockers.csv" | cut -d= -f2)
assert_eq 9 "$cyc" "a leading-zero eligible count reads as decimal 8, then increments"
h=$(grep -o 'hosts=[0-9]*' "$SWM_RUN/blockers.csv" | cut -d= -f2)
assert_eq 9 "$h" "a leading-zero per-check count reads as decimal 9, carried forward"

# anchored grep: an unanchored match could cross into a longer key this name
# is a SUFFIX of (a hypothetical future "vmhosts" key satisfies an unanchored
# search for "hosts=")
printf 'cycles=5 vmhosts=77\n' >"$SWM_RUN/blockers.csv"
SWM_BLOCKING_NAMES=""
swm_record_blockers
assert_eq "" "$(grep -o 'hosts=[0-9]*' "$SWM_RUN/blockers.csv")" "a suffix-colliding longer key is never read as this check's count"
# An elapsed countdown with every condition green and no explanation is
# indistinguishable from a plugin that has simply stopped working. When the
# minimum-useful-sleep guard suppresses a sleep, the status must say so.
swm_processList=""; swm_checkArray=no; swm_checkPoolList=""; swm_extraDisks=""
swm_pingHosts=""; swm_checkSMB=no; swm_checkSessions=no; swm_netThresholdKB=""
swm_sleepWindows=""; swm_wakeForTasks=""; swm_maxSleepHours=0
swm_minSleep=15; swm_idleMinutes=1; swm_dryRun=yes
REF_HOLD=1000000
swm_now() { echo "$REF_HOLD"; }
swm_localtime() { echo "1 12 00"; }

# swm_next_wake derives the local date and time from swm_now, so the wake time
# has to be built from the same instant rather than hard-coded
soon=$(date -d "@$((REF_HOLD + 120))" +%H:%M 2>/dev/null || date -r $((REF_HOLD + 120)) +%H:%M)
far=$(date -d "@$((REF_HOLD + 7200))" +%H:%M 2>/dev/null || date -r $((REF_HOLD + 7200)) +%H:%M)

# a wake time only 2 minutes away, well inside the 15 minute minimum
swm_wakeTimes="$soon=soon"
SWM_TIMER=0
swm_cycle
assert_eq wait "$SWM_ACTION" "a wake that is too close suppresses the sleep"
case $SWM_HOLD in
  *"minimum useful sleep"*) PASS=$((PASS+1)) ;;
  *) FAIL=$((FAIL+1)); echo "  FAIL: the hold reason should explain the minimum useful sleep, got [$SWM_HOLD]" ;;
esac
grep -q '"hold":"[^"]' "$SWM_RUN/status.json"
assert_rc 0 "the hold reason reaches the status the UI polls" test $? -eq 0

# and with a wake far enough out it sleeps, with no hold reason left behind
swm_wakeTimes="$far=later"
SWM_TIMER=0
swm_cycle
assert_eq sleep "$SWM_ACTION" "a wake far enough away still sleeps"
assert_eq "" "$SWM_HOLD" "no hold reason is left behind once it can sleep"

# --- what the "why didn't it sleep" summary counts ---
# The user's question is "why didn't it sleep when it could have?", so minutes
# where sleep was never on the table must not be counted at all. Being outside
# the schedule, or having inhibited it by hand, is the user saying "not yet".
rm -f "$SWM_RUN/blockers.csv"
SWM_BLOCKING_NAMES="schedule,disks,network,"
swm_record_blockers; swm_record_blockers
assert_eq 0 "$(grep -o 'eligible=[0-9]*' "$SWM_RUN/blockers.csv" | cut -d= -f2)" \
  "minutes outside the schedule are not counted as eligible"
assert_eq "" "$(grep -o ' disks=[0-9]*' "$SWM_RUN/blockers.csv")" \
  "and nothing is blamed for them either - sleep was never on the table"

rm -f "$SWM_RUN/blockers.csv"
SWM_BLOCKING_NAMES="inhibit,disks,"
swm_record_blockers
assert_eq 0 "$(grep -o 'eligible=[0-9]*' "$SWM_RUN/blockers.csv" | cut -d= -f2)" \
  "a manual inhibit is the user's decision, not a reason the server stayed awake"

rm -f "$SWM_RUN/blockers.csv"
SWM_BLOCKING_NAMES="disks,smb,"
swm_record_blockers; swm_record_blockers; swm_record_blockers
assert_eq 3 "$(grep -o 'eligible=[0-9]*' "$SWM_RUN/blockers.csv" | cut -d= -f2)" \
  "minutes when sleep was genuinely possible are counted"
assert_eq 3 "$(grep -oE '(^| )disks=[0-9]+' "$SWM_RUN/blockers.csv" | cut -d= -f2)" \
  "and the real reasons are attributed to them"
assert_eq "" "$(grep -o ' schedule=[0-9]*' "$SWM_RUN/blockers.csv")" \
  "the schedule never appears as a reason"

# the window is a rolling 24 hours of WALL-CLOCK time. Counting cycles instead
# would mean a server that sleeps half the day takes two real days to fill a
# "24 hour" window - which would simply be untrue.
was=$(swm_now)
swm_now() { echo $((was + 86401)); }
swm_record_blockers
assert_eq 1 "$(grep -o 'eligible=[0-9]*' "$SWM_RUN/blockers.csv" | cut -d= -f2)" \
  "the window resets after 24 hours of real time"
eval "swm_now() { echo $was; }"

# a settings change invalidates the tally: someone who raises the network limit
# and still sees minutes counted under the previous limit would conclude their
# change had no effect.
# This suite has no config file of its own, so give it one to change.
export SWM_CFG="$TMP/stats.cfg"
printf 'netThresholdKB="100"\n' >"$SWM_CFG"
rm -f "$SWM_RUN/blockers.csv"
SWM_BLOCKING_NAMES="network,"
swm_record_blockers; swm_record_blockers
printf 'netThresholdKB="9999"\n' >>"$SWM_CFG"
swm_record_blockers
assert_eq 1 "$(grep -o 'eligible=[0-9]*' "$SWM_RUN/blockers.csv" | cut -d= -f2)" \
  "changing the settings starts the measurement again"

# and the good-news half: what it actually did, not only what stopped it
swm_record_sleep_stat 3720
swm_record_sleep_stat 1800
assert_eq 2 "$(grep -o 'sleeps=[0-9]*' "$SWM_RUN/blockers.csv" | cut -d= -f2)" "sleeps in the window are counted"
assert_eq 5520 "$(grep -o 'slept=[0-9]*' "$SWM_RUN/blockers.csv" | cut -d= -f2)" "and their total duration"

# --- network pauses the countdown, it does not erase it --------------------
# Resetting on every burst would throw the countdown back to full, so traffic
# repeating faster than the idle timer would make sleep arithmetically
# impossible, forever. Freezing keeps the progress
# already earned, so a burst every ten minutes costs a minute rather than
# fifteen. Sustained traffic still blocks indefinitely, which is correct.
swm_idleMinutes=5
swm_netInterface=eth0; swm_netThresholdKB=100
NOWC=500000; swm_now() { echo $NOWC; }
BC=0
netbump() { NOWC=$((NOWC+60)); BC=$(( BC + $1 * 1024 * 60 )); printf 'eth0: %s 0 0 0 0 0 0 0 0 0\n' "$BC" >"$SWM_PROC/net/dev"; }

rm -f "$SWM_RUN"/net.hist "$SWM_RUN"/net.kbs
SWM_TIMER=5                     # start from full, not from whatever ran before
netbump 0;  swm_cycle           # baseline
netbump 10; swm_cycle
netbump 10; swm_cycle
netbump 10; swm_cycle
before=$SWM_TIMER
assert_rc 0 "quiet traffic lets the countdown advance" test "$before" -lt 5

netbump 5000; swm_cycle         # a burst
assert_eq "$before" "$SWM_TIMER" "a burst freezes the countdown rather than resetting it"
grep -q '"state":"blocked"' "$SWM_RUN/status.json"
assert_rc 0 "and the state says blocked, not waiting" test $? -eq 0

# The three-minute average still contains the burst for the next two cycles, so
# it stays frozen until the window has genuinely cleared - the smoothing and the
# freeze working together, which is the point.
netbump 10; swm_cycle
assert_eq "$before" "$SWM_TIMER" "still frozen while the average still covers the burst"
netbump 10; swm_cycle
netbump 10; swm_cycle
assert_rc 0 "the countdown resumes from where it paused, not from full" test "$SWM_TIMER" -lt "$before"
swm_netThresholdKB=""

# --- the countdown and the action come from the window in force -----------
swm_inhibit_release; swm_processList=""; swm_wakeTimes=""; swm_minSleep=5; swm_service=1
stub pgrep <<'EOF'
#!/bin/bash
exit 1
EOF
# The wake-time block above left the clock at exactly 12:00:00, the window's
# own exclusive end - anchor it back inside the window so this test does not
# depend on what an earlier, unrelated block happened to leave behind.
swm_localtime() { echo "1 01 00"; }
swm_sleepWindows="00:00-12:00/shutdown/idle1"
SWM_TIMER=5
swm_cycle
assert_eq 0 "$SWM_TIMER" "a countdown longer than the window's idle is clamped to it, then counts"
assert_eq shutdown "$SWM_WIN_ACTION" "and the window's action is what the main loop will take"
swm_cycle; assert_eq sleep "$SWM_ACTION" "the go signal fires on the next cycle"
swm_sleepWindows=""

finish
