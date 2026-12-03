#!/usr/bin/env bash
# Single-node k3s on a GCP ARM VM (Axion c4a), the Dagger Helm chart and one runner pod.
#   spikes/k8s/vm.sh up      create VM, install k3s + chart, register the runner
#   spikes/k8s/vm.sh runner  (re)register the runner with a fresh token
#   spikes/k8s/vm.sh ssh -- <cmd>
#   spikes/k8s/vm.sh down    delete the VM (and its disk)
set -euo pipefail
PROJECT="${PROJECT:-spotlite-464523}"; ZONE="${ZONE:-us-east4-a}"; VM="${VM:-ci-speed-lab-k3s}"
REPO=javier9609/ci-speed-lab; CHART_VERSION=1.0.0-beta.31
HERE="$(cd "$(dirname "$0")" && pwd)"
G=(--project "$PROJECT" --zone "$ZONE")
ssh_vm() { gcloud compute ssh "$VM" "${G[@]}" --quiet --command "$*"; }

case "$1" in
up)
  gcloud compute instances create "$VM" "${G[@]}" \
    --machine-type c4a-standard-4 --image-family ubuntu-2404-lts-arm64 --image-project ubuntu-os-cloud \
    --boot-disk-size 100GB --boot-disk-type hyperdisk-balanced --labels purpose=ci-speed-lab \
    --metadata startup-script='#!/bin/bash
# Graceful node shutdown: without it, a VM stop/reboot kills the engine mid-close and it
# discards its whole cache on the next start ("database was not closed cleanly").
mkdir -p /var/lib/rancher/k3s/agent/etc/kubelet.conf.d /etc/systemd/logind.conf.d
printf "apiVersion: kubelet.config.k8s.io/v1beta1\nkind: KubeletConfiguration\nshutdownGracePeriod: 90s\nshutdownGracePeriodCriticalPods: 10s\n" \
  > /var/lib/rancher/k3s/agent/etc/kubelet.conf.d/50-graceful-shutdown.conf
# "zz-" so it sorts after Ubuntu unattended-upgrades-logind-maxdelay.conf (30s)
printf "[Login]\nInhibitDelayMaxSec=90\n" > /etc/systemd/logind.conf.d/zz-k8s-shutdown.conf && systemctl restart systemd-logind
[ -x /usr/local/bin/k3s ] || curl -sfL https://get.k3s.io | INSTALL_K3S_EXEC="--write-kubeconfig-mode 644" sh -
[ -x /usr/local/bin/helm ] || curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash'
  until ssh_vm 'test -x /usr/local/bin/helm && sudo k3s kubectl --context default get nodes' 2>/dev/null; do sleep 10; done
  gcloud compute scp "$HERE/dagger-values.yaml" "$HERE/runner.yaml" "$VM:" "${G[@]}" --quiet
  ssh_vm "export KUBECONFIG=/etc/rancher/k3s/k3s.yaml; helm upgrade --install dagger oci://registry.dagger.io/dagger-helm \
    --version $CHART_VERSION -n dagger --create-namespace -f dagger-values.yaml --wait --timeout 5m"
  "$0" runner ;;
runner)
  tok=$(gh api -X POST "repos/$REPO/actions/runners/registration-token" --jq .token)
  ssh_vm "export KUBECONFIG=/etc/rancher/k3s/k3s.yaml; k3s kubectl --context default apply -f runner.yaml >/dev/null &&
    k3s kubectl --context default -n ci create secret generic gh-runner --from-literal=token=$tok --dry-run=client -o yaml | k3s kubectl --context default apply -f - &&
    k3s kubectl --context default -n ci rollout restart deploy/gh-runner && k3s kubectl --context default -n ci rollout status deploy/gh-runner" ;;
ssh) shift; [ "${1:-}" = -- ] && shift; ssh_vm "$@" ;;
down) gcloud compute instances delete "$VM" "${G[@]}" --quiet ;;
esac
