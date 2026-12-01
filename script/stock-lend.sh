#!/usr/bin/env bash
# StockLend and its LenderPot on ROBINHOOD CHAIN (4663): a holder brings a stock into its Mandate pool and borrows the dollar half
# from lenders; a tenth of the interest goes to the LenderPot (nine tenths to the owners, one tenth to World ID humans who stake).
#
#   bash script/stock-lend.sh check       sends nothing: the StockLend fork proofs at the live head (bring, swap, a week, exit; a 45% fall
#                                         and a close; a 70% fall and an under-water close written off; lend any coin through the gate's route), the node's gas for both creations, and
#                                         the verification payload recompiled to the build with a one-byte control
#   bash script/stock-lend.sh rehearse    sends nothing: check, then the deploy itself on a local anvil fork at the head with the REAL
#                                         arguments, from the deployer at its live nonce; read back; writes .forge/stock-lend-rehearsed.json
#                                         (nonce, the three addresses, gas, commit), which live requires
#   bash script/stock-lend.sh live        SENDS three creations (StockLend, LenderPot, RateFeed for syrupUSDG) from the keystore ACCOUNT; refuses
#                                         unless the rehearsal matches this commit and the nonce; reads all three back; writes "stockLend"
#                                         into deployments/4663.mandate.json; verifies all three on Sourcify AND Blockscout in the same run
#   bash script/stock-lend.sh verify      sends nothing: Sourcify and Blockscout again for the recorded pair (safe to repeat)
#   bash script/stock-lend.sh read        sends nothing: reads the recorded pair back from the chain
#
# The gate, the World ID check and the owners come from the record; USDG and TSLA are the chain's own tokens (as in robinhood.sh).
# Reads and forks go to Alchemy (~/Desktop/claude/fleet/scripts/alchemy-rpc.sh 4663; the keyed URL is never printed); the send goes
# to Robinhood Chain's public node. One heavy job at a time: each forge run waits for /tmp/claude-502/heavy.lock.
# If live stops part way, do not run it again: paste the output.
set -euo pipefail
self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
cd "$(dirname "$self")/.."
mkdir -p .forge

MODE="${1:-}"
ID=4663
ACCOUNT="${ACCOUNT:-default}"
DEPLOYER=0xA121e1eF31BbF0826aa67dc01e7977e80Af58D73
OWNER_B=0x19E56831a10d43CfF5d77f886c799C6b916da7Ae
PUBLIC_RPC=https://rpc.mainnet.chain.robinhood.com
USDG=0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168
STOCK=0x322F0929c4625eD5bAd873c95208D54E1c003b2d   # TSLA: its print limit sets maxAge (every listed stock has the same limit)
SYRUP_RATE=0xDd194C66aDcb422F188a04434e4824D70c151cF0   # Chainlink "syrupUSDG / USDG Exchange Rate" (the deploy checks its description)
RECORD=deployments/4663.mandate.json
REHEARSED=.forge/stock-lend-rehearsed.json
BROADCAST=broadcast/StockLendDeploy.s.sol/4663/run-latest.json
LOCK=/tmp/claude-502/heavy.lock
ALCHEMY=~/Desktop/claude/fleet/scripts/alchemy-rpc.sh

stop() { echo "STOP: $*" >&2; exit 1; }
lower() { tr '[:upper:]' '[:lower:]'; }
locked() { mkdir -p "$(dirname "$LOCK")"; lockf -k "$LOCK" "$@"; }
redact() { if [ -n "${READ_RPC:-}" ] && [ "$READ_RPC" != "$PUBLIC_RPC" ]; then sed "s#${READ_RPC}#<alchemy>#g"; else cat; fi; }

if [ "$MODE" = live ] || [ "$MODE" = read ] || [ "$MODE" = verify ]; then READ_RPC="${READ_RPC_URL:-$PUBLIC_RPC}"
else READ_RPC="${READ_RPC_URL:-$(bash "$ALCHEMY" $ID)}"; fi
RPC="${RPC_URL:-$PUBLIC_RPC}"
[ "$(cast chain-id --rpc-url "$READ_RPC")" = "$ID" ] || stop "the read node is not chain $ID"
[ -f "$RECORD" ] || stop "no $RECORD"

