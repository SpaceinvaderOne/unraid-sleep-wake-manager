#!/bin/bash
# include/summary.php - the settings, as something safe to paste into a forum.
#
# "What are your settings?" is the first question on any support thread, and
# the honest answer is forty controls across nine sections. This shows the
# three that always matter plus whatever the user actually changed, with every
# value through the masker on the way out.
source "$(dirname "$0")/harness.sh"
PLUG="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager"
INC="$PLUG/include/summary.php"

if ! command -v php >/dev/null 2>&1; then
  echo "$(basename "$0"): SKIPPED (php not installed)"
  exit 0
fi

cat >"$TMP/runner.php" <<'EOF'
<?php
require getenv('INC_PHP');
$defaults = parse_ini_file(getenv('DEFAULTS'));
$cfg = $defaults;
foreach (array_filter(explode('|', (string)getenv('OVERRIDE'))) as $kv) {
  [$k, $v] = array_pad(explode('=', $kv, 2), 2, '');
  $cfg[$k] = $v;
}
$b = swm_summary_build($cfg, $defaults, getenv('KEEP') === '1');
echo swm_summary_text($b, '9.9.9');
echo "---LEGEND---\n";
foreach ($b['legend'] as $l) echo $l['pseudo'], '=', $l['real'], "\n";
EOF
sum() { INC_PHP="$INC" DEFAULTS="$PLUG/default.cfg" OVERRIDE="$1" KEEP="${2:-0}" php "$TMP/runner.php"; }
has() { case "$out" in *"$1"*) return 0 ;; *) return 1 ;; esac; }
# Column padding is cosmetic and shifts whenever a label's length changes, so
# assertions match on the words rather than on the spacing between them.
hasn() { case "$(echo "$out" | tr -s ' ')" in *"$1"*) return 0 ;; *) return 1 ;; esac; }

# --- a stock install is three lines, not forty ----------------------------
# A setting left alone is not evidence. Listing all of them buries the ones
# that are, which is exactly what makes "paste your settings" so useless today.
out=$(sum "")
assert_rc 0 "the mode is always shown, whatever it is" has "Execute function:"
assert_rc 0 "so is the window" has "Sleep allowed during:"
assert_rc 0 "and the idle time" has "Idle time before sleep:"
assert_rc 0 "everything else is summarised as untouched" has "left at the default"
# PHP calls the string "0" falsy, so a plain array_filter over "0,1,2,3,4,5,6"
# silently drops Sunday and reports a six-day week on a stock install.
assert_rc 0 "a full week of allowed days reads as every day, Sunday included" \
  hasn "Sleep allowed during: any time · every day"
assert_eq 3 "$(echo "$out" | grep -cE '^  [A-Z].*: ')" "a stock install produces exactly the three core rows"

# --- a changed setting appears, under its own section ---------------------
out=$(sum "idleMinutes=45|checkArray=no")
assert_rc 0 "a changed value is shown" hasn "Wait for array disk inactivity: no"
assert_rc 0 "under its section heading" has "Idle conditions"
assert_rc 0 "and the core rows still carry their real values" hasn "Idle time before sleep: 45 min"

# --- keys that share a row are judged together ----------------------------
# "Stay awake while users are connected" is three keys. Any of them differing
# has to surface the row, or a user who turned off only the SMB half sees
# nothing and concludes the summary is broken.
out=$(sum "checkSMB=no")
assert_rc 0 "a row appears when any of its keys differs" hasn "Stay awake while users are connected: SSH/telnet"
case "$out" in *"open SMB files"*) hit=yes ;; *) hit=no ;; esac
assert_eq no "$hit" "and reads as one sentence rather than three booleans"

# --- secrets never appear, masked or not ----------------------------------
out=$(sum "plexEnable=yes|plexUrl=http://192.0.2.50:32400|plexToken=PLACEHOLDER_TEST_TOKEN")
assert_rc 0 "a media server is reported as configured" hasn "Plex at http://…:32400, token set"
case "$out" in *PLACEHOLDER_TEST_TOKEN*) hit=leaked ;; *) hit=safe ;; esac
assert_eq safe "$hit" "the token itself never appears"
case "$out" in *192.0.2.50*) hit=leaked ;; *) hit=safe ;; esac
assert_eq safe "$hit" "nor does the address it lives at"

# Even with the opt-out, which exists for names and not for credentials.
out=$(sum "plexEnable=yes|plexUrl=http://192.0.2.50:32400|plexToken=PLACEHOLDER_TEST_TOKEN" 1)
case "$out" in *PLACEHOLDER_TEST_TOKEN*) hit=leaked ;; *) hit=safe ;; esac
assert_eq safe "$hit" "the opt-out still does not expose a token"

# --- names become pseudonyms, with the key kept separate ------------------
out=$(sum "restartContainers=plex,sonarr|checkPoolList=viper")
assert_rc 0 "container names are replaced" hasn "Restart these containers after waking: container-1, container-2"
assert_rc 0 "and pool names too" hasn "Wait for pool inactivity: pool-1"
assert_rc 0 "the legend maps them back for the user's own screen" has "container-1=plex"
assert_rc 0 "and the document says the key is deliberately not in it" has "not included here"

out=$(sum "restartContainers=plex,sonarr" 1)
assert_rc 0 "the opt-out shows the real container names" hasn "Restart these containers after waking: plex, sonarr"
assert_eq "" "$(echo "$out" | sed -n '/---LEGEND---/,$p' | tail -n +2)" \
  "and needs no legend, because nothing was renamed"

