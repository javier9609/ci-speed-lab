#!/usr/bin/env bash
# Print bench.sh's timing columns (queue_s,exec_s,total_s,conclusion) for one run id.
set -euo pipefail
REPO="${REPO:-javier9609/ci-speed-lab}"
run=$(gh api "repos/$REPO/actions/runs/$1"); jobs=$(gh api "repos/$REPO/actions/runs/$1/jobs")
jq -rn --argjson run "$run" --argjson jobs "$jobs" '
  def t: fromdateiso8601;
  ($run.created_at | t) as $c | ([$jobs.jobs[].started_at | t] | min) as $s | ([$jobs.jobs[].completed_at | t] | max) as $e
  | [($s-$c), ($e-$s), ($e-$c), $run.conclusion] | @csv'
