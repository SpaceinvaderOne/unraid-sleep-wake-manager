#!/bin/bash
# Kernel refusal diagnostics and their history, trace and Status records.
# Only positive evidence from the current suspend attempt names a cause.
source "$(dirname "$0")/harness.sh"
DAEMON="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake"
export SWM_RUN="$TMP/run" SWM_SYS="$TMP/sys" SWM_CFG="$TMP/cfg" SWM_HISTORY="$TMP/history"
mkdir -p "$SWM_RUN" "$SWM_SYS/power"
printf 'service="1"\n' >"$SWM_CFG"
SWM_LIB=1 source "$DAEMON"; swm_defaults
swm_now() { echo 1787200000; }
swm_notify() { :; }

setdmesg() { cat >"$TMP/dmesg.out"; }
stub dmesg <<'EOF'
#!/bin/bash
cat "${SWM_RUN%/*}/dmesg.out" 2>/dev/null
EOF

# --- a task that would not freeze, named with the call it was stuck in ------
# Sanitised task-freeze fixture.
setdmesg <<'EOF'
[ 2000.0] PM: suspend entry (deep)
[ 2000.1] Filesystems sync: 0.011 seconds
[ 2020.1] Freezing user space processes
[ 2020.1] Freezing user space processes failed after 20.007 seconds (1 tasks refusing to freeze, wq_busy=0):
[ 2020.1] task:Radarr          state:D stack:0     pid:53391 tgid:52655 ppid:52654
[ 2020.1] fuse_statfs+0xaf/0x130
[ 2020.1] PM: suspend exit
EOF
out=$(swm_suspend_reason)
assert_eq "freeze:Radarr" "${out%%$'\t'*}" "the trace code names the task, with no spaces to break the six-field format"
assert_eq "Radarr would not pause (waiting on a user share)" "${out#*$'\t'}" \
  "and the sentence names the task and what it was waiting on"

# The call it was stuck in is the actionable half: a FUSE wait is the
# user-share layer, which is a different problem from a wedged device.
setdmesg <<'EOF'
[ 2000.0] PM: suspend entry (deep)
[ 2020.1] Freezing user space processes failed after 20.007 seconds (1 tasks refusing to freeze):
[ 2020.1] task:rsync           state:D stack:0     pid:100
[ 2020.1] nfs_file_write+0x1/0x2
EOF
assert_eq "rsync would not pause (waiting on an NFS mount)" "$(swm_suspend_reason | cut -f2)" \
  "an NFS wait is distinguished from a user-share wait"

setdmesg <<'EOF'
[ 2000.0] PM: suspend entry (deep)
[ 2020.1] Freezing of tasks failed after 20.00 seconds (1 tasks refusing to freeze):
[ 2020.1] task:qbittorrent     state:D stack:0     pid:200
EOF
assert_eq "qbittorrent would not pause" "$(swm_suspend_reason | cut -f2)" \
  "the older kernel wording is understood, and an unknown wait claims nothing"

# --- remaining freezable work: only in-flight reconnects name SMB ----------
# Sanitised kernel workqueue dump: inactive queues are normal in this output.
reconnect_fixture() {
  setdmesg <<'EOF'
[ 2000.0] PM: suspend entry (deep)
[ 2000.1] Freezing user space processes completed (elapsed 0.002 seconds)
[ 2020.1] Freezing remaining freezable tasks failed after 20.009 seconds (0 tasks refusing to freeze, wq_busy=1):
[ 2020.1] workqueue events_freezable: flags=0x4
[ 2020.1]     inactive: pci_pme_list_scan
[ 2020.1] workqueue cifsiod: flags=0x10c
[ 2020.1]   pwq 10: cpus=1 node=0 flags=0x0 nice=0 active=0 refcnt=3
[ 2020.1]     inactive: 2*cifs_echo_request [cifs]
[ 2020.1]   pwq 12: cpus=2 node=0 flags=0x0 nice=0 active=1 refcnt=2
[ 2020.1]     in-flight: 1234:smb2_reconnect_server [cifs]
[ 2020.1] Restarting kernel threads ...
[ 2020.1] PM: suspend exit
EOF
}
reconnect_sentence='a network-share reconnect prevented suspend. Check disconnected SMB mounts'
generic_sentence='remaining kernel work would not pause'
reconnect_fixture
out=$(swm_suspend_reason)
assert_eq 'workqueue:cifs-reconnect' "${out%%$'\t'*}" "an in-flight CIFS reconnect gets a six-field-safe code"
assert_eq "$reconnect_sentence" "${out#*$'\t'}" "the reconnect diagnosis suggests checking mounts, not an unproven server"

