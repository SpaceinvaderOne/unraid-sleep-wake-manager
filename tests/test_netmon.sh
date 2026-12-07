#!/bin/bash
source "$(dirname "$0")/harness.sh"
DAEMON="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake"
export SWM_RUN="$TMP/run" SWM_PROC="$TMP/proc" SWM_IDENT="$TMP/ident.cfg"
mkdir -p "$SWM_RUN" "$SWM_PROC/net"
SWM_LIB=1 source "$DAEMON"; swm_defaults

# Traffic is averaged over about three minutes, so these need a clock that moves.
NOW=100000
swm_now() { echo $NOW; }
B=0
tick() { # $1 = KB/s over the next minute, $2 = optional seconds instead of 60
  NOW=$(( NOW + ${2:-60} )); B=$(( B + $1 * 1024 * ${2:-60} ))
  printf '  eth0: %s 9 0 0 0 0 0 0 0 7 0 0 0 0 0 0\n' "$B" >"$SWM_PROC/net/dev"
}
swm_netInterface=eth0; swm_netThresholdKB=100

tick 0;  assert_rc 0 "first reading has no span to measure yet" swm_act_network
tick 20; assert_rc 0 "steady quiet traffic is under the limit" swm_act_network
tick 20; assert_rc 0 "and stays under" swm_act_network
tick 20; assert_rc 0 "and stays under with a full window" swm_act_network

# The point of averaging: one busy minute among quiet ones is not sustained work
# and must not throw away a countdown. 20+20+200 over three minutes is 80 KB/s.
tick 200; assert_rc 0 "a single busy minute among quiet ones does not block" swm_act_network

# But genuinely sustained traffic still does. 20+200+200 is 140 KB/s.
tick 200; assert_rc 1 "sustained traffic over the limit blocks" swm_act_network

# And magnitude survives averaging, which is what counting events cannot do: a
# real transfer runs hundreds of times over any sensible limit, so even one
# minute of it drags the average far past the line.
NOW=200000; B=0; rm -f "$SWM_RUN/net.hist"
tick 0; swm_act_network; tick 20; swm_act_network; tick 20; swm_act_network
tick 50000; assert_rc 1 "one minute of a real transfer still blocks" swm_act_network

# The span is measured rather than assumed, so a late cycle reports the true
# rate instead of one inflated by however long the daemon was held up.
NOW=300000; B=0; rm -f "$SWM_RUN/net.hist"
tick 0; swm_act_network
tick 50 600; assert_rc 0 "a late cycle is measured over its real elapsed time" swm_act_network
swm_netThresholdKB=""
assert_rc 0 "empty threshold disables monitor" swm_act_network

stub ps <<'EOF'
#!/bin/bash
printf -- '-bash            tty1\n'
EOF
swm_checkTTY=yes
assert_rc 1 "console login detected" swm_act_sessions
swm_checkTTY=no; swm_checkSSH=yes
echo 'PORTSSH="2222"' >"$SWM_IDENT"
stub lsof <<'EOF'
#!/bin/bash
echo 'sshd 900 33 IPv4 TCP 192.0.2.199:2222->192.0.2.5:50000 (ESTABLISHED)'
EOF
assert_rc 1 "ssh session on custom port detected" swm_act_sessions
stub lsof <<'EOF'
#!/bin/bash
exit 0
EOF
assert_rc 0 "no sessions -> idle" swm_act_sessions

# a missing lsof must fail closed (report active), never silently read as
# idle - a real system lsof lives under /usr/sbin on macOS, so trim PATH
# down to the stub dir plus plain /usr/bin:/bin (still has grep etc.) to
# actually make it unresolvable rather than just unstubbed
rm -f "$STUB_DIR/lsof"
OLDPATH="$PATH"; PATH="$STUB_DIR:/usr/bin:/bin"
assert_eq "could not check (tool missing)" "$(swm_act_sessions)" "lsof missing: reason names the missing tool"
assert_rc 1 "lsof missing: reports active, not idle" swm_act_sessions
# swm_eval_checks runs every monitor as $(fn), so the suppression has to survive
# a subshell - call it that way here or the test proves nothing about production.
# Unsuppressed this writes to the flash log on every cycle, forever.
export SWM_FLASH_LOG_DIR="$TMP/flashlog"; mkdir -p "$SWM_FLASH_LOG_DIR"
swm_debug=3; rm -f "$SWM_RUN"/lsof-missing.logged "$SWM_FLASH_LOG_DIR/sleepwake.log"
for _ in 1 2 3 4 5; do out=$(swm_act_sessions); done
assert_eq 1 "$(grep -c 'lsof not found' "$SWM_FLASH_LOG_DIR/sleepwake.log" 2>/dev/null || echo 0)" \
  "a missing lsof is logged once across five subshell cycles, not five times"
swm_debug=0
PATH="$OLDPATH"
stub lsof <<'EOF'
#!/bin/bash
exit 0
EOF

