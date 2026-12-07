#!/bin/bash
source "$(dirname "$0")/harness.sh"
DAEMON="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake"
export SWM_RUN="$TMP/run"; mkdir -p "$SWM_RUN"
SWM_LIB=1 source "$DAEMON"; swm_defaults

stub virsh <<'EOF'
#!/bin/bash
LOG="${VIRSH_LOG:?}"
case "$1" in
  list) printf 'plainvm\ngpuvm\n' ;;
  dumpxml) [[ $2 == gpuvm ]] && echo "<hostdev mode='subsystem'/>" || echo "<devices/>" ;;
  suspend|resume|shutdown|start) echo "$1 $2" >>"$LOG" ;;
  domstate) echo "shut off" ;;
  qemu-agent-command) echo "agent $2" >>"$LOG" ;;
esac
exit 0
EOF
export VIRSH_LOG="$TMP/virsh.log"; : >"$VIRSH_LOG"

assert_eq block "$(swm_vm_policy gpuvm)" "passthrough auto-blocks"
assert_eq pause "$(swm_vm_policy plainvm)" "plain vm defaults to pause"
swm_vmPolicies="gpuvm=ignore,plainvm=shutdown"
assert_eq ignore "$(swm_vm_policy gpuvm)" "explicit policy wins"

# a hand-edited/legacy cfg could still carry a name with an "=" in it (the
# update.sleepwake.php save path strips it, but the daemon
# must not assume only one "=" ever appears) - match on the LAST "=" so the
# whole "name=policy" pair is read correctly regardless
swm_vmPolicies="my=vm=block,plainvm=pause"
assert_eq block "$(swm_vm_policy "my=vm")" "a name containing = still matches on the whole pair"

swm_vmPolicies=""
assert_rc 1 "auto-blocked vm closes gate" swm_gate_vms
swm_vmPolicies="gpuvm=ignore"
assert_rc 0 "ignored vm opens gate" swm_gate_vms
swm_vmMode=block
assert_rc 1 "block-any mode blocks on any running vm" swm_gate_vms
swm_vmMode=ignore
assert_rc 0 "ignore mode never blocks" swm_gate_vms

swm_vmMode=policy; swm_vmPolicies="gpuvm=ignore,plainvm=pause"
swm_vms_prepare
assert_eq "suspend plainvm" "$(cat "$VIRSH_LOG")" "prepare pauses per policy"
assert_eq plainvm "$(cat "$SWM_RUN/vms.paused")" "paused vm recorded"
: >"$VIRSH_LOG"
swm_vms_restore
assert_eq "resume plainvm
agent plainvm" "$(cat "$VIRSH_LOG")" "restore resumes and resyncs clock"
assert_rc 1 "record cleared" test -s "$SWM_RUN/vms.paused"

# Before a power-off a paused VM cannot answer the shutdown signal and is
# killed. So when the server is going down for good, Pause means Shutdown.
: >"$VIRSH_LOG"
SWM_EXEC_ACTION=shutdown swm_vms_prepare
assert_eq "shutdown plainvm" "$(cat "$VIRSH_LOG")" "a pause-policy vm is stopped cleanly before a power-off"
assert_eq plainvm "$(cat "$SWM_RUN/vms.stopped")" "and recorded as stopped, not paused"
assert_rc 1 "nothing was paused" test -s "$SWM_RUN/vms.paused"
: >"$VIRSH_LOG"
SWM_EXEC_ACTION=sleep swm_vms_prepare
assert_eq "suspend plainvm" "$(cat "$VIRSH_LOG")" "before a suspend it is paused as before"
finish
