#!/bin/bash
# Naming what is behind a blocking minute.
#
# "network 242 KB/s" tells somebody their server is busy. "network 242 KB/s,
# mostly paperless-ngx" tells them what to do about it. Working that out by
# hand is slow and fiddly, so the plugin does it.
source "$(dirname "$0")/harness.sh"
DAEMON="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake"
export SWM_RUN="$TMP/run" SWM_PROC="$TMP/proc" SWM_SYS="$TMP/sys"
mkdir -p "$SWM_RUN" "$SWM_PROC/net" "$SWM_SYS/class/net"
SWM_LIB=1 source "$DAEMON"; swm_defaults
NOW=1786600000
swm_now() { echo $NOW; }

# Three containers and the host. plex has its own namespace, tautulli shares
# the host's (--net=host), which is the trap: reading its counters would hand
# every byte the host moved to whichever container happened to be listed.
mkns() { # $1 pid, $2 netns inode, $3 bytes
  mkdir -p "$SWM_PROC/$1/net" "$SWM_PROC/$1/ns"
  ln -sfn "net:[$2]" "$SWM_PROC/$1/ns/net"
  printf 'Inter-|   Receive\n face |bytes\n  eth0: %s 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0\n' "$3" >"$SWM_PROC/$1/net/dev"
}
mkdir -p "$SWM_PROC/1/ns"; ln -sfn 'net:[4026531840]' "$SWM_PROC/1/ns/net"   # the host
mkns 1001 4026532100 0        # plex      - own namespace
mkns 1002 4026532200 0        # paperless - own namespace
mkns 1003 4026531840 0        # tautulli  - HOST namespace

stub docker <<'EOF'
#!/bin/bash
case "$*" in
  *"ps -q"*)   printf 'c1\nc2\nc3\n' ;;
  *inspect*)   printf '/plex 1001\n/paperless-ngx 1002\n/tautulli 1003\n' ;;
esac
EOF
# virsh indents its table rows - matching this exactly matters, because an
# anchored pattern silently finds nothing and every VM goes unattributed.
stub virsh <<'EOF'
#!/bin/bash
case "$1" in
  list)      printf 'Homelab\n' ;;
  domiflist) printf ' Interface   Type     Source   Model        MAC\n------------------------\n vnet4       bridge   br0      virtio-net   52:54:00:12:34:56\n\n' ;;
esac
EOF
printf '  vnet4: 0 0 0 0 0 0 0 0 0 0\n' >"$SWM_PROC/net/dev"

assert_eq 0 "$(swm_attr_sample; echo $?)" "the first sample only establishes a baseline"

# a minute passes: paperless moves 12 MB, plex a trickle, the VM some, and the
# host-networked container appears to move a lot because it sees host traffic
NOW=$((NOW + 60))
mkns 1001 4026532100 $((    60 * 1024 * 60 ))     # plex       ~60 KB/s
mkns 1002 4026532200 $((   200 * 1024 * 60 ))     # paperless ~200 KB/s
mkns 1003 4026531840 $((999999 * 1024 * 60 ))     # tautulli  - host ns, must be ignored
printf '  vnet4: %s 0 0 0 0 0 0 0 0 0\n' $(( 90 * 1024 * 60 )) >"$SWM_PROC/net/dev"
swm_attr_sample

top=$(swm_attr_top)
assert_eq "paperless-ngx" "${top%% *}" "the busiest container is named"
# Matched in this shell, not through `bash -c`: a new shell has none of these
# functions, so such a test fails with "command not found" and any assertion
# expecting failure passes for entirely the wrong reason.
list=$(swm_attr_list)
case "$list" in *tautulli*) hit=yes ;; *) hit=no ;; esac
assert_eq no "$hit" "a container sharing the host network namespace is never blamed"
case "$list" in *Homelab*) hit=yes ;; *) hit=no ;; esac
assert_eq yes "$hit" "a VM is attributed by its own name, not its tap device"

# --- it rides along in the reason the user actually reads ------------------
swm_netInterface=eth0; swm_netThresholdKB=100
rm -f "$SWM_RUN/net.hist"
printf '  eth0: 0 0 0 0 0 0 0 0 0 0\n' >"$SWM_PROC/net/dev"
swm_act_network >/dev/null
NOW=$((NOW + 60))
printf '  eth0: %s 0 0 0 0 0 0 0 0 0\n' $(( 300 * 1024 * 60 )) >"$SWM_PROC/net/dev"
reason=$(swm_act_network)
case "$reason" in *paperless*) hit=yes ;; *) hit=no ;; esac
assert_eq yes "$hit" "the blocking reason names the busiest thing on the box"

# --- a map that builds but never lands is worse than one that fails loudly --
# The map is written to a .tmp and moved into place only if the block succeeded,
# and a group's exit status is its last command's. A trailing conditional that
# happens to be false would throw away a perfectly good map every cycle, in
# silence.
rm -f "$SWM_RUN/attr.map" "$SWM_RUN/attr.map.tmp"
stub virsh <<'EOF'
#!/bin/bash
case "$1" in
  list)      printf 'NoTapVM\n' ;;
  domiflist) printf ' Interface   Type\n-----\n\n' ;;
esac
EOF
swm_attr_map
assert_rc 0 "the map lands even when the last thing checked was false" test -f "$SWM_RUN/attr.map"
assert_rc 1 "and no stale .tmp is left behind" test -f "$SWM_RUN/attr.map.tmp"

finish
