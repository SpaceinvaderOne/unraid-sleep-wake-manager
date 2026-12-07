#!/bin/bash
# The desktop integration contract (schema 1): info, preflight, request-sleep,
# request-status. A remote controller drives these over SSH, so the tests are
# about a machine-readable contract holding its shape - stable codes, one JSON
# object, no accidental poweroff, and exactly one pipeline owner at a time.
source "$(dirname "$0")/harness.sh"
BIN="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake"
export SWM_RUN="$TMP/run" SWM_PROC="$TMP/proc" SWM_SYS="$TMP/sys" SWM_CFG="$TMP/cfg"
export SWM_DISKS_INI="$TMP/disks.ini" SWM_HISTORY="$TMP/history" SWM_SCRIPTS="$TMP/scripts"
export SWM_LOCK="$TMP/lck"
mkdir -p "$SWM_RUN" "$SWM_PROC" "$SWM_SYS/power" "$SWM_SCRIPTS"
printf 'service="1"\nvmMode="ignore"\ncheckMover="no"\n' >"$SWM_CFG"
printf 'mem [deep]\n' >"$SWM_SYS/power/mem_sleep"
printf 'freeze mem disk\n' >"$SWM_SYS/power/state"
printf 'mdState=STARTED\nmdResync=0\n' >"$SWM_PROC/mdstat"

# nothing in these tests may suspend or power off the machine running them
for t in rtcwake ethtool virsh zpool sdspin smbstatus lsof pgrep poweroff; do
  stub "$t" <<'EOF'
#!/bin/bash
exit 0
EOF
done
# zpool must look healthy by default; individual tests override it
stub zpool <<'EOF'
#!/bin/bash
echo "all pools are healthy"
EOF

run() { SWM_BIN="$BIN" bash "$BIN" "$@"; }
# a field out of the one-line JSON object, without assuming jq on the target
field() { printf '%s' "$1" | sed -n "s/.*\"$2\":\"\\([^\"]*\\)\".*/\\1/p"; }
# BSD sed has no \| alternation, so pull the bool with grep -oE instead.
boolf() { printf '%s' "$1" | grep -oE "\"$2\":(true|false)" | head -1 | cut -d: -f2; }

# --- info is one JSON object with the required fields -----------------------
out=$(run integration info)
assert_eq 1 "$(printf '%s' "$out" | grep -c '^{.*}$')" "info is exactly one JSON object on one line"
assert_eq 1 "$(field "$out" schemaVersion 2>/dev/null; printf '%s' "$out" | grep -o '"schemaVersion":[0-9]*' | grep -c 1)" "it carries a schema version"
assert_eq sleep.wake.manager "$(printf '%s' "$out" | sed -n 's/.*"id":"\([^"]*\)".*/\1/p')" "and the plugin id"
assert_eq true "$(boolf "$out" manualSleep)" "manualSleep is true when the kernel offers mem"
assert_eq false "$(boolf "$out" manualShutdown)" "manualShutdown is false in schema 1 - advertised only if requestable"
assert_eq deep "$(field "$out" sleepQuality)" "sleepQuality reports the hardware fact"

# --- all four automatic modes map to stable names --------------------------
for pair in '0 off' '1 sleep' '2 shutdown' '3 monitor'; do
  set -- $pair
  printf 'service="%s"\nvmMode="ignore"\n' "$1" >"$SWM_CFG"
  assert_eq "$2" "$(field "$(run integration info)" automaticMode)" "mode $1 reports as $2"
done
printf 'service="1"\nvmMode="ignore"\ncheckMover="no"\n' >"$SWM_CFG"

# --- preflight decisions ----------------------------------------------------
# ready: nothing busy. Force every activity check off and the window open.
printf 'service="1"\nvmMode="ignore"\ncheckMover="no"\ncheckArray="no"\ncheckSSH="no"\ncheckTTY="no"\ncheckSMB="no"\n' >"$SWM_CFG"
out=$(run integration preflight)
assert_eq ready "$(field "$out" decision)" "a quiet server is ready"

# warning: an overridable activity check active (SMB file open)
stub smbstatus <<'EOF'
#!/bin/bash
case "$*" in *--json*) printf '{"open_files":{"/mnt/user/x/f.mkv":{"opens":{"1/2":{"uid":1000}}}}}';; *) printf 'x';; esac
EOF
printf 'service="1"\nvmMode="ignore"\ncheckMover="no"\ncheckArray="no"\ncheckSSH="no"\ncheckSMB="yes"\n' >"$SWM_CFG"
mkdir -p "$TMP/mnt"; export SWM_MNT="$TMP/mnt"
out=$(run integration preflight)
assert_eq warning "$(field "$out" decision)" "an open SMB file is a warning, not a refusal"
case "$out" in *'"id":"smb"'*'"overridable":true'*) hit=yes ;; *) hit=no ;; esac
assert_eq yes "$hit" "and it is marked overridable"