setdmesg <<'EOF'
[ 2000.0] PM: suspend entry (deep)
[ 2020.1] Freezing remaining freezable tasks failed after 20.009 seconds (0 tasks refusing to freeze, wq_busy=1):
[ 2020.1] workqueue cifsiod: flags=0x10c
[ 2020.1]     inactive: smb2_reconnect_server [cifs]
[ 2020.1] workqueue unrelated: flags=0x4
[ 2020.1]     in-flight: 1234:other_worker
EOF
assert_eq "workqueue" "$(swm_suspend_reason | cut -f1)" "inactive CIFS reconnect does not blame SMB"
assert_eq "$generic_sentence" "$(swm_suspend_reason | cut -f2)" "an unrelated active queue gets the generic explanation"

setdmesg <<'EOF'
[ 1000.0] PM: suspend entry (deep)
[ 1020.1] Freezing remaining freezable tasks failed after 20.009 seconds (0 tasks refusing to freeze, wq_busy=1):
[ 1020.1]     in-flight: 1234:smb2_reconnect_server [cifs]
[ 1020.2] PM: suspend exit
[ 2000.0] PM: suspend entry (deep)
[ 2020.1] Freezing remaining freezable tasks failed after 20.009 seconds (0 tasks refusing to freeze, wq_busy=1):
EOF
assert_eq "workqueue" "$(swm_suspend_reason | cut -f1)" "a previous attempt's active reconnect is not current evidence"
assert_eq "$generic_sentence" "$(swm_suspend_reason | cut -f2)" "a freeze failure without a dump stays generic"

setdmesg <<'EOF'
[ 2000.0] PM: suspend entry (deep)
[ 2020.1] Freezing remaining freezable tasks failed after 20.009 seconds (0 tasks refusing to freeze, wq_busy=1):
[ 2020.1]     in-flight: 1234:cifs_echo_request [cifs]
[ 2020.1] smb2_reconnect_server [cifs]
EOF
assert_eq "workqueue" "$(swm_suspend_reason | cut -f1)" "CIFS activity plus a reconnect outside an in-flight line is insufficient"

setdmesg <<'EOF'
[ 2000.0] PM: suspend entry (deep)
[ 2020.1] Freezing remaining freezable tasks failed after 20.009 seconds (1 tasks refusing to freeze, wq_busy=0):
[ 2020.1] task:kernel_worker state:D stack:0 pid:1234
EOF
assert_eq "workqueue" "$(swm_suspend_reason | cut -f1)" "remaining kernel tasks retain the generic diagnostic category"
assert_eq "$generic_sentence" "$(swm_suspend_reason | cut -f2)" "without a busy workqueue the fallback does not blame one"

# --- a device that refused its own callback --------------------------------
setdmesg <<'EOF'
[ 2000.0] PM: suspend entry (deep)
[ 2001.0] PM: Device 0000:00:14.0 failed to suspend: error -16
[ 2001.0] PM: Some devices failed to suspend, or early wake event detected
EOF
out=$(swm_suspend_reason)
assert_eq "device:0000:00:14.0" "${out%%$'\t'*}" "a device failure is coded by device"
assert_eq "0000:00:14.0 refused to suspend (error -16)" "${out#*$'\t'}" "and quotes the kernel's error number"