eval "$(python3 - "$RECORD" <<'EOF'
import json, sys
r = json.load(open(sys.argv[1]))
print(f'GATE={r["gate"]} HUMAN={r["human"]["humanCheck"]} SAFE={r["safe"]}')
EOF
)"
export GATE USDG STOCK HUMAN SYRUP_RATE
export OWNER_A="$DEPLOYER" OWNER_B

what_ships() { git status --porcelain -- src script/StockLendDeploy.s.sol test/fork/StockLend.fork.t.sol; }

# The constructor arguments of each, at the addresses the deployer's nonce gives (n: StockLend, n + 1: LenderPot).
max_age() { echo $(( $(cast call "$GATE" 'coins(address)(address,uint8,uint8,bool,uint40,uint32)' "$STOCK" --rpc-url "$READ_RPC" | tail -1 | awk '{print $1}') + 3600 )); }
lend_args() {  # <pot address> <maxAge>
  cast abi-encode 'constructor(address,address,uint256,uint256,uint256,uint256,uint256,uint256,uint256,address)' \
    "$GATE" "$USDG" 6000 8000 500 200 1800 "$2" 1000 "$1"
}
pot_args() {  # <lend address>
  cast abi-encode 'constructor(address,address,address[],uint16[])' "$1" "$HUMAN" "[$DEPLOYER,$OWNER_B]" "[4500,4500]"
}

check() {
  [ -z "$(what_ships)" ] || stop "uncommitted changes in what gets deployed"
  ROBINHOOD_RPC="$READ_RPC" locked forge test --match-path test/fork/StockLend.fork.t.sol -vv 2>&1 | redact > .forge/stock-lend-check.out \
    || { tail -30 .forge/stock-lend-check.out; stop "the fork proofs failed"; }
  [ "$(grep -c '\[PASS\]' .forge/stock-lend-check.out)" -ge 4 ] || stop "the fork proofs did not all run (is the fork node reachable?)"
  echo "ok   fork of $ID at its head: $(grep -c '\[PASS\]' .forge/stock-lend-check.out) StockLend proofs pass (bring and exit, a fall and a close, an under-water close written off, lend any coin)"
  node_gas
  verify_payload
}

# What the NODE says each creation costs (tx-handoff BINDING 2026-10-06). The pot's creation needs StockLend's code on chain, so it
# is asked of the node with a stand-in vault that holds code (the gate): the gas does not depend on which ERC-20 the vault is.
node_gas() {
  local n lend_at pot_at age code
  n="$(cast nonce "$DEPLOYER" --rpc-url "$READ_RPC")"
  lend_at="$(cast compute-address "$DEPLOYER" --nonce "$n" | awk '{print $NF}')"
  pot_at="$(cast compute-address "$DEPLOYER" --nonce $((n + 1)) | awk '{print $NF}')"
  age="$(max_age)"
  code="$(forge inspect src/helpers/StockLend.sol:StockLend bytecode)"
  GAS_LEND="$(cast estimate --from "$DEPLOYER" --rpc-url "$READ_RPC" --create "${code}$(lend_args "$pot_at" "$age" | cut -c3-)" 2>&1 | redact)" \
    || stop "the node refused to estimate StockLend's creation: $GAS_LEND"
  [[ "$GAS_LEND" =~ ^[0-9]+$ ]] || stop "the node's estimate is not a number: $GAS_LEND"
  echo "ok   the node's estimate: StockLend $GAS_LEND gas (maxAge $age s, LenderPot at $pot_at)"
}