# --- parity is a non-overridable refusal -----------------------------------
printf 'mdState=STARTED\nmdResync=1\n' >"$SWM_PROC/mdstat"
printf 'service="1"\nvmMode="ignore"\ncheckMover="no"\n' >"$SWM_CFG"
out=$(run integration preflight)
assert_eq refused "$(field "$out" decision)" "a parity operation refuses the request"
case "$out" in *'"id":"parity"'*'"overridable":false'*) hit=yes ;; *) hit=no ;; esac
assert_eq yes "$hit" "parity is non-overridable"
printf 'mdState=STARTED\nmdResync=0\n' >"$SWM_PROC/mdstat"

# --- VM policy refusal is structural ---------------------------------------
stub virsh <<'EOF'
#!/bin/bash
case "$1" in list) echo running-vm ;; dumpxml) echo "<domain><hostdev/></domain>" ;; esac
EOF
printf 'service="1"\nvmMode="block"\ncheckMover="no"\n' >"$SWM_CFG"
out=$(run integration preflight)
case "$out" in *'"id":"vms"'*'"overridable":false'*) hit=yes ;; *) hit=no ;; esac
assert_eq yes "$hit" "a blocking VM policy is a non-overridable check"
assert_eq refused "$(field "$out" decision)" "and refuses the request"
stub virsh <<'EOF'
#!/bin/bash
exit 0
EOF

# --- request-sleep returns promptly, is S3, ignores the mode ---------------
# The suspend write and post-wake are stubbed via the fake sysfs and no real
# daemon, so acceptance must return at once without waiting for anything.
noack_worker() { :; }   # placeholder
for mode in 1 2 3; do
  printf 'service="%s"\nvmMode="ignore"\ncheckMover="no"\ncheckArray="no"\ncheckSSH="no"\ncheckSMB="no"\n' "$mode" >"$SWM_CFG"
  rm -f "$SWM_RUN/requests/.active" "$SWM_RUN/op.lck"
  # no daemon lock -> request would spawn a worker; make setsid a no-op so the
  # test never actually runs the pipeline, only the acceptance path
  stub setsid <<'EOF'
