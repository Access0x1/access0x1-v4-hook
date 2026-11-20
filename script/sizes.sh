#!/usr/bin/env bash
# Contract sizes at several optimizer settings, so `optimizer_runs` is the highest that keeps every deployed contract
# under EIP-170 (24,576 bytes runtime, 49,152 initcode). Builds into .forge/sizes/<runs> and leaves the normal build alone.
#   bash script/sizes.sh 20 200 1000 10000 1000000
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
for runs in "${@:-20}"; do
  out=".forge/sizes/$runs"
  FOUNDRY_OPTIMIZER_RUNS="$runs" FOUNDRY_OUT="$out/out" FOUNDRY_CACHE_PATH="$out/cache" \
    nice -n 10 forge build --skip test --skip script > "$out.log" 2> "$out.err" || { echo "runs $runs: build failed"; cat "$out.err"; exit 1; }
  echo "== runs $runs"; python3 script/sizes.py "$out/out" || echo "runs $runs: over the limit"
done