# The verification payloads recompiled here before anything is sent (tx-handoff BINDING 2026-11-09).
verify_payload() {
  local solc="$HOME/Library/Application Support/svm/0.8.38/solc-0.8.38"
  [ -x "$solc" ] || solc="$HOME/.svm/0.8.38/solc-0.8.38"
  [ -x "$solc" ] || stop "no solc 0.8.38 (the pinned compiler) to recompile the payload with"
  forge verify-contract 0x000000000000000000000000000000000000dEaD src/helpers/StockLend.sol:StockLend --chain $ID \
    --show-standard-json-input > .forge/stock-lend-payload.json 2>/dev/null || stop "could not build StockLend's verification payload"
  forge verify-contract 0x000000000000000000000000000000000000dEaD src/helpers/LenderPot.sol:LenderPot --chain $ID \
    --show-standard-json-input > .forge/lender-pot-payload.json 2>/dev/null || stop "could not build LenderPot's verification payload"
  forge verify-contract 0x000000000000000000000000000000000000dEaD src/helpers/RateFeed.sol:RateFeed --chain $ID \
    --show-standard-json-input > .forge/rate-feed-payload.json 2>/dev/null || stop "could not build RateFeed's verification payload"
  python3 - "$solc" <<'EOF'
import json, subprocess, sys, copy
solc = sys.argv[1]
def runtime(inp, path, name):
    inp = copy.deepcopy(inp)
    inp["settings"]["outputSelection"] = {path: {name: ["evm.deployedBytecode.object"]}}
    out = json.loads(subprocess.run([solc, "--standard-json"], input=json.dumps(inp), capture_output=True, text=True).stdout)
    return out["contracts"][path][name]["evm"]["deployedBytecode"]["object"]
for name, payload, swap in (("StockLend", ".forge/stock-lend-payload.json", ("VIRTUAL = 1e6", "VIRTUAL = 1e7")),
                            ("LenderPot", ".forge/lender-pot-payload.json", ("STREAM = 7 days", "STREAM = 8 days")),
                            ("RateFeed", ".forge/rate-feed-payload.json", ("rAt < dAt ? rAt : dAt", "rAt <= dAt ? rAt : dAt"))):
    path = f"src/helpers/{name}.sol"
    p = json.load(open(payload))
    built = json.load(open(f".forge/out/{name}.sol/{name}.json"))["deployedBytecode"]["object"].removeprefix("0x")
    if runtime(p, path, name) != built:
        sys.exit(f"STOP: {name}'s verification payload does not compile to the build's runtime code")
    bad = copy.deepcopy(p)
    src = bad["sources"][path]["content"]
    if swap[0] not in src:
        sys.exit(f"STOP: {name}'s one-byte control found no '{swap[0]}' to change")
    bad["sources"][path]["content"] = src.replace(swap[0], swap[1], 1)
    if runtime(bad, path, name) == built:
        sys.exit(f"STOP: {name}'s one-byte control compiled to the same code: the comparison proves nothing")
    print(f"ok   {name}: the verification payload compiles to the build's runtime code ({len(built) // 2} bytes); a one-byte change does not")
EOF
}

read_back() {  # <lend> <pot> <rateFeed> <rpc>
  local lend="$1" pot="$2" feed="$3" rpc="$4"
  [ "$(cast call "$lend" 'gate()(address)' --rpc-url "$rpc" | lower)" = "$(echo "$GATE" | lower)" ] || stop "$lend: gate() is not $GATE"
  [ "$(cast call "$lend" 'usdg()(address)' --rpc-url "$rpc" | lower)" = "$(echo "$USDG" | lower)" ] || stop "$lend: usdg() is not USDG"
  [ "$(cast call "$lend" 'feeTo()(address)' --rpc-url "$rpc" | lower)" = "$(echo "$pot" | lower)" ] || stop "$lend: feeTo() is not the pot $pot"
  [ "$(cast call "$lend" 'openBps()(uint256)' --rpc-url "$rpc")" = 6000 ] || stop "$lend: openBps() is not 6000"
  [ "$(cast call "$lend" 'liqBps()(uint256)' --rpc-url "$rpc")" = 8000 ] || stop "$lend: liqBps() is not 8000"
  [ "$(cast call "$lend" 'feeBps()(uint256)' --rpc-url "$rpc")" = 1000 ] || stop "$lend: feeBps() is not 1000"
  [ "$(cast call "$pot" 'vault()(address)' --rpc-url "$rpc" | lower)" = "$(echo "$lend" | lower)" ] || stop "$pot: vault() is not StockLend"
  [ "$(cast call "$pot" 'human()(address)' --rpc-url "$rpc" | lower)" = "$(echo "$HUMAN" | lower)" ] || stop "$pot: human() is not $HUMAN"
  echo "ok   StockLend $lend: gate $GATE, USDG, open 6000, close 8000, fee 1000 to $pot, maxAge $(cast call "$lend" 'maxAge()(uint256)' --rpc-url "$rpc" | awk '{print $1}')"
  echo "ok   LenderPot $pot: vault StockLend, human $HUMAN, owners $DEPLOYER and $OWNER_B (4500 each)"
  [ "$(cast call "$feed" 'rate()(address)' --rpc-url "$rpc" | lower)" = "$(echo "$SYRUP_RATE" | lower)" ] || stop "$feed: rate() is not $SYRUP_RATE"
  echo "ok   RateFeed $feed: syrupUSDG at $(cast call "$feed" 'latestRoundData()(uint80,int256,uint256,uint256,uint80)' --rpc-url "$rpc" | sed -n 2p | awk '{print $1}') (8 decimals), Chainlink's rate times the gate's USDG feed"
}

