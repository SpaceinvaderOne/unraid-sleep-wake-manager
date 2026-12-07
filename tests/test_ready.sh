#!/bin/bash
# The readiness check tells a user whether this hardware can actually sleep and
# wake before they trust it to. Everything is faked here - no real hardware.
source "$(dirname "$0")/harness.sh"
BIN="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake"
export SWM_CFG="$TMP/cfg" SWM_RUN="$TMP/run" SWM_SYS="$TMP/sys" SWM_LOCK="$TMP/lck"
mkdir -p "$SWM_RUN" "$SWM_SYS/power" "$SWM_SYS/class/rtc/rtc0" "$SWM_SYS/class/net/eth0"
: >"$SWM_CFG"

state() { echo "$1" | tr ',' '\n' | grep -A2 "\"id\":\"$2\"" | grep -o '"state":"[a-z]*"' | head -1 | cut -d'"' -f4; }

# a healthy machine
printf 's2idle [deep]\n' >"$SWM_SYS/power/mem_sleep"
: >"$SWM_SYS/class/rtc/rtc0/wakealarm"
stub ethtool <<'EOF'
#!/bin/bash
echo "	Supports Wake-on: pumbg"
echo "	Wake-on: g"
EOF
out=$(bash "$BIN" ready)
assert_eq ok "$(state "$out" s3)" "deep sleep offered -> ok"
assert_eq ok "$(state "$out" rtc)" "wake alarm present -> ok"
assert_eq ok "$(state "$out" wol)" "magic packet enabled -> ok"

# BIOS not offering S3: the single most common cause of "sleep does nothing"
printf '[s2idle]\n' >"$SWM_SYS/power/mem_sleep"
out=$(bash "$BIN" ready)
assert_eq fail "$(state "$out" s3)" "only s2idle -> fail"
echo "$out" | grep -qi "BIOS"; assert_rc 0 "the s3 failure names the BIOS" test $? -eq 0

# WOL disabled on the NIC
printf 's2idle [deep]\n' >"$SWM_SYS/power/mem_sleep"
stub ethtool <<'EOF'
#!/bin/bash
echo "	Supports Wake-on: pumbg"
echo "	Wake-on: d"
EOF
out=$(bash "$BIN" ready)
assert_eq warn "$(state "$out" wol)" "WOL off -> warn"

# no RTC at all
rm -f "$SWM_SYS/class/rtc/rtc0/wakealarm"
out=$(bash "$BIN" ready)
assert_eq warn "$(state "$out" rtc)" "no wake alarm -> warn"

# legacy: only the "not installed" branch is reachable here - the installed
# paths are hardcoded absolute system paths (/var/log/plugins/..., /boot/...)
# with no env override, and genuinely do not exist on the machine these
# tests run on
# The legacy check is deliberately silent when there is nothing to report: a
# green "no conflicting plugin" line is noise on a modal someone opened because
# something is wrong. It appears only when the old plugin IS installed.
assert_eq "" "$(state "$out" legacy)" "no conflicting plugin -> nothing is said about it"

# service: driven by the cfg file and SWM_LOCK, since `ready` runs as a
# separate process (not sourced) and only reads state through those
: >"$SWM_CFG"
out=$(bash "$BIN" ready)
assert_eq warn "$(state "$out" service)" "service=0 (default) -> disabled, warn"

printf 'service="1"\n' >"$SWM_CFG"
rm -f "$SWM_LOCK"
out=$(bash "$BIN" ready)
assert_eq warn "$(state "$out" service)" "service enabled but no live lock pid -> not running, warn"

echo $$ >"$SWM_LOCK"   # this test's own pid is guaranteed alive
out=$(bash "$BIN" ready)
assert_eq ok "$(state "$out" service)" "service enabled with a live lock pid -> running, ok"
rm -f "$SWM_LOCK"

# script: only present in the checks array at all when a pre-sleep script is
# configured AND set to cancel sleep on failure
: >"$SWM_CFG"
out=$(bash "$BIN" ready)
echo "$out" | grep -q '"id":"script"'; assert_rc 1 "no preScript configured -> no script entry at all" test $? -eq 0

