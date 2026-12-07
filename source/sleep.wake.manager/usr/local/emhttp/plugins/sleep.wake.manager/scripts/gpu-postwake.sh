#!/bin/bash
# Reloads the Nvidia driver after S3 and restarts the containers stopped pre-sleep.
# Kept in the plugin run dir (root-only) rather than /tmp: as root we
# would otherwise follow a symlink planted by anything that can write
# the host /tmp. tmpfs either way, so it still survives S3 and clears
# on a cold boot, which is the behaviour this state relies on.
STATE=${SWM_GPU_STATE:-/var/run/sleep.wake.manager/gpu-containers}
mkdir -p "$(dirname "$STATE")"

for m in nvidia nvidia_modeset nvidia_drm nvidia_uvm; do
  modprobe "$m" 2>&1 | logger -t swm-gpu
done

i=0
while [ "$i" -lt 10 ]; do
  nvidia-smi >/dev/null 2>&1 && break
  sleep 2; i=$((i+1))
done
logger -t swm-gpu "post-wake: GPU: $(nvidia-smi --query-gpu=name --format=csv,noheader 2>&1)"

if [ -s "$STATE" ]; then
  logger -t swm-gpu "post-wake: starting containers: $(tr '\n' ' ' <"$STATE")"
  xargs -r -n1 docker start <"$STATE" >/dev/null 2>&1
fi
rm -f "$STATE"
exit 0
