#!/bin/bash
# Watching the array apart from named disks.
#
# Excluding a busy disk, such as one holding appdata, lets the remaining
# array disks retain their inactivity checks without that disk blocking sleep.
source "$(dirname "$0")/harness.sh"
DAEMON="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake"
export SWM_RUN="$TMP/run" SWM_DISKS_INI="$TMP/disks.ini"
mkdir -p "$SWM_RUN"
SWM_LIB=1 source "$DAEMON"; swm_defaults

cat >"$SWM_DISKS_INI" <<'EOF'
["parity"]
name="parity"
device="sdb"
id="ST1-AAA"
type="Parity"
["disk1"]
name="disk1"
device="sdc"
id="ST2-BBB"
type="Data"
["disk2"]
name="disk2"
device="sdd"
id="ST3-CCC"
type="Data"
["cache"]
name="cache"
device="nvme0n1"
id="SSD-DDD"
type="Cache"
EOF

devs() { swm_array_devices | sort | tr '\n' ' '; }
swm_checkPoolList=""; swm_extraDisks=""

# --- Yes watches every array disk; No watches none ------------------------
swm_checkArray=yes; swm_arrayExclude="disk2"
assert_eq "sdb sdc sdd " "$(devs)" "Yes still watches every array disk, exclusions and all"
swm_checkArray=no;  swm_arrayExclude=""
assert_eq "" "$(devs)" "No still watches none of them"

# --- Some watches the array apart from the named exclusions ---------------
swm_checkArray=some; swm_arrayExclude="disk2"
assert_eq "sdb sdc " "$(devs)" "the named slot is dropped and the rest stay watched"

swm_checkArray=some; swm_arrayExclude=""
assert_eq "sdb sdc sdd " "$(devs)" "excepting nothing is the same as watching everything"

swm_checkArray=some; swm_arrayExclude="parity,disk1,disk2"
assert_eq "" "$(devs)" "excepting all of them is allowed - it is the user's array"

# --- keyed by slot, which is what survives a disk being replaced ------------
# The exclusion exists because of what lives on the slot, and a rebuild puts
# the same data back on that slot. Keying by serial would make the exclusion
# vanish the moment a failed disk was swapped: sleep would stop working and
# nothing on screen would explain why.
sed -i.bak 's/ST3-CCC/ST9-REPLACED/' "$SWM_DISKS_INI"
swm_arrayExclude="disk2"
assert_eq "sdb sdc " "$(devs)" "replacing the disk in a slot keeps the slot's exclusion"

# --- a slot name is matched literally, never as a pattern ------------------
# `[[ $a == $b ]]` glob-matches an unquoted right-hand side, so matching must
# quote the name to keep wildcard characters literal.
swm_arrayExclude="disk?"
assert_eq "sdb sdc sdd " "$(devs)" "a wildcard in the list matches no slot at all"

# --- a stale name excludes nothing, rather than something near it ----------
swm_arrayExclude="disk22"
assert_eq "sdb sdc sdd " "$(devs)" "a slot that no longer exists silently drops out"
swm_arrayExclude="disk"
assert_eq "sdb sdc sdd " "$(devs)" "and a prefix of a real slot is not a match for it"

# --- exclusions never reach past the array --------------------------------
swm_checkPoolList="cache"; swm_arrayExclude="cache,disk1"
assert_eq "sdb sdd nvme0n1 " "$(swm_array_devices | tr '\n' ' ')" \
  "naming a pool in the array list does not stop the pool being watched"

finish