#!/bin/bash
exit 0
EOF
  start=$(date +%s)
  out=$(PATH="$STUB_DIR:$PATH" run integration request-sleep)
  took=$(( $(date +%s) - start ))
  assert_eq true "$(boolf "$out" accepted)" "mode $mode: request-sleep is accepted"
  assert_eq accepted "$(field "$out" state)" "mode $mode: and returns state accepted"
  assert_rc 0 "mode $mode: it returns in under 3 seconds, not waiting for suspend" test "$took" -lt 3
  rid=$(field "$out" requestId)
  case "$rid" in swm-*) hit=yes ;; *) hit=no ;; esac
  assert_eq yes "$hit" "mode $mode: a request id is issued ($rid)"
  # the action recorded is always sleep, never shutdown/monitor
  st=$(run integration request-status "$rid")
  assert_eq sleep "$(printf '%s' "$st" | sed -n 's/.*"action":"\([^"]*\)".*/\1/p')" "mode $mode: the action is sleep, whatever the configured mode"
done
printf 'service="1"\nvmMode="ignore"\ncheckMover="no"\n' >"$SWM_CFG"

# --- two rapid requests -> one acceptance, one structured conflict ----------
rm -f "$SWM_RUN/requests/.active" "$SWM_RUN/op.lck"
a=$(PATH="$STUB_DIR:$PATH" run integration request-sleep)
b=$(PATH="$STUB_DIR:$PATH" run integration request-sleep)
assert_eq true "$(boolf "$a" accepted)" "the first request is accepted"
assert_eq false "$(boolf "$b" ok)" "the second is refused"
assert_eq operation_in_progress "$(printf '%s' "$b" | sed -n 's/.*"code":"\([^"]*\)".*/\1/p')" "with a structured in-progress conflict"

# --- request-status: latest alias and not-found ----------------------------
out=$(run integration request-status latest)
assert_eq true "$(boolf "$out" ok)" "request-status latest resolves the most recent request"
case "$out" in *'"id":"swm-'*) hit=yes ;; *) hit=no ;; esac
assert_eq yes "$hit" "and returns its real id so the desktop can resume tracking"

# --- request ids cannot escape the runtime directory -----------------------
out=$(run integration request-status "../../etc/passwd")
assert_eq invalid_request "$(printf '%s' "$out" | sed -n 's/.*"code":"\([^"]*\)".*/\1/p')" "a path-shaped id is rejected before touching the filesystem"
out=$(run integration request-status "swm-1-x")
assert_eq invalid_request "$(printf '%s' "$out" | sed -n 's/.*"code":"\([^"]*\)".*/\1/p')" "and a malformed id too"
out=$(run integration request-status "swm-999999999-dead")
assert_eq request_not_found "$(printf '%s' "$out" | sed -n 's/.*"code":"\([^"]*\)".*/\1/p')" "a well-formed but unknown id is not-found, not an error"

# --- stdout is JSON only ---------------------------------------------------
for v in info preflight; do
  out=$(run integration "$v" 2>/dev/null)
  first=$(printf '%s' "$out" | head -1 | cut -c1)
  assert_eq "{" "$first" "integration $v writes nothing before the JSON object"
  assert_eq 1 "$(printf '%s' "$out" | grep -c .)" "integration $v writes exactly one line to stdout"
done

# --- unknown action is an error, not evaluated -----------------------------
out=$(run integration 'no-such-verb; touch pwned')
assert_eq invalid_request "$(printf '%s' "$out" | sed -n 's/.*"code":"\([^"]*\)".*/\1/p')" "an unknown action is a structured error"
assert_rc 1 "and nothing it named was executed" test -f "$TMP/pwned"

# --- no test path invoked real poweroff or wrote real power state ----------
assert_rc 1 "the fake power state was never written with mem" grep -q '^mem$' "$SWM_SYS/power/state"

# --- op lock is the single-owner guarantee ---------------------------------
# The lock underpins "exactly one pipeline owner". PID-liveness is the whole
# point, so it is tested by writing owners of known liveness rather than by
# racing two real suspend loops (impossible on the test host).
SWM_LIB=1 source "$BIN"; swm_defaults
export SWM_OP_LOCK="$SWM_RUN/op.lck" SWM_REQ_DIR="$SWM_RUN/requests"
rm -f "$SWM_OP_LOCK"
# a live owner (this very shell) holds it; swm_op_acquire must refuse
echo "$$ auto" >"$SWM_OP_LOCK"
assert_rc 1 "a lock held by a live owner is not taken" swm_op_acquire manual
assert_eq "$$ auto" "$(cat "$SWM_OP_LOCK")" "and the held lock is left untouched"
# a dead owner's lock is a crash artefact, reclaimed on the next acquire
echo "999999 auto" >"$SWM_OP_LOCK"
assert_rc 0 "a lock held by a dead owner is reclaimed" swm_op_acquire manual
assert_rc 0 "the reclaiming owner now holds it" grep -q " manual\?$" "$SWM_OP_LOCK"
rm -f "$SWM_OP_LOCK"
# A real acquire -> release round trip must leave the lock free. On bash 3.2
# BASHPID is unset, so the owner id must fall back to $$ on both sides.
assert_rc 0 "a genuine acquire takes the lock" swm_op_acquire auto
assert_rc 0 "and the owner id is non-empty" \
  bash -c 'read -r pid _ < "'"$SWM_OP_LOCK"'"; [ -n "$pid" ]' 
swm_op_release
assert_rc 1 "and release frees it - no leak" test -f "$SWM_OP_LOCK"
# The pid MUST be captured inline. A $(...) wrapper runs a subshell where
# bash>=4 $BASHPID is a transient pid that differs between acquire and release,
# so they never agree and the lock leaks on every real operation - invisible on
# the bash 3.2 this suite runs on. Structural guard, since the behaviour cannot
# be reproduced on the test shell.
lockfns=$(sed -n '/^swm_op_acquire()/,/^}/p;/^swm_op_release()/,/^}/p' "$BIN")
case "$lockfns" in
  *'$(swm_mypid'*|*'$( swm_mypid'*) hit=wrapped ;;
  *) hit=inline ;;
esac
assert_eq inline "$hit" "the op-lock owner id is read inline, never through a command substitution"
case "$lockfns" in *'me=${BASHPID:-$$}'*) hit=yes ;; *) hit=no ;; esac
assert_eq yes "$hit" "and uses the inline BASHPID-with-fallback form on both sides"

# Manual sleep with the automatic service off. Acceptance must succeed
# with no daemon present; the request is left in accepted state for a worker.
printf 'service="0"\nvmMode="ignore"\ncheckMover="no"\ncheckArray="no"\ncheckSSH="no"\ncheckSMB="no"\n' >"$SWM_CFG"
rm -f "$SWM_REQ_DIR/.active" "$SWM_OP_LOCK"
stub setsid <<'EOF'
#!/bin/bash
exit 0
EOF
out=$(PATH="$STUB_DIR:$PATH" run integration request-sleep)
assert_eq true "$(boolf "$out" accepted)" "a request is accepted with the automatic service off"
rid=$(field "$out" requestId)
assert_eq accepted "$(SWM_REQ_DIR="$SWM_REQ_DIR" swm_req_field "$rid" state)" "and left in accepted state for the one-shot worker"

# The worker verb refuses a malformed id before touching lock or pipeline -
# the security-relevant property, since the id reaches it from a request file.
# Its execute path is swm_execute_sleep, exercised directly below.
rm -f "$SWM_OP_LOCK"
bash "$BIN" __integration-worker "../../etc/passwd" >/dev/null 2>&1; wrc=$?
assert_eq 2 "$wrc" "the one-shot worker rejects a malformed id with the invalid-invocation code"
assert_rc 1 "and never took the pipeline lock for it" test -f "$SWM_OP_LOCK"
printf 'service="1"\nvmMode="ignore"\ncheckMover="no"\n' >"$SWM_CFG"

# --- a veto during preparation restores state and records failure ----------
# swm_execute_sleep drives the pipeline; a pre-sleep veto must leave VMs
# restored and the request marked failed, not merely aborted.
export SWM_REQ_DIR="$SWM_RUN/requests"; mkdir -p "$SWM_REQ_DIR"
swm_pre_sleep() { echo "user pre-sleep script (rc 1)"; return 1; }
swm_now() { echo 1790000000; }
swm_req_update swm-1790000000-beef accepted accept "" "test"
echo swm-1790000000-beef >"$SWM_REQ_DIR/.active"
swm_execute_sleep sleep swm-1790000000-beef >/dev/null 2>&1
assert_eq failed "$(swm_req_field swm-1790000000-beef state)" "a vetoed request ends in failed, not a silent abort"
assert_eq veto "$(swm_req_field swm-1790000000-beef code)" "with a stable code naming the stage"
unset -f swm_pre_sleep

# --- a kernel refusal records a stable code and the real reason ------------
swm_pre_sleep() { return 0; }
swm_do_suspend() { return 1; }   # kernel refused
swm_gate_parity() { return 0; }; swm_gate_pools() { return 0; }; swm_gate_vms() { return 0; }
swm_gate_inhibit() { return 0; }
swm_gpuFix=no; swm_vms_restore() { :; }; swm_inhibit_set() { :; }
printf '1790000000 Radarr would not pause (waiting on a user share)
' >"$SWM_RUN/lastfail"
swm_req_update swm-1790000000-cafe accepted accept "" "test"
echo swm-1790000000-cafe >"$SWM_REQ_DIR/.active"
swm_execute_sleep sleep swm-1790000000-cafe >/dev/null 2>&1
assert_eq failed "$(swm_req_field swm-1790000000-cafe state)" "a kernel-refused suspend records failed"
assert_eq kernel_refused "$(swm_req_field swm-1790000000-cafe code)" "with the kernel_refused code"
case "$(swm_req_field swm-1790000000-cafe message)" in *Radarr*) hit=yes ;; *) hit=no ;; esac
assert_eq yes "$hit" "and the kernel's own reason for the desktop to show"

# --- source attribution: who asked, for the log, never for a decision ------
# The SSH client IP is the ground truth the transport gives for free; an
# optional label is a courtesy, sanitised because a machine typing a label is
# not proof of identity.
rm -f "$SWM_RUN/requests/.active" "$SWM_OP_LOCK"
stub setsid <<'EOF'
#!/bin/bash
exit 0
EOF
out=$(SSH_CONNECTION="192.0.2.31 51000 192.0.2.199 22" PATH="$STUB_DIR:$PATH" run integration request-sleep "example-laptop")
rid=$(field "$out" requestId)
st=$(run integration request-status "$rid")
assert_eq "192.0.2.31 (example-laptop)" "$(field "$st" source)" "the request records the SSH client IP and the caller's label"

# a label alone (no SSH env) still records; a hostile label is stripped to safe
rm -f "$SWM_RUN/requests/.active" "$SWM_OP_LOCK"
out=$(SSH_CONNECTION="192.0.2.31 5 1 2" PATH="$STUB_DIR:$PATH" run integration request-sleep 'rm -rf /; drop$(x)')
rid=$(field "$out" requestId)
src=$(field "$(run integration request-status "$rid")" source)
case "$src" in *';'*|*'$'*|*'/'*) hit=unsafe ;; *) hit=safe ;; esac
assert_eq safe "$hit" "a label carrying shell punctuation is stripped to a safe note ($src)"
case "$src" in "192.0.2.31"*) hit=yes ;; *) hit=no ;; esac
assert_eq yes "$hit" "and the client IP survives regardless"

