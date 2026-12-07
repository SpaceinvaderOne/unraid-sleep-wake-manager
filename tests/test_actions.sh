#!/bin/bash
# Per-window actions: a sleep window may say what "going down" means for it
# (sleep or shut down), how long its countdown is, and whether a sleeping
# server is woken so a shutdown window can do its job.
source "$(dirname "$0")/harness.sh"
DAEMON="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake"
export SWM_RUN="$TMP/run"; mkdir -p "$SWM_RUN"
SWM_LIB=1 source "$DAEMON"; swm_defaults
export TZ=UTC

# --- swm_window_parse: the token grammar ------------------------------------
# HH:MM-HH:MM[/option...][@d.d]  options: sleep|shutdown, idle<N>, nowake
assert_rc 0 "a plain window parses" swm_window_parse "23:00-06:00"
swm_window_parse "23:00-06:00"
assert_eq "23:00|06:00||||yes" "$SWM_WP_S|$SWM_WP_E|$SWM_WP_DAYS|$SWM_WP_ACTION|$SWM_WP_IDLE|$SWM_WP_WAKE" "plain window: no options, wake on"
swm_window_parse "23:00-06:00/shutdown/idle10@0.6"
assert_eq "23:00|06:00|0.6|shutdown|10|yes" "$SWM_WP_S|$SWM_WP_E|$SWM_WP_DAYS|$SWM_WP_ACTION|$SWM_WP_IDLE|$SWM_WP_WAKE" "action, idle and days all read"
swm_window_parse "23:00-06:00/nowake/shutdown"
assert_eq "shutdown|no" "$SWM_WP_ACTION|$SWM_WP_WAKE" "options in any order"
swm_window_parse "09:00-17:00/idle007"
assert_eq 7 "$SWM_WP_IDLE" "idle is read as base 10"
assert_rc 1 "an unknown option is unparseable" swm_window_parse "23:00-06:00/hibernate"
assert_rc 1 "a duplicate action is unparseable" swm_window_parse "23:00-06:00/sleep/shutdown"
assert_rc 1 "a duplicate idle is unparseable" swm_window_parse "23:00-06:00/idle5/idle6"
assert_rc 1 "idle 0 is out of range" swm_window_parse "23:00-06:00/idle0"
assert_rc 1 "idle 1441 is out of range" swm_window_parse "23:00-06:00/idle1441"
assert_rc 1 "a bare idle with no number is unparseable" swm_window_parse "23:00-06:00/idle"
assert_rc 1 "a bad day list still fails" swm_window_parse "23:00-06:00/sleep@0.6@1"
assert_rc 1 "a bad time still fails" swm_window_parse "25:00-06:00/sleep"
assert_rc 1 "an empty option is unparseable" swm_window_parse "23:00-06:00//sleep"
assert_rc 1 "no dash is not a window" swm_window_parse "23:00/sleep"

# shared grammar corpus - keep in step with the other two suites
assert_rc 0 "corpus: full grammar accepted" swm_window_parse "23:00-06:00/shutdown/idle10@0.6"
assert_rc 0 "corpus: a plain window accepted" swm_window_parse "06:00-23:00"
assert_rc 1 "corpus: a trailing slash after an option is unparseable" swm_window_parse "23:00-06:00/sleep/"
assert_rc 1 "corpus: a bare trailing slash is unparseable" swm_window_parse "23:00-06:00/"
assert_rc 1 "corpus: a doubled slash is unparseable" swm_window_parse "23:00-06:00//sleep"
assert_rc 1 "corpus: an unknown option is unparseable" swm_window_parse "23:00-06:00/hibernate"
assert_rc 1 "corpus: idle 0 is out of range" swm_window_parse "23:00-06:00/idle0"

# --- the default action follows Execute function ----------------------------
swm_service=1; assert_eq sleep "$(swm_default_action)" "mode Sleep defaults to sleep"
swm_service=2; assert_eq shutdown "$(swm_default_action)" "mode Shutdown defaults to shutdown"
swm_service=3; assert_eq sleep "$(swm_default_action)" "Monitor reports sleep as the action it would have taken"
swm_service=1

# --- the label no user can type ---------------------------------------------
assert_eq ",switchover" "$SWM_SWITCHOVER_LABEL" "the switch-over label starts with the comma a wake label can never carry"

