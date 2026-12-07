#!/bin/bash
source "$(dirname "$0")/harness.sh"
DAEMON="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake"
export SWM_RUN="$TMP/run"; mkdir -p "$SWM_RUN"
SWM_LIB=1 source "$DAEMON"; swm_defaults
swm_now() { echo 5000; }

assert_rc 0 "no file -> not inhibited" swm_gate_inhibit
swm_inhibit_set 10                      # expires at 5000+600
assert_rc 1 "timed inhibit blocks" swm_gate_inhibit
swm_now() { echo 5601; }
assert_rc 0 "expired inhibit clears" swm_gate_inhibit
assert_rc 1 "expired file was deleted" test -f "$SWM_RUN/inhibit"
swm_inhibit_set 0
assert_rc 1 "until-released blocks" swm_gate_inhibit
swm_inhibit_release
assert_rc 0 "release clears" swm_gate_inhibit
# foreign tool wrote a bare file with no content -> treat as until-released
touch "$SWM_RUN/inhibit"
assert_rc 1 "empty file blocks (external API)" swm_gate_inhibit
# The hold-off after waking reuses the inhibit file, so it has to be
# distinguishable from an inhibit the user asked for. Reporting it as a manual
# inhibit would blame them for something they never did, and could not have -
# the buttons only offer 1h, 8h or until released.
rm -f "$SWM_RUN/inhibit"
swm_now() { echo 1000000; }
swm_inhibit_set 10 wake
out=$(swm_gate_inhibit)
assert_rc 1 "a post-wake hold-off still blocks sleep" swm_gate_inhibit
case $out in
  *"waking"*) PASS=$((PASS+1)) ;;
  *) FAIL=$((FAIL+1)); echo "  FAIL: a post-wake hold-off must say so, got [$out]" ;;
esac
case $out in
  *inhibited*) FAIL=$((FAIL+1)); echo "  FAIL: a post-wake hold-off must not read as a manual inhibit, got [$out]" ;;
  *) PASS=$((PASS+1)) ;;
esac

# a genuine manual inhibit still reads as one
swm_inhibit_set 60
out=$(swm_gate_inhibit)
case $out in
  *"inhibited (60 min remaining)"*) PASS=$((PASS+1)) ;;
  *) FAIL=$((FAIL+1)); echo "  FAIL: a manual inhibit should report its remaining time, got [$out]" ;;
esac

# the file format is a documented API: a script may write a bare epoch, with no
# source field, and that must keep working and read as manual
echo $(( $(swm_now) + 1800 )) >"$SWM_RUN/inhibit"
out=$(swm_gate_inhibit)
assert_rc 1 "a bare epoch written by a user script still inhibits" swm_gate_inhibit
case $out in
  *"inhibited (30 min remaining)"*) PASS=$((PASS+1)) ;;
  *) FAIL=$((FAIL+1)); echo "  FAIL: a bare epoch should read as a manual inhibit, got [$out]" ;;
esac

# and a bare 0 still means "until released"
echo 0 >"$SWM_RUN/inhibit"
out=$(swm_gate_inhibit)
case $out in
  *"until released"*) PASS=$((PASS+1)) ;;
  *) FAIL=$((FAIL+1)); echo "  FAIL: a bare 0 should mean until released, got [$out]" ;;
esac

# an expired inhibit clears itself whatever set it
swm_inhibit_set 1 wake
swm_now() { echo 1000121; }
assert_rc 0 "an expired hold-off clears itself" swm_gate_inhibit
assert_rc 1 "and the file is removed" test -f "$SWM_RUN/inhibit"
swm_now() { echo 1000000; }
rm -f "$SWM_RUN/inhibit"

finish
