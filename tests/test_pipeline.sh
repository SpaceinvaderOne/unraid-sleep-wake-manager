#!/bin/bash
source "$(dirname "$0")/harness.sh"
DAEMON="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake"
export SWM_RUN="$TMP/run" SWM_SYS="$TMP/sys" SWM_SCRIPTS="$TMP/scripts" SWM_EXEC="$TMP/exec"
# do not make the suite sit through the real post-wake network grace period
export SWM_HEALTH_WAIT=0
mkdir -p "$SWM_RUN" "$SWM_SYS/power" "$SWM_SCRIPTS"
SWM_LIB=1 source "$DAEMON"; swm_defaults
export TZ=UTC
swm_now() { echo 100000; }
swm_vmMode=ignore   # keep VM stage inert for these tests

cat >"$SWM_SCRIPTS/preRun" <<'EOF'
#!/bin/bash
exit ${PRERUN_RC:-0}
EOF
chmod +x "$SWM_SCRIPTS/preRun"

assert_eq 0 "$(swm_run_user_script "$SWM_SCRIPTS/preRun" 5; echo $?)" "passing script rc 0"
export PRERUN_RC=3
assert_eq 3 "$(swm_run_user_script "$SWM_SCRIPTS/preRun" 5; echo $?)" "failing script rc propagated"
unset PRERUN_RC
cat >"$SWM_SCRIPTS/hang" <<'EOF'
#!/bin/bash
sleep 60
EOF
chmod +x "$SWM_SCRIPTS/hang"
assert_eq 124 "$(swm_run_user_script "$SWM_SCRIPTS/hang" 1; echo $?)" "hung script times out with 124"

# --- VM-prepare-failure rollback path ---
stub sleep <<'EOF'
#!/bin/bash
exit 0
EOF
stub virsh <<'EOF'
#!/bin/bash
LOG="${VIRSH_LOG:?}"
case "$1" in
  list) printf 'failvm\n' ;;
  shutdown|start) echo "$1 $2" >>"$LOG" ;;
  domstate) echo "running" ;;
esac
exit 0
EOF
export VIRSH_LOG="$TMP/virsh_fail.log"; : >"$VIRSH_LOG"
swm_vmMode=policy; swm_vmPolicies="failvm=shutdown"
out=$(swm_pre_sleep); rc=$?
assert_eq 1 "$rc" "vm prepare failure (shutdown timeout) vetoes"
assert_eq "virtual machines" "$out" "veto names vm stage"
assert_eq "shutdown failvm
start failvm" "$(cat "$VIRSH_LOG")" "vm rollback started the vm it had shut down"
assert_rc 1 "vms.paused cleared after rollback" test -s "$SWM_RUN/vms.paused"
assert_rc 1 "vms.stopped cleared after rollback" test -s "$SWM_RUN/vms.stopped"
swm_vmMode=ignore; swm_vmPolicies=""
rm "$STUB_DIR/sleep"

# The GPU tests are about the GPU stage, so give the later stages something
# workable: without a wake alarm and with no wake-on-LAN, swm_pre_sleep would
# correctly refuse to sleep for a reason that has nothing to do with the GPU.
stub rtcwake <<'EOF'
#!/bin/bash
exit 0
EOF

# --- GPU-teardown veto path ---
cat >"$SWM_SCRIPTS/gpu-presleep.sh" <<'EOF'
#!/bin/bash
echo "presleep" >>"${GPU_LOG:?}"
exit 1
EOF
chmod +x "$SWM_SCRIPTS/gpu-presleep.sh"
cat >"$SWM_SCRIPTS/gpu-postwake.sh" <<'EOF'
#!/bin/bash
echo "postwake" >>"${GPU_LOG:?}"
exit 0
EOF
chmod +x "$SWM_SCRIPTS/gpu-postwake.sh"
export GPU_LOG="$TMP/gpu.log"; : >"$GPU_LOG"
swm_gpuFix=yes; swm_gpuFailMode=cancel
out=$(swm_pre_sleep); rc=$?
assert_eq 1 "$rc" "gpu presleep failure vetoes (cancel mode)"
assert_eq "NVIDIA GPU teardown" "$out" "veto names gpu stage"
assert_eq "presleep
postwake" "$(cat "$GPU_LOG")" "gpu teardown veto rolled back via gpu-postwake.sh"

