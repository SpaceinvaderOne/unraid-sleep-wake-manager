#!/bin/bash
# User Scripts integration. The plugin stores each script in its own folder
# under /boot, with a "name" file holding a label the user can change - so the
# folder is the identity and the name is only for display. Folder names contain
# spaces routinely, /boot is FAT so files are non-executable and often carry
# CRLF, and a script may declare its own interpreter.
source "$(dirname "$0")/harness.sh"
DAEMON="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake"
export SWM_RUN="$TMP/run" SWM_USER_SCRIPTS="$TMP/us" SWM_USER_SCRIPTS_PLG="$TMP/us.plg"
mkdir -p "$SWM_RUN" "$SWM_USER_SCRIPTS"
SWM_LIB=1 source "$DAEMON"; swm_defaults

mk() { # $1 folder, $2 friendly name, $3 script body
  mkdir -p "$SWM_USER_SCRIPTS/$1"
  printf '%s\n' "$2" >"$SWM_USER_SCRIPTS/$1/name"
  printf '%s' "$3" >"$SWM_USER_SCRIPTS/$1/script"
  chmod 600 "$SWM_USER_SCRIPTS/$1/script"   # as it is on FAT: never executable
}

# --- detection ---
assert_rc 0 "the plugin is detected when its scripts directory exists" swm_us_installed
saved=$SWM_USER_SCRIPTS; export SWM_USER_SCRIPTS="$TMP/nope" SWM_USER_SCRIPTS_PLG="$TMP/nope.plg"
assert_rc 1 "and reported absent when it is not installed" swm_us_installed
export SWM_USER_SCRIPTS="$saved" SWM_USER_SCRIPTS_PLG="$TMP/us.plg"

# --- listing ---
mk "0000" "Sync to Nebu" $'#!/bin/bash\necho sync\n'
mk "Check for duplicate media files" "Check for duplicate media files" $'#!/bin/bash\ntrue\n'
mk "Mount remote vps" "mount via sshfs" $'#!/bin/bash\ntrue\n'
: >"$SWM_USER_SCRIPTS/._appledouble"          # litter from editing over SMB
mkdir -p "$SWM_USER_SCRIPTS/._alsolitter"
mkdir -p "$SWM_USER_SCRIPTS/noscript"          # a folder with no script file

assert_eq 3 "$(swm_us_list | wc -l | tr -d ' ')" "only real scripts are listed"
assert_eq "mount via sshfs" "$(swm_us_list | awk -F'\t' '$1=="Mount remote vps"{print $2}')" \
  "the friendly name is used for display, not the folder name"
assert_eq "Check for duplicate media files" \
  "$(swm_us_list | awk -F'\t' '$1=="Check for duplicate media files"{print $2}')" \
  "a folder name containing spaces survives listing"

# a script whose name file is missing falls back to the folder name
mkdir -p "$SWM_USER_SCRIPTS/nameless"; printf 'true\n' >"$SWM_USER_SCRIPTS/nameless/script"
assert_eq "nameless" "$(swm_us_list | awk -F'\t' '$1=="nameless"{print $2}')" \
  "a script with no name file falls back to its folder name"

# --- preparation: the three things /boot does to a script ---
mk "crlf" "crlf" $'#!/bin/bash\r\necho "carriage returns removed"\r\n'
p=$(swm_us_prepare crlf)
assert_rc 0 "a script on FAT is made runnable" test -x "$p"
assert_eq "" "$(tr -cd '\r' <"$p")" "carriage returns are stripped"
assert_eq "carriage returns removed" "$("$p")" "and it actually runs"

mk "noshebang" "no shebang" 'echo "shebang added for me"'
p=$(swm_us_prepare noshebang)
assert_eq "#!/bin/bash" "$(head -1 "$p")" "a script with no shebang gets bash"
assert_eq "shebang added for me" "$("$p")" "and runs"

# a User Scripts script may be written in PHP or another language: prepending bash would break it
mk "ownshebang" "php one" $'#!/usr/bin/env cat\nnot bash at all\n'
p=$(swm_us_prepare ownshebang)
assert_eq "#!/usr/bin/env cat" "$(head -1 "$p")" "a script that declares its own interpreter keeps it"
assert_eq 1 "$(grep -c '^#!' "$p")" "and does not get a second shebang bolted on top"

