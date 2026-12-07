#!/bin/bash
# Coverage for include/update.sleepwake.php - the $_POST normalization that
# runs before the cfg file is written. Runs against the real file via php -r
# (no reimplementation to drift out of sync). Skips cleanly on a machine
# without php, same convention as test_stripjs.sh does for node.
source "$(dirname "$0")/harness.sh"
UPDATE="${UPDATE_PHP_UNDER_TEST:-$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/include/update.sleepwake.php}"

if ! command -v php >/dev/null 2>&1; then
  echo "$(basename "$0"): SKIPPED (php not installed)"
  exit 0
fi

RUNNER="$TMP/runner.php"
cat >"$RUNNER" <<'EOF'
<?php
$_POST = [];
if (getenv('IN_VMPOL') !== false) $_POST['vmPolicies'] = getenv('IN_VMPOL');
if (getenv('IN_POOLS') !== false) $_POST['checkPoolList'] = getenv('IN_POOLS');
if (getenv('IN_EXCL') !== false) $_POST['arrayExclude'] = getenv('IN_EXCL');
if (getenv('IN_WINS') !== false) $_POST['sleepWindows'] = getenv('IN_WINS');
if (getenv('IN_DEFAULT')) $_POST['#default'] = '1';
$_POST['#command'] = 'restart-service';
$save = true;
$log = '';
function write_log($message) { $GLOBALS['log'] = $message; }
require getenv('UPDATE_PHP');
if (!$save) {
  if (getenv('IN_LOG')) { echo $log; exit; }
  echo isset($_POST['#command']) ? 'RESTART' : 'REJECTED'; exit;
}
echo ($_POST['vmPolicies'] ?? '')."\n";
echo ($_POST['checkPoolList'] ?? '')."\n";
echo ($_POST['arrayExclude'] ?? '')."\n";
echo ($_POST['sleepWindows'] ?? '')."\n";
EOF

run() { UPDATE_PHP="$UPDATE" IN_VMPOL="$1" IN_POOLS="$2" php "$RUNNER"; }
excl() { UPDATE_PHP="$UPDATE" IN_EXCL="$1" php "$RUNNER" | sed -n 3p; }
wins() { local out; out=$(UPDATE_PHP="$UPDATE" IN_WINS="$1" php "$RUNNER"); if [[ $out == REJECTED || $out == RESTART ]]; then printf '%s' "$out"; else printf '%s\n' "$out" | sed -n 4p; fi; }

# "=" inside a VM name is fully recoverable (no comma involved to have
# already split it apart client-side) - it must be stripped from the name,
# not left to be misread as a second name=policy pair
out=$(run 'weird=vm=pause,plain=block' '')
assert_eq "weirdvm=pause,plain=block" "$(echo "$out" | sed -n 1p)" "= in a vm name is stripped, policy is kept intact"

# a "," inside a name has already split the entry apart before it reaches
# $_POST (the browser joins name=policy pairs with ","); the orphaned
# nameless remainder must be dropped, not stored as a bogus entry
out=$(run 'my,vm=block,plain=pause' '')
assert_eq "vm=block,plain=pause" "$(echo "$out" | sed -n 1p)" "an orphaned comma-split token is dropped, not stored malformed"

# pool names: same two characters, no "=" split at all - just strip and rejoin
out=$(run '' 'pool=zfs,cache,extra=1')
assert_eq "poolzfs,cache,extra1" "$(echo "$out" | sed -n 2p)" "= and , are stripped from pool names too"

# "all" is a sentinel, not a name list - must survive untouched
out=$(run '' 'all')
assert_eq "all" "$(echo "$out" | sed -n 2p)" "the checkPoolList=all sentinel is left alone"

# Array exclusions are whitelisted rather than scrubbed. This list decides which
# disks are allowed to be busy while the machine suspends, so anything that is
# not a slot Unraid itself named has to be dropped outright - cleaning it up
# risks turning junk into something that goes on to match a real disk.
assert_eq "disk2" "$(excl 'disk2')" "a real slot survives"
assert_eq "parity,parity2,disk1,disk12" "$(excl 'parity,parity2,disk1,disk12')" "so do parity slots and two-digit disks"
assert_eq "" "$(excl 'cache')" "a pool name is not an array slot and is dropped"
assert_eq "" "$(excl 'disk')" "a bare prefix is dropped"
assert_eq "" "$(excl '../../etc/passwd')" "a path is dropped rather than sanitised into a name"
assert_eq "" "$(excl 'disk1;reboot')" "so is anything carrying shell punctuation"
assert_eq "disk1" "$(excl 'disk1,disk1,disk1')" "a repeated slot is stored once"
assert_eq "disk1,disk3" "$(excl ' disk1 , disk3 ')" "spacing a user typed is not a reason to drop a disk"