# smbstatus reports a handle on anything a client has open, including the
# directories a mounted share always holds. Only the files matter.
smbjson() { # $@ = absolute paths -> a stub emitting them as smbstatus JSON
  local body="" p
  for p in "$@"; do body+="\"$p\":{\"service_path\":\"/mnt/user\",\"opens\":{\"1/2\":{\"uid\":1000}}},"; done
  stub smbstatus <<STUB
#!/bin/bash
case "\$*" in
  *-L*--json*|*--json*-L*) printf '%s' '{"timestamp":"t","version":"4.22.10","open_files":{${body%,}}}' ;;
  *-p*) printf 'PID Username Group Machine\n---\n1 example-user users 192.0.2.31 SMB3_11\n' ;;
  *) printf 'Locked files:\n' ;;
esac
STUB
}
swm_checkSMB=yes
mkdir -p "$TMP/share/Media" "$TMP/share/.hidden dir"
: >"$TMP/share/film.mkv"; : >"$TMP/share/a \"quoted\" name.txt"

smbjson "$TMP/share/film.mkv"
assert_rc 1 "an open file blocks" swm_act_smb
assert_eq "1 open SMB file - film.mkv (example-user on 192.0.2.31)" "$(swm_act_smb)" \
  "and is named, with whoever has it open - the two questions somebody actually has"

# Mounted shares hold directory handles without any file being in use.
# These handles must not reset the idle countdown.
smbjson "$TMP/share/Media" "$TMP/share/.hidden dir"
assert_rc 0 "a directory handle is a mounted share, not a file in use" swm_act_smb
assert_eq "" "$(swm_act_smb)" "so it gives no reason at all"

smbjson "$TMP/share/Media" "$TMP/share/film.mkv" "$TMP/share/.hidden dir"
assert_eq "1 open SMB file - film.mkv (example-user on 192.0.2.31)" "$(swm_act_smb)" \
  "one real file among the directories still counts, alone"

# The address becomes a name once the neighbour panel has resolved one. Never
# resolved here: mDNS and NetBIOS can block for seconds and this runs a minute.
printf '192.0.2.31\texample-client\t%s\n' "$(date +%s)" >"$SWM_RUN/names.cache"
assert_eq "1 open SMB file - film.mkv (example-user on example-client)" "$(swm_act_smb)" \
  "a cached name is preferred to the bare address"
rm -f "$SWM_RUN/names.cache"

# Names are user-controlled and reach both a shell and a web page.
smbjson "$TMP/share/a \"quoted\" name.txt"
assert_rc 1 "a filename containing a quote is still counted" swm_act_smb

# Fail closed: a path that cannot be stat'ed might be a file somebody has open.
smbjson "$TMP/share/vanished.dat"
assert_rc 1 "a path that no longer exists is counted, not dismissed" swm_act_smb

smbjson
assert_rc 0 "no handles at all -> idle" swm_act_smb

# Samba without JSON support uses row counting rather than reading as idle.
stub smbstatus <<'STUB'
#!/bin/bash
case "$*" in
  *--json*) exit 1 ;;
  *) printf 'Locked files:\nPid User\n----\n1234 nobody DENY_NONE 0x12019f RDWR NONE /mnt/user/media film.mkv\n' ;;
esac
STUB
assert_rc 1 "no JSON support falls back to counting rows rather than sleeping" swm_act_smb

# a missing smbstatus must fail closed too - it is genuinely absent on the
# machine these tests run on, so no PATH trickery is needed here
rm -f "$STUB_DIR/smbstatus"
assert_eq "could not check (tool missing)" "$(swm_act_smb)" "smbstatus missing: reason names the missing tool"
assert_rc 1 "smbstatus missing: reports active, not idle" swm_act_smb
swm_debug=3; rm -f "$SWM_RUN"/smbstatus-missing.logged "$SWM_FLASH_LOG_DIR/sleepwake.log"
for _ in 1 2 3 4 5; do out=$(swm_act_smb); done
assert_eq 1 "$(grep -c 'smbstatus not found' "$SWM_FLASH_LOG_DIR/sleepwake.log" 2>/dev/null || echo 0)" \
  "a missing smbstatus is logged once across five subshell cycles, not five times"
swm_debug=0

stub ping <<'EOF'
#!/bin/bash
for a in "$@"; do [[ $a == 192.0.2.50 ]] && exit 0; done
exit 1
EOF
swm_pingHosts="192.0.2.60,192.0.2.50"
assert_rc 1 "responding host blocks" swm_act_ping
swm_pingHosts="192.0.2.60"
assert_rc 0 "silent host -> idle" swm_act_ping
# this suite does not otherwise touch /sys, so point the seam at the sandbox
# before building a fake bridge - without this the mkdir below targets the real
# /sys, which is read-only and would fail every assertion here
export SWM_SYS="$TMP/sys"

# A bridge's members include every running VM's tap interface, and a bond can
# sit under a bridge. Setting wake-on-LAN or restarting auto-negotiation on a
# vnet is meaningless, and missing the second bond slave means a cable moved to
# the other port cannot wake the server.
mkdir -p "$SWM_SYS/class/net/br0/brif/bond0" "$SWM_SYS/class/net/br0/brif/vnet1" \
         "$SWM_SYS/class/net/br0/brif/vnet2" "$SWM_SYS/class/net/bond0/bonding" \
         "$SWM_SYS/class/net/eth0" "$SWM_SYS/class/net/eth1"