# --- swm_window_now: the gate names the window's action and idle ----------
# It runs in the main shell (swm_eval_checks runs gates in a subshell, where
# nothing set inside survives), so swm_cycle can read SWM_WIN_* directly.
swm_localtime() { echo "3 01 30"; }   # Wednesday 01:30
swm_sleepDays="0,1,2,3,4,5,6"; swm_idleMinutes=30
swm_sleepWindows="23:00-06:00/shutdown/idle10"
swm_window_now
assert_eq "yes|shutdown|10|yes" "$SWM_WIN_OPEN|$SWM_WIN_ACTION|$SWM_WIN_IDLE|$SWM_WIN_WAKE" "inside a shutdown window at 01:30"
assert_rc 0 "and the gate passes" swm_gate_schedule
swm_sleepWindows="06:00-23:00/idle15,23:00-06:00/shutdown/idle10"
swm_localtime() { echo "3 12 00"; }
swm_window_now
assert_eq "yes|sleep|15|yes" "$SWM_WIN_OPEN|$SWM_WIN_ACTION|$SWM_WIN_IDLE|$SWM_WIN_WAKE" "the day window sleeps with its own idle"
swm_sleepWindows="06:00-23:00"
swm_window_now
assert_eq "yes|sleep|30" "$SWM_WIN_OPEN|$SWM_WIN_ACTION|$SWM_WIN_IDLE" "no options: default action, global idle"
swm_service=2; swm_window_now
assert_eq shutdown "$SWM_WIN_ACTION" "the default action follows Execute function"
swm_service=1
swm_localtime() { echo "3 04 00"; }
swm_window_now
assert_eq "no|sleep|30" "$SWM_WIN_OPEN|$SWM_WIN_ACTION|$SWM_WIN_IDLE" "outside every window: shut, defaults reported"
assert_rc 1 "and the gate fails" swm_gate_schedule
assert_eq "outside allowed windows 06:00-23:00" "$(swm_gate_schedule)" "with the reason it always gave"
swm_sleepWindows=""
swm_window_now
assert_eq "yes|sleep|30" "$SWM_WIN_OPEN|$SWM_WIN_ACTION|$SWM_WIN_IDLE" "no windows at all means always, with defaults"
swm_sleepWindows="23:00-06:00/hibernate"
swm_localtime() { echo "3 01 30"; }
assert_rc 1 "a window with an unknown option is skipped, so sleep is not allowed there" swm_gate_schedule
# conflicting overlap: opens nothing, says why, logs once
swm_sleepWindows="22:00-06:00,23:00-06:00/shutdown"
swm_window_now
assert_eq no "$SWM_WIN_OPEN" "two windows with different actions over the same minute open nothing"
assert_eq "two windows with different actions cover this time" "$(swm_gate_schedule)" "and the reason names the conflict"
assert_rc 0 "the conflict is logged through the once-only marker" test -f "$SWM_RUN/schedule.conflict"
swm_sleepWindows="22:00-06:00/sleep,23:00-06:00"
swm_window_now
assert_eq "yes|sleep" "$SWM_WIN_OPEN|$SWM_WIN_ACTION" "an explicit sleep over a default sleep is not a conflict"
swm_sleepWindows="22:00-06:00/idle20,23:00-06:00/idle5"
swm_window_now
assert_eq 20 "$SWM_WIN_IDLE" "same action twice: the first window's idle is the one in force"
swm_sleepWindows=""

# --- the boundary maths -----------------------------------------------------
# Real calendar time from here on, with the gate's clock derived from the same
# instant so both evaluators agree.
swm_localtime() { date -u -d "@$(swm_now)" +'%w %H %M' 2>/dev/null || date -u -r "$(swm_now)" +'%w %H %M'; }
epoch() { date -u -d "$1:00" +%s 2>/dev/null || date -u -j -f '%Y-%m-%d %H:%M:%S' "$1:00" +%s; }
at() { date -u -d "@$1" +'%a %H:%M' 2>/dev/null || date -u -r "$1" +'%a %H:%M'; }
NOW=$(epoch '2026-08-12 18:15')          # Wednesday evening, inside the day window
swm_now() { echo $NOW; }
swm_service=1; swm_idleMinutes=30; swm_sleepDays="0,1,2,3,4,5,6"
swm_sleepWindows="06:00-23:00/idle15,23:00-06:00/shutdown/idle10"

read -r b st act idle wake <<<"$(swm_schedule_next)"
assert_eq "Wed 23:00|open|shutdown|10|yes" "$(at "$b")|$st|$act|$idle|$wake" "the next boundary is the shutdown window opening, with its idle and wake flag"
assert_eq "open $(epoch '2026-08-12 23:00')" "$(swm_window_next)" "swm_window_next still says open until 23:00"
read -r so lead <<<"$(swm_switchover_next)"
assert_eq "Wed 23:00|10" "$(at "$so")|$lead" "the switch-over is that boundary, lead = the shutdown window's idle"
assert_eq "23:00" "$(swm_hm_of "$so")" "and it can be said as a clock time"

