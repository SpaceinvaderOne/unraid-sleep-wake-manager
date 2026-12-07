#!/bin/bash
# Stops Nvidia-configured containers, disables persistence, unloads the driver
# so the GPU survives S3. Exits 1 if the driver cannot be unloaded.
# Kept in the plugin run dir (root-only) rather than /tmp: as root we
# would otherwise follow a symlink planted by anything that can write
# the host /tmp. tmpfs either way, so it still survives S3 and clears
# on a cold boot, which is the behaviour this state relies on.
STATE=${SWM_GPU_STATE:-/var/run/sleep.wake.manager/gpu-containers}
mkdir -p "$(dirname "$STATE")"
RETRIES=${SWM_GPU_RETRIES:-15}
: >"$STATE"

for c in $(docker ps --format '{{.Names}}' 2>/dev/null); do
  runtime=$(docker inspect "$c" --format '{{.HostConfig.Runtime}}' 2>/dev/null)
  nv=$(docker inspect "$c" --format '{{range .Config.Env}}{{println .}}{{end}}' 2>/dev/null \
       | grep -m1 '^NVIDIA_VISIBLE_DEVICES=')
  case "$nv" in
    NVIDIA_VISIBLE_DEVICES=|NVIDIA_VISIBLE_DEVICES=void) nv="" ;;
  esac
  if [ "$runtime" = "nvidia" ] || [ -n "$nv" ]; then
    echo "$c" >>"$STATE"
  fi
done

if [ -s "$STATE" ]; then
  logger -t swm-gpu "pre-sleep: stopping GPU containers: $(tr '\n' ' ' <"$STATE")"
  xargs -r -n1 docker stop -t 30 <"$STATE" >/dev/null
fi

nvidia-smi --persistence-mode=0 >/dev/null 2>&1

try_unload() {
  for m in nvidia_uvm nvidia_drm nvidia_modeset nvidia; do
    lsmod | grep -q "^$m " && rmmod "$m" 2>/dev/null
  done
  [ "$(lsmod | grep -c '^nvidia')" -eq 0 ]
}

i=0
while [ "$i" -lt "$RETRIES" ]; do
  try_unload && break
  sleep 2; i=$((i+1))
done

if [ "$(lsmod | grep -c '^nvidia')" -eq 0 ]; then
  logger -t swm-gpu "pre-sleep: nvidia modules unloaded OK"
  exit 0
fi
logger -t swm-gpu "pre-sleep: FAILED - modules still loaded: $(lsmod | grep '^nvidia' | tr '\n' ' ')"
# Include both NVIDIA device handles and DRM clients when naming holders.
holders=$(for p in /proc/[0-9]*; do
  for f in "$p"/fd/*; do
    case $(readlink "$f" 2>/dev/null) in
      (/dev/nvidia*|/dev/dri/*) echo "$(cat "$p/comm" 2>/dev/null)($(basename "$p"))"; break ;;
    esac
  done
done 2>/dev/null | sort -u | tr '\n' ' ')
logger -t swm-gpu "pre-sleep: holders: ${holders:-none found - refs are kernel-internal}"
exit 1
