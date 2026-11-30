#!/usr/bin/env bash
# The Safe's stock batch, proven before anyone signs it: plan it (script/stocks.py), send it on a fork of Robinhood Chain and put
# a $20 swap through every route it pins (test/fork/RobinhoodStocks.fork.t.sol). A pool that refuses the swap is written to
# deployments/4663.refused.json and the batch is planned again without it, until every route takes the swap or a coin has no
# pool left (it is then listed with no route). Nothing signs or sends: the fork is local.
# Usage: bash script/stocks-prove.sh
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
export ROBINHOOD_RPC="${ROBINHOOD_RPC:-https://rpc.mainnet.chain.robinhood.com}"
LOG="${TMPDIR:-/tmp}/stocks-prove.log"
for round in $(seq 1 20); do
  python3 script/stocks.py | tail -1
  if forge test --match-path test/fork/RobinhoodStocks.fork.t.sol --match-test everyRoute -vv > "$LOG" 2>&1; then
    echo "round $round: every route takes a \$20 swap"; exit 0
  fi
  new="$(grep -oE 'REFUSED 0x[0-9a-f]{64}' "$LOG" | awk '{print $2}' | sort -u)"
  [ -n "$new" ] || { echo "round $round: the fork test failed for another reason, see $LOG"; exit 1; }
  python3 - "$new" <<'PY'
import json, os, sys
p = "deployments/4663.refused.json"
old = set(json.load(open(p))) if os.path.exists(p) else set()
new = set(sys.argv[1].split())
json.dump(sorted(old | new), open(p, "w"), indent=1); open(p, "a").write("\n")
print(f"{len(new - old)} pools refused this round, {len(old | new)} in all")
PY
done
echo "twenty rounds and still refused: see $LOG"; exit 1