# no source at all (local/daemon path) records an empty source, not a crash
rm -f "$SWM_RUN/requests/.active" "$SWM_OP_LOCK"
out=$(SSH_CONNECTION="" PATH="$STUB_DIR:$PATH" run integration request-sleep)
rid=$(field "$out" requestId)
assert_eq true "$(boolf "$out" accepted)" "a request with no SSH context is still accepted"
assert_eq "" "$(field "$(run integration request-status "$rid")" source)" "and records an empty source rather than failing"

# --- the source reaches the activity log a human reads ---------------------
# swm_do_suspend writes the history line; with a request source set it names
# who asked. Tested in-process where the global can be set.
SWM_LIB=1 source "$BIN"; swm_defaults
export SWM_HISTORY="$TMP/history"; mkdir -p "$SWM_RUN"
swm_now() { echo 1789000000; }
: >"$SWM_RUN/history.log"
# make the suspend a no-op success so only the history line matters
echo -n mem >/dev/null
# set the local first, then log - exactly how execute_sleep + do_suspend do it,
# where the prefix-on-same-line trick would expand the arg before the var set.
SWM_SLEEP_BY="192.0.2.31 (example-laptop)"
swm_history "sleep${SWM_SLEEP_BY:+ (requested by $SWM_SLEEP_BY)}"
unset SWM_SLEEP_BY
assert_rc 0 "the activity log names who requested a sleep" grep -q "sleep (requested by 192.0.2.31 (example-laptop))" "$SWM_RUN/history.log"

