#!/bin/bash
# include/report.php - turning a week of one-line-per-minute trace into
# sentences somebody can act on.
#
# The arithmetic is the whole feature. A report that says "the server was busy"
# is true of every server and helps nobody; each finding here has to name a
# cause, a duration, and where possible a number to try instead.
source "$(dirname "$0")/harness.sh"
INC="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/include/report.php"

if ! command -v php >/dev/null 2>&1; then
  echo "$(basename "$0"): SKIPPED (php not installed)"
  exit 0
fi

T0=1786500000                       # a round starting point, UTC
export TZ=UTC

# Writes N minutes of trace from $1, one line per minute.
# usage: gen <startOffsetMin> <count> <state> <timer> <kbs> <win> <blockers>
gen() {
  local i
  for ((i = 0; i < $2; i++)); do
    printf '%s %s %s %s %s %s\n' $((T0 + ($1 + i) * 60)) "$3" "$4" "$5" "$6" "$7"
  done
}

cat >"$TMP/runner.php" <<'EOF'
<?php
require getenv('INC_PHP');
$s = swm_report_samples(explode(':', getenv('FILES')), 0, PHP_INT_MAX);
$cfg = ['idleMinutes' => getenv('IDLE') ?: 30, 'netThresholdKB' => getenv('LIMIT') ?: 0];
$r = swm_report_build($s, $cfg, 0, PHP_INT_MAX);
echo "SAMPLES ", $r['samples'], "\n";
echo "ELIGIBLE ", $r['eligible'], " WAIVED ", $r['waived'], "\n";
foreach ($r['minutes'] as $k => $v) echo "MIN $k $v\n";
foreach ($r['blockers'] as $k => $v) echo "BLOCK $k $v\n";
echo "BANDS ", count($r['bands']), "\n";
foreach ($r['bands'] as $b) echo "BAND {$b['state']} ", (int)round(($b['end'] - $b['t']) / 60), "\n";
foreach ($r['findings'] as $f) echo "FIND {$f['kind']} {$f['text']}\n";
foreach ($r['refusals'] as $x) echo "REFUSE {$x['t']} {$x['code']}\n";
foreach (swm_report_waived_spans($s) as $w) echo "WAIVE ", $w[0], " ", $w[1], "\n";
if ($r['floor']) { $f = $r['floor'];
  echo "FLOOR n={$f['samples']} typ={$f['typical']} p90={$f['p90']} peak={$f['peak']} suggest={$f['suggest']}\n"; }
EOF
cat >"$TMP/days.php" <<'EOF'
<?php
date_default_timezone_set(getenv('TZ') ?: 'UTC');   // PHP ignores TZ on its own
require getenv('INC_PHP');
$s = swm_report_samples(explode(':', getenv('FILES')), 0, PHP_INT_MAX);
$r = swm_report_build($s, ['idleMinutes' => 30], 0, PHP_INT_MAX);
foreach (swm_report_days($r, (int)getenv('FROM'), (int)getenv('TO')) as $d) {
  echo "DAY {$d['label']}|{$d['kind']}|{$d['head']}|{$d['text']}\n";
  foreach ($d['segs'] as $g) echo "SEG {$g['from']}-{$g['to']} {$g['show']} ", implode(',', array_keys($g['why'])), "\n";
  foreach ($d['marks'] as $x) echo "MARK {$x['at']} {$x['text']}\n";
  echo "LEN ", ($d['end'] - $d['start']) / 3600, "\n";
}
EOF
days() { INC_PHP="$INC" FILES="$1" FROM="${2:-0}" TO="${3:-9999999999}" TZ="${4:-UTC}" php "$TMP/days.php"; }
report() { INC_PHP="$INC" FILES="$1" IDLE="${2:-30}" LIMIT="${3:-0}" TZ=UTC php "$TMP/runner.php"; }
# Plain substring match, no regex - a "." here is a full stop.
# Substring match in this shell. Not `bash -c "grep '$out'"`: quoting a report
# full of punctuation into a nested shell is a way to make an assertion pass or
# fail for reasons that have nothing to do with the code under test.
has() { case "$out" in *"$1"*) return 0 ;; *) return 1 ;; esac; }