nonce_both() {
  local l p
  l="$(cast nonce "$DEPLOYER" --rpc-url "$1" --block latest)"; p="$(cast nonce "$DEPLOYER" --rpc-url "$1" --block pending)"
  [ "$l" = "$p" ] || stop "the deployer's nonce: latest $l, pending $p (a send is waiting; let it land first)"
  echo "$l"
}

ceiling_ok() {  # <gas> <rpc whose balance is read>; the price is always the live chain's (a local anvil fork prices at 1 gwei)
  local price bal
  price="$(cast gas-price --rpc-url "$PUBLIC_RPC")"; bal="$(cast balance "$DEPLOYER" --rpc-url "$2")"
  CEILING="$(python3 -c "import sys;print(int(sys.argv[1]) * 2 * int(sys.argv[2]))" "$1" "$price")"
  echo "ok   spend ceiling $(cast from-wei "$CEILING") ETH ($1 gas at 2 x $(cast from-wei "$price" gwei) gwei); the deployer holds $(cast from-wei "$bal") ETH"
  [ "$(python3 -c "import sys;print(int(int(sys.argv[1]) >= int(sys.argv[2])))" "$bal" "$CEILING")" = 1 ] \
    || stop "the deployer holds $(cast from-wei "$bal") ETH; the ceiling is $(cast from-wei "$CEILING") ETH"
}

deploy() {  # <rpc> <extra forge args...>; prints the two addresses
  local rpc="$1"; shift
  locked forge script script/StockLendDeploy.s.sol --rpc-url "$rpc" --sender "$DEPLOYER" --broadcast --slow \
    --gas-estimate-multiplier 200 -vv "$@"
}

rehearse() {
  check
  local port=8563 local_rpc nonce lend pot feed block commit used
  nonce="$(nonce_both "$READ_RPC")"
  anvil --fork-url "$READ_RPC" --port "$port" --auto-impersonate --silent --gas-price "$(cast gas-price --rpc-url "$PUBLIC_RPC")" --base-fee 0 --compute-units-per-second 300 & apid=$!
  trap 'kill $apid 2>/dev/null || true; rm -rf broadcast/local/StockLendDeploy.s.sol .forge/cache/local-sl' EXIT
  local_rpc="http://127.0.0.1:$port"
  for _ in $(seq 1 60); do cast chain-id --rpc-url "$local_rpc" >/dev/null 2>&1 && break; sleep 0.5; done
  case "$(cast rpc web3_clientVersion --rpc-url "$local_rpc")" in *anvil*) ;; *) stop "the local node is not anvil";; esac
  [ "$(cast chain-id --rpc-url "$local_rpc")" = $ID ] || stop "the fork is not chain $ID"
  block="$(cast block-number --rpc-url "$local_rpc")"
  ceiling_ok "$((GAS_LEND * 4))" "$local_rpc"
  FOUNDRY_BROADCAST=broadcast/local FOUNDRY_CACHE_PATH=.forge/cache/local-sl deploy "$local_rpc" --unlocked \
    > .forge/stock-lend-rehearse.out 2>&1 || { tail -30 .forge/stock-lend-rehearse.out; stop "the deploy failed on the fork"; }
  lend="$(grep -Eo 'stockLend 0x[0-9a-fA-F]{40}' .forge/stock-lend-rehearse.out | awk '{print $2}' | tail -1)"
  pot="$(grep -Eo 'lenderPot 0x[0-9a-fA-F]{40}' .forge/stock-lend-rehearse.out | awk '{print $2}' | tail -1)"
  feed="$(grep -Eo 'rateFeed 0x[0-9a-fA-F]{40}' .forge/stock-lend-rehearse.out | awk '{print $2}' | tail -1)"
  [ -n "$lend" ] && [ -n "$pot" ] && [ -n "$feed" ] || stop "no addresses in the fork deploy's output"
  [ "$(echo "$lend" | lower)" = "$(cast compute-address "$DEPLOYER" --nonce "$nonce" | awk '{print $NF}' | lower)" ] || stop "StockLend is not at nonce $nonce's address"
  [ "$(echo "$pot" | lower)" = "$(cast compute-address "$DEPLOYER" --nonce $((nonce + 1)) | awk '{print $NF}' | lower)" ] || stop "LenderPot is not at nonce $((nonce + 1))'s address"
  [ "$(echo "$feed" | lower)" = "$(cast compute-address "$DEPLOYER" --nonce $((nonce + 2)) | awk '{print $NF}' | lower)" ] || stop "RateFeed is not at nonce $((nonce + 2))'s address"
  read_back "$lend" "$pot" "$feed" "$local_rpc"
  [ "$(cast nonce "$DEPLOYER" --rpc-url "$local_rpc")" = "$((nonce + 3))" ] || stop "the deployer's nonce on the fork did not move by exactly three"
  used="$(python3 -c "import json;r=json.load(open('broadcast/local/StockLendDeploy.s.sol/$ID/run-latest.json'));print(sum(int(x['gasUsed'],16) for x in r['receipts']))")"
  commit="$(git rev-parse --short HEAD)"
  python3 - "$REHEARSED" "$nonce" "$lend" "$pot" "$used" "$GAS_LEND" "$commit" "$block" "$feed" <<'EOF'
