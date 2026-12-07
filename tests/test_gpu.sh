#!/bin/bash
# Exercise NVIDIA teardown and restore using isolated command and state stubs.
source "$(dirname "$0")/harness.sh"
SCRIPTS="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts"
export SWM_GPU_STATE="$TMP/gpu-containers" SWM_GPU_RETRIES=2
export GPU_TEST_ROOT="$TMP"

stub docker <<'EOF'
#!/bin/bash
case $1 in
  ps) cat "$GPU_TEST_ROOT/containers" ;;
  inspect)
    if [[ $* == *HostConfig.Runtime* ]]; then
      case $2 in runtime|runtime-void) echo nvidia ;; *) echo runc ;; esac
    else
      case $2 in
        visible) echo NVIDIA_VISIBLE_DEVICES=GPU-example ;;
        all) echo NVIDIA_VISIBLE_DEVICES=all ;;
        none) echo NVIDIA_VISIBLE_DEVICES=none ;;
        void|runtime-void) echo NVIDIA_VISIBLE_DEVICES=void ;;
        empty) echo NVIDIA_VISIBLE_DEVICES= ;;
        unrelated) echo OTHER_NVIDIA_VISIBLE_DEVICES=all ;;
      esac
    fi ;;
  stop|start) echo "docker $*" >>"$GPU_TEST_ROOT/calls" ;;
  *) exit 99 ;;
esac
EOF
stub nvidia-smi <<'EOF'
#!/bin/bash
echo "nvidia-smi $*" >>"$GPU_TEST_ROOT/calls"
case $1 in
  --persistence-mode=0) exit 0 ;;
  --query-gpu=name) echo 'Example NVIDIA GPU'; exit 0 ;;
esac
n=$(cat "$GPU_TEST_ROOT/ready-after")
if [ "$n" -gt 0 ]; then
  echo $((n-1)) >"$GPU_TEST_ROOT/ready-after"
  exit 1
fi
EOF
stub lsmod <<'EOF'
#!/bin/bash
cat "$GPU_TEST_ROOT/modules"
EOF
stub rmmod <<'EOF'
#!/bin/bash
echo "rmmod $*" >>"$GPU_TEST_ROOT/calls"
[ "$(cat "$GPU_TEST_ROOT/refuse")" = yes ] && exit 1
# Rewrite only the simulated module list, without moving or deleting files.
contents=$(grep -v "^$1 " "$GPU_TEST_ROOT/modules")
printf '%s\n' "$contents" >"$GPU_TEST_ROOT/modules"
EOF
stub modprobe <<'EOF'
#!/bin/bash
echo "modprobe $*" >>"$GPU_TEST_ROOT/calls"
EOF
stub logger <<'EOF'
#!/bin/bash
echo "$*" >>"$GPU_TEST_ROOT/log"
EOF
stub sleep <<'EOF'
#!/bin/bash
echo "sleep $*" >>"$GPU_TEST_ROOT/calls"
EOF
# Do not inspect host process descriptors during the refusal case.
stub readlink <<'EOF'
#!/bin/bash
exit 1
EOF

reset_case() {
  : >"$TMP/calls"; : >"$TMP/log"
  : >"$TMP/containers"; : >"$TMP/modules"
  echo no >"$TMP/refuse"; echo 0 >"$TMP/ready-after"
}
modules() {
  printf 'nvidia_uvm 1 0\nnvidia_drm 1 0\nnvidia_modeset 1 0\nnvidia 1 0\n' >"$TMP/modules"
}

reset_case
modules
printf '%s\n' runtime visible all none runtime-void void empty plain unrelated >"$TMP/containers"
echo stale-container >"$SWM_GPU_STATE"
assert_rc 0 "teardown succeeds when modules unload" bash "$SCRIPTS/gpu-presleep.sh"
selected=$(printf '%s\n' runtime visible all none runtime-void)
assert_eq "$selected" "$(cat "$SWM_GPU_STATE")" "record only running NVIDIA-configured containers, replacing stale state"
assert_eq "$(printf 'docker stop -t 30 %s\n' runtime visible all none runtime-void)" \
  "$(grep '^docker ' "$TMP/calls")" "stop exactly the selected containers with timeout"
