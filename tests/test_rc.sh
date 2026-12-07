#!/bin/bash
source "$(dirname "$0")/harness.sh"
PLUG="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager"
export SWM_CFG="$TMP/cfg"
stub sleepwake <<'EOF'
#!/bin/bash
echo "sleepwake $1" >>"${RC_LOG:?}"
EOF
export RC_LOG="$TMP/rc.log"; : >"$RC_LOG"
export SWM_BIN="$STUB_DIR/sleepwake"

echo 'service="0"' >"$SWM_CFG"
bash "$PLUG/scripts/rc.sleepwake" start
assert_eq "" "$(cat "$RC_LOG")" "disabled service does not start"
echo 'service="1"' >"$SWM_CFG"
bash "$PLUG/scripts/rc.sleepwake" start
assert_eq "sleepwake start" "$(cat "$RC_LOG")" "enabled service starts daemon"
: >"$RC_LOG"
bash "$PLUG/scripts/rc.sleepwake" stop
assert_eq "sleepwake stop" "$(cat "$RC_LOG")" "stop delegates"

: >"$RC_LOG"
echo 'service=1' >"$SWM_CFG"
bash "$PLUG/scripts/rc.sleepwake" start
assert_eq "sleepwake start" "$(cat "$RC_LOG")" "unquoted service=1 starts daemon"
finish
