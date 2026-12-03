#!/usr/bin/env bash
# Memory used by the Dagger engine through a cold -> warm -> idle cycle, sampled every ~1 s.
#   cgroup_mb  = whole engine container (engine + the build containers it runs + page cache)
#   anon_mb    = cgroup anonymous memory (what can't be reclaimed: processes' heaps)
#   engine_mb  = RSS of the dagger-engine process alone (the "service overhead")
#   procs_mb   = RSS of every process in the container (engine + go/golangci-lint/... workloads)
# Also records the CLI's peak RSS per run (the client side, e.g. on a CI runner).
# Usage: spikes/local/mem.sh   -> results/mem-<ts>.csv (samples) + summary on stdout
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; cd "$ROOT"
export DAGGER_NO_UPDATE_CHECK=1
C=dagger-engine-v1.0.0-beta.31
TS=$(date +%Y%m%d-%H%M%S); OUT="results/mem-$TS.csv"; PHASE=$(mktemp)
echo "t_s,phase,cgroup_mb,anon_mb,file_mb,engine_mb,procs_mb" > "$OUT"

sample() {
  local t0; t0=$(date +%s)
  while :; do
    docker exec "$C" sh -c '
      awk "/^anon /{a=\$2} /^file /{f=\$2} END{printf \"%d,%d,\", a/1048576, f/1048576}" /sys/fs/cgroup/memory.stat
      c=$(cat /sys/fs/cgroup/memory.current)
      grep -H -E "^(Name|VmRSS)" /proc/[0-9]*/status 2>/dev/null | awk -v c="$c" -F"[:\t ]+" "
        /Name/{n[\$1]=\$3} /VmRSS/{r[\$1]=\$3}
        END{for(p in r){t+=r[p]; if(n[p]==\"dagger-engine\") e+=r[p]}; printf \"%d,%d,%d\n\", c/1048576, e/1024, t/1024}"
    ' 2>/dev/null | awk -F, -v t=$(( $(date +%s) - t0 )) -v ph="$(cat "$PHASE")" '{print t","ph","$3","$1","$2","$4","$5}' >> "$OUT" || true
    sleep 1
  done
}

phase() { echo "$1" > "$PHASE"; }
run() { # phase label, then dagger args
  phase "$1"; shift
  /usr/bin/time -l dagger "$@" >/dev/null 2>"results/mem-$TS-cli.log" || { echo "dagger failed"; tail -5 "results/mem-$TS-cli.log"; }
  echo "$(cat "$PHASE") cli_peak_rss_mb=$(awk '/maximum resident set size/{printf "%d", $1/1048576}' "results/mem-$TS-cli.log") secs=$(awk '/ real /{print $1}' "results/mem-$TS-cli.log")"
}

# fresh engine + empty cache
ids=$(docker ps -aq --filter name=dagger-engine); [ -n "$ids" ] && {
  vols=$(docker inspect $ids --format '{{range .Mounts}}{{if eq .Type "volume"}}{{.Name}} {{end}}{{end}}')
  docker rm -f $ids >/dev/null; [ -n "$vols" ] && docker volume rm $vols >/dev/null; }
trap 'kill $SP 2>/dev/null; git checkout -- internal/todo/store.go; rm -f "$PHASE"' EXIT

phase boot; dagger core version >/dev/null 2>&1    # starts the engine container
sample & SP=$!
phase idle-fresh; sleep 20
run cold check --progress=plain
phase idle-after-cold; sleep 30
printf '\n// mem %s\n' "$(date +%s)" >> internal/todo/store.go
run warm-change check --progress=plain
run warm-noop check --progress=plain
git checkout -- internal/todo/store.go
phase idle-after-warm; sleep 60
kill $SP

echo; echo "peak (max) and end-of-phase values, MB:"
python3 - "$OUT" <<'PY'
import csv,sys
rows=list(csv.DictReader(open(sys.argv[1])))
order=[]; d={}
for r in rows:
    p=r['phase']; d.setdefault(p,[]).append(r)
    if p not in order: order.append(p)
k=['cgroup_mb','anon_mb','engine_mb','procs_mb']
print(f"{'phase':16}"+''.join(f"{x+' max':>15}" for x in k)+f"{'engine last':>13}")
for p in order:
    rs=d[p]; print(f"{p:16}"+''.join(f"{max(int(r[x]) for r in rs):>15}" for x in k)+f"{int(rs[-1]['engine_mb']):>13}")
PY
echo "samples: $OUT"
