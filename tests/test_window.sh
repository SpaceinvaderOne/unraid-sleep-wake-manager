#!/bin/bash
# "Sleep is not permitted right now" leaves the obvious question unanswered:
# then when? These cover the answer - when the window next opens, or when the
# one we are standing in closes.
source "$(dirname "$0")/harness.sh"
DAEMON="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake"
SWM_LIB=1 source "$DAEMON"; swm_defaults
export TZ=UTC

# Wednesday 12 August 2026, 14:00 UTC
NOW=$(date -u -d '2026-08-12 14:00:00' +%s 2>/dev/null || date -u -j -f '%Y-%m-%d %H:%M:%S' '2026-08-12 14:00:00' +%s)
swm_now() { echo $NOW; }
at() { date -u -d "@$1" +'%a %H:%M' 2>/dev/null || date -u -r "$1" +'%a %H:%M'; }

# --- no windows means always, so there is nothing to report ---------------
swm_sleepWindows=""
assert_eq always "$(swm_window_next)" "no windows configured reports always"

# --- outside the window: when does it open? -------------------------------
swm_sleepWindows="23:00-10:00"
read -r state when <<<"$(swm_window_next)"
assert_eq shut "$state" "14:00 is outside a 23:00-10:00 window"
assert_eq "Wed 23:00" "$(at "$when")" "and it opens at 23:00 tonight"

# --- inside the window: when does it close? -------------------------------
NOW=$(date -u -d '2026-08-13 02:00:00' +%s 2>/dev/null || date -u -j -f '%Y-%m-%d %H:%M:%S' '2026-08-13 02:00:00' +%s)
read -r state when <<<"$(swm_window_next)"
assert_eq open "$state" "02:00 is inside a window that wrapped midnight"
assert_eq "Thu 10:00" "$(at "$when")" "and it closes at 10:00"

# --- a window restricted to certain days ----------------------------------
# Wednesday 14:00, window only on Saturday and Sunday
NOW=$(date -u -d '2026-08-12 14:00:00' +%s 2>/dev/null || date -u -j -f '%Y-%m-%d %H:%M:%S' '2026-08-12 14:00:00' +%s)
swm_sleepWindows="01:00-06:00@0.6"
read -r state when <<<"$(swm_window_next)"
assert_eq shut "$state" "a weekend-only window is shut midweek"
assert_eq "Sat 01:00" "$(at "$when")" "and opens on the next Saturday"

# --- the global day list also gates it -------------------------------------
swm_sleepWindows="23:00-10:00"
swm_sleepDays="5,6"                       # Friday and Saturday only
read -r state when <<<"$(swm_window_next)"
assert_eq shut "$state" "a day the schedule excludes is shut"
# A window belongs to the day it starts on, so a Friday window opens Friday
# night and runs into Saturday morning. It does not grant Friday morning.
assert_eq "Fri 23:00" "$(at "$when")" "and opens on the evening of the next included day"
swm_sleepDays="0,1,2,3,4,5,6"

# --- two windows in a day: the nearer one wins -----------------------------
swm_sleepWindows="02:00-04:00,18:00-20:00"
read -r state when <<<"$(swm_window_next)"
assert_eq shut "$state" "14:00 sits between two windows"
assert_eq "Wed 18:00" "$(at "$when")" "and the next one today is the answer"

# --- an unparseable window is skipped, not honoured ------------------------
swm_sleepWindows="notatime-09:00,18:00-20:00"
read -r state when <<<"$(swm_window_next)"
assert_eq "Wed 18:00" "$(at "$when")" "a malformed window is ignored rather than guessed at"

finish
