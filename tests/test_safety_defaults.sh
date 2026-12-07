#!/bin/bash
# Defaults must not rewrite an existing choice or disable other wake alarms.
source "$(dirname "$0")/harness.sh"
PLUG="$(cd "$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager" && pwd)"
export SWM_CFG="$TMP/missing.cfg" SWM_RUN="$TMP/run"
mkdir -p "$SWM_RUN"
bash -n "$PLUG/scripts/sleepwake" || exit 1
SWM_LIB=1 source "$PLUG/scripts/sleepwake" || exit 1
swm_default_nic() { echo eth0; }
swm_load_config
assert_eq 0 "$swm_maxSleepHours" "missing config defaults to safety wake off"
printf 'service="0"\n' >"$SWM_CFG"
swm_load_config
assert_eq 0 "$swm_maxSleepHours" "missing safety key defaults to off"
SWM_CFG="$PLUG/default.cfg" swm_load_config
assert_eq 0 "$swm_maxSleepHours" "fresh shipped config defaults to off"
printf 'maxSleepHours="invalid"\n' >"$SWM_CFG"
swm_load_config
assert_eq 0 "$swm_maxSleepHours" "invalid stored safety hours fall back to off"
printf 'maxSleepHours="24"\n' >"$SWM_CFG"
swm_load_config
assert_eq 24 "$swm_maxSleepHours" "saved 24 hours stays enabled"
printf 'maxSleepHours="0"\nwakeTimes="07:00=morning"\n' >"$SWM_CFG"
swm_load_config
export TZ=UTC
swm_now() { echo 954000; } # 1970-01-12 01:00 UTC
assert_eq '975600 morning' "$(swm_wake_deadline)" "saved zero still allows the scheduled wake"
swm_wakeTimes=''
assert_eq '' "$(swm_wake_deadline)" "zero alone adds no safety alarm"

if command -v php >/dev/null 2>&1; then
  export PLUG
  got=$(php -r '$_POST=["maxSleepHours"=>"24"]; require getenv("PLUG")."/include/update.sleepwake.php"; echo $_POST["maxSleepHours"];')
  assert_eq 24 "$got" "saving an existing 24 hour choice preserves it"
  got=$(php -r '$_POST=["maxSleepHours"=>"invalid"]; require getenv("PLUG")."/include/update.sleepwake.php"; echo $_POST["maxSleepHours"];')
  assert_eq 0 "$got" "invalid submitted safety hours fall back to off"
  got=$(php -r '$_POST=[]; require getenv("PLUG")."/include/update.sleepwake.php"; echo isset($_POST["maxSleepHours"]) ? "added" : "absent";')
  assert_eq absent "$got" "partial saves do not replace an omitted saved value"
else
  echo 'Safety save checks: SKIPPED (php not installed)'
fi
finish
