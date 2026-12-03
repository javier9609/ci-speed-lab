# Spike results (2026-12-03)

**Workload:** a small Go HTTP service (chi, prometheus, testify). Each run does `go test`, golangci-lint and a Docker image build. Dagger runs this as `dagger check`, using the official `dagger.io/go` and `dagger.io/go/golangci-lint` modules plus a 20-line Dang module for the image. Dagger `1.0.0-beta.31`.

**Scenario:** each run edits one Go file first (`mutate=true`). This simulates a push with a code change and unchanged dependencies. 3 runs per setup, medians below.
- `queue` = time from the GitHub job being created until a machine picks it up
- `exec` = the job's run time
- `total` = what you wait for after pushing

| Setup | Compute | queue | exec | **total** |
|---|---|---:|---:|---:|
| Dagger → warm engine (ssh) | GitHub x64 | 4 | 26 | **30** |
| Dagger → warm engine (ssh) | GitHub arm64 | 6 | 22 | **31** |
| Dagger → warm engine (ssh) | CodeBuild EC2 ARM (4 vCPU) | 18 | 20 | **38** |
| Dagger thin client → warm engine | CodeBuild Lambda ARM 4 GB | 13 | 25 | **38** |
| Plain YAML, cached, 3 parallel jobs | GitHub arm64 | 6 | 40 | 45 |
| Plain YAML, cached, 3 parallel jobs | GitHub x64 | 4 | 44 | 49 |
| Native test + lint, no image build | CodeBuild Lambda ARM | 13 | 43 | 56 |
| Dagger, local engine (always cold) | GitHub arm64 | 6 | 96 | 102 |
| Dagger, local engine (always cold) | GitHub x64 | 3 | 116 | 119 |
| Dagger, local engine (always cold) | CodeBuild EC2 ARM | 19 | 116 | 135 |
| Dagger, local engine (always cold) | CodeBuild reserved fleet ARM | 46 | 116 | 162 |

Local (M-series Mac, local engine): cold 30–38 s · nothing changed **1.9 s** · one file changed **~6 s**.
Laptop → warm engine in us-east-1 (~80 ms per round trip): nothing changed 14.6 s · one file changed 24.9 s.

### Plain CodeBuild projects (buildspec, no GitHub Actions runner)

The push webhook starts the build directly, and the result appears on the commit as a status check ([infra/codebuild-buildspec.yml](infra/codebuild-buildspec.yml), [buildspec/](buildspec/)). `total` runs from the push finishing (or the API call) to the build ending. Medians of 4 runs (3 plus 1 smoke run):

| Setup | Compute | provisioning | build phase | **total** |
|---|---|---:|---:|---:|
| Dagger thin client → warm engine (push) | CodeBuild Lambda ARM 4 GB | **1.5** | 21 | **27** (22–33) |
| Dagger → warm engine (start-build) | CodeBuild EC2 ARM 4 vCPU | 7 | 14.5 | **28** |
| Dagger, local engine (push) | CodeBuild EC2 ARM 4 vCPU | 7 | 110 | 124 |

The webhook delivered within 1 s of the push. Without the runner, there's no ~10 s of runner download and registration, so **Lambda's ~1.5 s Firecracker provisioning shows up directly**. This is the fastest push-to-green measured in the spike.

Raw data: `results/mem-*.csv`, `results/k8s.csv`, `results/batch.csv` (mutated runs), `results/gh.csv` (first round and smoke runs), `results/codebuild-buildspec.csv`, `results/local-*.csv`.

### Dagger on Kubernetes (k3s, Helm chart, in-cluster runner)

[spikes/k8s/](spikes/k8s/): one GCP Axion VM (c4a-standard-4, 4 vCPU ARM, us-east4) running k3s, the Dagger Helm chart `1.0.0-beta.31` as a DaemonSet (cache on hostPath), and one persistent GitHub Actions runner pod sharing the node's engine socket (`DAGGER_ENGINE=unix:///run/dagger/engine.sock`, no SSH). Same mutated `dagger check`.