# --- masking that had nothing to do is reported as such -------------------
# The opt-out is only worth offering when it would change something. A config
# that lists no containers, pools, hosts or processes has no names in it at
# all, so the legend is empty and the control is a switch wired to nothing.
out=$(sum "")
assert_eq "" "$(echo "$out" | sed -n '/---LEGEND---/,$p' | tail -n +2)" \
  "a config with no names in it produces an empty legend"
out=$(sum "restartContainers=plex")
assert_rc 0 "and one with a container name produces a legend entry" has "container-1=plex"

# --- a script body is never rendered, only measured -----------------------
out=$(sum "preScript=echo%20hi%0Aecho%20there")
assert_rc 0 "a custom script reports its length and behaviour" hasn "Custom script before sleep: set, 2 lines, cancels sleep on failure"
case "$out" in *"echo"*) hit=leaked ;; *) hit=safe ;; esac
assert_eq safe "$hit" "and never a line of what it contains"

# --- every label still exists on the settings page ------------------------
# The whole point of this file is that it uses the exact on-screen wording. A
# label edited on the page and forgotten here would leave the summary quietly
# describing a control that no longer goes by that name, so the drift fails
# the build instead.
missing=0
while IFS= read -r lab; do
  grep -qF "_($lab)_" "$PLUG/SleepWakeSettings.page" || { echo "  no such label on the page: $lab"; missing=$((missing+1)); }
done < <(INC_PHP="$INC" php -r 'require getenv("INC_PHP"); foreach (swm_summary_rows() as $r) echo $r[1], "\n";')
assert_eq 0 "$missing" "every summary label matches the wording on the settings page"

# --- every config key is accounted for ------------------------------------
# A key nobody covers is a setting that can be changed without ever appearing
# in a summary - which is precisely the setting somebody will be asked about.
uncovered=$(INC_PHP="$INC" DEFAULTS="$PLUG/default.cfg" php -r '
  require getenv("INC_PHP");
  $keys = array_keys(parse_ini_file(getenv("DEFAULTS")));
  $seen = [];
  foreach (swm_summary_rows() as $r) foreach ($r[2] as $k) $seen[$k] = 1;
  // monitorDays/monitorUntil are the Monitor period, shown on the Status tab
  // while it runs and meaningless afterwards. All other settings, including
  // electricity price, must be available in the summary.
  // Avoid apostrophes here: this PHP lives inside a single-quoted shell string.
  foreach (["monitorDays","monitorUntil"] as $x) $seen[$x] = 1;
  echo implode(" ", array_diff($keys, array_keys($seen)));')
assert_eq "" "$uncovered" "no config key is left out of the summary entirely"

# --- windows say what they do -----------------------------------------------
out=$(sum "sleepWindows=06:00-23:00/idle15,23:00-06:00/shutdown/idle10@0.6")
assert_rc 0 "each window is described with its action and idle" hasn "06:00-23:00 (sleep, 15 min), 23:00-06:00 (shut down, 10 min, Sun Sat)"
out=$(sum "sleepWindows=23:00-06:00|service=2")
assert_rc 0 "a window with no action reports the default" hasn "23:00-06:00 (shut down, 30 min)"
out=$(sum "sleepWindows=23:00-06:00/shutdown/nowake")
assert_rc 0 "opting out of the wake is said" hasn "(shut down, 30 min, no wake for it)"

# --- the knowledge catalog covers every summary row, and nothing imaginary --
# Three places name a setting: the Settings page (the truth), the summary
# (quotes it), and the assistant's catalog (explains it). One test holds all
# three together so a renamed control breaks the build instead of quietly
# orphaning its explanation.
missing=$(INC_PHP="$INC" KN="$PLUG/include/knowledge.php" php -r '
  require getenv("INC_PHP"); require getenv("KN");
  $cat = swm_knowledge_settings();
  $out = [];
  foreach (swm_summary_rows() as $r) if (!isset($cat[$r[1]])) $out[] = $r[1];
  echo implode("|", $out);')
assert_eq "" "$missing" "every settings row has a catalog explanation"

# The catalog may explain MORE rows than the summary shows - "Wake lead time"
# and "Disks to ignore" are real on-screen controls the summary folds into
# sibling rows - so phantoms are judged against the page itself, the truth.
phantom=0
while IFS= read -r lab; do
  grep -qF "_($lab)_" "$PLUG/SleepWakeSettings.page" || { echo "  catalog explains a control the page does not have: $lab"; phantom=$((phantom+1)); }
done < <(KN="$PLUG/include/knowledge.php" php -r 'require getenv("KN"); foreach (array_keys(swm_knowledge_settings()) as $l) echo $l, "\n";')
assert_eq 0 "$phantom" "and the catalog explains nothing that does not exist on the page"

# --- the electricity price is data, not display trivia ---------------------
out=$(sum "powerRate=0.25|powerCurrency=GBP|powerIdleW=120")
assert_rc 0 "the price renders with its currency" hasn "Electricity price: £0.25 per kWh"
out=$(sum "")
case "$(echo "$out" | tr -s ' ')" in *"Electricity price"*) hit=shown ;; *) hit=hidden ;; esac
assert_eq hidden "$hit" "and an unset price stays out of the changed-only summary"

finish
