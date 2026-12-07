#!/bin/bash
# include/export.php - the diagnostic bundle a user hands to an AI model.
#
# This is the highest-stakes rendering in the plugin: everything it emits is
# designed to be pasted into somebody else's model. The tests are therefore
# mostly about what must NOT appear - and about the prompt itself, which is as
# much a part of the product as the data underneath it.
source "$(dirname "$0")/harness.sh"
PLUG="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager"
INC="$PLUG/include/export.php"

if ! command -v php >/dev/null 2>&1; then
  echo "$(basename "$0"): SKIPPED (php not installed)"
  exit 0
fi

cat >"$TMP/runner.php" <<'EOF'
<?php
require getenv('INC_PHP');
$defaults = parse_ini_file(getenv('DEFAULTS'));
$cfg = $defaults;
$cfg['service'] = '1'; $cfg['idleMinutes'] = '10';
$cfg['netThresholdKB'] = '100'; $cfg['netInterface'] = 'eth0';
$cfg['plexEnable'] = 'yes'; $cfg['plexUrl'] = 'http://192.0.2.50:32400';
$cfg['plexToken'] = 'hunter2secret';
$cfg['restartContainers'] = 'paperless-ngx';
$cfg['vmPolicies'] = 'example-vm=block,Windows 11=pause';
$cfg['powerRate'] = '0.25'; $cfg['powerCurrency'] = 'GBP'; $cfg['powerIdleW'] = '120';

$data = [
  'version' => '9.9.9', 'unraid' => '7.3.2', 'kernel' => '6.18.38-Unraid',
  'memSleep' => 's2idle [deep]',
  'cfg' => $cfg, 'defaults' => $defaults,
  'status' => ['state' => 'blocked', 'timer' => 7, 'idleMinutes' => 10, 'windowIdle' => 15,
               'windowState' => 'shut', 'windowAt' => 1787252400,
               'nextWake' => 1787290000, 'nextWakeLabel' => ',safety',
               'lastFail' => 'Radarr would not pause (waiting on a user share)',
               'lastFailAt' => 1787200000],
  'checks' => [
    ['name' => 'network', 'kind' => 'gate', 'state' => 'blocked',
     'reason' => 'network 242 KB/s on eth0 (limit 100) - mostly paperless-ngx (198 KB/s)'],
    ['name' => 'smb', 'kind' => 'activity', 'state' => 'active',
     'reason' => '1 open SMB file - film.mkv (example-user on example-client)'],
    ['name' => 'disks', 'kind' => 'activity', 'state' => 'ok', 'reason' => ''],
  ],
  'ready' => [
    ['state' => 'ok', 'title' => 'This server can properly sleep', 'detail' => 'It supports true suspend-to-RAM.'],
  ],
  'report' => [
    'minutes' => ['slept' => 120, 'counting' => 30, 'blocked' => 60, 'off' => 0, 'nodata' => 15],
    'eligible' => 200, 'waived' => 900,
    'blockers' => ['smb' => 90, 'network' => 40],
    'refusals' => [['t' => 1787200000, 'code' => 'freeze:Radarr']],
    'bands' => [
      ['t' => 1787140000, 'end' => 1787147200, 'state' => 'slept', 'why' => []],
      ['t' => 1787147200, 'end' => 1787150000, 'state' => 'blocked', 'why' => ['network']],
      ['t' => 1787150000, 'end' => 1787150300, 'state' => 'counting', 'why' => []],
    ],
    'findings' => [
      ['kind' => 'cause', 'text' => 'Smb held sleep off for 1h 30m - 45% of the time sleep was allowed.'],
    ],
    'net' => [],
    'floor' => ['samples' => 400, 'typical' => 19, 'p90' => 283, 'peak' => 6523, 'suggest' => 425],
  ],
  'periodDays' => 7, 'from' => 1786600000, 'to' => 1787204600,
  'dayRows' => [['Mon 17 Aug', 120, 60, 0]],
  'attr' => ['paperless-ngx 198', 'example-vm 42'],
  'history' => ['1787132827 sleep (requested by 192.0.2.31 (example-laptop))',
                '1787132945 wake (external (WOL / power button))',
                '1787119132 veto: NVIDIA GPU teardown'],
  'monitorWould' => 0,
  'savings' => ['slept' => 34327, 'since' => 1786763435, 'kwh' => 1.09, 'cost' => 0.27,
                'symbol' => '£', 'haveRate' => true, 'havePower' => true],
  'gpus' => ['NVIDIA Corporation GB202 [GeForce RTX 5090]', 'Intel Corporation Raptor Lake-S UHD Graphics'],
  'macs' => ['eth0' => '02:00:00:00:00:50'],
  'assistant' => getenv('ASSIST') === '1',
  'names' => [
    'container' => ['paperless-ngx', 'plex', 'Radarr', 'sonarr-and-thirty-more'],
    'vm' => ['example-vm'],
    'user' => ['example-user'],
    'host' => ['example-client', '192.0.2.31', 'example-laptop'],
    'file' => ['film.mkv'],
    'share' => ['Paperless'],
  ],
];
$b = swm_export_build($data, getenv('KEEP') === '1');
echo $b['text'];
echo "\n---LEGEND---\n";
foreach ($b['legend'] as $l) echo $l['pseudo'], '=', $l['real'], "\n";
EOF
build() { INC_PHP="$INC" DEFAULTS="$PLUG/default.cfg" KEEP="${1:-0}" ASSIST="${2:-0}" TZ=UTC php "$TMP/runner.php"; }
out=$(build)
has() { case "$out" in *"$1"*) return 0 ;; *) return 1 ;; esac; }