| Scenario | queue | exec | **total** | cache kept? |
|---|---:|---:|---:|---|
| cold (first run) | 3 | 71 | 74 | n/a |
| warm (median of 3) | 3 | 15 | **18** | yes |
| k3s service restart | 3 | 24 | 27 | yes |
| engine pod deleted (graceful) | 4 | 17 | 21 | yes |
| `helm uninstall` + install | 3 | 15 | 18 | yes |
| engine `kill -9` | 3 | 74 | 77 | **no**, cache reset |
| VM stop/start, default k3s | 31 | 79 | 110 | **no**, cache reset |
| VM stop/start, graceful node shutdown | 78* | 16 | 94* | yes |

\* Runner pod reinstalling and re-registering after boot. The engine itself was warm.

- **Fastest setup in the whole spike: 18 s push-to-green**, about 2.5× faster than cached YAML. Queueing is 3 s (an idle persistent runner), and there is no network hop to the engine.
- **The cache persists across pod, chart and k3s restarts** because it lives on the node's disk (hostPath `/var/lib/dagger-<release>`), as the docs say. Each node has its own cache, so a new or replaced node starts cold.
- **It does not survive an unclean stop.** After `kill -9`, an OOM kill, or a node shutdown that doesn't drain the pod, the engine logs `local cache state invalid; resetting ... database was not closed cleanly` and throws away the *whole* cache (3.6 GB to 110 MB). On a VM stop, stock k3s gave the engine about 2 s before `got 3 SIGTERM/SIGINTs, forcing shutdown`. Fix: kubelet graceful node shutdown (`shutdownGracePeriod: 90s`), plus logind `InhibitDelayMaxSec=90`. On Ubuntu, that logind file must sort after `unattended-upgrades-logind-maxdelay.conf`, which caps it at 30 s. On managed clusters: drain nodes before maintenance, avoid spot/preemptible nodes for engines, and give the engine pod a memory limit with headroom.
- Cold builds were faster than on any hosted runner (74 s vs 96–119 s), on a 4 vCPU Axion VM.

### Memory overhead (local engine, M-series Mac, Docker Desktop)

[spikes/local/mem.sh](spikes/local/mem.sh) samples the engine container about every 4 s through a cold run, then a run with one changed file, then a no-change run, then 60 s idle (`results/mem-*.csv`). MB:

| Phase | engine process RSS | all processes (engine + go/lint) | cgroup anon | cgroup total incl. page cache |
|---|---:|---:|---:|---:|
| fresh engine, idle | 250 | 270 | 188 | 255 |
| cold `dagger check` (peak) | 800 | **1,740** | 1,400 | 4,940 |
| idle after cold | 880 | 890 | 780 | 4,670 |
| one file changed (peak) | 880 | 1,025 | 820 | 4,920 |
| idle after warm | **690** (600 anon) | 700 | 600 | 4,690 |
| `dagger` CLI client (peak RSS) | cold 206 · warm 105 · no-op 81 | | | |

- **The engine service itself costs about 250 MB when fresh, and about 0.7–0.9 GB once it has served builds.** That's the in-memory call cache and metadata DBs. The peak process RSS was 0.9 GB (`VmHWM`). It didn't shrink after 60 s idle. An engine left idle for about 6 hours earlier was back at about 200 MB, so it is released eventually.
- **The build containers add the rest:** go test, golangci-lint and the image build take total RSS to about 1.7 GB at the cold peak, and about 1 GB when warm.
- **About 3.6 GB of the cgroup is page cache** (`file`) from writing cache layers. The kernel can reclaim it, but it shows up in `docker stats` and in container memory metrics. `docker stats` showed about 1.2 GiB at the end.
- **The CI-side client is light:** 80–200 MB. A 4 GB CodeBuild Lambda as a thin client is more than enough.
- **Kubernetes sizing:** for a project this size, request about 1 Gi for the engine. Set any memory limit well above the build peak plus page-cache pressure (start at about 4 Gi, or leave it unlimited on dedicated nodes). **An OOM kill is an unclean stop, which wipes the whole cache** (see above), so a tight limit costs much more than the memory saves. Peaks scale with the build's parallelism and toolchains, so measure your real pipelines. Sampling every 4 s misses very short spikes.

