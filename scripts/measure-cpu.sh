#!/bin/bash
# Measures StorageHub's average CPU and memory over a period, from the kernel's CPU-time counter.
# Usage: scripts/measure-cpu.sh <path/to/StorageHub.app> [seconds=600] [--open-apps] [--force-active]
#   --open-apps     opens the Apps & Memory window at launch (Debug builds only) to measure the active budget.
#   --force-active  keeps active sampling even if the window gets covered (Debug builds only).
# The app only reads process and memory stats; nothing is cleaned or quit.
set -euo pipefail
APP="${1:?path to StorageHub.app}"
DURATION="${2:-600}"
ARGS=()
for flag in "${@:3}"; do
  case "$flag" in
    --open-apps) ARGS+=("-perf-open-apps") ;;
    # Keeps the 3 s cadence even if the window is covered. Lower bound: hidden windows skip drawing.
    --force-active) ARGS+=("-perf-force-active") ;;
  esac
done
WARMUP=20

if pgrep -x StorageHub >/dev/null; then
  echo "Note: another StorageHub is running. Only the instance launched here is measured." >&2
fi

cpu_seconds() { # ps prints cumulative CPU as [[dd-]hh:]mm:ss.cc
  ps -o time= -p "$1" | awk -F'[:-]' '{ s = 0; for (i = 1; i <= NF; i++) s = s * 60 + $i; print s }'
}

"$APP/Contents/MacOS/StorageHub" "${ARGS[@]+"${ARGS[@]}"}" >/dev/null 2>&1 &
PID=$!
trap 'kill $PID 2>/dev/null || true' EXIT
echo "Launched pid $PID; warming up ${WARMUP}s, then measuring ${DURATION}s…"
sleep "$WARMUP"

START_CPU=$(cpu_seconds "$PID")
START=$(date +%s)
sleep "$DURATION"
END_CPU=$(cpu_seconds "$PID")
END=$(date +%s)

FOOTPRINT=$(footprint -p "$PID" 2>/dev/null | awk '/phys_footprint:/ { print $2, $3; exit }')
awk -v c0="$START_CPU" -v c1="$END_CPU" -v t0="$START" -v t1="$END" -v fp="$FOOTPRINT" 'BEGIN {
  printf "CPU time %.2f s over %d s = %.3f%% average (of one core)\n", c1 - c0, t1 - t0, (c1 - c0) / (t1 - t0) * 100
  printf "Memory (phys_footprint): %s\n", fp
}'