# --- only THIS attempt is read --------------------------------------------
# dmesg holds every previous attempt too, and a refusal from last week must
# never be reported as the reason for tonight's.
setdmesg <<'EOF'
[ 1000.0] PM: suspend entry (deep)
[ 1020.0] Freezing user space processes failed after 20.007 seconds (1 tasks refusing to freeze):
[ 1020.0] task:OldOffender     state:D stack:0     pid:1
[ 2000.0] PM: suspend entry (deep)
[ 2001.0] PM: Device 0000:02:00.0 failed to suspend: error -110
EOF
assert_eq "0000:02:00.0 refused to suspend (error -110)" "$(swm_suspend_reason | cut -f2)" \
  "only the text after the LAST suspend entry counts"

# --- a refusal it cannot explain says so, rather than inventing one ---------
setdmesg <<'EOF'
[ 2000.0] PM: suspend entry (deep)
[ 2000.1] something entirely unfamiliar happened
EOF
assert_eq "" "$(swm_suspend_reason)" "an unrecognised refusal produces nothing to guess from"

# --- and the whole path: a refused suspend is recorded everywhere ----------
setdmesg <<'EOF'
[ 2000.0] PM: suspend entry (deep)
[ 2020.1] Freezing user space processes failed after 20.007 seconds (1 tasks refusing to freeze):
[ 2020.1] task:Radarr          state:D stack:0     pid:53391
[ 2020.1] fuse_statfs+0xaf/0x130
EOF
rm -f "$SWM_RUN/trace" "$SWM_RUN/history.log" "$SWM_RUN/lastfail"
# a power/state that cannot be written is exactly what a refusing kernel looks like
export SWM_SYS="$TMP/nowhere"
swm_service=1
swm_do_suspend >/dev/null 2>&1
rc=$?
export SWM_SYS="$TMP/sys"
assert_eq 1 "$rc" "a refused suspend still fails, so the caller restores the GPU and VMs"
assert_rc 0 "the reason reaches the history" grep -q 'sleep failed - Radarr would not pause' "$SWM_RUN/history.log"
# The trace is what persists to flash and what the report and the export read;
# history lives in RAM and holds fifty lines, so a 3am refusal is gone by
# breakfast and would never reach either.
assert_rc 0 "and the trace, which is what survives a reboot" grep -q ' refused 0 - 1 freeze:Radarr$' "$SWM_RUN/trace"
assert_rc 0 "and lastfail, which the Status tab reads" grep -q 'Radarr would not pause' "$SWM_RUN/lastfail"

# The same refusal path carries workqueue diagnostics without changing power behaviour.
reconnect_fixture
export SWM_SYS="$TMP/nowhere"
swm_do_suspend >/dev/null 2>&1
rc=$?
export SWM_SYS="$TMP/sys"
assert_eq 1 "$rc" "a workqueue refusal still returns failure for restoration"
assert_rc 0 "the reconnect sentence reaches history" grep -Fq "sleep failed - $reconnect_sentence" "$SWM_RUN/history.log"
assert_rc 0 "the reconnect code reaches trace" grep -q ' refused 0 - 1 workqueue:cifs-reconnect$' "$SWM_RUN/trace"
assert_eq "1787200000 $reconnect_sentence" "$(cat "$SWM_RUN/lastfail")" "Status receives the complete reconnect sentence"

setdmesg <<'EOF'
[ 2000.0] PM: suspend entry (deep)
[ 2000.1] Not enough free memory
EOF
assert_eq "memory" "$(swm_suspend_reason | cut -f1)" "memory refusal code is preserved"
assert_eq "there was not enough free memory to suspend" "$(swm_suspend_reason | cut -f2)" "memory refusal wording is preserved"

# A kernel that refuses silently must not produce an empty sentence.
setdmesg </dev/null
rm -f "$SWM_RUN/lastfail"
export SWM_SYS="$TMP/nowhere"; swm_do_suspend >/dev/null 2>&1; export SWM_SYS="$TMP/sys"
assert_rc 0 "an unexplained refusal is still recorded, saying so" \
  grep -q 'gave no reason' "$SWM_RUN/lastfail"
assert_rc 0 "with a code the report can render" grep -q ' refused 0 - 1 unknown$' "$SWM_RUN/trace"

finish