# Window options are validated to the daemon's grammar before the cfg is
# written, so a crafted POST cannot store a window the daemon would skip.
assert_eq "23:00-06:00/shutdown/idle10@0.6" "$(wins '23:00-06:00/shutdown/idle10@0.6')" "a well-formed window is kept as it is"
assert_eq "23:00-06:00/shutdown/idle10" "$(wins '23:00-06:00/idle010/shutdown')" "options are written in canonical order, idle in base 10"
assert_eq "REJECTED" "$(wins '06:00-23:00,23:00-06:00/hibernate')" "one invalid window rejects the entire save"
assert_eq "REJECTED" "$(wins '23:00-06:00/idle0')" "idle out of range rejects the save"
assert_eq "REJECTED" "$(wins '23:00-06:00/sleep/shutdown')" "so does a duplicate action"
assert_eq "23:00-06:00/shutdown/nowake" "$(wins '23:00-06:00/nowake/shutdown')" "nowake is kept"
assert_eq "06:00-23:00,23:00-06:00" "$(wins ' 06:00-23:00 , 23:00-06:00 ')" "plain windows are untouched beyond the usual trim"

# shared grammar corpus - keep in step with the other two suites
assert_eq "23:00-06:00/shutdown/idle10@0.6" "$(wins '23:00-06:00/shutdown/idle10@0.6')" "corpus: full grammar accepted"
assert_eq "06:00-23:00" "$(wins '06:00-23:00')" "corpus: a plain window accepted"
assert_eq "REJECTED" "$(wins '23:00-06:00/sleep/')" "corpus: a trailing slash after an option is unparseable"
assert_eq "REJECTED" "$(wins '23:00-06:00/')" "corpus: a bare trailing slash is unparseable"
assert_eq "REJECTED" "$(wins '23:00-06:00//sleep')" "corpus: a doubled slash is unparseable"
assert_eq "REJECTED" "$(wins '23:00-06:00/hibernate')" "corpus: an unknown option is unparseable"
assert_eq "REJECTED" "$(wins '23:00-06:00/idle0')" "corpus: idle 0 is out of range"

assert_eq "" "$(wins '')" "intentionally empty windows remain unrestricted"
assert_eq "REJECTED" "$(wins '23:00-06:00/idle18446744073709553056')" "corpus: overflowing idle rejects the save"
assert_eq "23:00-06:00/idle1440" "$(wins '23:00-06:00/idle00000000000000000000001440')" "corpus: zero padding preserves bounded idle"
assert_eq "REJECTED" "$(wins '23:00-06:00/idle00000000000000000000001441')" "corpus: zero padding cannot conceal out of range idle"
for invalid in '23:00-06:00/0' '23:00-06:00/sleep/0' '"' '"23:00-06:00"' '24:00-06:00' '23:60-06:00' '23:00-06:00,' ',' '0' '23:00-06:00/idle18446744073709551617'; do
  assert_eq "REJECTED" "$(wins "$invalid")" "invalid schedule rejects save and restart: $invalid"
done
assert_eq "23:00-06:00/hibernate" "$(IN_DEFAULT=1 wins '23:00-06:00/hibernate')" "Default remains available with an invalid current schedule"

assert_eq 'Settings not saved. Correct the invalid sleep window, then apply your settings again.' "$(UPDATE_PHP="$UPDATE" IN_WINS='bad' IN_LOG=1 php "$RUNNER")" "rejected save explains how to correct it"

# Feed accepted settings through the real daemon; a rejected POST keeps the
# existing restriction rather than turning it into unrestricted eligibility.
DAEMON="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake"
export SWM_RUN="$TMP/run"; mkdir -p "$SWM_RUN"
SWM_LIB=1 source "$DAEMON"; swm_defaults
swm_localtime() { echo '3 12 00'; }
swm_sleepDays='0,1,2,3,4,5,6'
for swm_service in 1 2; do
  swm_sleepWindows='23:00-06:00'
  result=$(wins '23:00-06:00/hibernate')
  [[ $result == REJECTED ]] || swm_sleepWindows=$result
  swm_window_now
  assert_eq no "$SWM_WIN_OPEN" "rejected schedule retains daytime restriction in mode $swm_service"
  swm_sleepWindows=$(wins '')
  swm_window_now
  assert_eq yes "$SWM_WIN_OPEN" "explicit empty schedule allows daytime in mode $swm_service"
done

finish
