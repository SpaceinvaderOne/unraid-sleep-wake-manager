#!/bin/bash
source "$(dirname "$0")/harness.sh"
DAEMON="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake"
SWM_LIB=1 source "$DAEMON"
swm_defaults

swm_localtime() { echo "3 01 30"; }   # Wednesday 01:30
swm_now() { echo 1000000; }

# window 23:00-09:00 wraps midnight; 01:30 is inside
swm_sleepWindows="23:00-09:00"; swm_sleepDays="0,1,2,3,4,5,6"
assert_rc 0 "01:30 inside 23-09 window" swm_gate_schedule
swm_localtime() { echo "3 12 00"; }
assert_rc 1 "12:00 outside 23-09 window" swm_gate_schedule
swm_localtime() { echo "3 01 30"; }
swm_sleepDays="0,6"   # weekend only
assert_rc 1 "Wednesday not an allowed day" swm_gate_schedule
swm_sleepDays="0,1,2,3,4,5,6"; swm_sleepWindows=""
assert_rc 0 "empty window list means always allowed" swm_gate_schedule
swm_sleepWindows="23:00-09:00,12:00-14:00"
swm_localtime() { echo "3 13 00"; }
assert_rc 0 "13:00 inside second window" swm_gate_schedule
swm_localtime() { echo "3 10 00"; }
assert_rc 1 "10:00 outside both windows" swm_gate_schedule
swm_localtime() { echo "3 01 30"; }
assert_rc 0 "01:30 inside wrapping first window" swm_gate_schedule
swm_sleepWindows=""

# swm_next_wake works in real calendar time, not the fictional swm_localtime()
# stub used above for swm_gate_schedule: a wake time rolling to "tomorrow"
# must land on a real calendar day to be DST-safe (see the spring-forward test below and
# test_cron.sh's own DST tests for swm_cron_next, which this mirrors), and
# that means both the date and the current time-of-day have to come from one
# `date` call on $now.
export TZ=UTC
DAY=950400   # 1970-01-12 00:00:00 UTC

# next wake: now=01:30, wakes at 03:00 and 07:00 -> 03:00 is 90 min away
swm_now() { echo $((DAY + 1*3600 + 30*60)); }
swm_wakeTimes="07:00=morning,03:00=backup"
assert_eq "$(($(swm_now) + 90*60)) backup" "$(swm_next_wake)" "nearest future wake wins"

# 08:00 -> both 03:00 and 07:00 have already passed today; 03:00 tomorrow
# (19h away) is nearer than 07:00 tomorrow (23h away)
swm_now() { echo $((DAY + 8*3600)); }
assert_eq "$(($(swm_now) + 19*3600)) backup" "$(swm_next_wake)" "past times roll to tomorrow"
swm_wakeTimes=""
assert_eq "" "$(swm_next_wake)" "no wake times -> empty"

# DST spring-forward: rolling to "tomorrow" must land on the intended clock
# time, not drift by an hour. 2026-03-29 is the UK transition (same date
# test_cron.sh uses for swm_cron_next) - naive now+86400 arithmetic here
# lands on 08:00, an hour late.
TZ=Europe/London
export TZ
REF_DST=$(date -d '2026-03-28 23:00:00' +%s 2>/dev/null || date -j -f '%Y-%m-%d %H:%M:%S' '2026-03-28 23:00:00' +%s)
swm_now() { echo "$REF_DST"; }
swm_wakeTimes="07:00=morning"
exp=$(date -d '2026-03-29 07:00:00' +%s 2>/dev/null || date -j -f '%Y-%m-%d %H:%M:%S' '2026-03-29 07:00:00' +%s)
assert_eq "$exp morning" "$(swm_next_wake)" "spring-forward: a wake time due tomorrow lands on the intended clock time, not an hour late"
swm_wakeTimes=""