# --- the prompt is part of the product -------------------------------------
assert_rc 0 "the document opens by saying what it is and what to do" has "help me get my Unraid server to sleep"
assert_rc 0 "the grounding rule is stated outright" has "Only cite numbers that appear in this document"
assert_rc 0 "settings must be named exactly, with a value to try" has "give the specific value to try"
assert_rc 0 "the glossary explains gate versus activity" has "FREEZES"
assert_rc 0 "and eligible time" has "Eligible time"
assert_rc 0 "and the floor-versus-limit trap" has "can never be met"

# --- names are pseudonyms everywhere they appear ---------------------------
# The same container appears in a check reason, the attribution list and the
# restart setting; one pseudonym must cover all three or the document lies.
n=$(echo "$out" | grep -o 'container-1' | wc -l | tr -d ' ')
assert_rc 0 "a container is masked in the check reason" has "mostly container-1 (198 KB/s)"
assert_rc 0 "and in the attribution list" has "container-1: 198 KB/s"
assert_rc 0 "and in the settings" has "Restart these containers after waking: container-1"
doc=$(echo "$out" | sed -n '1,/---LEGEND---/p' | sed '$d')
case "$doc" in *paperless-ngx*) hit=leaked ;; *) hit=safe ;; esac
assert_eq safe "$hit" "the real name appears nowhere in the document itself"

assert_rc 0 "a VM in the attribution list is masked as a vm" has "vm-1: 42 KB/s"
assert_rc 0 "the SMB reason masks file, user and machine alike" has "1 open SMB file - file-1 (user-1 on host-1)"
assert_rc 0 "the kernel refusal masks the task it names" has "container-2 would not pause"

# --- the legend is exactly what the document uses --------------------------
# Thirty containers are candidates; the document mentions two. A legend that
# lists all thirty is a key nobody reads.
case "$out" in *sonarr-and-thirty-more*) hit=leaked ;; *) hit=ok ;; esac
assert_eq ok "$hit" "an unmentioned candidate appears nowhere"
legend=$(echo "$out" | sed -n '/---LEGEND---/,$p')
case "$legend" in *sonarr-and-thirty-more*) hit=inflated ;; *) hit=lean ;; esac
assert_eq lean "$hit" "and earns no legend entry"
case "$legend" in *container-1=paperless-ngx*) hit=yes ;; *) hit=no ;; esac
assert_eq yes "$hit" "while every used pseudonym maps back"

# --- secrets and addresses never appear, and the legend stays out ----------
case "$out" in *hunter2secret*) hit=leaked ;; *) hit=safe ;; esac
assert_eq safe "$hit" "the media token never appears"
case "$out" in *192.0.2.50*) hit=leaked ;; *) hit=safe ;; esac
assert_eq safe "$hit" "nor the media server's address"
doc=$(echo "$out" | sed -n '1,/---LEGEND---/p')
case "$doc" in *"The mapping back to real names exists only on the owner"*) hit=yes ;; *) hit=no ;; esac
assert_eq yes "$hit" "the document tells the model the names are pseudonyms"

# --- the data sections carry what the model needs --------------------------
assert_rc 0 "time accounting distinguishes permitted from waived" has "Sleep was permitted for 3h 20m"
assert_rc 0 "the blocker table is present" has "| smb | 90 |"
assert_rc 0 "refused suspends are listed with their kernel reason" has "Refused suspends"
assert_rc 0 "the network floor is stated with its basis" \
  has "typically (median) 19 KB/s, 9 minutes in 10 under 283 KB/s, busiest single minute 6523"
assert_rc 0 "and declares itself the source of the findings, so the two cannot be read as rivals" \
  has "same figures the findings above are derived from"
assert_rc 0 "the prompt forbids reclassifying check kinds" has "Do not reclassify"
assert_rc 0 "day rows render" has "| Mon 17 Aug | 2h | 1h |"
assert_rc 0 "history events are dated, not epoch-stamped" has "2026-08-19"
assert_rc 0 "mem_sleep is interpreted, not just quoted" has "true suspend-to-RAM selected"