# --- the two trace copies are merged, not chosen between -------------------
# The flush to flash is periodic, so the newest minutes only ever exist in RAM.
# Reading one file alone silently truncates the report to the last flush.
gen 0 10 counting 25 5 1 -            >"$TMP/flash"
gen 5 10 counting 20 5 1 -            >"$TMP/live"      # overlaps by 5
out=$(report "$TMP/flash:$TMP/live")
assert_eq 15 "$(echo "$out" | awk '/^SAMPLES/{print $2}')" "overlapping minutes are counted once, not twice"

# --- a hole in the trace is not the same as a quiet server -----------------
# Sleeping, being switched off and the daemon not running all look identical in
# a file that only gets written while the daemon runs. Only the markers tell
# them apart, and conflating them would let the report show a plugin that never
# ran as a plugin working perfectly.
{ gen 0 5 counting 25 5 1 -; echo "$((T0 + 300)) slept 0 - 1 -"
  echo "$((T0 + 8 * 3600)) woke 0 - 1 -"; gen 481 5 counting 25 5 1 -; } >"$TMP/t"
out=$(report "$TMP/t")
assert_eq 475 "$(echo "$out" | awk '/^MIN slept/{print $3}')" "the gap after a sleep marker is counted as sleep"
assert_eq 0 "$(echo "$out" | awk '/^MIN nodata/{print $3}')" "and none of it is counted as missing data"

{ gen 0 5 counting 25 5 1 -; gen 300 5 counting 25 5 1 -; } >"$TMP/t"
out=$(report "$TMP/t")
assert_eq 0 "$(echo "$out" | awk '/^MIN slept/{print $3}')" "an unexplained gap is never counted as sleep"
assert_rc 0 "it is reported as missing data instead" has "Nothing was recorded for"

# --- runs, not minutes ------------------------------------------------------
{ gen 0 60 blocked 30 400 1 network; gen 60 30 counting 20 5 1 -; } >"$TMP/t"
out=$(report "$TMP/t")
assert_eq 2 "$(echo "$out" | awk '/^BANDS/{print $2}')" "like minutes collapse into one band"
assert_eq 60 "$(echo "$out" | awk '/^BAND blocked/{print $3}')" "and the band carries its length"

# --- causes are ranked by minutes, not by episodes -------------------------
# Four one-minute interruptions and one four-hour block are different problems.
{ gen 0 240 blocked 30 5 1 disks; for i in 0 1 2 3; do gen $((300 + i * 10)) 1 blocked 30 400 1 network; done; } >"$TMP/t"
out=$(report "$TMP/t")
assert_eq "disks" "$(echo "$out" | awk '/^BLOCK/{print $2; exit}')" "the longest-running cause ranks first"

# --- the countdown's best run turns "it never sleeps" into a distance ------
{ gen 0 20 counting 22 5 1 -; gen 20 5 counting 3 5 1 -; gen 25 20 blocked 30 400 1 network; } >"$TMP/t"
out=$(report "$TMP/t" 30)
assert_rc 0 "the closest the countdown ever got is stated in minutes" has "FIND info The countdown got to within 3 minutes of finishing"

# --- a shut window is reported as a decision, not a fault ------------------
gen 0 600 blocked 30 5 0 schedule >"$TMP/t"
out=$(report "$TMP/t" 30)
assert_rc 0 "a period spent outside the sleep window says so plainly" has "That's your setting, not a fault"
assert_rc 0 "and names when the server was actually idle, which is the useful part" has "otherwise idle for 10h"

# --- network advice is derived from the floor, not from the peak -----------
# A limit set from the busiest minute ever seen would let the server sleep in
# the middle of a file copy. The basis has to be what this server does when
# nothing else is going on, which is measurable only because the trace records
# what else was blocking at the same time.
{ gen 0 40 blocked 30 300 1 network; gen 40 5 blocked 30 9000 1 network,disks; } >"$TMP/t"
out=$(report "$TMP/t" 30 100)
assert_rc 0 "a huge burst while a disk was busy does not set the suggestion" has "Try 450 KB/s"
assert_rc 0 "and the floor is quoted, not the burst" has "reached 300"

