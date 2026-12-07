#!/bin/bash
# What the Status tab needs in order to answer "why didn't it sleep?".
# Blocked minutes alone cannot answer it: seven scattered blocking minutes in an
# hour is up to seven separate interruptions, each discarding a whole countdown.
# So these cover interruptions and how far the countdown actually got.
source "$(dirname "$0")/harness.sh"
DAEMON="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake"
export SWM_RUN="$TMP/run" SWM_PROC="$TMP/proc" SWM_DISKS_INI="$TMP/disks.ini" SWM_SYS="$TMP/sys"
export SWM_CFG="$TMP/swm.cfg"
mkdir -p "$SWM_RUN" "$SWM_PROC/net" "$SWM_SYS/power"
printf 'service="1"\n' >"$SWM_CFG"
SWM_LIB=1 source "$DAEMON"; swm_defaults
export TZ=UTC
NOW=200000
swm_now() { echo $NOW; }
swm_localtime() { echo "3 02 00"; }

# quiet world: nothing configured, so nothing blocks unless a test asks for it
swm_checkArray=no; swm_checkPoolList=""; swm_netThresholdKB=""; swm_checkSSH=no
swm_checkTTY=no; swm_checkSMB=no; swm_checkMover=no; swm_vmMode=ignore
swm_idleMinutes=10
printf 'mdState=STARTED\nmdResync=0\n' >"$SWM_PROC/mdstat"
F="$SWM_RUN/blockers.csv"

get() { swm_stats_get "$1" "$F"; }

# --- the countdown getting part-way and being knocked back ----------------
SWM_TIMER=10
swm_cycle; swm_cycle; swm_cycle          # 10 -> 7, so three minutes of progress
assert_eq 3 "$(get best)" "best records how far the countdown got"
assert_eq 0 "$(get resets)" "no interruption yet"

# an activity check fires: the countdown restarts
swm_pingHosts="192.0.2.9"
stub ping <<'EOF'
#!/bin/bash
exit 0
EOF
swm_cycle
assert_eq 10 "$SWM_TIMER" "activity resets the countdown"
assert_eq 1 "$(get resets)" "the restart is counted"
assert_eq 1 "$(get r_hosts)" "the restart is attributed to the check that caused it"
assert_eq 3 "$(get best)" "best survives the restart"

# --- a shorter run afterwards must not lower best -------------------------
swm_pingHosts=""
swm_cycle
assert_eq 3 "$(get best)" "a later, shorter run does not lower best"

# --- a gate freezes rather than restarts, so it is not an interruption -----
swm_inhibit_set 0
swm_cycle
assert_eq 1 "$(get resets)" "a frozen gate is not a countdown restart"
swm_inhibit_release

# --- the most recent restart is recorded for the line under the timer -----
swm_pingHosts="192.0.2.9"
swm_cycle
assert_rc 0 "lastreset is written" test -f "$SWM_RUN/lastreset"
read -r lr_when lr_name lr_why <"$SWM_RUN/lastreset"
assert_eq "$NOW" "$lr_when" "lastreset carries when it happened"
assert_eq hosts "$lr_name" "lastreset carries which check"
assert_rc 0 "lastreset carries the reason text" test -n "$lr_why"
swm_pingHosts=""

# --- a settings change clears counts gathered under different settings ----
# Counts gathered under the old settings genuinely do not apply afterwards.
printf 'service="1"\nidleMinutes="9"\n' >"$SWM_CFG"
swm_cycle
assert_eq 0 "$(get resets)" "a settings change clears the interruption counts"

finish