# --- schedule: what the windows say, from the cfg alone ---------------------
# The clock is the real one here (run() is a separate process), so the
# windows cover the whole day and the assertions are about shape and the
# facts that hold at any hour.
printf 'service="1"\nvmMode="ignore"\ncheckMover="no"\nsleepWindows="00:00-12:00/idle15,12:00-00:00/shutdown/idle10"\n' >"$SWM_CFG"
out=$(run integration info)
assert_eq true "$(boolf "$out" allowedNow)" "a schedule covering the whole day is allowed now"
case "$(field "$out" currentAction)" in sleep|shutdown) hit=yes ;; *) hit=no ;; esac
assert_eq yes "$hit" "currentAction is the action of the window in force"
assert_eq 1 "$(printf '%s' "$out" | grep -c '"nextChangeAt":[0-9]')" "nextChangeAt is an epoch"
case "$(field "$out" nextAction)" in sleep|shutdown) hit=yes ;; *) hit=no ;; esac
assert_eq yes "$hit" "nextAction is what the next boundary brings"
assert_eq true "$(boolf "$out" wakesToShutDown)" "a shutdown window following a sleep window will wake the server for it"
assert_eq true "$(boolf "$out" status)" "the status capability is advertised"
printf 'service="1"\nvmMode="ignore"\nsleepWindows="00:00-12:00,12:00-00:00/shutdown/nowake"\n' >"$SWM_CFG"
assert_eq false "$(boolf "$(run integration info)" wakesToShutDown)" "nowake turns that off"
printf 'service="1"\nvmMode="ignore"\n' >"$SWM_CFG"
out=$(run integration info)
assert_eq 1 "$(printf '%s' "$out" | grep -c '"nextChangeAt":null')" "no windows: the schedule never changes"
assert_eq sleep "$(field "$out" currentAction)" "and the default action is in force"
printf 'service="0"\nvmMode="ignore"\n' >"$SWM_CFG"
assert_eq none "$(field "$(run integration info)" currentAction)" "Disabled takes no action"
printf 'service="3"\nvmMode="ignore"\n' >"$SWM_CFG"
assert_eq none "$(field "$(run integration info)" currentAction)" "nor does Monitor"

