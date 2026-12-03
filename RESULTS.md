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

Raw data: `results/batch.csv` (mutated runs), `results/gh.csv` (first round and smoke runs), `results/codebuild-buildspec.csv`, `results/local-*.csv`.

## Findings

1. **Dagger's speed comes from a persistent cache, and ephemeral runners throw it away.** On any fresh machine (GitHub hosted, CodeBuild on-demand, even a CodeBuild *reserved fleet*), the engine starts empty: 100–160 s, 2–3× slower than cached YAML.
2. **A single warm engine ([infra/engine.yml](infra/engine.yml), c7g.xlarge) changes the picture.** CI becomes a thin client, and every setup hits 30–38 s, faster than the best-tuned YAML (45–49 s). It's also the *same* `dagger check` you run locally, with no YAML logic to debug.
3. **CodeBuild reserved fleets don't keep the Dagger cache.** Each build runs in a fresh container on the fleet instance, so the engine (Docker-in-Docker) starts empty. Queueing was also worse (46 s median), apparently while the single instance resets between builds. Fleets also bill at least 1 hour per instance: deletion stays `PENDING_DELETION` until that hour is up.
4. **Firecracker start is real, but the GitHub runner setup hides it.** CodeBuild Lambda `PROVISIONING` averaged **1.5 s** (EC2: about 10 s queued plus provisioning). End-to-end queue was still 12–15 s, spent on webhook delivery plus downloading and registering the runner. GitHub's own runners picked up jobs in 3–6 s.
5. **Lambda compute can't run Docker or the engine, but works as a thin client.** Two gotchas:
   - The `go1.21` Lambda image is Amazon Linux 2 (glibc 2.26), and the GitHub runner's Node 24 won't start on it. Use the `nodejs20` image (AL2023).
   - The Dagger CLI's own `fork/exec ssh` is blocked with `EPERM` in the Lambda sandbox, while bash and node can exec ssh. The workaround is [spikes/lambda/ssh-relay.js](spikes/lambda/ssh-relay.js), a unix socket relayed over ssh, with `DAGGER_ENGINE=unix://`.
6. **The arm64 engine serves x64 clients transparently.** GitHub x64 runners using the Graviton engine build arm64 images. To publish multi-arch images you'd add a `platform` argument or a second engine.
7. **Dagger 1.0 beta churn:** the docs say beta.18 to 20, but the official Go module needs ≥ beta.26. The installer's `latest` is still 0.21.12. Pin versions.

## Not done / next
- **Dagger Cloud** (`--engine=cloud`, Cloud Checks with no runner): needs an account sign-up.
- **Security of the warm engine:** the SSH key can only run `buildctl dial-stdio`, but anyone holding it can run privileged containers on that host. For real use, keep it in a VPC (CodeBuild VPC config, or self-hosted runners next to it), use `tls://` with client certificates, or run one engine per trust boundary. Fork pull requests never get the key, because GitHub doesn't expose secrets to them.
- **Cache growth/GC** on the engine disk, and **concurrency** (many PRs at once on one engine) are untested.
- **Lambda MicroVMs** with a pre-warmed engine snapshot: would combine ~1.5 s provisioning with a warm cache, but without the GitHub runner integration overhead you'd need your own webhook.