assert_rc 1 "a folder that no longer exists cannot be prepared" swm_us_prepare gone-away
# --- the asynchronous phase ---
# This is the reason for the whole design. A pre-sleep script can legitimately
# run for an hour, and running it inline would block the daemon for that hour:
# the status page freezes, and nothing notices that someone has started using
# the server, so it suspends a machine in use once the script finishes.
export SWM_PROC="$TMP/proc" SWM_SYS="$TMP/sys" SWM_DISKS_INI="$TMP/disks.ini" SWM_CFG="$TMP/cfg"
mkdir -p "$SWM_PROC" "$SWM_SYS/power"; : >"$SWM_CFG"; : >"$SWM_DISKS_INI"
printf 'mdResync=0\n' >"$SWM_PROC/mdstat"
swm_defaults
swm_service=1 swm_dryRun=yes swm_idleMinutes=1 swm_minSleep=0 swm_notify=off
swm_checkArray=no swm_checkPoolList="" swm_extraDisks="" swm_pingHosts=""
swm_checkSMB=no swm_checkSessions=no swm_netThresholdKB="" swm_sleepWindows=""
swm_wakeTimes="" swm_maxSleepHours=0 swm_wakeForTasks="" swm_vmMode=ignore
swm_processList="" swm_checkMover=no swm_preFailMode=cancel

enc() { python3 -c "import sys,urllib.parse; print(urllib.parse.quote(sys.argv[1]))" "$1"; }

mk "slow one" "A slow backup" $'#!/bin/bash\nsleep 30\n'
swm_preUserScripts=$(enc "slow one")

SWM_TIMER=0
swm_cycle
assert_eq preparing "$SWM_STATE" "reaching the sleep decision starts the scripts and enters 'preparing'"
assert_rc 0 "the runner is actually running" swm_us_running
assert_eq wait "$SWM_ACTION" "it does not suspend while they run"
grep -q '"state":"preparing"' "$SWM_RUN/status.json"
assert_rc 0 "the status the UI polls says so" test $? -eq 0
grep -q '"hold":"running your pre-sleep scripts' "$SWM_RUN/status.json"
assert_rc 0 "and names what it is waiting on" test $? -eq 0

# the daemon is still watching: activity returning must abandon the sleep
swm_processList="somethingbusy"
stub pgrep <<'EOF'
#!/bin/bash
echo 1; exit 0
EOF
swm_cycle
assert_eq waiting "$SWM_STATE" "activity returning while scripts run abandons the sleep"
assert_rc 1 "and stops the running script rather than orphaning it" swm_us_running
assert_eq "$swm_idleMinutes" "$SWM_TIMER" "the idle timer is reset"

# a script that fails cancels the sleep, per the existing failure setting
stub pgrep <<'EOF'
#!/bin/bash
exit 1
EOF
swm_processList=""
mk "bad one" "A failing script" $'#!/bin/bash\nexit 3\n'
swm_preUserScripts=$(enc "bad one")
SWM_TIMER=0
swm_cycle                      # starts it
for _ in 1 2 3 4 5 6 7 8 9 10; do swm_us_running || break; sleep 1; done
swm_cycle                      # reaps it
assert_eq waiting "$SWM_STATE" "a failing pre-sleep script cancels the sleep"
assert_eq wait "$SWM_ACTION" "and the server does not suspend"

# a script the user deleted from User Scripts after picking it must be reported,
# not silently skipped - silence looks exactly like success
swm_preUserScripts=$(enc "deleted since you picked it")
SWM_TIMER=0
swm_cycle
for _ in 1 2 3 4 5; do swm_us_running || break; sleep 1; done
swm_cycle
assert_eq waiting "$SWM_STATE" "a script that no longer exists cancels the sleep"
grep -q "no longer exists" "$SWM_RUN/history.log"
assert_rc 0 "and is reported in the activity log" test $? -eq 0

# and the happy path: they finish, then it sleeps
mk "quick" "A quick one" $'#!/bin/bash\ntrue\n'
swm_preUserScripts=$(enc quick)
SWM_TIMER=0
swm_cycle
for _ in 1 2 3 4 5; do swm_us_running || break; sleep 1; done
swm_cycle
assert_eq sleep "$SWM_ACTION" "once the scripts succeed, the sleep proceeds"

