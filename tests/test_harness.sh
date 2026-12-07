#!/bin/bash
source "$(dirname "$0")/harness.sh"
assert_eq hello hello "identical strings match"
stub fakecmd <<'EOF'
#!/bin/bash
echo stubbed
EOF
assert_eq stubbed "$(fakecmd)" "stub is on PATH"
assert_rc 0 "true returns 0" true
finish
