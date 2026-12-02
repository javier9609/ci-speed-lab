# Fast, local-reproducible CI: research notes (2026-12-02)

Goal: CI that runs the same on a laptop as in a hosted environment, starts fast, caches well, and isn't written as YAML you can only test by pushing.

> Sources are mixed: official docs and changelogs, plus many vendor-run or vendor-affiliated blogs and benchmarks. Treat every speed claim as a hypothesis for the spikes to test.

---

## 1. Dagger: what changed in 2026

| When | What | Why it matters to us |
|---|---|---|
| Oct 2025 (v0.19.4), blog Mar 30 2026 | **Module functions are cached by default** (up to 7 days). Per-function control: `cache: "15m"` / `"session"` / `"never"` | A whole function call (e.g. `test(src)`) is skipped on a cache hit, not only its container layers |
| Feb 2026 (v0.20) | Targeted local cache pruning; `dagger check --failfast` (v0.20.6) | |
| May 22 2026 (v0.21) | **"Project Theseus": BuildKit removed**, replaced by Dagger's own engine. Lockfiles (`--lock=live/pinned/frozen`), `dagger trace` | Reproducible pins for images, git and http inputs |
| Jun–Sep 2026 (v0.21.5–.10) | Auto-prune on low disk, Dockerfile `COPY` caches only on the copied files, AWS Secrets Manager/SSM secret providers, `dagger up`, healthchecks | |
| **Oct 22–23 2026** | **Dagger 1.0 beta** (not GA). Docs install `1.0.0-beta.18`; the changelog links `beta.20` | See below |
| Oct 29 / Nov 10 2026 | **Cloud Checks**: Dagger runs `dagger check` on every push/PR from a GitHub App (or GitLab MR) on **Dagger-managed engines. No GH Actions workflow, no runner** | Takes GH runners out of the loop |

### Dagger 1.0 beta in practice
- **Breaking changes:** `dagger.json` is replaced by `dagger.toml` (workspace) and `dagger-module.toml` (module). Many CLI commands changed. Migrate with `dagger workspace migrate` and `dagger module migrate`.
- **Official modules** (Go, pytest, ESLint, Playwright…): `dagger init` then `dagger module recommend` detects your toolchain and installs ready-made checks. You may not need to write a pipeline for a typical repo.
- **`dagger check`** is the main command: one result per test, re-run only what failed, `-i` opens a shell at the point of failure.
- **Performance claims:** 1,000 parallel containers went from 35–61 s to 16–17 s, and collecting 300 files from 11.8 s to 1.1 s. SDK runtimes now run on "Dang", Dagger's own scripting language.
- **Remote execution:** `--engine=` (or `DAGGER_ENGINE`) accepts `ssh://host`, `tcp://`, `tls://`, `kube-pod://`, `container://`, `image://`, or `cloud`. Your laptop or a thin CI client streams inputs and outputs to a remote engine that **keeps its cache warm**.
- **Dagger Cloud pricing:** billed per pipeline resource use (CPU, memory, data); idle time is free; operations that *could* be served from cache bill at 1/5 the price. I found no dollar figures; check dagger.io/pricing.
- **Coming soon, not shipped:** Distributed cache v2 (sharing single results instead of whole disks), bring-your-own-compute for Cloud, test splitting, smart checks.

