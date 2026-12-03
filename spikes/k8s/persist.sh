#!/usr/bin/env bash
# Does the Dagger cache on k3s survive disruption? Each scenario disrupts the engine, then times
# one mutated `dagger check` on the in-cluster runner (cold ~100 s vs warm ~10-20 s tells).
# Usage: spikes/k8s/persist.sh <scenario> [runs]
#   cold | warm | k3s-restart | delete-pod | helm-reinstall | kill-9 | vm-restart | vm-restart-graceful
set -euo pipefail
S="$1"; RUNS="${2:-1}"
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$HERE/../.."
OUT="$ROOT/results/k8s.csv"
[ -f "$OUT" ] || echo "scenario,workflow,inputs,run,run_id,queue_s,exec_s,total_s,conclusion,cache_after" > "$OUT"
vm() { "$HERE/vm.sh" ssh -- "$@"; }
K='sudo k3s kubectl --context default'
H='sudo KUBECONFIG=/etc/rancher/k3s/k3s.yaml helm'
ready() { vm "$K -n dagger rollout status ds/dagger-engine-engine --timeout 5m && $K -n ci rollout status deploy/gh-runner --timeout 5m" >/dev/null; }

case "$S" in
warm|cold|k3s-restart) ;;
delete-pod) vm "$K -n dagger delete pod -l app.kubernetes.io/name=dagger-helm --wait" ;;  # graceful (SIGTERM)
helm-reinstall) vm "$H uninstall dagger -n dagger --wait && $H install dagger oci://registry.dagger.io/dagger-helm \
    --version 1.0.0-beta.31 -n dagger -f dagger-values.yaml --wait --timeout 5m" ;;
vm-restart|vm-restart-graceful)
  gcloud compute instances stop ci-speed-lab-k3s --project spotlite-464523 --zone us-east4-a --quiet
  gcloud compute instances start ci-speed-lab-k3s --project spotlite-464523 --zone us-east4-a --quiet
  until vm "$K get nodes" >/dev/null 2>&1; do sleep 5; done
  "$HERE/vm.sh" runner ;;                                  # registration token is 1 h; re-register
kill-9) vm 'sudo pkill -9 -x dagger-engine; sleep 2; pgrep -x dagger-engine || echo killed' ;;
*) echo "unknown scenario $S" >&2; exit 1 ;;
esac
ready
vm "sudo du -sh /var/lib/dagger-dagger-engine | cut -f1" | sed 's/^/cache before run: /'
tmp=$(mktemp); rm -f "$tmp"   # bench.sh writes the header only to a new file
OUT="$tmp" "$ROOT/spikes/gh/bench.sh" dagger.yml "$RUNS" target=k3s-gcp engine=unix:///run/dagger/engine.sock mutate=true >/dev/null
size=$(vm "sudo du -sh /var/lib/dagger-dagger-engine | cut -f1")
tail -n +2 "$tmp" | sed "s/^/$S,/; s/$/,$size/" | tee -a "$OUT"
rm -f "$tmp"