assert_eq "$(printf '%s\n' 'nvidia-smi --persistence-mode=0' 'rmmod nvidia_uvm' 'rmmod nvidia_drm' 'rmmod nvidia_modeset' 'rmmod nvidia')" \
  "$(grep -E '^(nvidia-smi|rmmod)' "$TMP/calls")" "disable persistence before dependency-ordered unload"
assert_eq 0 "$(grep -c '^nvidia' "$TMP/modules")" "all NVIDIA modules removed"
assert_rc 1 "successful unload needs no delay" grep -q '^sleep ' "$TMP/calls"

: >"$TMP/calls"
echo 2 >"$TMP/ready-after"
assert_rc 0 "wake reloads driver and restores containers" bash "$SCRIPTS/gpu-postwake.sh"
assert_eq "$(printf 'modprobe %s\n' nvidia nvidia_modeset nvidia_drm nvidia_uvm)" \
  "$(grep '^modprobe ' "$TMP/calls")" "load modules in dependency order"
assert_eq 3 "$(grep -c '^nvidia-smi $' "$TMP/calls")" "wait for GPU readiness"
assert_eq 2 "$(grep -c '^sleep 2$' "$TMP/calls")" "readiness retries use bounded delays"
assert_eq "$(printf 'docker start %s\n' runtime visible all none runtime-void)" \
  "$(grep '^docker ' "$TMP/calls")" "restart precisely the recorded containers"
assert_rc 1 "consume state after restore" test -e "$SWM_GPU_STATE"
assert_rc 1 "wake does not enable persistence" grep -q -- '--persistence-mode' "$TMP/calls"
assert_rc 0 "GPU name logged before container restart" bash -c \
  'q=$(awk "/--query-gpu=name/{print NR}" "$1"); d=$(awk "/^docker start/{print NR; exit}" "$1"); [ "$q" -lt "$d" ]' _ "$TMP/calls"

reset_case
modules
echo runtime >"$TMP/containers"
echo yes >"$TMP/refuse"
assert_rc 1 "unload refusal vetoes sleep" bash "$SCRIPTS/gpu-presleep.sh"
assert_eq 8 "$(grep -c '^rmmod ' "$TMP/calls")" "retry every loaded module twice"
assert_eq 2 "$(grep -c '^sleep 2$' "$TMP/calls")" "unload retries are bounded"
assert_eq runtime "$(cat "$SWM_GPU_STATE")" "preserve container state for abort recovery"
assert_rc 0 "log modules remaining after refusal" grep -q 'FAILED - modules still loaded:.*nvidia' "$TMP/log"
assert_rc 0 "log holder diagnostic on refusal" grep -q 'holders: none found - refs are kernel-internal' "$TMP/log"
assert_rc 0 "holder scan includes both device families" grep -Fq '/dev/nvidia*|/dev/dri/*)' "$SCRIPTS/gpu-presleep.sh"
assert_rc 0 "abort recovery restores recorded containers" bash "$SCRIPTS/gpu-postwake.sh"
assert_eq 'docker start runtime' "$(grep '^docker start' "$TMP/calls")" "recover stopped GPU container after refusal"
assert_rc 1 "abort recovery clears container state" test -e "$SWM_GPU_STATE"

reset_case
assert_rc 0 "no loaded modules or running containers is harmless" bash "$SCRIPTS/gpu-presleep.sh"
assert_rc 1 "empty selection causes no container stops" grep -q '^docker ' "$TMP/calls"
assert_rc 1 "absent modules cause no unload calls" grep -q '^rmmod ' "$TMP/calls"
assert_rc 0 "empty state restores without container starts" bash "$SCRIPTS/gpu-postwake.sh"
assert_rc 1 "empty state causes no container operation" grep -q '^docker ' "$TMP/calls"
: >"$TMP/calls"
assert_rc 0 "missing state restores driver safely" bash "$SCRIPTS/gpu-postwake.sh"
assert_rc 1 "missing state causes no container starts" grep -q '^docker ' "$TMP/calls"

finish
