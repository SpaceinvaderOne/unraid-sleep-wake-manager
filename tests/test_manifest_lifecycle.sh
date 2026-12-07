#!/bin/bash
# Runs only with the helper's mandatory OS sandbox; never calls a plugin manager.
set -eu
if ! command -v python3 >/dev/null 2>&1; then
  echo 'SKIP manifest lifecycle: python3 is required'
  exit 0
fi
exec python3 "$(dirname "$0")/manifest_lifecycle_helper.py"