echo "eth0 eth1" >"$SWM_SYS/class/net/bond0/bonding/slaves"

swm_netInterface=br0
assert_eq "eth0 eth1" "$(swm_phys_nics | tr '\n' ' ' | sed 's/ $//')" \
  "a bridge over a bond resolves to both real ports, not the VM taps"

swm_netInterface=bond0
assert_eq "eth0 eth1" "$(swm_phys_nics | tr '\n' ' ' | sed 's/ $//')" \
  "a bond resolves to both of its slaves"

swm_netInterface=eth0
assert_eq "eth0" "$(swm_phys_nics)" "a plain port resolves to itself"

swm_netInterface=vnet1
assert_eq "" "$(swm_phys_nics)" "a VM tap interface is never treated as real hardware"

# The right interface to watch is the lowest layer that still sees everything
# and survives the cable moving to the other port. A bond aggregates its slaves;
# br0 and VLANs sit above it and can only under-count - on a box with macvlan
# docker networks br0 misses their traffic entirely.
rm -rf "$SWM_SYS/class/net"
mkdir -p "$SWM_SYS/class/net/eth0" "$SWM_SYS/class/net/eth1" \
         "$SWM_SYS/class/net/bond0/bonding" "$SWM_SYS/class/net/br0"
assert_eq bond0 "$(swm_default_nic)" "with bonding, the bond is chosen over the ports and the bridge"

rm -rf "$SWM_SYS/class/net/bond0"
assert_eq eth0 "$(swm_default_nic)" "without bonding, the first physical port is chosen, not br0"

# an empty saved value must resolve per machine rather than assuming eth0 -
# driven through swm_load_config, which is where a real install picks it up
mkdir -p "$SWM_SYS/class/net/bond0/bonding"
printf 'netInterface=""\n' >"$TMP/nic.cfg"
SWM_CFG="$TMP/nic.cfg" swm_load_config
assert_eq bond0 "$swm_netInterface" "an unset interface resolves to the bond on load"

# a saved interface that has gone away must NOT read as an idle network: docker
# names a bridge after a network id that changes when the stack is recreated
swm_netThresholdKB=100
swm_netInterface=br-deadbeef1234
rm -f "$SWM_RUN/net.prev"
swm_act_network >/dev/null 2>&1
out=$(swm_act_network); rc=$?
assert_eq 1 "$rc" "a vanished interface blocks sleep instead of reading as idle"
case $out in
  *"no longer exists"*) PASS=$((PASS+1)) ;;
  *) FAIL=$((FAIL+1)); echo "  FAIL: a vanished interface should say so, got [$out]" ;;
esac
swm_netInterface=eth0; rm -f "$SWM_RUN/net.prev" "$SWM_RUN"/net-missing-*.logged

# The device scan must not list docker's own plumbing. Filtering by INTERFACE
# rather than subnet is deliberate: a macvlan docker network declares the real
# LAN subnet, so subnet matching would hide every genuine device.
stub ip <<'EOF'
#!/bin/bash
[[ $1 == -4 && $2 == neigh ]] || exit 0
cat <<'ARP'
192.0.2.1 dev shim-br0 lladdr 02:00:00:00:00:01 REACHABLE
192.0.2.50 dev br0 lladdr aa:bb:cc:dd:ee:ff STALE
172.17.0.6 dev docker0 lladdr 02:42:ac:11:00:06 REACHABLE
172.18.0.2 dev br-0123456789ab lladdr 02:42:ac:12:00:02 REACHABLE
192.168.122.9 dev virbr0 lladdr 52:54:00:12:34:56 REACHABLE
192.0.2.77 dev bond0 lladdr 11:22:33:44:55:66 REACHABLE
192.0.2.78 dev br0 lladdr 99:88:77:66:55:44 FAILED
192.0.2.79 dev vnet3 lladdr 52:54:00:aa:bb:cc REACHABLE
ARP
EOF
got=$(swm_neighbours | awk '{print $1}' | sort | tr '\n' ' ')
assert_eq "192.0.2.1 192.0.2.50 192.0.2.77 " "$got" \
  "only real LAN neighbours are listed - docker, libvirt and VM taps are dropped"

# a user whose LAN genuinely IS 172.16/12 must keep their devices, which is
# why the filter works on the interface rather than the subnet
stub ip <<'EOF'
#!/bin/bash
[[ $1 == -4 && $2 == neigh ]] || exit 0
cat <<'ARP'
172.20.5.10 dev br0 lladdr aa:bb:cc:00:11:22 REACHABLE
172.17.0.6 dev docker0 lladdr 02:42:ac:11:00:06 REACHABLE
ARP
EOF
got=$(swm_neighbours | awk '{print $1}' | tr '\n' ' ')
assert_eq "172.20.5.10 " "$got" "a LAN on 172.16/12 survives, while docker0 on 172.17 does not"

finish
