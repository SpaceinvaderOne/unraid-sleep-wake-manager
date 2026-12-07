#!/bin/bash
# Energy accounting: each completed sleep adds its measured duration to a
# running total on flash, and implausible values are discarded rather than
# inflating what we tell the user they saved.
source "$(dirname "$0")/harness.sh"
DAEMON="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake"
export SWM_RUN="$TMP/run" SWM_SAVINGS="$TMP/savings.cfg"
mkdir -p "$SWM_RUN"
SWM_LIB=1 source "$DAEMON"; swm_defaults

g() { grep -m1 "^$1=" "$SWM_SAVINGS" 2>/dev/null | cut -d'"' -f2; }

# a normal two-hour sleep
swm_now() { echo 100000; }; echo 92800 > "$SWM_RUN/sleep.start"   # 7200s earlier
swm_record_sleep
assert_eq 7200 "$(g sleptSeconds)" "a two-hour sleep is recorded"
assert_eq 92800 "$(g since)" "since is the first sleep's start"
assert_rc 1 "marker is consumed" test -f "$SWM_RUN/sleep.start"

# a second sleep accumulates
swm_now() { echo 200000; }; echo 196400 > "$SWM_RUN/sleep.start"  # 3600s
swm_record_sleep
assert_eq 10800 "$(g sleptSeconds)" "totals accumulate across sleeps"
assert_eq 92800 "$(g since)" "since is not moved by later sleeps"

# clock moved backwards during suspend -> discard, do not corrupt the total
echo 300000 > "$SWM_RUN/sleep.start"; swm_now() { echo 200000; }
swm_record_sleep
assert_eq 10800 "$(g sleptSeconds)" "negative duration is ignored"

# implausibly long gap (over 30 days) -> discard
swm_now() { echo 999999999; }; echo 1 > "$SWM_RUN/sleep.start"
swm_record_sleep
assert_eq 10800 "$(g sleptSeconds)" "absurd duration is ignored"

# too short to be a real sleep cycle
swm_now() { echo 400000; }; echo 399970 > "$SWM_RUN/sleep.start"
swm_record_sleep
assert_eq 10800 "$(g sleptSeconds)" "sub-minute blip is ignored"

# no marker at all (e.g. woken without our suspend) -> no change, no error
assert_rc 0 "missing marker is harmless" swm_record_sleep
assert_eq 10800 "$(g sleptSeconds)" "total unchanged with no marker"
finish
