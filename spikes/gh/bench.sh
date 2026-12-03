#!/usr/bin/env bash
# Dispatch a workflow N times (sequentially) and record timings from the GitHub API.
#   queue_s = first job started  - run created     (waiting for a machine)
#   exec_s  = last job completed - first job started
#   total_s = last job completed - run created      (what a developer waits for)
# Usage: spikes/gh/bench.sh <workflow.yml> <runs> [key=value ...]
#   spikes/gh/bench.sh plain.yml 3 runner=ubuntu-24.04-arm
#   spikes/gh/bench.sh dagger.yml 3 target=cb-ec2-arm
set -euo pipefail

WF="$1"; RUNS="$2"; shift 2
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
REPO="${REPO:-$(gh repo view --json nameWithOwner --jq .nameWithOwner)}"
OUT="${OUT:-$ROOT/results/gh.csv}"
[ -f "$OUT" ] || echo "workflow,inputs,run,run_id,queue_s,exec_s,total_s,conclusion" > "$OUT"

fields=(); label=""
for kv in "$@"; do fields+=(-f "$kv"); label="$label ${kv#*=}"; done
label="$(echo "$label" | xargs)"

for i in $(seq 1 "$RUNS"); do
  tag="b$(date +%s)$RANDOM"
  gh workflow run "$WF" -R "$REPO" "${fields[@]}" -f tag="$tag" >/dev/null
  run_id=""
  for _ in $(seq 1 30); do
    run_id=$(gh run list -R "$REPO" -w "$WF" -L 20 --json databaseId,displayTitle \
      --jq ".[] | select(.displayTitle | endswith(\"$tag\")) | .databaseId" | head -1)
    [ -n "$run_id" ] && break
    sleep 2
  done
  [ -n "$run_id" ] || { echo "run for $tag not found" >&2; exit 1; }
  gh run watch -R "$REPO" "$run_id" --interval 5 --exit-status >/dev/null 2>&1 || true

  run=$(gh api "repos/$REPO/actions/runs/$run_id")
  jobs=$(gh api "repos/$REPO/actions/runs/$run_id/jobs")
  row=$(jq -rn --argjson run "$run" --argjson jobs "$jobs" '
    def t: fromdateiso8601;
    ($run.created_at | t) as $c
    | ([$jobs.jobs[].started_at | t] | min) as $s
    | ([$jobs.jobs[].completed_at | t] | max) as $e
    | [($s-$c), ($e-$s), ($e-$c), $run.conclusion] | @csv')
  echo "${WF%.yml},\"$label\",$i,$run_id,$row" | tee -a "$OUT"
done