: >"$GPU_LOG"
swm_gpuFailMode=continue
assert_rc 0 "gpu continue mode ignores presleep failure" swm_pre_sleep

# A shutdown leaves the driver loaded: neither GPU script runs, so a driver
# that would refuse to unload cannot cancel a power-off.
: >"$GPU_LOG"
swm_gpuFailMode=cancel
out=$(swm_pre_sleep shutdown); rc=$?
assert_eq 0 "$rc" "shutdown is not vetoed by the GPU stage"
assert_eq "" "$(cat "$GPU_LOG")" "shutdown runs neither gpu-presleep.sh nor gpu-postwake.sh"

# A sleep with the same settings still unloads the driver.
: >"$GPU_LOG"
out=$(swm_pre_sleep sleep); rc=$?
assert_eq 1 "$rc" "sleep still runs the GPU stage"
assert_eq "presleep
postwake" "$(cat "$GPU_LOG")" "sleep still unloads and, on failure, restores the driver"
swm_gpuFix=no; swm_gpuFailMode=cancel

# --- the user pre-sleep script is materialized from the cfg value
#     ($swm_preScript) rather than read from a file on disk ---
swm_test_urlencode() { # percent-encode $1 so swm_urldecode reconstructs it exactly
  local s="$1" out="" c i
  for ((i=0; i<${#s}; i++)); do
    c=${s:$i:1}
    case "$c" in
      [a-zA-Z0-9.~_-]) out+="$c" ;;
      ' ') out+='+' ;;
      *) out+=$(printf '%%%02X' "'$c") ;;
    esac
  done
  printf '%s' "$out"
}

# echo -e swallows a body that is exactly "-n" or "-e", reading it as a flag,
# and mishandles a "%" that is not followed by two hex digits. Neither goes
# through the encode helper above, since a well-formed encoder would never
# produce that input
assert_eq "-n" "$(swm_urldecode "-n")" "urldecode: a literal -n is not swallowed as an echo flag"
assert_eq "-e" "$(swm_urldecode "-e")" "urldecode: a literal -e is not swallowed as an echo flag"
assert_eq "100%done" "$(swm_urldecode "100%done")" "urldecode: a % not followed by two hex digits is left alone"
assert_eq "hello world" "$(swm_urldecode "hello%20world")" "urldecode: a normal escape still decodes"