import json, sys
f, nonce, lend, pot, used, node, commit, block, feed = sys.argv[1:10]
json.dump({"chainId": 4663, "nonce": int(nonce), "stockLend": lend, "lenderPot": pot, "rateFeed": feed, "gasUsed": int(used), "nodeGasStockLend": int(node),
           "commit": commit, "forkBlock": int(block)}, open(f, "w"), indent=2)
EOF
  echo "ok   rehearsed on a fork of Robinhood Chain at block $block: StockLend $lend (nonce $nonce), LenderPot $pot, RateFeed $feed, gas used $used"
  echo "ok   wrote $REHEARSED; live sends these exact creations and refuses if the nonce or the commit moved"
}

record() {  # <lend> <pot> <rateFeed>
  python3 - "$RECORD" "$1" "$2" "$BROADCAST" "$3" <<'EOF'
import json, sys, subprocess
rec_path, lend, pot, bc, feed = sys.argv[1:6]
man = json.loads(subprocess.run(["python3", "script/utils/explorer_verify.py", "manifest", bc, "4663"], capture_output=True, text=True, check=True).stdout)
text = open(rec_path).read()
d = json.loads(text)
d["stockLend"] = {"stockLend": lend, "lenderPot": pot, "rateFeed": feed, "contracts": man["contracts"]}
open(rec_path, "w").write(json.dumps(d, indent=2) + ("\n" if text.endswith("\n") else ""))
print(f"ok   stockLend {lend} and lenderPot {pot} written to {rec_path}")
EOF
  python3 -c "import json;print(json.dumps({'contracts': json.load(open('$RECORD'))['stockLend']['contracts']}, indent=2))" > .forge/stock-lend-contracts.json
}

verify_both() {
  python3 -c "import json;print(json.dumps({'contracts': json.load(open('$RECORD'))['stockLend']['contracts']}, indent=2))" > .forge/stock-lend-contracts.json
  python3 script/utils/explorer_verify.py sourcify .forge/stock-lend-contracts.json $ID "${VERIFY_MINUTES:-30}" \
    || stop "Sourcify does not read both back verified yet; the contracts are live. Resume: bash script/stock-lend.sh verify"
  python3 script/utils/explorer_verify.py verify .forge/stock-lend-contracts.json $ID "${VERIFY_MINUTES:-30}" \
    || stop "Blockscout does not read both back verified yet; the contracts are live. Resume: bash script/stock-lend.sh verify"
  echo "ok   both verified on Sourcify and Blockscout"
}

