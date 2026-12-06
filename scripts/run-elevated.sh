#!/bin/bash
# Runs MacDirStat as root via sudo so every file on the partition can be scanned and modified.
#   scripts/run-elevated.sh [path-to-scan]
# macOS privacy (TCC) still applies to root: give Terminal Full Disk Access for complete results.
set -euo pipefail
cd "$(dirname "$0")/.."
BIN="build/MacDirStat.app/Contents/MacOS/MacDirStat"
[[ -x "$BIN" ]] || scripts/build.sh
if [[ $# -gt 0 ]]; then
    exec sudo "$BIN" --scan "$1"
else
    exec sudo "$BIN"
fi
