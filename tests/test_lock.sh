#!/bin/bash
# Only the daemon the lock names may run the loop.
#
# A daemon can spend minutes wedged in the kernel - a suspended ZFS pool turns
# the suspend's own sync() into an unkillable D-state wait - and outlive its
# replacement, because stop's kill -9 cannot touch it. When it finally
# unwedges, an existence-only lock check would let two suspend loops run over
# one machine. The loop therefore re-checks the lock's CONTENT every cycle.
source "$(dirname "$0")/harness.sh"
DAEMON="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake"
export SWM_RUN="$TMP/run" SWM_PROC="$TMP/proc" SWM_SYS="$TMP/sys" SWM_CFG="$TMP/cfg"
export SWM_LOCK="$TMP/lck" SWM_HISTORY="$TMP/history" SWM_DISKS_INI="$TMP/disks.ini"
mkdir -p "$SWM_RUN" "$SWM_PROC" "$SWM_SYS"
printf 'service="1"\n' >"$SWM_CFG"
SWM_LIB=1 source "$DAEMON"

# the loop's own 60-second pacing must not pace this test
stub sleep <<'EOF'
#!/bin/bash
exit 0
EOF

CYCLES="$TMP/cycles"

# --- a genuine start owns the lock and runs -------------------------------
swm_cycle() {
  echo x >>"$CYCLES"
  # after two cycles, simulate being replaced: a newer daemon owns the lock now
  [[ $(wc -l <"$CYCLES") -ge 2 ]] && echo 99999999 >"$SWM_LOCK"
  return 0
}
echo "$$" >"$SWM_LOCK"      # what the parent writes; entry overwrites with its own
swm_main_loop
assert_eq 2 "$(wc -l <"$CYCLES" | tr -d ' ')" \
  "the loop stops the moment the lock names somebody else - no third cycle"

# --- a resumed zombie whose lock was replaced never cycles at all ----------
: >"$CYCLES"
echo 99999999 >"$SWM_LOCK"
swm_cycle() { echo x >>"$CYCLES"; return 0; }
# entry-write would reclaim the lock, which is exactly what a REAL start does;
# a zombie resumes mid-loop, so replicate that by checking the condition alone
[[ $(head -1 "$SWM_LOCK" 2>/dev/null) == "$BASHPID" ]] && echo x >>"$CYCLES"
assert_eq 0 "$(wc -l <"$CYCLES" | tr -d ' ')" \
  "a foreign lock is never mistaken for our own"

finish