### Cache "providers": the real picture
- **Officially supported:** (a) the engine's local cache, which persists as long as the engine does; (b) cache volumes (`withMountedCache` + `cacheVolume("name")`) for package-manager caches; (c) **Dagger Cloud** engines with one organization-wide cache. `DAGGER_ENGINE=cloud` locally means a check that passed before you pushed is a cache hit in CI.
- **Not officially supported:** S3- or registry-backed remote cache. There is an *experimental* remote-cache WebSocket protocol, and community projects implement it (e.g. `disaster37/dagger-kubernetes`, an S3 design in `zerobull-consulting/dagger`), but there are open bugs (dagger#14657).
- **Self-hosted pattern that works today:** a long-lived engine (an EC2 box, a k8s pod, or a CodeBuild reserved fleet with a persistent disk) that CI connects to with `--engine=ssh://` or `tcp://`. A shared warm cache, with no vendor involved.
- **Key caveat for spikes:** on an ephemeral GH runner, Dagger starts with a **cold engine every run**. Without one of the options above, Dagger on stock GH runners is often *slower* than plain YAML with `actions/cache`.

---

## 2. AWS options

**Dagger's CodeBuild integration page** ([0.16 docs](https://docs.dagger.io/0.16/ci/integrations/aws-codebuild)) has no 1.0-beta equivalent (`/ci/integrations/aws-codebuild` returns 404). The 1.0 docs cover only GitHub Actions (`dagger/dagger-for-github@v6`, `verb: check`) and Cloud Checks for GitHub and GitLab. The old page only described installing the CLI in a buildspec and running `dagger call`, so the same approach should still work with `dagger check`. It needs EC2 compute with privileged mode, because the engine runs as a container; Lambda compute can't run it. The 0.16 page never covered caching or privileged mode.

| Option | Start latency | Docker / Dagger engine? | Notes |
|---|---|---|---|
| **CodeBuild, Lambda compute (ARM)** | Fastest; AWS says "optimized start-up", no queueing | ❌ no Docker, no root, no VPC, 15 min max | This is probably the "~2 s Firecracker" box you remember. It can't host a Dagger engine, but it **can be a thin Dagger client** using `--engine=ssh://warm-engine`. Cheapest: ARM 1 GB ≈ $0.0006/min (verify) |
| **CodeBuild, EC2 on-demand ARM** | Tens of seconds of provisioning; managed GH runner adds about 10–20 s to download the runner | ✅ privileged mode | Runs as a managed GH Actions runner (label `codebuild-<project>-${{ github.run_id }}-${{ github.run_attempt }}`). Billing rounds up per minute |
| **CodeBuild, reserved capacity fleet (ARM)** | Warm instances, no per-build provisioning | ✅ | Minimum billing period. Best place in AWS for a *persistent* Dagger cache on one machine |
| **Lambda MicroVMs** (new, ~Jun 22 2026) | Snapshot restore with near-instant start. One write-up: GitLab job pickup went from 2 min to ~4 s with dockerd already running in the snapshot | ✅ Docker if you enable `additionalOsCapabilities: ["ALL"]` | Firecracker with a pre-warmed snapshot: in principle **a snapshot with a running, pre-warmed Dagger engine**. Most promising new option for you, and the least proven. Up to 8 h lifetime. AWS docs cover a GitHub-workflow integration |

---

## 3. GitHub Actions changes in 2026
- Hosted runner prices dropped up to 39% on Jan 1, 2026. Linux 2-core: x64 $0.006/min, arm64 $0.005/min.
- A $0.002/min **self-hosted runner fee** was announced Dec 2025 for Mar 1, 2026, then **postponed** (not charged as of Nov 2026). It could return.
- Standard arm64 runners are free for **public** repos only. Private repos need paid larger runners.

## 4. Other tools

| Tool | What it is | Fit |
|---|---|---|
| **Depot CI** (launched Mar 24 2026; API/CLI GA Jun 2026) | A new CI engine that runs existing GHA YAML (`depot ci migrate workflows`). Can **run a workflow against your uncommitted local changes** on remote Depot compute. Durable cache disks, SSH debugging, Depot Metal | Strong if you keep YAML but want "test before push" and fast hardware. Execution is remote, not on your laptop |
| **Blacksmith / Namespace / Ubicloud / RunsOn / WarpBuild / Avrea** | Drop-in faster GH runners (`runs-on:` change). Vendor benchmarks claim roughly 1.1–2.6× over GH 2 vCPU. Ubicloud is cheapest; RunsOn runs in your own AWS account | Fastest win with no code change. Doesn't fix "YAML is hard to test" |
| **Earthly** | ⚠️ Maintenance mode. Earthly Cloud and Satellites shut down Jul 16 2025; the company moved to "Lunar" | Avoid for new work |
| **act** (already installed) / gitlab-ci-local | Run GHA or GitLab YAML locally in Docker | Partial fidelity only; useful as a control |
| **Taskfile/Make + Docker** | The low-tech option: the same `task ci` locally and in CI | Baseline to beat; no cross-machine cache |

## 5. Early take (before spikes)
1. **Dagger 1.0 beta with a persistent or remote engine** is the best match for "same locally as hosted, with a good cache". Its weak spot is a cold engine on ephemeral runners, which is exactly what the spikes should measure.
2. **Dagger Cloud Checks** removes GH runners entirely. Worth one spike to compare speed and cost against self-hosting.
3. On AWS, the interesting experiments are a **CodeBuild reserved ARM fleet with a persistent Dagger engine**, **CodeBuild Lambda as a thin client to a warm engine**, and the more experimental **Lambda MicroVM with a pre-warmed engine snapshot**.
4. Depot CI is the best alternative if the team would rather keep GHA YAML.

## Sources
- Dagger: [blog](https://dagger.io/blog/) · [changelog](https://dagger.io/changelog/) · [1.0 beta](https://dagger.io/blog/dagger-10-beta) · [Dagger for GitHub](https://dagger.io/blog/dagger-for-github) · [Dagger for GitLab](https://dagger.io/blog/dagger-for-gitlab) · [cache control](https://dagger.io/blog/cache-control-for-modules) · [remote execution](https://dagger.io/changelog/remote-execution) · [releases](https://github.com/dagger/dagger/releases) · [quickstart](https://docs.dagger.io/getting-started/quickstart/) · [remote cache bug #14657](https://github.com/dagger/dagger/issues/14657) · [dagger-kubernetes](https://github.com/disaster37/dagger-kubernetes) · [S3 cache exploration](https://github.com/zerobull-consulting/dagger/issues/1)
- AWS: [CodeBuild compute types](https://docs.aws.amazon.com/codebuild/latest/userguide/build-env-ref-compute-types.html) · [Lambda compute](https://docs.aws.amazon.com/codebuild/latest/userguide/lambda.html) · [reserved fleets](https://docs.aws.amazon.com/us_en/codebuild/latest/userguide/fleets.html) · [managed GHA runners](https://aws.amazon.com/about-aws/whats-new/2024/04/aws-codebuild-managed-github-action-runners) · [CodeBuild vs self-hosted](https://builder.aws.com/content/3KpWAIuljatHdHx5fj89B1kpU30/aws-codebuild-vs-self-hosted-github-actions-runners-lessons-from-scaling-cicd) · [Lambda MicroVMs launch](https://aws.amazon.com/blogs/compute/announcing-lambda-microvms-serverless-compute-environments-with-vm-level-isolation-and-near-instant-startup/) · [MicroVMs + GitHub workflows](https://docs.aws.amazon.com/it_it/lambda/latest/dg/microvms-integrations-github-workflows.html) · [GitLab runners on MicroVMs](https://builder.aws.com/content/3HMopuQnxMhQ2yCDS3U6iFJX1UY/serverless-gitlab-runners-on-aws-lambda-microvms-killing-our-idle-ci-cluster) · [GHA runners on MicroVMs](https://www.kartikeytripathi.in/blog/github-actions-runners-lambda-microvms)
- GitHub: [pricing changelog](https://github.blog/changelog/2025-12-16-coming-soon-simpler-pricing-and-a-better-experience-for-github-actions/) · [self-hosted fee status](https://northflank.com/blog/github-pricing-change-self-hosted-alternatives-github-actions) · [arm64 public repos GA](https://github.blog/changelog/2025-08-07-arm64-hosted-runners-for-public-repositories-are-now-generally-available/)
- Runners and alternatives: [runner benchmark Oct 2026](https://dev.to/josephvitko/github-actions-runners-ranked-by-speed-and-cost-per-job-october-2026-294g) · [RunsOn CPU benchmark](https://runs-on.com/benchmarks/github-actions-cpu-performance/) · [cheapest runners 2026](https://dev.to/nedomas/the-cheapest-github-actions-runners-in-2026-what-100000-minutes-cost-2mlc) · [Depot CI take](https://tenki.cloud/blog/depot-ci-vs-tenki-agentic-runners) · [Depot: local GHA runs](https://depot.dev/resources/guides/can-i-run-github-actions-workflows-locally-before-pushing) · [Earthly → Dagger migration / status](https://computingforgeeks.com/migrate-earthly-to-dagger-ci-cd/) · [3mdeb: Taskfile vs Dagger](https://blog.3mdeb.com/2026/2026-04-27-stop-rewriting-your-pipelines/)
