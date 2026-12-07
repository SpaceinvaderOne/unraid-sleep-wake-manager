#!/bin/bash
# Request bookkeeping only: no daemon, worker, hardware or server operations.
source "$(dirname "$0")/harness.sh"
BIN=${SWM_TEST_BIN:-"$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake"}
export SWM_RUN="$TMP/run" SWM_LOCK="$TMP/daemon.lck" SWM_SYS="$TMP/sys"
export SWM_REQ_DIR="$SWM_RUN/requests" SWM_OP_LOCK="$SWM_RUN/op.lck"
mkdir -p "$SWM_SYS/power"
printf 'mem\n' >"$SWM_SYS/power/state"
export SWM_LIB=1
source "$BIN"
swm_hard_refusals() { return 0; }
stub setsid <<'EOF'
#!/bin/bash
exit 0
EOF
n=0
fixture() {
  n=$((n + 1))
  SWM_RUN="$TMP/run$n"; SWM_REQ_DIR="$SWM_RUN/requests"; SWM_OP_LOCK="$SWM_RUN/op.lck"
  mkdir -p "$SWM_REQ_DIR"
  rid="swm-1794900000-$(printf '%04x' "$n")"
  swm_req_update "$rid" accepted accept '' 'Request accepted'
  echo "$rid" >"$SWM_REQ_DIR/.active"
}
# Record actual ownership, never an accepting process or a different holder.
fixture
assert_eq '' "$(swm_req_field "$rid" workerPid)" 'accepted has no worker'
echo "$$ request" >"$SWM_OP_LOCK"
swm_req_update "$rid" preparing prepare '' 'Preparing'
assert_eq "$$" "$(swm_req_field "$rid" workerPid)" 'lock holder establishes provenance inline'
swm_req_update "$rid" suspending suspend '' 'Suspending'
assert_eq "$$" "$(swm_req_field "$rid" workerPid)" 'later stages preserve provenance'
swm_req_reconcile
assert_eq suspending "$(swm_req_field "$rid" state)" 'live worker and lock preserved'

# Use an actual reaped process for positive absence, not an assumed unused PID.
bash -c 'exit 0' & dead=$!; wait "$dead"
assert_rc 0 'reaped process is positively absent' swm_req_pid_absent "$dead"
for state in preparing suspending post-wake; do
  fixture
  SWM_REQ_SOURCE='Test client'
  swm_req_update "$rid" "$state" stage '' 'In progress'
  printf 'workerPid=%s\n' "$dead" >"$TMP/owner"
  # Replace the empty provenance in this deliberately crashed fixture.
  sed "s/^workerPid=.*/workerPid=$dead/" "$SWM_REQ_DIR/$rid.req" >"$TMP/record"
  cp "$TMP/record" "$SWM_REQ_DIR/$rid.req"
  created=$(swm_req_field "$rid" createdAt)
  echo "$dead request" >"$SWM_OP_LOCK"
  swm_req_reconcile
  assert_eq failed "$(swm_req_field "$rid" state)" "$state orphan terminalised"
  assert_eq worker_lost "$(swm_req_field "$rid" code)" 'honest unknown outcome code'
  assert_eq "$created" "$(swm_req_field "$rid" createdAt)" 'creation retained'
  assert_eq 'Test client' "$(swm_req_field "$rid" source)" 'source retained'
  assert_rc 1 'active pointer removed' test -e "$SWM_REQ_DIR/.active"
done

fixture
swm_req_reconcile
assert_eq accepted "$(swm_req_field "$rid" state)" 'queued without operation lock preserved'
assert_eq "$rid" "$(cat "$SWM_REQ_DIR/.active")" 'queued pointer retained'
fixture
swm_req_update "$rid" preparing prepare '' 'Legacy worker'
swm_req_reconcile
assert_eq preparing "$(swm_req_field "$rid" state)" 'missing provenance preserved'
fixture
swm_req_update "$rid" preparing prepare '' 'Worker'
sed "s/^workerPid=.*/workerPid=$dead/" "$SWM_REQ_DIR/$rid.req" >"$TMP/record"
cp "$TMP/record" "$SWM_REQ_DIR/$rid.req"
echo "$$ automatic" >"$SWM_OP_LOCK"
swm_req_reconcile
assert_eq preparing "$(swm_req_field "$rid" state)" 'live unrelated operation holder preserved'
# A failed inventory or permission-style kill failure is never proof of death.
assert_rc 1 'failed inventory uncertain' bash -c 'source "$1"; ps() { return 1; }; swm_req_pid_absent "$2"' _ "$BIN" "$dead"
( ps() { echo "$$"; }; kill() { return 1; }; swm_req_pid_absent "$$" )
assert_eq 1 "$?" 'listed owner retained even when kill fails'
assert_rc 1 'malformed pid uncertain' swm_req_pid_absent broken
( ps() { return 0; }; swm_req_pid_absent "$dead" )
assert_eq 1 "$?" 'empty inventory uncertain'
fixture
echo "$dead request" >"$SWM_OP_LOCK"
swm_req_update "$rid" preparing prepare '' 'Not the holder'
assert_eq '' "$(swm_req_field "$rid" workerPid)" 'non-holder cannot establish provenance'
sed "s/^workerPid=.*/workerPid=$dead/" "$SWM_REQ_DIR/$rid.req" >"$TMP/record"
cp "$TMP/record" "$SWM_REQ_DIR/$rid.req"
printf 'unknown\n' >"$SWM_OP_LOCK"
swm_req_reconcile
assert_eq preparing "$(swm_req_field "$rid" state)" 'uncertain operation lock retained'
fixture
mkdir "$SWM_REQ_DIR/.$rid.clean"
swm_req_update "$rid" failed reconcile worker_lost 'Interrupted cleanup'
swm_req_reconcile
assert_eq "$rid" "$(cat "$SWM_REQ_DIR/.active")" 'interrupted cleanup claim is not guessed stale'

# Missing record is an acceptance in flight, not a terminal request.
fixture
other=swm-1794900000-ffff
echo "$other" >"$SWM_REQ_DIR/.active"
out=$(swm_int_request_sleep test); rc=$?
assert_eq 4 "$rc" 'incomplete acceptance conflicts'
assert_eq "$other" "$(cat "$SWM_REQ_DIR/.active")" 'incomplete pointer preserved'

# Two acceptors race over a proven orphan: exactly one gets the new pointer.
fixture
swm_req_update "$rid" preparing prepare '' 'Worker'
sed "s/^workerPid=.*/workerPid=$dead/" "$SWM_REQ_DIR/$rid.req" >"$TMP/record"
cp "$TMP/record" "$SWM_REQ_DIR/$rid.req"
(swm_int_request_sleep first >"$TMP/first") & one=$!
(swm_int_request_sleep second >"$TMP/second") & two=$!
wait "$one"; r1=$?; wait "$two"; r2=$?
assert_eq 4 "$((r1 + r2))" 'exactly one racing acceptance and one conflict'
new=$(cat "$SWM_REQ_DIR/.active")
assert_eq accepted "$(swm_req_field "$new" state)" 'new accepted request survives race'
swm_req_done "$rid"
assert_eq "$new" "$(cat "$SWM_REQ_DIR/.active")" 'delayed old cleanup cannot remove replacement'
assert_eq failed "$(swm_req_field "$rid" state)" 'old orphan remains diagnosable'
finish
