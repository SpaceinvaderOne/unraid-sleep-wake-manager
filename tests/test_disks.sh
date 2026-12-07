#!/bin/bash
source "$(dirname "$0")/harness.sh"
DAEMON="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake"
export SWM_RUN="$TMP/run" SWM_PROC="$TMP/proc" SWM_DISKS_INI="$TMP/disks.ini" SWM_DISK_CFG="$TMP/disk.cfg"
export SWM_BY_ID="$TMP/byid"
mkdir -p "$SWM_BY_ID"
ln -sf ../../sdx "$SWM_BY_ID/ata-ST14000NM001G-2KJ103_ZLW00001"
printf 'spindownDelay="15"\n' >"$TMP/disk.cfg"
mkdir -p "$SWM_RUN" "$SWM_PROC"
SWM_LIB=1 source "$DAEMON"; swm_defaults

cat >"$SWM_DISKS_INI" <<'EOF'
["parity"]
name="parity"
device="sdf"
spindownDelay="-1"
type="Parity"
["disk1"]
name="disk1"
device="sde"
type="Data"
["cache"]
name="cache"
device="nvme0n1"
type="Cache"
["cache2"]
name="cache2"
device="nvme1n1"
type="Cache"
["22"]
name="22"
device="sdq"
type="Cache"
["tank"]
name="tank"
device="sdz"
type="Cache"
["disk2"]
name="disk2"
device=""
type="Data"
["flash"]
name="flash"
device="sda"
type="Flash"
EOF

assert_eq "sde
sdf" "$(swm_array_devices | sort)" "default: parity+data only"
swm_checkPoolList=all
assert_eq "nvme0n1
nvme1n1
sde
sdf
sdq
sdz" "$(swm_array_devices | sort)" "all pools adds every pool device"
swm_checkPoolList="22"
assert_eq "sde
sdf
sdq" "$(swm_array_devices | sort)" "all-digit pool name still matches"
swm_checkPoolList="cache"
assert_eq "nvme0n1
nvme1n1
sde
sdf" "$(swm_array_devices | sort)" "named pool matches its numbered members only"
swm_checkPoolList=""; swm_extraDisks="sdx"
assert_eq "sde
sdf
sdx" "$(swm_array_devices | sort)" "extraDisks appended"
swm_extraDisks=""

stub sdspin <<'EOF'
#!/bin/bash
# Real /usr/local/sbin/sdspin signals spin state purely via exit code and
# never writes to stdout: rc=0 spun up, rc=2 spun down (standby).
[[ $1 == /dev/sdf ]] && exit 0   # sdf spinning
exit 2                            # others parked
EOF
printf 'sdf 100\nsde 200\n' | awk '{printf "   8 0 %s 1 1 %s 1 1 1 %s 1 1\n",$1,$2,$2}' >"$SWM_PROC/diskstats"

swm_monitorMode=status
assert_rc 1 "sdf spinning -> not idle" swm_act_disks
stub sdspin <<'EOF'
#!/bin/bash
exit 2
EOF
assert_rc 0 "all parked -> idle" swm_act_disks
stub sdspin <<'EOF'
#!/bin/bash
exit 1
EOF
assert_rc 0 "sdspin error (unsupported standby) -> no hit, treated as idle" swm_act_disks

swm_monitorMode=counters
assert_rc 0 "first counter sample -> no baseline, idle" swm_act_disks
assert_rc 0 "unchanged counters -> idle" swm_act_disks
printf 'sdf 100\nsde 999\n' | awk '{printf "   8 0 %s 1 1 %s 1 1 1 %s 1 1\n",$1,$2,$2}' >"$SWM_PROC/diskstats"
assert_rc 1 "changed counters -> active" swm_act_disks

swm_checkArray=no; swm_checkPoolList=""; swm_extraDisks=""
assert_rc 0 "all disk groups off disables monitor" swm_act_disks
# spin state is ignored when the disk never spins down
swm_checkArray=yes; swm_checkPoolList=""; swm_extraDisks=""; swm_monitorMode=status
stub sdspin <<'EOF'
#!/bin/bash
exit 0
EOF
assert_rc 1 "spinning disk blocks while spin-down is enabled" swm_act_disks
printf 'spindownDelay="0"\n' >"$TMP/disk.cfg"
assert_rc 0 "spin state ignored when spin-down is disabled globally" swm_act_disks
printf 'spindownDelay="15"\n' >"$TMP/disk.cfg"

