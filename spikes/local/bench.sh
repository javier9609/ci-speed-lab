#!/usr/bin/env bash
# Times `dagger check` locally in three scenarios:
#   cold         - engine container + cache volume removed (first run on a fresh machine)
#   warm-noop    - nothing changed since the previous run
#   warm-change  - one Go source file edited (deps + toolchain images cached)
# Usage: spikes/local/bench.sh [runs-per-scenario]   (default 3)
set -euo pipefail

RUNS="${1:-3}"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="$ROOT/results/local-$(date +%Y%m%d-%H%M%S).csv"
export DAGGER_NO_UPDATE_CHECK=1
cd "$ROOT"
mkdir -p "$ROOT/results"

reset_engine() {
  local ids vols
  ids=$(docker ps -aq --filter name=dagger-engine)
  [ -z "$ids" ] && return 0
  vols=$(docker inspect $ids --format '{{range .Mounts}}{{if eq .Type "volume"}}{{.Name}} {{end}}{{end}}')
  docker rm -f $ids >/dev/null
  [ -n "$vols" ] && docker volume rm $vols >/dev/null
  return 0
}

touch_source() {
  # change a comment, so tests/lint/build must rerun but go.mod/go.sum are unchanged
  printf '\n// bench %s\n' "$(date +%s%N)" >> internal/todo/store.go
}

restore_source() { git checkout -- internal/todo/store.go; }
trap restore_source EXIT

timed_check() {
  local scenario="$1" run="$2" start end rc=0
  start=$(python3 -c 'import time; print(time.time())')
  dagger check --progress=plain >"$ROOT/results/raw-local-$scenario-$run.log" 2>&1 || rc=$?
  end=$(python3 -c 'import time; print(time.time())')
  local secs
  secs=$(python3 -c "print(round($end-$start,2))")
  echo "$scenario,$run,$secs,$rc" | tee -a "$OUT"
}

echo "scenario,run,seconds,exit_code" > "$OUT"
for i in $(seq 1 "$RUNS"); do
  reset_engine
  timed_check cold "$i"
  timed_check warm-noop "$i"
  touch_source
  timed_check warm-change "$i"
  restore_source
done
echo "results: $OUT"