# --- the opt-out keeps names but never secrets -----------------------------
out=$(build 1)
assert_rc 0 "with real names on, the container is itself" has "mostly paperless-ngx"
assert_rc 0 "and the refusal names the real task" has "Radarr would not pause"
case "$out" in *hunter2secret*) hit=leaked ;; *) hit=safe ;; esac
assert_eq safe "$hit" "the token stays hidden regardless"
case "$out" in *"exists only on the owner"*) hit=present ;; *) hit=absent ;; esac
assert_eq absent "$hit" "and the pseudonym note is dropped, since nothing is masked"

# --- the clock facts: answering "when will it next sleep?" -----------------
out=$(build)
assert_rc 0 "the bundle knows what time it is" has "Server local time:"
assert_rc 0 "the countdown is quoted against the window's own idle, not the global one" has "countdown 7 of 15 min remaining"
assert_rc 0 "and when the window next opens" has "Sleep window: shut, next opens"
assert_rc 0 "and the next programmed wake, with the safety net named" has "(safety net)"
assert_rc 0 "every display adapter is listed, not just NVIDIA" has "UHD Graphics"

# --- the knowledge block: commands, catalog, pitfalls -----------------------
assert_rc 0 "wake commands are included" has "wakeonlan"
assert_rc 0 "masked builds point at the Guide tab instead of printing MACs" \
  has "shown on the plugin's Guide tab"
case "$out" in *02:00:00*) hit=leaked ;; *) hit=safe ;; esac
assert_eq safe "$hit" "a MAC never appears in the masked build"
assert_rc 0 "the catalog explains settings, not just lists them" \
  has "pause (suspend+resume, clock resynced via guest agent)"
assert_rc 0 "the pitfalls carry the ErP lesson" has "ErP/EuP"

out=$(build 1)
assert_rc 0 "the unmasked build carries the real MAC in the commands" has "wakeonlan 02:00:00:00:00:50"

# --- the timeline: last 24h as a sequence -----------------------------------
out=$(build)
assert_rc 0 "the timeline renders sleeps with their span" has "Timeline, last 24 hours"
assert_rc 0 "a sleep band appears however short" has ": slept"
assert_rc 0 "refusals stand out in the sequence, masked like everything else" has "SLEEP REFUSED - container-2 would not pause"

# --- assistant variant: everything valued, nothing padded -------------------
out=$(build 1 1)
assert_rc 0 "the assistant sees every setting's value, defaults included" \
  has "Minimum useful sleep: 15 min"
assert_rc 0 "and each VM's own policy" has "Per-VM policies: example-vm=block, Windows 11=pause"
# ok-state readiness detail is reassurance prose for humans; the assistant
# gets the title and keeps the tokens.
case "$out" in *"It supports true suspend-to-RAM."*) hit=padded ;; *) hit=lean ;; esac
assert_eq lean "$hit" "an ok readiness check is title-only for the assistant"
out=$(build 0 0)
assert_rc 0 "the frontier export keeps the ok details - a human may read it" \
  has "It supports true suspend-to-RAM."

# --- the small-model budget, pinned -----------------------------------------
# The bundle is rebuilt per message and prefill is the responsiveness, so its
# size is a hard limit: past ~16k characters (~4k tokens) a 12 GB card stops
# being a comfortable host and a small model reasons worse, not better.
n=$(build 1 1 | wc -c | tr -d " ")
assert_rc 0 "the assistant bundle stays inside the small-model budget ($n chars)" test "$n" -lt 16000

# --- a savings question is answerable from measured figures -----------------
# The bundle includes the configured price and the plugin's computed savings,
# so an answer uses measured figures rather than a model doing energy maths.
out=$(build 1 1)
assert_rc 0 "the electricity price reaches the bundle" has "Electricity price:"
assert_rc 0 "with the measured savings already computed" \
  has "9h 32m asleep, 1.09 kWh saved (£0.27 at the configured price)"

# --- who-requested-it attribution masks like any other host ----------------
# The activity log can name who asked for a sleep. That name (SSH client IP and
# an optional label) is exactly the kind of thing self-hosters do not want in a
# frontier paste, so it masks; the local assistant sees it as-is.
out=$(build)
doc=$(echo "$out" | sed -n '1,/---LEGEND---/p' | sed '$d')
case "$doc" in *192.0.2.31*) hit=leaked ;; *) hit=safe ;; esac
assert_eq safe "$hit" "the requester IP never appears in the masked export"
case "$doc" in *example-laptop*) hit=leaked ;; *) hit=safe ;; esac
assert_eq safe "$hit" "nor the requester label"
assert_rc 0 "the event survives, attributed to a pseudonymous host" has "sleep (requested by host-"

out=$(build 1)
assert_rc 0 "the opt-out keeps the real requester in the log" has "requested by 192.0.2.31 (example-laptop)"

finish