# The trap worth naming outright: a limit under the server's own idle chatter
# can never be met, and no amount of waiting will change that.
gen 0 60 blocked 30 300 1 network >"$TMP/t"
out=$(report "$TMP/t" 30 12)
assert_rc 0 "a limit below the background traffic is called out as unmeetable" \
  has "is below what this server does when nothing else is happening"
assert_rc 0 "and the countdown's futility is stated rather than implied" has "can never finish"

# --- causes are measured only while sleep was allowed ----------------------
# The same rule as the daemon's own 24-hour counters: the schedule and an
# inhibit are the user saying "not yet" - the denominator, never causes. An SMB
# handle held open all day on a server that only sleeps at night otherwise tops
# the ranking with a figure that is technically true and practically
# misleading: most of those minutes, sleep was never on offer.
{ gen 0 300 blocked 30 5 0 schedule,smb        # all day: window shut, share mounted
  gen 300 60 blocked 30 5 1 smb                # window open: the hour that counts
  gen 360 30 counting 20 5 1 -; } >"$TMP/t"
out=$(report "$TMP/t" 30)
assert_eq "smb 60" "$(echo "$out" | awk '/^BLOCK smb/{print $2, $3}')" \
  "a cause is charged only the minutes when sleep was permitted"
assert_eq "90" "$(echo "$out" | awk '/^ELIGIBLE/{print $2}')" \
  "eligible time is what the schedule and inhibits left over"
assert_rc 0 "and the percentage is out of that, not the whole period" \
  has "Open SMB files kept the server awake for 1h - 67% of the time sleep was allowed"

# The schedule can never appear as a bar at all - there is nothing to filter
# and no toggle to forget.
assert_eq "" "$(echo "$out" | awk '/^BLOCK schedule/')" "the schedule is never listed as a cause"

# An inhibit is the same statement made by hand, and waives whatever else was
# happening in the same minute.
{ gen 0 100 blocked 30 5 1 inhibit,disks; gen 100 20 blocked 30 5 1 disks; } >"$TMP/t"
out=$(report "$TMP/t" 30)
assert_eq "disks 20" "$(echo "$out" | awk '/^BLOCK disks/{print $2, $3}')" \
  "minutes under a manual inhibit are not charged to the disks"

# --- the schedule never masks the thing that can be changed ----------------
# On a server that only sleeps at night the schedule outranks everything, so
# leading with it would bury the actual cause under a setting chosen on purpose.
{ gen 0 300 blocked 30 5 0 schedule; gen 300 100 blocked 30 5 1 disks; } >"$TMP/t"
out=$(report "$TMP/t" 30)
assert_rc 0 "the top cause named is the one that can be acted on" has "FIND cause Disk activity kept the server awake"

# --- a busy disk is named, and points at the setting that fixes it ---------
gen 0 90 blocked 30 5 1 disk3 >"$TMP/t"
out=$(report "$TMP/t")
assert_rc 0 "the specific disk is named alongside the exclusion setting" has "disk3 was busy for 1h 30m. If that disk is always in use"

# --- a good night is reported as one ---------------------------------------
{ gen 0 5 counting 25 5 1 -; echo "$((T0 + 300)) slept 0 - 1 -"
  echo "$((T0 + 6 * 3600)) woke 0 - 1 -"; gen 361 5 counting 25 5 1 -; } >"$TMP/t"
out=$(report "$TMP/t")
assert_rc 0 "time actually spent asleep leads the findings" has "FIND good The server slept for 5h 55m"

# --- nothing recorded yet says exactly that --------------------------------
: >"$TMP/t"
out=$(report "$TMP/t")
assert_rc 0 "an empty trace produces no invented conclusions" has "Not enough has been recorded yet"