## Findings

1. **Dagger's speed comes from a persistent cache, and ephemeral runners throw it away.** On any fresh machine (GitHub hosted, CodeBuild on-demand, even a CodeBuild *reserved fleet*), the engine starts empty: 100–160 s, 2–3× slower than cached YAML.
2. **The best setup is a runner next to a persistent engine:** k3s + Dagger Helm chart + in-cluster runner, **18 s** (see above). Engine cache durability depends on clean shutdowns: any hard kill wipes it.
3. **A single warm engine ([infra/engine.yml](infra/engine.yml), c7g.xlarge) changes the picture.** CI becomes a thin client, and every setup hits 30–38 s, faster than the best-tuned YAML (45–49 s). It's also the *same* `dagger check` you run locally, with no YAML logic to debug.
4. **CodeBuild reserved fleets don't keep the Dagger cache.** Each build runs in a fresh container on the fleet instance, so the engine (Docker-in-Docker) starts empty. Queueing was also worse (46 s median), apparently while the single instance resets between builds. Fleets also bill at least 1 hour per instance: deletion stays `PENDING_DELETION` until that hour is up.
5. **Firecracker start is real, but the GitHub runner setup hides it.** CodeBuild Lambda `PROVISIONING` averaged **1.5 s** (EC2: about 10 s queued plus provisioning). End-to-end queue was still 12–15 s, spent on webhook delivery plus downloading and registering the runner. GitHub's own runners picked up jobs in 3–6 s.
6. **Lambda compute can't run Docker or the engine, but works as a thin client.** Two gotchas:
   - The `go1.21` Lambda image is Amazon Linux 2 (glibc 2.26), and the GitHub runner's Node 24 won't start on it. Use the `nodejs20` image (AL2023).
   - The Dagger CLI's own `fork/exec ssh` is blocked with `EPERM` in the Lambda sandbox, while bash and node can exec ssh. The workaround is [spikes/lambda/ssh-relay.js](spikes/lambda/ssh-relay.js), a unix socket relayed over ssh, with `DAGGER_ENGINE=unix://`.
7. **The arm64 engine serves x64 clients transparently.** GitHub x64 runners using the Graviton engine build arm64 images. To publish multi-arch images you'd add a `platform` argument or a second engine.
8. **Dagger 1.0 beta churn:** the docs say beta.18 to 20, but the official Go module needs ≥ beta.26. The installer's `latest` is still 0.21.12. Pin versions.

## Not done / next
- **Dagger Cloud** (`--engine=cloud`, Cloud Checks with no runner): needs an account sign-up.
- **Security of the warm engine:** the SSH key can only run `buildctl dial-stdio`, but anyone holding it can run privileged containers on that host. For real use, keep it in a VPC (CodeBuild VPC config, or self-hosted runners next to it), use `tls://` with client certificates, or run one engine per trust boundary. Fork pull requests never get the key, because GitHub doesn't expose secrets to them.
- **ARC ephemeral runners** (autoscaling runner sets) instead of one persistent runner: this adds pod start and registration time to each job, and needs a GitHub App or PAT in the cluster. A pod with tools preinstalled (not `apt-get` at boot) would also remove most of the 78 s re-registration seen after a reboot.
- **k8s security:** any pod that can reach the engine socket can effectively get root on the node (privileged engine). Keep CI engines on dedicated, tainted nodes, and only trusted repos on those runners.
- **Cache growth/GC** on the engine disk, and **concurrency** (many PRs at once on one engine) are untested.
- **Lambda MicroVMs** with a pre-warmed engine snapshot: would combine ~1.5 s provisioning with a warm cache, but without the GitHub runner integration overhead you'd need your own webhook.
