#!/bin/bash
# Diagnostics must not consume the daemon's next activity sample.
source "$(dirname "$0")/harness.sh"
BIN="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake"
export SWM_CFG="$TMP/cfg" SWM_RUN="$TMP/run" SWM_PROC="$TMP/proc" SWM_DISKS_INI="$TMP/disks.ini" SWM_SYS="$TMP/sys" SWM_LOCK="$TMP/lck" SWM_FLASH_LOG_DIR="$TMP/log" SWM_IDENT="$TMP/ident" SWM_BY_ID="$TMP/by-id"
mkdir -p "$SWM_RUN" "$SWM_PROC/net" "$SWM_SYS" "$SWM_FLASH_LOG_DIR"
cat >"$SWM_CFG" <<'EOF'
service="1"
checkMover="no"
checkSSH="no"
checkSMB="no"
vmMode="ignore"
netInterface="eth0"
netThresholdKB="1"
debug="3"
EOF
printf 'name="disk1"\ndevice="sda"\ntype="Data"\n' >"$SWM_DISKS_INI"
printf '8 0 sda 0 0 100 0 0 0 100\n' >"$SWM_PROC/diskstats"
printf 'mdResync=0\n' >"$SWM_PROC/mdstat"
printf 'sda=100\n' >"$SWM_RUN/diskstats.prev"
printf 'eth0: 1048576 0 0 0 0 0 0 0 1048576\n' >"$SWM_PROC/net/dev"
now=1800000000
export TEST_NOW=$now
stub date <<'EOF'
#!/bin/bash
if [[ $1 == +%s ]]; then echo "$TEST_NOW"; else /bin/date "$@"; fi
EOF
printf '%s 0\n%s 0\n%s 0\n%s 0\n' "$((now-180))" "$((now-120))" "$((now-60))" "$now" >"$SWM_RUN/net.hist"
echo 42 >"$SWM_RUN/net.kbs"
echo '1 manual' >"$SWM_RUN/inhibit"
echo marker >"$SWM_RUN/net-missing-eth0.logged"
stub zpool <<'EOF'
#!/bin/bash
printf '  pool: fixture\n state: SUSPENDED\n'
EOF
snapshot() { (cd "$SWM_RUN" && for f in *; do [[ -f $f ]] && cksum "$f"; done); }
mkdir -p "$TMP/baseline"
cp "$SWM_RUN/net.hist" "$SWM_RUN/net.kbs" "$TMP/baseline/"
before=$(snapshot)
out=$(bash "$BIN" check)
assert_eq "$before" "$(snapshot)" 'check preserves every runtime file'
assert_rc 0 'check observes disk burst' test "${out#*disk1 is active}" != "$out"
assert_rc 0 'check sees real network history' test "${out#*network }" != "$out"
assert_rc 0 'check sees unsafe pool' test "${out#*pool fixture cannot take writes}" != "$out"
assert_rc 1 'check writes no flash log' test -e "$SWM_FLASH_LOG_DIR/sleepwake.log"
for n in 1 2 3; do bash "$BIN" check >"$TMP/check.$n" & done
pids=$(jobs -p); for p in $pids; do wait "$p"; done
for n in 1 2 3; do
  assert_rc 0 'concurrent pool result remains visible' grep -q 'pool fixture cannot take writes' "$TMP/check.$n"
done
out=$(bash "$BIN" integration preflight)
assert_eq "$before" "$(snapshot)" 'rapid concurrent checks and preflight preserve runtime'
assert_rc 0 'preflight sees disk burst' test "${out#*disk1 is active}" != "$out"
assert_rc 0 'preflight refuses unsafe pool' test "${out#*\"decision\":\"refused\"}" != "$out"
SWM_LIB=1 source "$BIN"
swm_load_config
assert_rc 1 'next daemon sample still detects diagnostic burst' swm_act_disks
assert_eq 'sda=200' "$(cat "$SWM_RUN/diskstats.prev")" 'daemon alone advances disk baseline'
assert_rc 0 'following daemon disk sample quiet' swm_act_disks
baseline_reason=$(SWM_RUN="$TMP/baseline" swm_act_network); baseline_rc=$?
daemon_reason=$(swm_act_network); daemon_rc=$?
assert_eq 1 "$daemon_rc" 'daemon network sample still detects burst'
assert_eq "$baseline_rc:$baseline_reason" "$daemon_rc:$daemon_reason" 'next network decision matches no-observer baseline'
assert_rc 0 'next network history matches no-observer baseline' cmp "$TMP/baseline/net.hist" "$SWM_RUN/net.hist"
assert_eq '17' "$(cat "$SWM_RUN/net.kbs")" 'daemon publishes expected network rate'
assert_rc 0 'daemon cleans expired inhibit' swm_gate_inhibit
assert_rc 1 'expired inhibit removed by daemon only' test -e "$SWM_RUN/inhibit"
# Active and indefinite inhibits remain authoritative in each public observer.
for inhibit in "$((now+600)) manual" '0 manual'; do
  echo "$inhibit" >"$SWM_RUN/inhibit"
  out=$(bash "$BIN" check)
  assert_rc 0 'check sees active inhibit' test "${out#*sleep inhibited}" != "$out"
  out=$(bash "$BIN" integration preflight)
  assert_rc 0 'preflight sees active inhibit' test "${out#*sleep inhibited}" != "$out"
  assert_eq "$inhibit" "$(cat "$SWM_RUN/inhibit")" 'observer preserves inhibit'