# --- a malformed line is skipped, not fatal --------------------------------
{ echo "not a trace line at all"; echo "$((T0)) counting 25 5 1 -"; echo "1786500060 counting"; } >"$TMP/t"
out=$(report "$TMP/t")
assert_eq 1 "$(echo "$out" | awk '/^SAMPLES/{print $2}')" "short and non-numeric lines are ignored"

# --- the dimmed hours come from the record, not from the schedule ----------
# Any window shape - split windows, day rules, DST - is free, because every
# minute already carries the daemon's own judgement at the time. And a config
# changed at lunchtime dims what was true then, not what today's settings
# would retroactively claim.
{ gen 0 10 blocked 30 5 0 schedule       # shut morning
  gen 10 5 counting 25 5 1 -             # open spell
  gen 15 5 blocked 30 5 0 schedule       # shut again: a split window
  gen 20 5 blocked 30 5 1 inhibit        # runs straight on: merges with it
  gen 25 5 counting 25 5 1 -             # open again
  gen 30 5 blocked 30 5 1 inhibit; } >"$TMP/t"
out=$(report "$TMP/t" 30)
assert_eq 3 "$(echo "$out" | grep -c '^WAIVE')" "each shut spell is its own span - split windows just work"
assert_eq "$T0 $((T0 + 600))" "$(echo "$out" | awk '/^WAIVE/{print $2, $3; exit}')" \
  "a span runs from its first shut minute to the end of its last"
assert_eq "$((T0 + 900)) $((T0 + 1500))" "$(echo "$out" | awk '/^WAIVE/{n++; if (n==2) print $2, $3}')" \
  "schedule and inhibit minutes that touch merge into one dimmed span - dimming is dimming"
assert_eq "$((T0 + 1800)) $((T0 + 2100))" "$(echo "$out" | awk '/^WAIVE/{a=$2; b=$3} END{print a, b}')" \
  "an inhibit on its own dims exactly like the schedule - both are the user saying not yet"

# A hole in the record ends a span: sleeping, powered off and not-running
# minutes make no claim either way, and dimming them would invent one.
{ gen 0 5 blocked 30 5 0 schedule; gen 60 5 blocked 30 5 0 schedule; } >"$TMP/t"
out=$(report "$TMP/t" 30)
assert_eq 2 "$(echo "$out" | grep -c '^WAIVE')" "a gap in the samples splits the dimming rather than bridging it"

# --- a refused suspend is an event, not a blocking cause -------------------
# Everything worked - conditions met, pipeline run, countdown at zero - and the
# kernel still said no. It outranks every blocker in the findings, and must
# never appear as a bar: its code sits in the field where a cycle carries
# check names, so counted blindly it would show up as "freeze:Radarr".
{ gen 0 30 counting 5 5 1 -
  echo "$((T0 + 1800)) refused 0 - 1 freeze:Radarr"
  gen 31 30 counting 5 5 1 -; } >"$TMP/t"
out=$(report "$TMP/t" 30)
assert_eq 1 "$(echo "$out" | grep -c '^REFUSE')" "the refusal is captured from the trace"
assert_eq "" "$(echo "$out" | awk '/^BLOCK/')" "and never becomes a blocking cause"
assert_eq 60 "$(echo "$out" | awk '/^ELIGIBLE/{print $2}')" "nor does it count as a minute of eligible time"
assert_rc 0 "the finding names the task in words, from the trace's terse code" \
  has "Sleep was refused by the kernel once in this period"
assert_rc 0 "and says what the kernel blamed" has "Radarr would not pause"

# Each code renders back into a sentence; the trace stays terse because its
# six-field format allows no spaces.
{ echo "$T0 refused 0 - 1 device:0000:00:14.0"
  echo "$((T0+60)) refused 0 - 1 memory"
  echo "$((T0+120)) refused 0 - 1 unknown"; } >"$TMP/t"
out=$(report "$TMP/t" 30)
assert_rc 0 "several refusals are counted together" has "refused by the kernel 3 times"
assert_rc 0 "and the most recent is the one explained" has "the kernel gave no reason"