# The same-day branch needs the same treatment as the tomorrow branch. A raw
# now+(tsec-cur) clock delta is wrong whenever a transition falls between now
# and the target later today, so both have to resolve through `date`.
REF_DST3=$(date -d '2026-03-29 00:30:00' +%s 2>/dev/null || date -j -f '%Y-%m-%d %H:%M:%S' '2026-03-29 00:30:00' +%s)
swm_now() { echo "$REF_DST3"; }
swm_wakeTimes="07:00=morning"
exp=$(date -d '2026-03-29 07:00:00' +%s 2>/dev/null || date -j -f '%Y-%m-%d %H:%M:%S' '2026-03-29 07:00:00' +%s)
assert_eq "$exp morning" "$(swm_next_wake)" "spring-forward: a same-day wake time lands on the intended clock time, not an hour late"
swm_wakeTimes=""

# 2026-10-25 is the UK fall-back transition (01:00 UTC / 02:00 local, clocks
# go back an hour) - checked from both sides of the actual transition instant
REF_DST4=$(date -d '2026-10-25 00:30:00' +%s 2>/dev/null || date -j -f '%Y-%m-%d %H:%M:%S' '2026-10-25 00:30:00' +%s)
swm_now() { echo "$REF_DST4"; }
swm_wakeTimes="07:00=morning"
exp=$(date -d '2026-10-25 07:00:00' +%s 2>/dev/null || date -j -f '%Y-%m-%d %H:%M:%S' '2026-10-25 07:00:00' +%s)
assert_eq "$exp morning" "$(swm_next_wake)" "fall-back: a same-day wake time checked before the transition lands on the intended clock time, not an hour early"
swm_wakeTimes=""

REF_DST5=$(date -d '2026-10-25 01:30:00' +%s 2>/dev/null || date -j -f '%Y-%m-%d %H:%M:%S' '2026-10-25 01:30:00' +%s)
swm_now() { echo "$REF_DST5"; }
swm_wakeTimes="07:00=morning"
assert_eq "$exp morning" "$(swm_next_wake)" "fall-back: a same-day wake time checked after the transition lands on the intended clock time too"
swm_wakeTimes=""
export TZ=UTC

# the safety net: a server must always come back even if WOL never works
swm_now() { echo $((DAY + 3600)); }   # 01:00
swm_wakeTimes=""; swm_maxSleepHours=24
assert_eq "$(($(swm_now) + 24*3600)) ,safety" "$(swm_wake_deadline)" "with no wake times, the fallback is used"

swm_wakeTimes="07:00=morning"     # 6 hours away, sooner than the fallback
assert_eq "$(($(swm_now) + 6*3600)) morning" "$(swm_wake_deadline)" "an earlier user wake time wins"

swm_wakeTimes="23:00=evening"     # 22 hours away
swm_maxSleepHours=8
assert_eq "$(($(swm_now) + 8*3600)) ,safety" "$(swm_wake_deadline)" "the fallback wins when it comes first"

swm_maxSleepHours=0
assert_eq "$(($(swm_now) + 22*3600)) evening" "$(swm_wake_deadline)" "disabled fallback leaves the user wake time"
swm_wakeTimes=""
assert_eq "" "$(swm_wake_deadline)" "disabled with no wake times means sleep indefinitely"

# selected Unraid tasks fold into the deadline too: task next-run minus lead
# time competes with the user wake time and the safety net, earliest wins.
# restore now=1000000 (1970-01-12 13:46:40 UTC, Monday): swm_cron_next needs
# real calendar time to know weekdays/month days, same as swm_next_wake
# does above, so these values need no further adjustment from here on.
swm_now() { echo 1000000; }
printf '00 20 * * * /usr/local/sbin/mover start\n' >"$TMP/mover.cron"
swm_wakeForTasks="$TMP/mover.cron"; swm_wakeLeadMinutes=10
assert_eq "1021800 mover" "$(swm_wake_deadline)" "a selected task's next run, minus lead time, becomes the deadline"

# a task that only runs next Monday (~7 days out) - the same-day user wake
# time above must still win. now=1000000 is 1970-01-12 13:46:40 UTC; the
# target resolves through `date` exactly on the minute (:00s), same as
# every candidate swm_cron_next resolves, not carrying the :40 forward
printf '00 10 * * 1 /x\n' >"$TMP/weekly-task.cron"
swm_wakeForTasks="$TMP/weekly-task.cron"
swm_wakeTimes="23:00=evening"
exp=$(date -u -d '1970-01-12 23:00:00' +%s 2>/dev/null || date -u -j -f '%Y-%m-%d %H:%M:%S' '1970-01-12 23:00:00' +%s)
assert_eq "$exp evening" "$(swm_wake_deadline)" "an earlier user wake time beats a later task"
swm_wakeTimes=""