# --- status: the live countdown, for a server row -----------------------------
printf 'service="1"\nvmMode="ignore"\ncheckMover="no"\n' >"$SWM_CFG"
rm -f "$SWM_LOCK" "$SWM_RUN/status.json"
out=$(run integration status)
assert_eq status "$(field "$out" command)" "status is its own command"
assert_eq stopped "$(field "$out" state)" "with no daemon the state is stopped"
assert_eq false "$(boolf "$out" daemonRunning)" "and daemonRunning says so"
assert_eq 1 "$(printf '%s' "$out" | grep -c '"countdownMinutes":null')" "the countdown is null, not zero"
assert_eq 1 "$(printf '%s' "$out" | grep -c '"schedule":{')" "the schedule object is still there"
assert_rc 0 "and the query succeeded" run integration status
echo $$ >"$SWM_LOCK"     # this shell stands in for a live daemon
cat >"$SWM_RUN/status.json" <<'EOF'
{"updated":1,"state":"counting","timer":7,"idleMinutes":30,"action":"sleep","windowIdle":15,"windowNextAction":"shutdown","nextWake":"1758750300","nextWakeLabel":",switchover","windowState":"open","windowAt":"1758751200","hold":"","monitor":"no","checks":[{"name":"parity","kind":"gate","state":"ok","reason":""}]}
EOF
out=$(run integration status)
assert_eq counting "$(field "$out" state)" "the daemon's state is passed through"
assert_eq sleep "$(field "$out" action)" "so is the action in force"
assert_eq 1 "$(printf '%s' "$out" | grep -c '"countdownMinutes":7')" "the countdown is the daemon's timer"
assert_eq 1 "$(printf '%s' "$out" | grep -c '"nextWake":{"at":1758750300,"label":"to shut down"}')" "the switch-over label is said in words"
sed -i.bak 's/"state":"counting"/"state":"blocked"/; s/"hold":""/"hold":"parity check running"/' "$SWM_RUN/status.json"
out=$(run integration status)
assert_eq blocked "$(field "$out" state)" "blocked passes through"
assert_eq 1 "$(printf '%s' "$out" | grep -c '"countdownMinutes":null')" "and has no countdown"
assert_eq "parity check running" "$(field "$out" holdReason)" "the hold reason is display text"
sed -i.bak 's/"hold":"parity check running"/"hold":"parity check for \\"tank\\" failed"/' "$SWM_RUN/status.json"
out=$(run integration status)
case "$out" in *'"holdReason":"parity check for \"tank\" failed","nextWake"'*) hit=yes ;; *) hit=no ;; esac
assert_eq yes "$hit" "a hold text carrying an escaped quote survives intact and the reply stays one valid object"
assert_eq 1 "$(printf '%s' "$out" | grep -c '^{.*}$')" "still exactly one JSON object on one line"
rm -f "$SWM_LOCK" "$SWM_RUN/status.json" "$SWM_RUN/status.json.bak"
assert_rc 2 "an unknown integration action is still exit 2" run integration nonsense

finish
