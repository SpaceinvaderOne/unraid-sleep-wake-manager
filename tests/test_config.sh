#!/bin/bash
source "$(dirname "$0")/harness.sh"
DAEMON="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake"

export SWM_CFG="$TMP/test.cfg" SWM_RUN="$TMP/run"; mkdir -p "$SWM_RUN"
SWM_LIB=1 source "$DAEMON"

swm_load_config   # no cfg file present -> pure defaults
assert_eq 30 "$swm_idleMinutes" "default idleMinutes"
assert_eq yes "$swm_checkArray" "default checkArray"
assert_eq "" "$swm_checkPoolList" "default checkPoolList empty"
assert_eq "0,1,2,3,4,5,6" "$swm_sleepDays" "default sleepDays"

cat >"$SWM_CFG" <<'EOF'
idleMinutes="45"
netThresholdKB="100"
wakeTimes="03:00=backup,07:00=morning"
badkey!="ignored"
EOF
swm_load_config
assert_eq 45 "$swm_idleMinutes" "cfg overrides default"
assert_eq "03:00=backup,07:00=morning" "$swm_wakeTimes" "csv value loads"
assert_eq yes "$swm_checkArray" "unset key keeps default"

cat >"$SWM_CFG" <<'BCEOF'
sleepWindowStart="22:00"
sleepWindowEnd="06:00"
BCEOF
swm_load_config
assert_eq "22:00-06:00" "$swm_sleepWindows" "pre-multi-window cfg synthesizes list"
printf 'sleepWindows=""\nsleepWindowStart="22:00"\nsleepWindowEnd="06:00"\n' >"$SWM_CFG"
swm_load_config
assert_eq "" "$swm_sleepWindows" "explicit empty sleepWindows wins over old pair"
printf 'idleMinutes="99"' >"$SWM_CFG"
swm_load_config
assert_eq 99 "$swm_idleMinutes" "last line without newline still loads"

printf 'idleMinutes="45"\r\n' >"$SWM_CFG"
swm_load_config
assert_eq 45 "$swm_idleMinutes" "CRLF-terminated value loads without trailing CR"

printf 'idleMinutes="abc"\r\n' >"$SWM_CFG"
swm_load_config
assert_eq 30 "$swm_idleMinutes" "non-numeric idleMinutes falls back to default 30"

printf 'processList="rclone , HandBrakeCLI"\nvmPolicies="vm1=pause , vm2=block"\n' >"$SWM_CFG"
swm_load_config
assert_eq "rclone,HandBrakeCLI" "$swm_processList" "csv spaces normalized"
assert_eq "vm1=pause,vm2=block" "$swm_vmPolicies" "vmPolicies normalized"
# leading zeros must not reach bash arithmetic (09 is a fatal error there,
# 010 would silently mean 8) - a hand-edited cfg can easily contain them
cat >"$SWM_CFG" <<'ZEROEOF'
idleMinutes="08"
holdoff="09"
preTimeout="010"
minSleep="007"
netThresholdKB="0100"
ZEROEOF
swm_load_config
assert_eq 8 "$swm_idleMinutes" "idleMinutes 08 parses as 8, not an error"
assert_eq 9 "$swm_holdoff" "holdoff 09 parses as 9"
assert_eq 10 "$swm_preTimeout" "preTimeout 010 parses as 10, not octal 8"
assert_eq 7 "$swm_minSleep" "minSleep 007 parses as 7"
assert_eq 100 "$swm_netThresholdKB" "netThresholdKB 0100 parses as 100, not 64"
# and they are usable in arithmetic without erroring
assert_rc 0 "normalised values are arithmetic-safe" bash -c "[[ $swm_holdoff -gt 0 && $swm_idleMinutes -gt 0 ]]"

: >"$SWM_CFG"
swm_load_config
assert_eq g "$swm_wolOptions" "magic packet is the default WOL setting"

# A csv field must never pathname-expand. The daemon's cwd on a live server is
# /usr/local/emhttp, so a process entry like "log*" would silently become every
# matching file there and stop matching the process the user actually named.
# Run in the parent shell, not a subshell - assertions inside ( ) never reach
# the harness's counters, so a failure would look like a pass.
mkdir -p "$TMP/globbait" && : >"$TMP/globbait/logfile1" && : >"$TMP/globbait/logfile2"
swm_globtest_dir=$PWD
cd "$TMP/globbait"
swm_split "log*,plex"
assert_eq 2 "${#SWM_SPLIT[@]}" "a csv field with a glob character is not expanded"
assert_eq "log*" "${SWM_SPLIT[0]}" "the glob character survives verbatim"
swm_split ""
assert_eq 0 "${#SWM_SPLIT[@]}" "an empty list splits to nothing"
swm_split "a b,c=d,  spaced  "
assert_eq 3 "${#SWM_SPLIT[@]}" "spaces and = inside fields do not split them"
assert_eq "a b" "${SWM_SPLIT[0]}" "a field containing a space is one field"
cd "$swm_globtest_dir"

finish