printf 'preScript="echo%%20hi"\npreFailMode="cancel"\n' >"$SWM_CFG"
out=$(bash "$BIN" ready)
assert_eq warn "$(state "$out" script)" "a cancel-mode preScript -> warn"

printf 'preScript="echo%%20hi"\npreFailMode="continue"\n' >"$SWM_CFG"
out=$(bash "$BIN" ready)
echo "$out" | grep -q '"id":"script"'; assert_rc 1 "continue-mode preScript never cancels sleep -> no script entry" test $? -eq 0

# JSON envelope shape: one {"checks":[...]} object, every element carrying
# id/state/title/detail in that fixed order (matches swm_ready_add exactly)
: >"$SWM_CFG"
out=$(bash "$BIN" ready)
echo "$out" | grep -qE '^\{"checks":\[.*\]\}$'; assert_rc 0 "ready output is a single {\"checks\":[...]} envelope" test $? -eq 0
# legacy and scripts are conditional - they appear only when there is a problem
# to report, so the always-present set is the hardware capability ones
for id in s3 rtc wol shutdown service; do
  echo "$out" | grep -q "\"id\":\"$id\""; assert_rc 0 "envelope includes the $id check" test $? -eq 0
done
n_ids=$(echo "$out" | grep -o '"id":"[a-z]*"' | wc -l | tr -d ' ')
n_full=$(echo "$out" | grep -oE '\{"id":"[a-z]+","state":"(ok|warn|fail)","title":"[^"]*","detail":"[^"]*"\}' | wc -l | tr -d ' ')
assert_eq "$n_ids" "$n_full" "every check object carries id/state/title/detail in that order"
# ethtool reporting "Wake-on: g" only means the card WILL emit a wake signal.
# The kernel separately decides whether the device is armed as a wake source,
# and a card with wol=g but power/wakeup disabled simply stays asleep - which
# is what an ErP/EuP BIOS option does. Both have to be true.
mkdir -p "$SWM_SYS/class/net/eth0/device/power" "$SWM_SYS/class/rtc/rtc0/device/power"
printf 's2idle [deep]\n' >"$SWM_SYS/power/mem_sleep"
: >"$SWM_SYS/class/rtc/rtc0/wakealarm"
echo enabled >"$SWM_SYS/class/rtc/rtc0/device/power/wakeup"
stub ethtool <<'EOF'
#!/bin/bash
echo "	Supports Wake-on: pumbg"
echo "	Wake-on: g"
EOF

echo enabled >"$SWM_SYS/class/net/eth0/device/power/wakeup"
out=$(bash "$BIN" ready)
assert_eq ok "$(state "$out" wol)" "magic packet enabled and armed -> ok"
case $out in *'"id":"wolarm"'*) FAIL=$((FAIL+1)); echo "  FAIL: no arming warning should appear when it is armed" ;; *) PASS=$((PASS+1)) ;; esac

echo disabled >"$SWM_SYS/class/net/eth0/device/power/wakeup"
out=$(bash "$BIN" ready)
assert_eq fail "$(state "$out" wolarm)" "wol set but not armed by the kernel -> reported as a failure"
case $out in *ErP*) PASS=$((PASS+1)) ;; *) FAIL=$((FAIL+1)); echo "  FAIL: the arming failure should name the BIOS option that causes it" ;; esac
echo enabled >"$SWM_SYS/class/net/eth0/device/power/wakeup"

# an RTC whose alarm can be set but which is not armed will never fire
echo disabled >"$SWM_SYS/class/rtc/rtc0/device/power/wakeup"
out=$(bash "$BIN" ready)
assert_eq fail "$(state "$out" rtc)" "a wake alarm that is not armed -> reported as a failure"
echo enabled >"$SWM_SYS/class/rtc/rtc0/device/power/wakeup"