done
# Success must not clear outage markers; failures must not create them/log.
cat >>"$SWM_CFG" <<'EOF'
plexEnable="yes"
plexUrl="http://fixture.invalid"
embyEnable="yes"
embyUrl="http://fixture.invalid"
jellyfinEnable="yes"
jellyfinUrl="http://fixture.invalid"
processList="["
EOF
stub curl <<'EOF'
#!/bin/bash
printf '<MediaContainer size="0"></MediaContainer>'
EOF
stub pgrep <<'EOF'
#!/bin/bash
exit 2
EOF
for media in plex emby jellyfin; do echo retained >"$SWM_RUN/media-$media.logged"; done
before=$(snapshot)
out=$(bash "$BIN" check)
assert_eq "$before" "$(snapshot)" 'media success and invalid process preserve markers'
stub curl <<'EOF'
#!/bin/bash
exit 1
EOF
out=$(bash "$BIN" integration preflight)
assert_eq "$before" "$(snapshot)" 'media outages preserve markers'
# An interface disappearing also preserves the last daemon rate/history.
printf 'other: 0 0 0 0 0 0 0 0 0\n' >"$SWM_PROC/net/dev"
out=$(bash "$BIN" check)
assert_eq "$before" "$(snapshot)" 'missing interface preserves last authoritative samples'
assert_rc 0 'missing interface explains unknown traffic' test "${out#*interface eth0 no longer exists}" != "$out"
# Missing history is unknown, not an invented quiet measurement.
SWM_RUN="$TMP/empty"; export SWM_RUN; mkdir -p "$SWM_RUN"
printf 'eth0: 1048576 0 0 0 0 0 0 0 1048576\n' >"$SWM_PROC/net/dev"
out=$(bash "$BIN" check)
assert_rc 0 'missing disk history explained' test "${out#*cannot check disk activity}" != "$out"
assert_rc 0 'missing network history explained' test "${out#*cannot check traffic}" != "$out"
assert_eq '' "$(snapshot)" 'observer does not seed missing history'
for history in 'bad data' "$now 0" "$((now-60)) 99999999"; do
  echo "$history" >"$SWM_RUN/net.hist"
  before=$(snapshot)
  out=$(bash "$BIN" integration preflight)
  assert_rc 0 'malformed short or reset history explained' test "${out#*insufficient or reset counter history}" != "$out"
  assert_eq "$before" "$(snapshot)" 'unusable history unchanged'
done
# Concurrent final hard checks must each read their own pool output.
stub zpool <<'EOF'
#!/bin/bash
printf '  pool: %s\n state: SUSPENDED\n' "$TEST_POOL"
EOF
mkdir -p "$TMP/pool-scratch"
export TMPDIR="$TMP/pool-scratch"
(TEST_POOL=alpha swm_gate_pools >"$TMP/pool-a") & pa=$!
(TEST_POOL=beta swm_gate_pools >"$TMP/pool-b") & pb=$!
wait "$pa"; ra=$?; wait "$pb"; rb=$?
assert_eq 1 "$ra" 'first final pool check blocks'
assert_eq 1 "$rb" 'second final pool check blocks'
assert_rc 0 'first final pool check owns output' grep -q 'pool alpha cannot' "$TMP/pool-a"
assert_rc 0 'second final pool check owns output' grep -q 'pool beta cannot' "$TMP/pool-b"
assert_eq '' "$(ls -A "$TMPDIR")" 'pool scratch cleaned'
assert_rc 1 'pool scratch failure fails closed' env TMPDIR="$TMP/nonexistent" bash -c 'SWM_LIB=1 source "$1"; swm_gate_pools' _ "$BIN"
finish