swm_wakeForTasks="$TMP/mover.cron"
swm_maxSleepHours=1
assert_eq "$((1000000 + 3600)) ,safety" "$(swm_wake_deadline)" "the safety net still wins over a later task"
swm_maxSleepHours=0

# a task due at 13:50 is only 3m20s away; a 10 minute lead would land before
# "now" - that candidate must be dropped rather than programming a stale alarm
printf '50 13 * * * /x\n' >"$TMP/soon.cron"
swm_wakeForTasks="$TMP/soon.cron"
assert_eq "" "$(swm_wake_deadline)" "a lead time that lands in the past drops that task's candidate"

swm_wakeForTasks="$TMP/soon.cron,$TMP/mover.cron"
assert_eq "1021800 mover" "$(swm_wake_deadline)" "a dropped task is skipped in favour of the next valid candidate"
swm_wakeForTasks=""; swm_wakeLeadMinutes=10

# a window may be limited to particular days (weekend lie-ins, weekday nights).
# Days are "." separated ("@0.6") - not "," - specifically so this can never
# collide with the "," that separates windows in the list.
swm_sleepDays="0,1,2,3,4,5,6"; swm_maxSleepHours=0
swm_sleepWindows="09:00-17:00@0.6"      # weekends only
swm_localtime() { echo "0 12 00"; }      # Sunday noon
assert_rc 0 "weekend window applies on Sunday" swm_gate_schedule
swm_localtime() { echo "3 12 00"; }      # Wednesday noon
assert_rc 1 "weekend window does not apply midweek" swm_gate_schedule
swm_localtime() { echo "6 12 00"; }      # Saturday noon
assert_rc 0 "weekend window also applies on Saturday (both days of a multi-day suffix)" swm_gate_schedule

swm_sleepWindows="23:00-07:00,09:00-17:00@0.6"
swm_localtime() { echo "3 23 30"; }
assert_rc 0 "an unrestricted window still applies on any allowed day" swm_gate_schedule

swm_sleepDays="1,2,3,4,5"                # global days still win
swm_sleepWindows="09:00-17:00@0.6"
swm_localtime() { echo "0 12 00" ; }
assert_rc 1 "a day excluded globally is never allowed" swm_gate_schedule

# a day-restricted window can still wrap midnight
swm_sleepDays="0,1,2,3,4,5,6"
swm_sleepWindows="23:00-07:00@5.6"
swm_localtime() { echo "5 23 30"; }      # Friday 23:30, one of the listed days
assert_rc 0 "wrapping window with a day suffix applies on its listed day" swm_gate_schedule
swm_localtime() { echo "2 23 30"; }      # Tuesday 23:30, not listed
assert_rc 1 "wrapping window with a day suffix does not apply on an unlisted day" swm_gate_schedule

# "." as the day separator keeps a day-suffixed window unambiguous when another
# window follows it. With a comma the day list could swallow the start time of
# the next window.
swm_sleepWindows="07:00-08:00@1.2,20:00-21:00"
swm_localtime() { echo "1 07 30"; }      # Monday 07:30, inside the first window, day 1 listed
assert_rc 0 "day-suffixed window followed by another window: first window matches" swm_gate_schedule
swm_localtime() { echo "3 07 30"; }      # Wednesday 07:30, day 3 not listed on the first window
assert_rc 1 "day-suffixed window followed by another window: unlisted day is excluded" swm_gate_schedule
swm_localtime() { echo "3 20 30"; }      # Wednesday 20:30, inside the second (unrestricted) window
assert_rc 0 "day-suffixed window followed by another window: second window is untouched" swm_gate_schedule

# a window with no day suffix, which is what the legacy importer writes,
# applies on every day the schedule allows
swm_sleepWindows="23:00-09:00"
swm_localtime() { echo "0 01 30"; }
assert_rc 0 "legacy no-suffix window still applies on Sunday" swm_gate_schedule
swm_localtime() { echo "6 01 30"; }
assert_rc 0 "legacy no-suffix window still applies on Saturday" swm_gate_schedule