# Waking from a full shutdown is a different question from waking from sleep:
# ACPI declares, per device, the deepest state it can wake the machine from,
# and S4/S5 means the port stays alive with the main power off. It is reported
# as a strong hint, never as a red cross, because waking from S5 is largely
# motherboard firmware and outside what ACPI reports.
export SWM_ACPI_WAKEUP="$TMP/wakeup"
mkdir -p "$SWM_SYS/class/net/eth0/device"
printf 'Device\tS-state\t  Status   Sysfs node\nGLAN\t  S4\t*enabled   pci:0000:04:00.0\n' >"$SWM_ACPI_WAKEUP"
ln -sfn "$SWM_SYS/class/net/eth0/device" "$SWM_SYS/class/net/eth0/device" 2>/dev/null
out=$(bash "$BIN" ready)
# assert on the check's identity, not its prose, or every rewording breaks it
case $out in
  *'"id":"shutdown"'*) PASS=$((PASS+1)) ;;
  *) FAIL=$((FAIL+1)); echo "  FAIL: the shutdown question should always be answered" ;;
esac
# the timed wake is the mechanism people actually want from shutdown mode, and
# the one ACPI cannot tell us about - so it must be described, not just WOL
case $out in
  *"clock"*) PASS=$((PASS+1)) ;;
  *) FAIL=$((FAIL+1)); echo "  FAIL: the shutdown line should cover the timed wake, not only the network" ;;
esac
# never a hard failure, whatever the firmware says
st=$(state "$out" shutdown)
case $st in
  ok|warn) PASS=$((PASS+1)) ;;
  *) FAIL=$((FAIL+1)); echo "  FAIL: the shutdown line must never be a red cross, got [$st]" ;;
esac

# a board that says nothing about its ports gets the honest "unproven" wording
printf 'Device\tS-state\t  Status   Sysfs node\n' >"$SWM_ACPI_WAKEUP"
out=$(bash "$BIN" ready)
assert_eq warn "$(state "$out" shutdown)" "no declared wake source -> unproven rather than broken"
case $out in
  *ErP*) PASS=$((PASS+1)) ;;
  *) FAIL=$((FAIL+1)); echo "  FAIL: it should name the BIOS option people actually need to change" ;;
esac

# --- a port cabled only for waking -----------------------------------------
# A common layout: data goes over a fast card in br0 whose slot cannot wake the
# board, and a separate onboard port, in no bridge, is cabled just for wake-on-
# LAN. The check must look past the watched interface, report the server as
# wakeable, and name the address the packet has to go to.
W="$TMP/wolsys"; rm -rf "$W"
mkdir -p "$W/power" "$W/class/rtc/rtc0/device/power" "$W/class/net/br0/brif/eth0" \
         "$W/class/net/eth0/device/power" "$W/class/net/eth1/device/power" "$W/class/net/br0" "$W/class/net/virbr0/device"
printf 's2idle [deep]\n' >"$W/power/mem_sleep"
: >"$W/class/rtc/rtc0/wakealarm"; echo enabled >"$W/class/rtc/rtc0/device/power/wakeup"
setport() { # name mac carrier wakeup
  echo "$2" >"$W/class/net/$1/address"; echo "$3" >"$W/class/net/$1/carrier"
  [[ $3 == 1 ]] && echo up >"$W/class/net/$1/operstate" || echo down >"$W/class/net/$1/operstate"
  echo "$4" >"$W/class/net/$1/device/power/wakeup"
}
setport eth0 02:00:00:00:10:01 1 disabled     # 10GbE card, slot cannot wake
setport eth1 02:00:00:00:10:02 1 enabled      # onboard, cabled for waking
stub ethtool <<'EOF'
#!/bin/bash
echo "	Supports Wake-on: pumbg"
echo "	Wake-on: g"
EOF
printf 'netInterface="br0"\n' >"$SWM_CFG"
out=$(SWM_SYS="$W" bash "$BIN" ready)
assert_eq ok "$(state "$out" wol)" "a ready port outside the watched bridge makes it wakeable"
case $out in *'eth1 (02:00:00:00:10:02)'*) r=0 ;; *) r=1 ;; esac
assert_eq 0 "$r" "and the check names that port's address, which the packet must go to"
case $out in *'"id":"wolarm"'*) r=1 ;; *) r=0 ;; esac
assert_eq 0 "$r" "an unarmed data card is not a failure when another port can wake it"
case $out in *'packet sent to eth0 (02:00:00:00:10:01) will not wake it'*) r=0 ;; *) r=1 ;; esac
assert_eq 0 "$r" "but it is named, so nobody sends the packet to the wrong address"
case $out in *virbr0*) r=1 ;; *) r=0 ;; esac
assert_eq 0 "$r" "virtual bridges are never treated as ports"

