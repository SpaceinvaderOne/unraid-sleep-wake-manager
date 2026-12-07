#!/bin/bash
source "$(dirname "$0")/harness.sh"
IMP="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/import-legacy"

old="$TMP/old.cfg"; new="$TMP/new.cfg"
cat >"$old" <<'EOF'
service="1"
checkHDD="-a -c"
timeout="30"
port="eth0"
checkTCP="-n"
idle="12500"
login=""
pingIP="192.0.2.50,192.0.2.51"
stopDay="0,6"
stopHour="09,10,11,12,13,14,15,16,17,18,19,20,21,22,23"
dhcpRenew=""
forceGb="-F"
setWol="g"
preRun="echo%20presleep"
postRun=""
debug="0"
hdparm="-f 1"
outside="sdx"
EOF
warns=$(bash "$IMP" "$old" "$new")
assert_rc 0 "importer succeeds" test -f "$new"
g(){ grep -m1 "^$1=" "$new" | cut -d'"' -f2; }
assert_eq 1 "$(g service)" "service carried"
assert_eq yes "$(g checkArray)" "-a -c: array monitored"
assert_eq "" "$(g checkPoolList)" "-a -c: no pools waited"
assert_eq status "$(g monitorMode)" "-f 1 maps to status"
assert_eq 30 "$(g idleMinutes)" "timeout maps"
assert_eq 12 "$(g netThresholdKB)" "idle 12500 B/s maps to 12 KB/s"
assert_eq eth0 "$(g netInterface)" "port maps"
assert_eq no "$(g checkTTY)" "empty login: no TTY"
assert_eq no "$(g checkSSH)" "empty login: no SSH"
assert_eq "192.0.2.50,192.0.2.51" "$(g pingHosts)" "pingIP maps"
assert_eq "1,2,3,4,5" "$(g sleepDays)" "stopDay 0,6 inverts to weekdays"
assert_eq "00:00-09:00" "$(g sleepWindows)" "contiguous excluded 09-23 inverts to 00:00-09:00"
assert_eq "sdx" "$(g extraDisks)" "outside maps"
assert_eq g "$(g wolOptions)" "setWol maps"
assert_eq "echo%20presleep" "$(g preScript)" "preRun maps to preScript"
assert_eq yes "$(g checkSMB)" "new-only key gets default"
assert_eq no "$(g plexEnable)" "media keys are written too"
assert_eq "" "$(g embyUrl)" "media url written empty"
assert_eq no "$(g jellyfinEnable)" "jellyfin key written"
assert_eq 15 "$(g minSleep)" "new-only minSleep default"
echo "$warns" | grep -q "force gigabit"; assert_rc 0 "forceGb warns" test $? -eq 0

# non-contiguous exclusion warns and picks largest block
cat >"$old" <<'EOF'
stopHour="04,05,12,13"
EOF
warns=$(bash "$IMP" "$old" "$new")
assert_eq "06:00-12:00,14:00-04:00" "$(g sleepWindows)" "every allowed block imported (chronological), wrapping block joined"
echo "$warns" | grep -q "non-contiguous"; assert_rc 1 "no warning needed: all blocks are kept" test $? -eq 0

# every hour excluded -> never allowed, with a warning
cat >"$old" <<'EOF'
stopHour="00,01,02,03,04,05,06,07,08,09,10,11,12,13,14,15,16,17,18,19,20,21,22,23"
EOF
warns=$(bash "$IMP" "$old" "$new")
assert_eq "00:00-00:00" "$(g sleepWindows)" "all hours excluded -> never sleep"
echo "$warns" | grep -q "never allowed"; assert_rc 0 "all-excluded warns" test $? -eq 0

# empty old cfg -> pure defaults, no window
: >"$old"
bash "$IMP" "$old" "$new" >/dev/null
assert_eq "" "$(g sleepWindows)" "no exclusions -> always allowed"
assert_eq no "$(g checkArray)" "empty checkHDD -> array off"
assert_eq "" "$(g checkPoolList)" "empty checkHDD -> no pools"
assert_rc 1 "missing old cfg fails" bash "$IMP" "$TMP/nope.cfg" "$new"
# --- an absent old value means "use our default", not "set to empty" --------
# The old plugin leaving wake-on-LAN alone is not the same as asking for it to
# be off. Importing the emptiness would give a server that could not be woken
# over the network, silently, on the one path every migrating user takes.
cat >"$TMP/old-nowol.cfg" <<'EOF'
service="1"
timeout="10"
checkHDD="-a"
setWol=""
checkTCP=""
EOF
"$IMP" "$TMP/old-nowol.cfg" "$TMP/new-nowol.cfg" >/dev/null 2>&1
assert_eq 'g' "$(grep -oE '^wolOptions="[^"]*"' "$TMP/new-nowol.cfg" | cut -d'"' -f2)" \
  "no wake-on-LAN in the old config falls back to our default"

cat >"$TMP/old-wol.cfg" <<'EOF'
service="1"
timeout="10"
checkHDD="-a"
setWol="ug"
checkTCP=""
EOF
"$IMP" "$TMP/old-wol.cfg" "$TMP/new-wol.cfg" >/dev/null 2>&1
assert_eq 'ug' "$(grep -oE '^wolOptions="[^"]*"' "$TMP/new-wol.cfg" | cut -d'"' -f2)" \
  "but a deliberate choice is carried across untouched"

# --- warn when the old network limit will not behave the same --------------
cat >"$TMP/old-net.cfg" <<'EOF'
service="1"
timeout="10"
checkHDD="-a"
checkTCP="-n"
idle="12500"
port="eth0"
EOF
out=$("$IMP" "$TMP/old-net.cfg" "$TMP/new-net.cfg" 2>&1)
assert_eq 12 "$(grep -oE '^netThresholdKB="[^"]*"' "$TMP/new-net.cfg" | cut -d'"' -f2)" \
  "the limit converts from bytes to KB/s"
echo "$out" | grep -q "^WARN:.*kilobits"
assert_rc 0 "and warns that it measured at half the true rate" test $? -eq 0

finish
