#!/bin/bash
# Waking for a scheduled task is only useful if the next run is computed
# correctly, including "later today" vs "tomorrow" and day-of-week entries.
source "$(dirname "$0")/harness.sh"
DAEMON="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake"
SWM_LIB=1 source "$DAEMON"; swm_defaults

# a fixed reference point: Wednesday 2026-08-12 01:00:00 UTC
export TZ=UTC
REF=$(date -u -d '2026-08-12 01:00:00' +%s 2>/dev/null || date -u -j -f '%Y-%m-%d %H:%M:%S' '2026-08-12 01:00:00' +%s)
swm_now() { echo "$REF"; }

printf '# Generated mover schedule:\n40 3 * * * /usr/local/sbin/mover start\n' >"$TMP/mover.cron"
exp=$(date -u -d '2026-08-12 03:40:00' +%s 2>/dev/null || date -u -j -f '%Y-%m-%d %H:%M:%S' '2026-08-12 03:40:00' +%s)
assert_eq "$exp" "$(swm_cron_next "$TMP/mover.cron")" "daily job later today"

printf '30 0 * * * /x\n' >"$TMP/past.cron"
exp=$(date -u -d '2026-08-13 00:30:00' +%s 2>/dev/null || date -u -j -f '%Y-%m-%d %H:%M:%S' '2026-08-13 00:30:00' +%s)
assert_eq "$exp" "$(swm_cron_next "$TMP/past.cron")" "daily job already past today rolls to tomorrow"

printf '11 0 * * 1 /x\n' >"$TMP/weekly.cron"
exp=$(date -u -d '2026-08-17 00:11:00' +%s 2>/dev/null || date -u -j -f '%Y-%m-%d %H:%M:%S' '2026-08-17 00:11:00' +%s)
assert_eq "$exp" "$(swm_cron_next "$TMP/weekly.cron")" "weekly Monday job finds next Monday"

assert_eq "" "$(swm_cron_next "$TMP/nope.cron")" "missing file yields nothing"
printf '# only comments\n' >"$TMP/empty.cron"
assert_eq "" "$(swm_cron_next "$TMP/empty.cron")" "no schedule yields nothing"

# a pathological every-minute entry must resolve quickly, not scan 10080
# minutes one `date` shell-out at a time
printf '* * * * * /x\n' >"$TMP/everymin.cron"
t0=$(date +%s)
got=$(swm_cron_next "$TMP/everymin.cron")
t1=$(date +%s)
assert_eq "1" "$([[ -n $got && $got -gt $REF ]] && echo 1)" "every-minute entry resolves to a real future time"
assert_eq "1" "$([[ $((t1 - t0)) -le 5 ]] && echo 1)" "every-minute entry resolves quickly (bounded work)"

# --- DST spring-forward: the transition day is only 23 hours long. Walking
# days as now+N*86400 (absolute seconds) skips it entirely once the current
# local time-of-day is late enough that the +1 hour shift pushes into the
# following calendar day - this happens with GNU coreutils on Europe/London,
# not only with BSD date. 2026-03-29 is the UK transition.
TZ=Europe/London
export TZ
REF_DST=$(date -d '2026-03-28 23:00:00' +%s 2>/dev/null || date -j -f '%Y-%m-%d %H:%M:%S' '2026-03-28 23:00:00' +%s)
swm_now() { echo "$REF_DST"; }
printf '40 3 * * * /usr/local/sbin/mover start\n' >"$TMP/dst-mover.cron"
exp=$(date -d '2026-03-29 03:40:00' +%s 2>/dev/null || date -j -f '%Y-%m-%d %H:%M:%S' '2026-03-29 03:40:00' +%s)
assert_eq "$exp" "$(swm_cron_next "$TMP/dst-mover.cron")" "spring-forward: a job on the 23-hour day is not skipped a whole day late"

REF_DST2=$(date -d '2026-03-27 23:00:00' +%s 2>/dev/null || date -j -f '%Y-%m-%d %H:%M:%S' '2026-03-27 23:00:00' +%s)
swm_now() { echo "$REF_DST2"; }
printf '0 0 * * 0 /x\n' >"$TMP/dst-weekly.cron"
exp=$(date -d '2026-03-29 00:00:00' +%s 2>/dev/null || date -j -f '%Y-%m-%d %H:%M:%S' '2026-03-29 00:00:00' +%s)
assert_eq "$exp" "$(swm_cron_next "$TMP/dst-weekly.cron")" "spring-forward: a weekly job the night before is not delayed a further week"

export TZ=UTC
swm_now() { echo "$REF"; }

# --- horizon: Unraid's own parity-check scheduler offers Yearly and Monthly,
# so a schedule that only recurs once a year, or that skips a short month,
# must still resolve - not silently return nothing with no alarm ever set
printf '0 3 1 1 * /x\n' >"$TMP/yearly.cron"
exp=$(date -u -d '2027-01-01 03:00:00' +%s 2>/dev/null || date -u -j -f '%Y-%m-%d %H:%M:%S' '2027-01-01 03:00:00' +%s)
assert_eq "$exp" "$(swm_cron_next "$TMP/yearly.cron")" "a yearly schedule resolves"