# The same server before the cable was moved: the onboard port is set up but
# has nothing plugged in, so nothing can wake it, and the reason says why.
setport eth1 02:00:00:00:10:02 0 enabled
out=$(SWM_SYS="$W" bash "$BIN" ready)
assert_eq fail "$(state "$out" wolarm)" "only the unarmed card has a cable -> not armed"
case $out in *'eth1 is set up to wake it but has no cable plugged in'*) r=0 ;; *) r=1 ;; esac
assert_eq 0 "$r" "and the idle port is pointed out"
case $out in *'"id":"wol"'*) r=1 ;; *) r=0 ;; esac
assert_eq 0 "$r" "there is no contradictory 'nothing can wake it' line beside the failure"

# Wake-on-LAN is set on every port, the wake-only one included.
setport eth1 02:00:00:00:10:02 1 enabled
stub ethtool <<'EOF'
#!/bin/bash
echo "$@" >>"${ETHTOOL_LOG:?}"
EOF
export ETHTOOL_LOG="$TMP/ethtool-all.log"; : >"$ETHTOOL_LOG"
( export SWM_SYS="$W"; SWM_LIB=1 source "$BIN"; swm_defaults; swm_netInterface=br0; swm_wolOptions=g; swm_set_wol )
assert_eq "-s eth0 wol g
-s eth1 wol g" "$(sort "$ETHTOOL_LOG")" "wake-on-LAN is applied to the wake-only port too"

# --- the order the checks are shown in --------------------------------------
# The Status page shows them as given: can it sleep, will it come back, will
# the hardware survive it, is the plugin set up, then the shutdown case.
stub ethtool <<'EOF'
#!/bin/bash
echo "	Supports Wake-on: pumbg"
echo "	Wake-on: g"
EOF
printf 'service="1"\npreScript="echo%%20hi"\npreFailMode="cancel"\n' >"$SWM_CFG"
out=$(SWM_SYS="$W" bash "$BIN" ready)
order=$(echo "$out" | grep -oE '"id":"[a-z0-9]+"' | cut -d'"' -f4 | tr '\n' ' ')
assert_eq "s3 rtc wol service script shutdown " "$order" "checks come in the order the questions arise"

# --- a host-owned NVIDIA card is the hardware that does not survive sleep ---
export SWM_VFIO_CFG="$TMP/vfio-pci.cfg"
mkdir -p "$SWM_SYS/bus/pci/devices/0000:01:00.0" "$SWM_SYS/bus/pci/drivers/nvidia"
echo 0x10de >"$SWM_SYS/bus/pci/devices/0000:01:00.0/vendor"
echo 0x030000 >"$SWM_SYS/bus/pci/devices/0000:01:00.0/class"
ln -sf "$SWM_SYS/bus/pci/drivers/nvidia" "$SWM_SYS/bus/pci/devices/0000:01:00.0/driver"
stub lspci <<'EOF'
#!/bin/bash
echo "01:00.0 VGA compatible controller: NVIDIA Corporation GB202 [GeForce RTX 5090]"
EOF

printf 'gpuFix="no"\n' >"$SWM_CFG"
out=$(bash "$BIN" ready)
echo "$out" | grep -q '"id":"gpu","state":"warn"'
assert_rc 0 "a host NVIDIA card with the fix off warns that sleep may break it" test $? -eq 0
echo "$out" | grep -q 'GeForce RTX 5090'
assert_rc 0 "and names the card" test $? -eq 0

printf 'gpuFix="yes"\n' >"$SWM_CFG"
out=$(bash "$BIN" ready)
echo "$out" | grep -q '"id":"gpu","state":"ok"'
assert_rc 0 "with the fix on it reassures instead" test $? -eq 0

# a card a VM holds is the VM section's business, not this check's
mkdir -p "$SWM_SYS/bus/pci/drivers/vfio-pci"
ln -sfn "$SWM_SYS/bus/pci/drivers/vfio-pci" "$SWM_SYS/bus/pci/devices/0000:01:00.0/driver"
out=$(bash "$BIN" ready)
echo "$out" | grep -q '"id":"gpu"'
assert_rc 1 "a passthrough card produces no gpu line at all" test $? -eq 0

finish
