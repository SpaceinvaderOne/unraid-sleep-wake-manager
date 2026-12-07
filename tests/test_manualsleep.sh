#!/bin/bash
# The manual sleep path, and the promises it has to keep.
#
# Sleep Now overrides ordinary activity checks, but not hard safety gates.
# Parity protection is always enforced, whether the request comes from a
# web button or directly from the CLI; a confirmation cannot bypass it.
source "$(dirname "$0")/harness.sh"
DAEMON="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake"
export SWM_RUN="$TMP/run" SWM_PROC="$TMP/proc" SWM_SYS="$TMP/sys" SWM_CFG="$TMP/cfg"
export SWM_DISKS_INI="$TMP/disks.ini" SWM_HISTORY="$TMP/history" SWM_SCRIPTS="$TMP/scripts"
mkdir -p "$SWM_RUN" "$SWM_PROC" "$SWM_SYS/power" "$SWM_SCRIPTS"
printf 'service="1"\nvmMode="ignore"\nwolOptions=""\nmaxSleepHours="0"\n' >"$SWM_CFG"

# Nothing here may actually suspend the machine running the tests.
stub rtcwake <<'EOF'
#!/bin/bash
echo "$*" >>"$SWM_RUN/rtcwake.calls"
exit 0
EOF
stub ethtool <<'EOF'
#!/bin/bash
exit 0
EOF
stub virsh <<'EOF'
#!/bin/bash
exit 0
EOF

run_sleep_now() { SWM_LIB=0 bash "$DAEMON" sleep-now 2>&1; }

# --- parity is refused, not warned about ----------------------------------
printf 'mdState=STARTED\nmdResync=1\n' >"$SWM_PROC/mdstat"
out=$(run_sleep_now); rc=$?
assert_eq 1 "$rc" "a manual sleep during a parity operation fails rather than proceeding"
case "$out" in *parity*) hit=yes ;; *) hit=no ;; esac
assert_eq yes "$hit" "and says parity is why, in the check's own words"
case "$out" in *refused*) hit=yes ;; *) hit=no ;; esac
assert_eq yes "$hit" "worded as a refusal, not as a cancellation it might retry"
assert_rc 1 "nothing was ever written to the power state" test -s "$SWM_SYS/power/state"

# --- a rebuild counts too, not only a scheduled check ----------------------
printf 'mdState=STARTED\nmdResync=37\n' >"$SWM_PROC/mdstat"
out=$(run_sleep_now)
case "$out" in *parity*) hit=yes ;; *) hit=no ;; esac
assert_eq yes "$hit" "any resync in progress refuses, whatever its progress figure"

# --- and with the array quiet, parity is not what stops it -----------------
# This checks only the parity gate; other hard safety gates remain separate.
printf 'mdState=STARTED\nmdResync=0\n' >"$SWM_PROC/mdstat"
out=$(run_sleep_now)
case "$out" in *parity*) hit=yes ;; *) hit=no ;; esac
assert_eq no "$hit" "an idle array is not refused for parity"

# --- a spent alarm is disarmed on the way back in --------------------------
# The alarm has done its job either way: fired, it is already spent; overtaken
# by a magic packet, it is a pending alarm for a time nobody intends. Left
# armed it can switch a server back on hours after the user disabled the plugin
# or shut the machine down by hand. A fresh one is programmed before every
# sleep, so nothing between waking and sleeping again wants the old one.
SWM_LIB=1 source "$DAEMON"; swm_defaults
swm_now() { echo 1786800000; }
: >"$SWM_RUN/rtcwake.calls"
printf '1786800000 alarm\n' >"$SWM_RUN/last.alarm"
swm_healthCheck=no; swm_notify=off; swm_autoneg=no; swm_dhcpRenew=no; swm_gpuFix=no
swm_restartContainers=""; swm_postScript=""; swm_postUserScripts=""; swm_holdoff=0
swm_post_wake >/dev/null 2>&1
assert_rc 0 "waking disarms the hardware alarm" grep -q 'disable' "$SWM_RUN/rtcwake.calls"
assert_rc 1 "and forgets the alarm it had recorded" test -f "$SWM_RUN/last.alarm"

# Shutdown mode must NOT be caught by this: there, the alarm is the only thing
# that brings a powered-off machine back, and it is never disarmed because that
# path never reaches a resume.
assert_rc 1 "the disarm lives in the wake path, not in the stop path" \
  grep -q 'rtcwake -m disable' <(sed -n '/^swm_request_stop()/,/^}/p' "$DAEMON")

finish