# --- staging location ---
# Unraid mounts /run noexec. A script staged there has perfect permissions and
# still fails with rc 126, because the kernel refuses to execute from that
# filesystem at all. That applies to the user scripts and to the inline custom
# script alike, so both must be staged in the exec dir, not the run dir.
p=$(swm_us_prepare quick 2>/dev/null || swm_us_prepare crlf)
case $p in
  "$SWM_RUN"/*) FAIL=$((FAIL+1)); echo "  FAIL: scripts are staged in the run dir, which is noexec on Unraid" ;;
  "$SWM_EXEC"/*) PASS=$((PASS+1)) ;;
  *) FAIL=$((FAIL+1)); echo "  FAIL: scripts staged somewhere unexpected: $p" ;;
esac

sp=$(swm_materialize_script "$(enc 'exit 0')" "$SWM_EXEC/preRun")
case $sp in
  "$SWM_RUN"/*) FAIL=$((FAIL+1)); echo "  FAIL: the inline script is staged in the noexec run dir" ;;
  "$SWM_EXEC"/*) PASS=$((PASS+1)) ;;
  *) FAIL=$((FAIL+1)); echo "  FAIL: inline script staged somewhere unexpected: $sp" ;;
esac

# and the readiness check must say so plainly when the staging dir refuses to
# execute, rather than leaving the user to decode rc 126
swm_preScript=$(enc 'exit 0')
export SWM_EXEC="$TMP/noexec-sim"
mkdir -p "$SWM_EXEC"
# simulate the refusal by making the directory unwritable, the closest a test
# can get to a noexec mount without root
chmod 500 "$SWM_EXEC"
out=$(swm_ready_json)
chmod 700 "$SWM_EXEC"
case $out in
  *'"id":"scripts"'*) PASS=$((PASS+1)) ;;
  *) FAIL=$((FAIL+1)); echo "  FAIL: the readiness check should report on script executability" ;;
esac

# A pre-sleep script can run for an hour, so the decision to sleep is made long
# before it is acted on. Everything that happens in between still counts: if
# the server has become busy while the scripts ran, the sleep is abandoned.
rm -f "$SWM_RUN"/prep.* "$SWM_RUN/blockers.csv"
mk "quick2" "quick" $'#!/bin/bash\ntrue\n'
swm_preUserScripts=$(enc quick2)
swm_processList=""
SWM_TIMER=0
swm_cycle                                   # starts the runner
for _ in 1 2 3 4 5; do swm_us_running || break; sleep 1; done
swm_processList="somethingbusy"             # the server gets busy while it ran
stub pgrep <<'EOF'
#!/bin/bash
echo 1; exit 0
EOF
swm_cycle                                   # reaps the runner
assert_eq wait "$SWM_ACTION" "activity during the scripts abandons the sleep, even once they succeed"
assert_eq waiting "$SWM_STATE" "and the timer starts again"
stub pgrep <<'EOF'
#!/bin/bash
exit 1
EOF
swm_processList=""

# The run dir is tmpfs and outlives a daemon restart. A result left by a
# previous run must not be read as this run's and acted on immediately.
rm -f "$SWM_RUN"/prep.*
printf '0\n' >"$SWM_RUN/prep.rc"
SWM_TIMER=30
swm_cycle
assert_eq wait "$SWM_ACTION" "a leftover result does not trigger a sleep"

# a runner killed between creating its result file and writing to it leaves the
# file empty, which must not read as a clean exit
rm -f "$SWM_RUN"/prep.*
: >"$SWM_RUN/prep.rc"
swm_preFailMode=cancel
SWM_TIMER=0
swm_cycle
assert_eq wait "$SWM_ACTION" "an empty result file is treated as a failure, not a success"
rm -f "$SWM_RUN"/prep.*

# A folder name is a single name, never a path. The value is percent-decoded
# out of the config, so an entry containing a separator would otherwise read
# and write outside the User Scripts folder.
assert_rc 1 "a folder name containing a path separator is refused" swm_us_prepare "../../etc/evil"
assert_rc 1 "and so is a bare parent reference" swm_us_prepare ".."
assert_rc 1 "and an empty one" swm_us_prepare ""

finish