# Workqueue refusal codes are events, never eligibility checks or busy minutes.
{ gen 0 2 counting 5 5 1 -
  echo "$((T0+120)) refused 0 - 1 workqueue:cifs-reconnect"; } >"$TMP/t"
out=$(report "$TMP/t" 30)
assert_rc 0 "the report retains the specific reconnect code" has "REFUSE $((T0+120)) workqueue:cifs-reconnect"
assert_rc 0 "the report gives actionable reconnect wording" has "a network-share reconnect prevented suspend. Check disconnected SMB mounts"
assert_eq "" "$(echo "$out" | awk '/^BLOCK/')" "a workqueue refusal is not an activity blocker"
assert_eq 2 "$(echo "$out" | awk '/^ELIGIBLE/{print $2}')" "a workqueue refusal adds no eligible minutes"
echo "$((T0+180)) refused 0 - 1 workqueue" >>"$TMP/t"
out=$(report "$TMP/t" 30)
assert_rc 0 "a generic refusal covers remaining kernel tasks even when wq_busy is zero" has "remaining kernel work would not pause"
assert_rc 1 "a later generic refusal does not inherit the earlier SMB diagnosis" has "Check disconnected SMB mounts"

# --- THE floor: one function, median not mean, contamination honoured ------
# The report and export share one network floor calculation, so their
# typical traffic and threshold suggestions agree.

# The median carries "typical": ten quiet minutes and one 1000 KB/s burst is a
# server that typically sits at 10; a mean would be inflated by the burst.
{ gen 0 10 counting 5 10 1 -; gen 10 1 blocked 30 1000 1 network; gen 11 10 counting 5 10 1 -; } >"$TMP/t"
out=$(report "$TMP/t" 30)
assert_eq "n=21 typ=10 p90=10 peak=1000 suggest=25" "$(echo "$out" | awk -F"FLOOR " '/^FLOOR/{print $2}')" \
  "a burst moves the peak, not the typical - and the burst itself is kept"

# Any other blocker poisons its minute AND the two that follow - a three-
# minute reach counting itself. The reading averages the preceding minutes
# and still carries a stream's traffic for
# as long as that window reaches back into it.
{ gen 0 5 counting 5 10 1 -
  gen 5 1 blocked 30 900 1 media          # a stream: skipped, and dirties
  gen 6 2 counting 5 400 1 -              # still contaminated: within 3 min
  gen 8 5 counting 5 10 1 -; } >"$TMP/t"
out=$(report "$TMP/t" 30)
assert_eq "n=10" "$(echo "$out" | awk -F"FLOOR " '/^FLOOR/{print $2}' | awk '{print $1}')" \
  "the blocked minute and the contaminated tail are both excluded"

# Out-of-window minutes are not floor: the limit only matters when sleep is
# allowed, and overnight patterns say nothing about the allowed hours.
{ gen 0 10 blocked 30 500 0 schedule; gen 10 8 counting 5 10 1 -; } >"$TMP/t"
out=$(report "$TMP/t" 30)
assert_eq "n=6" "$(echo "$out" | awk -F"FLOOR " '/^FLOOR/{print $2}' | awk '{print $1}')" \
  "schedule minutes are excluded and dirty the two that follow"

# The findings quote the same figures - they cannot disagree with the floor
# section of an export, because both read one structure.
{ gen 0 40 blocked 30 300 1 network; } >"$TMP/t"
out=$(report "$TMP/t" 30 100)
assert_rc 0 "the finding and the floor carry the same typical" has "sat around 300 KB/s and reached 300"
assert_eq "typ=300" "$(echo "$out" | awk -F"FLOOR " '/^FLOOR/{print $2}' | awk '{print $2}')" \
  "as one structure, computed once"

