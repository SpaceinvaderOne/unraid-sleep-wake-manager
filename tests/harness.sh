#!/bin/bash
# Shared test harness. Source from tests/test_*.sh.
PASS=0; FAIL=0
TMP=$(mktemp -d) || exit 1
STUB_DIR="$TMP/stubs"; mkdir -p "$STUB_DIR"; PATH="$STUB_DIR:$PATH"
trap 'rm -rf "$TMP"' EXIT

assert_eq() { # expected actual msg
  if [[ "$1" == "$2" ]]; then PASS=$((PASS+1))
  else FAIL=$((FAIL+1)); echo "  FAIL: ${3:-}: expected [$1] got [$2]"; fi
}
assert_rc() { # expected_rc msg cmd...
  local exp=$1 msg=$2; shift 2
  "$@" >/dev/null 2>&1; local got=$?
  if [[ $exp -eq $got ]]; then PASS=$((PASS+1))
  else FAIL=$((FAIL+1)); echo "  FAIL: $msg: expected rc=$exp got rc=$got"; fi
}
stub() { # name; body on stdin
  cat >"$STUB_DIR/$1"; chmod +x "$STUB_DIR/$1"
}
finish() {
  echo "$(basename "$0"): $PASS passed, $FAIL failed"
  [[ $FAIL -eq 0 ]]
}
