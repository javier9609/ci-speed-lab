#!/usr/bin/env bash
# Plain CodeBuild (buildspec, no GitHub Actions runner) timings.
#   push mode: empty commit + push; both webhook projects build it. Measures push -> build end.
#   api mode:  start-build on the EC2 project with DAGGER_ENGINE=<engine> (warm-engine variant).
# Columns: delivery = webhook push -> build startTime; queue/provision/source = CodeBuild phases;
#          total = push (or API call) -> build endTime.
# Usage: spikes/codebuild/bench.sh push <runs>
#        spikes/codebuild/bench.sh api <runs> ssh://dagger@host
set -euo pipefail
export TZ=UTC  # aws cli prints local time; the jq parser assumes UTC
MODE="$1"; RUNS="$2"; ENGINE="${3:-}"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="$ROOT/results/codebuild-buildspec.csv"
[ -f "$OUT" ] || echo "project,variant,run,build_id,delivery_s,queued_s,provisioning_s,download_source_s,build_s,total_s,status" > "$OUT"
cd "$ROOT"

now() { python3 -c 'import time; print(time.time())'; }

report() { # build_id variant run t0
  local b
  until b=$(aws codebuild batch-get-builds --ids "$1" --output json) && \
        [ "$(jq -r '.builds[0].buildComplete' <<<"$b")" = "true" ]; do sleep 5; done
  jq -r --arg v "$2" --arg r "$3" --argjson t0 "$4" '
    .builds[0] as $x
    | def ts: sub("\\.[0-9]+";"") | sub("(?<z>[+-][0-9]{2}):(?<m>[0-9]{2})$"; "\(.z)\(.m)") | strptime("%Y-%m-%dT%H:%M:%S%z") | mktime;
      def ph($t): ([$x.phases[] | select(.phaseType==$t) | .durationInSeconds // 0] | add // 0);
    [$x.projectName, $v, $r, $x.id,
     (($x.startTime|ts) - $t0 | floor), ph("QUEUED"), ph("PROVISIONING"), ph("DOWNLOAD_SOURCE"), ph("BUILD"),
     (($x.endTime|ts) - $t0 | floor), $x.buildStatus] | @csv' <<<"$b" | tee -a "$OUT"
}

for i in $(seq 1 "$RUNS"); do
  if [ "$MODE" = push ]; then
    git commit -q --allow-empty -m "bench: codebuild push $i"
    git push -q
    t0=$(now); sha=$(git rev-parse HEAD)
    for p in ci-speed-lab-bs-ec2-arm ci-speed-lab-bs-lambda-arm; do
      id=""
      for _ in $(seq 1 60); do
        for cand in $(aws codebuild list-builds-for-project --project-name "$p" --query 'ids[0:3]' --output text); do
          [ "$(aws codebuild batch-get-builds --ids "$cand" --query 'builds[0].resolvedSourceVersion' --output text)" = "$sha" ] && id=$cand && break
        done
        [ -n "$id" ] && break; sleep 1
      done
      [ -n "$id" ] || { echo "no build for $p @ $sha" >&2; continue; }
      variant=$([ "$p" = ci-speed-lab-bs-ec2-arm ] && echo local-engine || echo thin-warm-engine)
      report "$id" "push $variant" "$i" "$t0" &
    done
    wait
  else
    t0=$(now)
    id=$(aws codebuild start-build --project-name ci-speed-lab-bs-ec2-arm --source-version main \
      --environment-variables-override "name=DAGGER_ENGINE,value=$ENGINE,type=PLAINTEXT" --query build.id --output text)
    report "$id" "api warm-engine" "$i" "$t0"
  fi
done
