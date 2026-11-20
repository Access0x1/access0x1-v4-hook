#!/usr/bin/env bash
# The gas of every paid path (test/Mandate.gas.t.sol, each call its own transaction) at two optimizer settings.
#   bash script/gas.sh 20 1000000
# Each setting builds into .forge/gas/<runs>; the committed snapshots/mandate.json is the one at foundry.toml's setting.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
mkdir -p .forge/gas
for runs in "$@"; do
  out=".forge/gas/$runs"
  rm -f snapshots/mandate.json
  FOUNDRY_OPTIMIZER_RUNS="$runs" FOUNDRY_OUT="$out/out" FOUNDRY_CACHE_PATH="$out/cache" \
    nice -n 10 forge test --match-contract MandateGasTest --isolate > "$out.log" 2>&1 || { echo "runs $runs: failed"; tail -30 "$out.log"; exit 1; }
  cp snapshots/mandate.json "$out.json"
done
git checkout -q -- snapshots/mandate.json 2>/dev/null || true
python3 - "$@" <<'PY'
import json, sys
runs = sys.argv[1:]
data = [json.load(open(f".forge/gas/{r}.json")) for r in runs]
print(f"{'path':22}" + "".join(f"{'runs ' + r:>16}" for r in runs) + (f"{'change':>10}" if len(runs) == 2 else ""))
for k in data[0]:
    vals = [int(d[k]) for d in data]
    line = f"{k:22}" + "".join(f"{v:16,}" for v in vals)
    if len(vals) == 2:
        line += f"{vals[1] - vals[0]:+10,}"
    print(line)
PY