stub rtcwake <<'EOF'
#!/bin/bash
exit 0
EOF
swm_vmMode=ignore; swm_gpuFix=no; swm_preFailMode=cancel
MARKER="$TMP/prerun.marker"; rm -f "$SWM_EXEC/preRun" "$MARKER"
swm_preScript=$(swm_test_urlencode 'echo hi >"'"$MARKER"'"
exit 0')
out=$(swm_pre_sleep); rc=$?
assert_eq 0 "$rc" "materialized preScript runs and succeeds"
assert_eq hi "$(cat "$MARKER" 2>/dev/null)" "materialized preScript wrote its marker"
# NOT in SWM_RUN: Unraid mounts /run noexec, so a script staged there fails
# with rc 126 whatever its permissions say.
assert_rc 0 "materialized preRun exists in the exec dir" test -f "$SWM_EXEC/preRun"
assert_rc 0 "materialized preRun is executable" test -x "$SWM_EXEC/preRun"
assert_rc 1 "and is NOT left in the noexec run dir" test -e "$SWM_RUN/preRun"

swm_preScript=$(swm_test_urlencode 'exit 1')
out=$(swm_pre_sleep); rc=$?
assert_eq 1 "$rc" "failing materialized preScript vetoes"
assert_eq "user pre-sleep script (rc 1)" "$out" "veto names the stage"
swm_preFailMode=continue
assert_rc 0 "continue mode ignores materialized script failure" swm_pre_sleep
swm_preFailMode=cancel

rm -f "$SWM_EXEC/preRun" "$MARKER"
swm_preScript=""
assert_rc 0 "empty preScript: swm_pre_sleep still succeeds" swm_pre_sleep
assert_rc 1 "empty preScript materializes nothing" test -e "$SWM_EXEC/preRun"

stub rtcwake <<'EOF'
#!/bin/bash
echo "$@" >"${RTC_LOG:?}"
EOF
export RTC_LOG="$TMP/rtc"
# swm_now=100000 is 03:46:40 UTC; the target resolves through `date` exactly
# on the minute (:00s) - like every candidate swm_cron_next resolves - not
# carrying today's :40 seconds-of-now forward
ALARM=$(date -u -d '1970-01-02 09:46:00' +%s 2>/dev/null || date -u -j -f '%Y-%m-%d %H:%M:%S' '1970-01-02 09:46:00' +%s)
swm_wakeTimes="09:46=morning"
swm_pre_sleep >/dev/null
assert_eq "-m no -t $ALARM" "$(cat "$RTC_LOG")" "rtc alarm programmed"

# --- wake reason survives the swm_pre_sleep subshell via $SWM_RUN/last.alarm ---
assert_eq "$ALARM morning" "$(cat "$SWM_RUN/last.alarm")" "alarm persisted to last.alarm file"

swm_now() { echo $((ALARM + 30)); }
assert_eq "RTC alarm: morning" "$(swm_wake_reason)" "wake reason within 90s window names the RTC alarm"

# The internal comma-prefixed sentinels are never something a user typed and
# must never reach history or a notification raw - swm_wake_reason maps them
# to words, the same way swm_int_wake_label does for the remote contract.
printf '%s %s\n' "$ALARM" "$SWM_SAFETY_LABEL" >"$SWM_RUN/last.alarm"
assert_eq "RTC alarm: safety net" "$(swm_wake_reason)" "the safety net sentinel reads as words, not the raw label"
printf '%s %s\n' "$ALARM" "$SWM_SWITCHOVER_LABEL" >"$SWM_RUN/last.alarm"
assert_eq "RTC alarm: to shut down" "$(swm_wake_reason)" "the switch-over sentinel reads as words, not the raw label"
printf '%s %s\n' "$ALARM" morning >"$SWM_RUN/last.alarm"

swm_now() { echo $((ALARM + 5000)); }
assert_eq "external (WOL / power button)" "$(swm_wake_reason)" "wake reason far from alarm reports external"

swm_now() { echo 100000; }

swm_service=1
swm_do_suspend
assert_eq mem "$(cat "$SWM_SYS/power/state")" "suspend writes mem"

stub ethtool <<'EOF'
#!/bin/bash
echo "$@" >>"${ETHTOOL_LOG:?}"
EOF
export ETHTOOL_LOG="$TMP/eth"; : >"$ETHTOOL_LOG"
mkdir -p "$SWM_SYS/class/net/eth0"
swm_netInterface=eth0; swm_autoneg=yes; swm_gpuFix=no; swm_holdoff=10
swm_post_wake
grep -q -- "-r eth0" "$ETHTOOL_LOG"; assert_rc 0 "autoneg restarted" test $? -eq 0
# the source field is what stops the UI calling this a manual inhibit
assert_eq "$((100000 + 600)) wake" "$(cat "$SWM_RUN/inhibit")" "post-wake holdoff written, tagged as automatic"

cat >"$TMP/notify" <<'EOF'
#!/bin/bash
echo "$@" >>"${NOTIFY_LOG:?}"
EOF
chmod +x "$TMP/notify"
export SWM_NOTIFY="$TMP/notify" NOTIFY_LOG="$TMP/notify.log"; : >"$NOTIFY_LOG"
swm_notify "TestSubj" "TestMsg"
grep -q "TestSubj" "$NOTIFY_LOG"; assert_rc 0 "swm_notify uses SWM_NOTIFY override" test $? -eq 0

# containers that do not survive suspend can be restarted for the user
export DOCKER_LOG="$TMP/docker.log"; : >"$DOCKER_LOG"
stub docker <<'EOF'
#!/bin/bash
echo "$@" >>"${DOCKER_LOG:?}"
[[ $1 == ps ]] && echo "plex"
exit 0
EOF
swm_restartContainers="plex,nextcloud"
swm_healthCheck=no
swm_post_wake >/dev/null 2>&1
grep -q "restart plex" "$DOCKER_LOG"; assert_rc 0 "listed container is restarted" test $? -eq 0
grep -q "restart nextcloud" "$DOCKER_LOG"; assert_rc 0 "second container is restarted" test $? -eq 0
swm_restartContainers=""

# health check: a container that came back is left alone, one that did not
# is reported via notify and history - the network stage needs `ip` stubbed
# too, since only the container branch is meant to be under test here
stub ip <<'EOF'
#!/bin/bash
[[ $1 == -4 && $2 == addr && $3 == show ]] && echo "    inet 192.0.2.5/24 scope global"
exit 0
EOF
: >"$NOTIFY_LOG"; : >"$SWM_RUN/history.log"
swm_restartContainers="plex,nextcloud"
swm_healthCheck=yes
swm_post_wake >/dev/null 2>&1
grep -q "container nextcloud is not running" "$NOTIFY_LOG"; assert_rc 0 "health check notifies about the missing container" test $? -eq 0
grep -q "container plex is not running" "$NOTIFY_LOG"; assert_rc 0 "health check leaves the container that came back alone" test $? -eq 1
grep -q "woke with problems" "$SWM_RUN/history.log"; assert_rc 0 "health check records history on a bad wake" test $? -eq 0

# a name with a glob character or an embedded space must reach docker
# untouched - never unquoted word-split or path-expanded first. A decoy file
# proves it: if the loop ever regresses to unquoted splitting, "plex*" would
# silently expand to this file's name instead of staying literal.
: >"$DOCKER_LOG"
mkdir -p "$TMP/globcwd"; : >"$TMP/globcwd/plexdecoy"
( cd "$TMP/globcwd" && swm_restartContainers="plex*,web app" swm_healthCheck=no swm_post_wake >/dev/null 2>&1 )
grep -qF "restart plex*" "$DOCKER_LOG"; assert_rc 0 "glob character in a container name is not expanded" test $? -eq 0
grep -qF "restart plexdecoy" "$DOCKER_LOG"; assert_rc 0 "glob is not expanded against a matching filename" test $? -eq 1
grep -qF "restart web app" "$DOCKER_LOG"; assert_rc 0 "space in a container name reaches docker as one argument" test $? -eq 0
swm_restartContainers=""; swm_healthCheck=yes
# The health check must look for a routable address anywhere, not on each
# physical NIC. On a bridged or bonded server, which is the Unraid default, the
# address lives on br0 or bond0 and eth0 has none, so a per-NIC check would
# report a fault after every wake on a perfectly healthy machine.
stub ip <<'EOF'
#!/bin/bash
# a realistic bridged Unraid host: nothing on eth0, the address on br0, plus
# the docker/vm bridges that are up even when the real network is not
if [[ $1 == -4 && $2 == -o && $3 == addr ]]; then
  echo '1: br0    inet 192.0.2.50/24 scope global br0'
  echo '2: docker0 inet 172.17.0.1/16 scope global docker0'
  echo '3: virbr0 inet 192.168.122.1/24 scope global virbr0'
fi
exit 0
EOF
assert_eq br0 "$(swm_routable_ip)" "the bridge address is what counts, not the physical NIC"

stub ip <<'EOF'
#!/bin/bash
# only the host's own container/VM bridges - the real network is down
if [[ $1 == -4 && $2 == -o && $3 == addr ]]; then
  echo '2: docker0 inet 172.17.0.1/16 scope global docker0'
  echo '3: br-0000000000aa inet 172.18.0.1/16 scope global br-0000000000aa'
  echo '4: virbr0 inet 192.168.122.1/24 scope global virbr0'
  echo '5: tailscale1 inet 100.64.0.10/32 scope global tailscale1'
fi
exit 0
EOF
assert_eq "" "$(swm_routable_ip)" "docker, libvirt and tailscale interfaces do not count as the network being back"

finish