NOW=$(epoch '2026-08-13 02:00')          # inside the shutdown window
read -r b st act idle _ <<<"$(swm_schedule_next)"
assert_eq "Thu 06:00|open|sleep|15" "$(at "$b")|$st|$act|$idle" "at 02:00 the next boundary hands back to the sleep window"
read -r so lead <<<"$(swm_switchover_next)"
assert_eq "Thu 23:00|10" "$(at "$so")|$lead" "and the next switch-over is tomorrow night's"

NOW=$(epoch '2026-08-12 18:15')
swm_sleepWindows="06:00-22:00,23:00-06:00/shutdown"
read -r b st _ _ _ <<<"$(swm_schedule_next)"
assert_eq "Wed 22:00|shut" "$(at "$b")|$st" "a gap: the next boundary is the sleep window closing into it"
read -r so lead <<<"$(swm_switchover_next)"
assert_eq "Wed 23:00|30" "$(at "$so")|$lead" "the switch-over looks past the gap; lead is the global idle when the window sets none"

swm_sleepWindows="06:00-23:00,23:00-06:00/shutdown/nowake"
assert_eq "" "$(swm_switchover_next)" "a nowake shutdown window arms no switch-over"
swm_sleepWindows="23:00-06:00"
assert_eq "" "$(swm_switchover_next)" "no shutdown window, no switch-over"
swm_service=2; swm_sleepWindows="23:00-06:00"
assert_eq "" "$(swm_switchover_next)" "pure Shutdown mode: nothing is ever asleep before the window, so nothing to switch over"
swm_service=1
swm_sleepWindows="06:00-23:00,23:00-06:00/shutdown"; swm_service=3
assert_eq "" "$(swm_switchover_next)" "monitor mode never arms one"
swm_service=1
swm_sleepWindows=""
assert_eq always "$(swm_schedule_next)" "no windows reports always"
assert_eq "" "$(swm_switchover_next)" "and no switch-over"

swm_sleepWindows="22:00-06:00,23:00-06:00/shutdown"
swm_window_at "$(epoch '2026-08-12 23:30')"
assert_eq no "$SWM_AT_OPEN" "a conflicting overlap in the future evaluates as shut"
swm_window_at "$(epoch '2026-08-12 22:30')"
assert_eq "yes|sleep" "$SWM_AT_OPEN|$SWM_AT_ACTION" "while the minutes only one window covers are open"
swm_sleepWindows="01:00-06:00/shutdown@0.6"
swm_window_at "$(epoch '2026-08-15 02:00')"    # Saturday
assert_eq "yes|shutdown" "$SWM_AT_OPEN|$SWM_AT_ACTION" "a day-limited window is open on its day"
swm_window_at "$(epoch '2026-08-13 02:00')"    # Thursday
assert_eq no "$SWM_AT_OPEN" "and shut on another"
swm_sleepWindows=""

# --- bounded idle input, including leading zeroes ----------------------------
assert_rc 1 "idle must not wrap a 64-bit integer into 1" swm_window_parse "23:00-06:00/idle18446744073709551617"
assert_rc 1 "idle must not wrap a 64-bit integer into 1440" swm_window_parse "23:00-06:00/idle18446744073709553056"
assert_rc 1 "a very long idle is rejected before arithmetic" swm_window_parse "23:00-06:00/idle999999999999999999999999999999999999999999"
assert_rc 0 "leading zeroes do not change the idle limit" swm_window_parse "23:00-06:00/idle00000000000000000000001440"
assert_eq 1440 "$SWM_WP_IDLE" "leading zeroes normalise to 1440"
assert_rc 1 "leading zeroes cannot hide an out-of-range idle" swm_window_parse "23:00-06:00/idle00000000000000000000001441"

# --- calendar-local projection across DST ------------------------------------
export TZ=Europe/London
local_epoch() { date -d "$1:00" +%s 2>/dev/null || date -j -f '%Y-%m-%d %H:%M:%S' "$1:00" +%s; }
swm_localtime() { date -d "@$NOW" +'%w %H %M' 2>/dev/null || date -r "$NOW" +'%w %H %M'; }
for day in 2026-03-29 2026-10-25; do
  NOW=$(local_epoch "$day 21:30")
  swm_sleepWindows="06:00-23:00/sleep/idle15,23:00-06:00/shutdown/idle10"
  read -r b st act idle wake <<<"$(swm_schedule_next)"
  assert_eq "$(local_epoch "$day 23:00")|open|shutdown|10|yes" "$b|$st|$act|$idle|$wake" "$day: boundary is local 23:00"
  assert_eq "open $(local_epoch "$day 23:00")" "$(swm_window_next)" "$day: window closes at local 23:00"
  NOW=$(local_epoch "$day 22:30")
  swm_window_now; swm_window_at "$NOW"
  assert_eq "$SWM_WIN_OPEN|$SWM_WIN_ACTION" "$SWM_AT_OPEN|$SWM_AT_ACTION" "$day: projection agrees with civil gate before shutdown"
  assert_eq "yes|sleep" "$SWM_AT_OPEN|$SWM_AT_ACTION" "$day: no projected early shutdown"
  NOW=$(local_epoch "$day 05:30")
  swm_sleepWindows="23:00-06:00/shutdown@6"
  swm_window_now; swm_window_at "$NOW"
  assert_eq "yes|shutdown" "$SWM_AT_OPEN|$SWM_AT_ACTION" "$day: Saturday overnight ends at Sunday local 06:00"
  assert_eq "$SWM_WIN_OPEN|$SWM_WIN_ACTION" "$SWM_AT_OPEN|$SWM_AT_ACTION" "$day: overnight start-day restriction agrees with gate"
  NOW=$(local_epoch "$day 06:00")
  swm_window_at "$NOW"
  assert_eq no "$SWM_AT_OPEN" "$day: overnight end is exclusive"