# --- day rows: sorted by what the reader is asking, not by the timer -------
# T0 is 15:20 UTC. A day starting at midnight keeps the arithmetic readable.
D0=$(( (T0 / 86400 + 1) * 86400 ))
dgen() {   # like gen, from midnight D0
  local i
  for ((i = 0; i < $2; i++)); do
    printf '%s %s %s %s %s %s\n' $((D0 + ($1 + i) * 60)) "$3" "$4" "$5" "$6" "$7"
  done
}
# Outside the window the timer is frozen ("blocked"), exactly as during real
# activity. The day row must not draw the two the same.
{ dgen 0 60 blocked 30 5 0 schedule; dgen 60 30 blocked 30 5 0 schedule,disks
  dgen 90 20 blocked 30 5 1 disks; dgen 110 10 counting 20 5 1 -; } >"$TMP/t"
out=$(days "$TMP/t")
assert_eq "SEG 00:00-01:30 closed " "$(echo "$out" | grep '^SEG' | head -1)" \
  "hours outside the window are one quiet stretch, however busy the disks were"
assert_eq "SEG 01:30-01:50 held disks" "$(echo "$out" | grep '^SEG' | sed -n 2p)" \
  "activity is only drawn as keeping it awake while sleep was allowed"
case "$out" in *"Disk activity kept it awake for 20 minutes of the 30 minutes sleep was allowed"*) r=0 ;; *) r=1 ;; esac
assert_eq 0 "$r" "the sentence names the cause, its time, and the time sleep was on offer"

# A night that slept is headed by it, with its times.
{ dgen 60 5 counting 5 5 1 -; echo "$((D0 + 65 * 60)) slept 0 - 1 -"
  echo "$((D0 + 420 * 60)) woke 0 - 1 -"; dgen 421 30 blocked 30 5 0 schedule; } >"$TMP/t"
out=$(days "$TMP/t")
case "$out" in *"DAY "*"|good|Slept 5h 55m|01:05 to 07:00."*) r=0 ;; *) r=1 ;; esac
assert_eq 0 "$r" "a good night leads with how long and when"

# Failed attempts are marks on the row, and the day is headed by the failure.
{ dgen 60 10 counting 5 5 1 -; echo "$((D0 + 70 * 60)) refused 0 - 1 workqueue:cifs-reconnect"
  dgen 71 30 blocked 30 5 1 inhibit; } >"$TMP/t"
out=$(days "$TMP/t")
assert_eq "MARK 01:10 a network-share reconnect prevented suspend. Check disconnected SMB mounts" \
  "$(echo "$out" | grep '^MARK')" "a refusal is an instant on the row, in words"
case "$out" in *"|warn|Didn't sleep|1 sleep attempt failed"*) r=0 ;; *) r=1 ;; esac
assert_eq 0 "$r" "and the day is headed by it"
assert_eq "SEG 01:11-01:41 hold " "$(echo "$out" | grep '^SEG' | tail -1)" \
  "the pause after a failed attempt is a hold, not activity"

# A gap is never drawn as something it was not.
{ dgen 0 60 blocked 30 5 0 schedule; dgen 600 60 blocked 30 5 0 schedule; } >"$TMP/t"
out=$(days "$TMP/t")
assert_eq "nodata" "$(echo "$out" | grep '^SEG' | sed -n 2p | awk '{print $3}')" \
  "an unexplained gap is a stretch of no record"
case "$out" in *"|none|No record for 9h|"*) r=0 ;; *) r=1 ;; esac
assert_eq 0 "$r" "and a day mostly unrecorded is headed by that, not by the schedule"

# A state this reader does not know claims nothing.
dgen 0 10 frobnicating 30 5 1 - >"$TMP/t"
assert_eq "nodata" "$(days "$TMP/t" | grep '^SEG' | awk '{print $3}')" "an unknown state is drawn as no record"

# Days follow the calendar: the day the clocks go back is 25 hours long, so a
# night after it still lands at the right hour of its own row.
OCT=1792882800   # Sun 25 Oct 2026 00:00 BST, Europe/London; clocks go back at 02:00
{ for ((i = 0; i < 1500; i++)); do printf '%s blocked 30 5 0 schedule\n' $((OCT + i * 60)); done; } >"$TMP/t"
out=$(days "$TMP/t" 0 9999999999 Europe/London)
assert_eq "LEN 25" "$(echo "$out" | grep '^LEN' | head -1)" "the day the clocks go back is 25 hours long"

finish