# a window this daemon cannot parse must fail closed (never grant sleep) -
# not fall through a shell arithmetic error into an accidental "allowed"
swm_sleepWindows="09:00-17:0x"
swm_localtime() { echo "3 12 00"; }      # would be inside 09:00-17:00 if the garbage were ignored
assert_rc 1 "an unparseable window time fails closed rather than granting sleep" swm_gate_schedule

# swm_hm_to_sec must reject out-of-range clock values the same way the UI's
# hm() does (hour > 23, minute > 59). Checking only the character class would
# leave the daemon and the UI disagreeing about what a window means.
swm_sleepWindows="00:00-24:00"
assert_rc 1 "an out-of-range end hour (24) fails closed" swm_gate_schedule
swm_sleepWindows="23:00-25:00"
# checked at 12:00, this window is outside 23:00-25:00 even if the garbage
# hour were let through unrejected - that assertion would pass either way,
# so it would not exercise the range check. 23:30 is inside
# 23:00-25:00 if that happened (a real discriminator).
swm_localtime() { echo "3 23 30"; }
assert_rc 1 "an out-of-range hour (25) fails closed" swm_gate_schedule
swm_localtime() { echo "3 12 00"; }
swm_sleepWindows="09:60-09:00"
assert_rc 1 "an out-of-range minute (60) fails closed" swm_gate_schedule

# an absurdly large hour must never reach the arithmetic below: 10#<huge>*3600
# overflows bash's 64-bit integers into a large negative number, which would
# make both comparisons in the caller true and silently grant sleep
swm_sleepWindows="99999999999999999999:00-17:00"
assert_rc 1 "an absurdly large hour fails closed rather than overflowing into permission" swm_gate_schedule

# An invalid day token (the valid range is 0-6) is not a day list, so the whole
# window has to be dropped rather than accepted by a naive substring check.
# A single "@" keeps this independent of which "@" a parser splits on, which
# isolates the day-list validation itself. A doubled "@" would corrupt the time
# portion as well, and so would pass for the wrong reason.
swm_sleepWindows="09:00-17:00@0.9"
swm_localtime() { echo "0 12 00"; }      # Sunday, which a substring check on ".0.9." would still (wrongly) match
assert_rc 1 "an invalid day token in the suffix makes the window unparseable and fails closed" swm_gate_schedule
swm_sleepWindows=""
# --- a window belongs to the day it starts on ------------------------------
# The daemon and the savings projection must agree on this. "23:00-10:00 on
# Friday" means Friday night through into Saturday morning. It must not grant
# Friday morning, which nobody asked for, and must not refuse Saturday morning,
# which is the tail of the night they did ask for.
swm_sleepDays="0,1,2,3,4,5,6"
swm_sleepWindows="23:00-10:00@5"          # Friday only

swm_localtime() { echo "5 23 30"; }       # Friday 23:30
assert_rc 0 "Friday night is inside a Friday window" swm_gate_schedule
swm_localtime() { echo "6 02 00"; }       # Saturday 02:00
assert_rc 0 "Saturday morning is still inside the Friday window" swm_gate_schedule
swm_localtime() { echo "6 09 59"; }       # Saturday 09:59
assert_rc 0 "right up to the moment it ends" swm_gate_schedule
swm_localtime() { echo "6 10 00"; }       # Saturday 10:00
assert_rc 1 "and not a minute past it" swm_gate_schedule
swm_localtime() { echo "5 02 00"; }       # Friday 02:00
assert_rc 1 "Friday morning is NOT granted by a Friday window" swm_gate_schedule

# the same rule applies to the global day list
swm_sleepWindows="23:00-10:00"
swm_sleepDays="5"                          # Friday only
swm_localtime() { echo "6 02 00"; }        # Saturday 02:00
assert_rc 0 "the global day list is also read against the start day" swm_gate_schedule
swm_localtime() { echo "5 02 00"; }        # Friday 02:00
assert_rc 1 "so Friday morning belongs to Thursday, which is not allowed" swm_gate_schedule
swm_sleepDays="0,1,2,3,4,5,6"

finish
