#!/bin/bash
source "$(dirname "$0")/harness.sh"
DAEMON="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake"
export SWM_SYS="$TMP/sys"
SWM_LIB=1 source "$DAEMON"; swm_defaults

# topology: br0 -> bond0 -> eth0,eth1 ; plus standalone eth2
mkdir -p "$SWM_SYS/class/net/br0/brif/bond0" "$SWM_SYS/class/net/bond0/bonding" \
         "$SWM_SYS/class/net/eth0" "$SWM_SYS/class/net/eth1" "$SWM_SYS/class/net/eth2"
echo "eth0 eth1" >"$SWM_SYS/class/net/bond0/bonding/slaves"

swm_netInterface=eth2
assert_eq "eth2" "$(swm_phys_nics)" "plain nic resolves to itself"
swm_netInterface=bond0
assert_eq "eth0 eth1" "$(echo $(swm_phys_nics | sort))" "bond resolves to members"
swm_netInterface=br0
assert_eq "eth0 eth1" "$(echo $(swm_phys_nics | sort))" "bridge over bond resolves to members"

stub ethtool <<'EOF'
#!/bin/bash
echo "$@" >>"${ETHTOOL_LOG:?}"
EOF
export ETHTOOL_LOG="$TMP/ethtool.log"; : >"$ETHTOOL_LOG"
swm_wolOptions=g
swm_set_wol
assert_eq "-s eth0 wol g
-s eth1 wol g" "$(sort "$ETHTOOL_LOG")" "wol applied to physical members"

# 102-byte payload: 6x FF then 16x MAC
payload=$(swm_magic_payload "aa:bb:cc:dd:ee:ff" | od -An -tx1 | tr -d ' \n')
assert_eq 204 "${#payload}" "payload is 102 bytes"
assert_eq "ffffffffffff" "${payload:0:12}" "starts with 6xFF"
assert_eq "aabbccddeeff" "${payload:12:12}" "first MAC repetition"
assert_eq "aabbccddeeff" "${payload:192:12}" "16th MAC repetition"
assert_rc 1 "bad MAC rejected" swm_magic_payload "not-a-mac"

# --- swm_wol_relay distinguishes invalid MAC vs send failure vs success (level-4 log -> stderr) ---
swm_debug=4
out=$(swm_wol_relay "not-a-mac=BadHost" 2>&1)
assert_eq "invalid WOL MAC: not-a-mac" "$out" "invalid MAC logged distinctly"

swm_magic_packet() { return 1; }   # force a send failure on an otherwise-valid MAC
out=$(swm_wol_relay "aa:bb:cc:dd:ee:ff=Office" 2>&1)
assert_eq "magic packet send failed: Office" "$out" "send failure logged distinctly from invalid MAC"

swm_magic_packet() { return 0; }   # force a successful send
out=$(swm_wol_relay "aa:bb:cc:dd:ee:ff=Office" 2>&1)
assert_eq "sent magic packet to Office" "$out" "successful send keeps original message"
swm_debug=0
finish