# a CRLF disk.cfg (as written on the FAT boot flash) must still parse
printf 'spindownDelay="15"\r\n' >"$TMP/disk.cfg"
stub sdspin <<'EOF'
#!/bin/bash
exit 0
EOF
assert_rc 1 "CRLF disk.cfg: spin-down still detected as enabled" swm_act_disks
printf 'spindownDelay="15"\n' >"$TMP/disk.cfg"

# a device with no spin state at all (SSD/NVMe) must not block
stub sdspin <<'EOF'
#!/bin/bash
exit 25
EOF
assert_rc 0 "no spin state reported -> not treated as active" swm_act_disks

# disk names must be the ones Unraid shows the user, not kernel device names
assert_eq "parity" "$(swm_disk_label sdf)" "parity disk named"
assert_eq "disk1" "$(swm_disk_label sde)" "array disk named"
assert_eq "pool cache" "$(swm_disk_label nvme0n1)" "pool member reports its pool"
assert_eq "pool cache" "$(swm_disk_label nvme1n1)" "second pool member reports the same pool"
assert_eq "sdy" "$(swm_disk_label sdy)" "unknown device with no by-id entry falls back to the device name"
assert_eq "unassigned disk sdx (ST14000NM001G-2KJ103_ZLW00001)" "$(swm_disk_label sdx)" "unassigned disk names its model"
assert_eq "" "$(swm_disk_label "")" "an unassigned slot's empty device must not match an empty query"

# and the activity reason uses them
swm_checkArray=yes; swm_checkPoolList=""; swm_extraDisks=""; swm_monitorMode=status
stub sdspin <<'EOF'
#!/bin/bash
[[ $1 == /dev/sde ]] && exit 0
exit 2
EOF
printf 'spindownDelay="15"\n' >"$TMP/disk.cfg"
out=$(swm_act_disks)
assert_eq "disk1 is active" "$out" "activity reason names the disk as Unraid does"
# --- a pool that cannot take writes vetoes sleep before the kernel tries ----
# Suspend-to-RAM begins with sync(), and a SUSPENDED ZFS pool holds its I/O
# until the device returns - so the daemon wedges unkillably inside the write
# to /sys/power/state, and nothing short of resolving the pool or the reset
# button gets the machine back. For example: a drive imported to test its
# data and pulled while the pool is still imported.
stub zpool <<'EOF'
#!/bin/bash
printf 'all pools are healthy\n'
EOF
assert_rc 0 "healthy pools do not block" swm_gate_pools

stub zpool <<'EOF'
#!/bin/bash
printf '  pool: viper\n state: ONLINE\n\n  pool: disk4\n state: SUSPENDED\nstatus: One or more devices are faulted in response to IO failures.\n'
EOF
assert_rc 1 "a suspended pool blocks" swm_gate_pools
assert_eq "pool disk4 cannot take writes - sleeping now would hang the whole server" \
  "$(swm_gate_pools)" "and the reason names the pool and the stakes"

stub zpool <<'EOF'
#!/bin/bash
printf '  pool: viper\n state: DEGRADED\nstatus: One or more devices could not be used.\n'
EOF
assert_rc 0 "a degraded pool still works, so it does not keep the server awake" swm_gate_pools

# zpool itself wedging must not stall the cycle forever - bounded, fail closed.
stub zpool <<'EOF'
#!/bin/bash
sleep 60
EOF
assert_rc 1 "a zpool that never answers fails closed within its bound" swm_gate_pools
assert_eq "storage pools are not answering - sleeping now could hang the server" \
  "$(swm_gate_pools)" "and says that is what happened"

# A machine without ZFS at all is simply fine.
rm -f "$STUB_DIR/zpool"
if ! command -v zpool >/dev/null 2>&1; then
  assert_rc 0 "no zpool binary means no ZFS and no objection" swm_gate_pools
fi

finish