REF_FEB=$(date -u -d '2026-02-01 00:00:00' +%s 2>/dev/null || date -u -j -f '%Y-%m-%d %H:%M:%S' '2026-02-01 00:00:00' +%s)
swm_now() { echo "$REF_FEB"; }
printf '0 3 31 * * /x\n' >"$TMP/day31.cron"
exp=$(date -u -d '2026-03-31 03:00:00' +%s 2>/dev/null || date -u -j -f '%Y-%m-%d %H:%M:%S' '2026-03-31 03:00:00' +%s)
assert_eq "$exp" "$(swm_cron_next "$TMP/day31.cron")" "a monthly-on-31st schedule skips a short February and finds March"
swm_now() { echo "$REF"; }

printf '0 0 30 2 * /x\n' >"$TMP/impossible.cron"
t0=$(date +%s)
got=$(swm_cron_next "$TMP/impossible.cron")
t1=$(date +%s)
assert_eq "" "$got" "a genuinely unsatisfiable schedule (Feb 30) returns nothing"
assert_eq "1" "$([[ $((t1 - t0)) -le 15 ]] && echo 1)" "an unsatisfiable schedule still terminates quickly rather than looping"

# --- POSIX: when BOTH day-of-month and day-of-week are restricted they OR
# together, not AND. Unreachable through anything Unraid itself writes (they
# always leave one of the two as "*"), only through a hand-edited Custom cron.
printf '0 0 1 * 1 /x\n' >"$TMP/domdow.cron"
exp=$(date -u -d '2026-08-17 00:00:00' +%s 2>/dev/null || date -u -j -f '%Y-%m-%d %H:%M:%S' '2026-08-17 00:00:00' +%s)
assert_eq "$exp" "$(swm_cron_next "$TMP/domdow.cron")" "day-of-month OR day-of-week wins when both are restricted"

# --- swm_cron_match edge cases reachable only via a hand-written Custom cron
printf '*/0 * * * * /x\n' >"$TMP/stepzero.cron"
err=$(swm_cron_next "$TMP/stepzero.cron" 2>&1 1>/dev/null)
assert_eq "" "$err" "*/0 does not raise a division-by-zero error"

printf '0 3 */10 * * /x\n' >"$TMP/step10.cron"
exp=$(date -u -d '2026-08-21 03:00:00' +%s 2>/dev/null || date -u -j -f '%Y-%m-%d %H:%M:%S' '2026-08-21 03:00:00' +%s)
assert_eq "$exp" "$(swm_cron_next "$TMP/step10.cron")" "day-of-month */10 steps from 1 (1,11,21,31), not from 0 (10,20,30)"

printf '0 0 * * 7 /x\n' >"$TMP/dow7.cron"
exp=$(date -u -d '2026-08-16 00:00:00' +%s 2>/dev/null || date -u -j -f '%Y-%m-%d %H:%M:%S' '2026-08-16 00:00:00' +%s)
assert_eq "$exp" "$(swm_cron_next "$TMP/dow7.cron")" "day-of-week 7 also means Sunday"

# --- mutation coverage: several runs a day, and the first has already
# passed. Disabling the day==0 floor (accepting any hh:mm on today) would
# make the FIRST matching hh:mm win regardless of "now", landing on
# tomorrow's 00:00 run instead of today's still-upcoming 06:00 one.
printf '0 */6 * * * /x\n' >"$TMP/every6h.cron"
exp=$(date -u -d '2026-08-12 06:00:00' +%s 2>/dev/null || date -u -j -f '%Y-%m-%d %H:%M:%S' '2026-08-12 06:00:00' +%s)
assert_eq "$exp" "$(swm_cron_next "$TMP/every6h.cron")" "a later run today wins over the already-passed first run of the day"

# --- mutation coverage: the final "probe -gt now" guard. It is normally
# unreachable once the floor/day-walk arithmetic is correct - it exists as a
# last-resort refusal to hand back a stale time. Prove it is still live by
# stubbing `date` to answer every HH:MM:SS conversion with an obviously-past
# epoch EXCEPT the noon anchor (left alone so the day-walk itself still
# works): with the guard, that stale answer is never returned; without it,
# swm_cron_next would hand it straight back.
stub date <<'EOF'
#!/bin/bash
for a in "$@"; do
  if [[ $a == *' '[0-9][0-9]:[0-9][0-9]:[0-9][0-9] ]] && [[ $a != *' 12:00:00' ]]; then
    echo 1
    exit 0
  fi
done
exec command -p date "$@"
EOF
printf '40 3 * * * /x\n' >"$TMP/staleprobe.cron"
assert_eq "" "$(swm_cron_next "$TMP/staleprobe.cron")" "a stale/past probe is discarded rather than returned as the next run"
finish