done
swm_sleepWindows="06:00-06:00/shutdown"
assert_eq "" "$(swm_schedule_spans)" "equal endpoints remain empty, as in the civil gate"
export TZ=UTC
swm_sleepWindows=""

# --- gaps and folds follow each real occurrence of the civil clock -----------
assert_projection() {
  NOW=$(epoch "$1")
  swm_window_now; swm_window_at "$NOW"
  assert_eq "$2" "$SWM_WIN_OPEN" "$3: civil gate fixture"
  assert_eq "$SWM_WIN_OPEN|$SWM_WIN_ACTION|$SWM_WIN_IDLE|$SWM_WIN_WAKE" "$SWM_AT_OPEN|$SWM_AT_ACTION|$SWM_AT_IDLE|$SWM_AT_WAKE" "$3: projection agrees with gate"
}
export TZ=Europe/London
swm_sleepWindows="01:15-01:45/shutdown/idle10"
assert_projection '2026-10-25 00:14' no 'fold before first opening'
assert_projection '2026-10-25 00:15' yes 'fold first opening'
assert_projection '2026-10-25 00:45' no 'fold first exclusive end'
assert_projection '2026-10-25 01:05' no 'fold repeated clock before second opening'
assert_projection '2026-10-25 01:15' yes 'fold second opening'
assert_projection '2026-10-25 01:45' no 'fold second exclusive end'
assert_projection '2026-03-29 01:20' no 'gap-only window never opens'
swm_sleepWindows="01:15-03:00/shutdown"
assert_projection '2026-03-29 00:59' no 'gap-start window before jump'
assert_projection '2026-03-29 01:00' yes 'gap-start window opens at clock jump'
swm_sleepWindows="00:30-01:45/shutdown"
assert_projection '2026-03-29 01:00' no 'gap-end window closes at clock jump'
swm_sleepWindows="23:00-01:45/shutdown@6"
assert_projection '2026-10-25 00:50' no 'overnight first closing'
assert_projection '2026-10-25 01:05' yes 'overnight reopens when clock repeats'
swm_sleepWindows="00:30-03:00/sleep,01:15-01:45/shutdown"
assert_projection '2026-10-25 00:30' no 'first fold overlap stays closed'
assert_projection '2026-10-25 01:30' no 'second fold overlap stays closed'
assert_projection '2026-10-25 00:50' yes 'between fold overlaps sleep allowed'
export TZ=Australia/Lord_Howe
swm_sleepWindows="01:40-01:50/shutdown"
assert_projection '2026-04-04 14:45' yes 'half-hour fold first occurrence'
assert_projection '2026-04-04 14:55' no 'half-hour fold between occurrences'
assert_projection '2026-04-04 15:15' yes 'half-hour fold second occurrence'
swm_sleepWindows="02:10-02:20/shutdown"
assert_projection '2026-10-03 15:40' no 'half-hour gap has no occurrence'
export TZ=UTC

# Same-action overlaps keep configuration order, even across midnight.
swm_sleepWindows="00:00-03:00/shutdown/idle60/nowake,23:00-02:00/shutdown/idle5"
assert_projection '2026-11-17 01:00' yes 'first configured daytime window beats yesterday overnight'
assert_eq "60|no" "$SWM_AT_IDLE|$SWM_AT_WAKE" "projection preserves first window idle and opt-out"
swm_sleepWindows="23:00-02:00/shutdown/idle5,00:00-03:00/shutdown/idle60/nowake"
assert_projection '2026-11-17 01:00' yes 'reversing config makes overnight window first'
assert_eq "5|yes" "$SWM_AT_IDLE|$SWM_AT_WAKE" "reversed configuration changes precedence"

finish