live() {
  [ "$(cast chain-id --rpc-url "$RPC")" = $ID ] || stop "the send endpoint is not chain $ID"
  [ -z "$(python3 -c "import json;print(json.load(open('$RECORD')).get('stockLend') or '')")" ] || stop "$RECORD already names a stockLend"
  [ -z "$(what_ships)" ] || stop "uncommitted changes in what gets deployed"
  [ -f "$REHEARSED" ] || stop "no rehearsal: run  bash script/stock-lend.sh rehearse  first"
  local nonce r_nonce r_commit r_lend r_pot r_node lend pot feed
  r_nonce="$(python3 -c "import json;print(json.load(open('$REHEARSED'))['nonce'])")"
  r_commit="$(python3 -c "import json;print(json.load(open('$REHEARSED'))['commit'])")"
  r_lend="$(python3 -c "import json;print(json.load(open('$REHEARSED'))['stockLend'])")"
  r_pot="$(python3 -c "import json;print(json.load(open('$REHEARSED'))['lenderPot'])")"
  r_node="$(python3 -c "import json;print(json.load(open('$REHEARSED'))['nodeGasStockLend'])")"
  nonce="$(nonce_both "$RPC")"
  [ "$nonce" = "$r_nonce" ] || stop "the deployer's nonce is $nonce; the rehearsal was at $r_nonce. Rehearse again: bash script/stock-lend.sh rehearse"
  git diff --quiet "$r_commit" HEAD -- src script/StockLendDeploy.s.sol || stop "what gets deployed changed since the rehearsal at $r_commit: rehearse again"
  [ -z "$(cast code "$r_lend" --rpc-url "$RPC" | sed 's/^0x$//')" ] || stop "code is already at $r_lend"
  ceiling_ok "$((r_node * 4))" "$RPC"
  echo "plan three creations from $DEPLOYER on Robinhood Chain: StockLend at $r_lend (nonce $nonce), LenderPot at $r_pot (nonce $((nonce + 1))), RateFeed (nonce $((nonce + 2)))"
  echo "     gate $GATE, USDG, open 6000, close 8000, bonus 500, rate 200 + 1800, fee 1000 to the pot; pot: human $HUMAN, owners 4500 + 4500"
  [ -t 0 ] || stop "live needs a terminal"
  printf 'Type SEND to deploy StockLend, LenderPot and RateFeed from %s on Robinhood Chain: ' "$DEPLOYER"; read -r word; [ "$word" = SEND ] || stop "not sent"
  deploy "$RPC" --account "$ACCOUNT" --chain $ID > .forge/stock-lend-live.out 2>&1 \
    || { tail -20 .forge/stock-lend-live.out; stop "the deploy stopped: paste this output, do not run it again"; }
  lend="$(grep -Eo 'stockLend 0x[0-9a-fA-F]{40}' .forge/stock-lend-live.out | awk '{print $2}' | tail -1)"
  pot="$(grep -Eo 'lenderPot 0x[0-9a-fA-F]{40}' .forge/stock-lend-live.out | awk '{print $2}' | tail -1)"
  feed="$(grep -Eo 'rateFeed 0x[0-9a-fA-F]{40}' .forge/stock-lend-live.out | awk '{print $2}' | tail -1)"
  [ -n "$lend" ] && [ -n "$pot" ] && [ -n "$feed" ] || stop "no addresses in the deploy output: paste .forge/stock-lend-live.out"
  [ "$(echo "$lend" | lower)" = "$(echo "$r_lend" | lower)" ] || echo "NOTE StockLend $lend differs from the rehearsal's $r_lend: paste this output"
  for _ in $(seq 1 60); do [ -n "$(cast code "$feed" --rpc-url "$READ_RPC" 2>/dev/null | sed 's/^0x$//')" ] && break; sleep 2; done
  read_back "$lend" "$pot" "$feed" "$READ_RPC"
  record "$lend" "$pot" "$feed"
  verify_both
  echo "DONE StockLend $lend, LenderPot $pot and RateFeed $feed on Robinhood Chain, verified on Sourcify and Blockscout. Commit $RECORD."
}

case "$MODE" in
  check) check ;;
  rehearse) rehearse ;;
  live) live ;;
  verify) [ -n "$(python3 -c "import json;print(json.load(open('$RECORD')).get('stockLend') or '')")" ] || stop "the record names no stockLend yet"; verify_both ;;
  read)
    lend="$(python3 -c "import json;print((json.load(open('$RECORD')).get('stockLend') or {}).get('stockLend') or '')")"
    pot="$(python3 -c "import json;print((json.load(open('$RECORD')).get('stockLend') or {}).get('lenderPot') or '')")"
    feed="$(python3 -c "import json;print((json.load(open('$RECORD')).get('stockLend') or {}).get('rateFeed') or '')")"
    [ -n "$lend" ] || stop "the record names no stockLend yet"
    read_back "$lend" "$pot" "$feed" "$READ_RPC" ;;
  *) sed -n '2,20p' "$self"; exit 1 ;;
esac
