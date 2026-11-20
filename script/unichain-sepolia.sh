#!/usr/bin/env bash
# The Mandate hook and one pool on Unichain Sepolia (chain 1301), for the pages at access0x1.com/hook.
#
#   bash script/unichain-sepolia.sh check        sends nothing: chain, nonce, balance, then the whole life on a local fork
#   bash script/unichain-sepolia.sh live kit     SENDS stage 1 (14 transactions) and verifies every contract on Uniscan
#   (wait 10 minutes: the price source's public wait)
#   bash script/unichain-sepolia.sh live pool    SENDS stage 2 (4 transactions): open the pool and seed it
#   bash script/unichain-sepolia.sh read         sends nothing: reads the deployment back from the chain
#
# The deployer is the keystore account ACCOUNT (default "default", 0xA121...8D73). Each live stage refuses unless the deployer's
# nonce, latest AND pending, is the one the stage was rehearsed at, needs a terminal, the typed word SEND, then the keystore password.
# If a live stage stops part way, do not run it again: paste the output.
set -euo pipefail
self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
cd "$(dirname "$self")/.."

RPC="${RPC_URL:-https://sepolia.unichain.org}"
ACCOUNT="${ACCOUNT:-default}"
DEPLOYER=0xA121e1eF31BbF0826aa67dc01e7977e80Af58D73
NONCE_KIT=183   # stage 1 uses 183..196 (165..182 went to the superseded test send of 11-20, hook 0x8402...68C8)
NONCE_POOL=197  # stage 2 uses 197..200
NONCE_END=201
SCRIPT=script/UnichainSepoliaPool.s.sol:UnichainSepoliaPool
# forge 1.8.3 sends chain 1301 to the old api-sepolia.uniscan.xyz/api, which answers an HTML error page (its key probe then prints
# "inconclusive"); Etherscan v2 serves 1301 with the same key (measured 2026-11-20: getabi -> "Contract source code not verified")
VERIFIER_URL="https://api.etherscan.io/v2/api?chainid=1301"
STATE=deployments/1301.mandate.json
KIT_RECORD=broadcast/UnichainSepoliaPool.s.sol/1301/kit-latest.json
POOL_RECORD=broadcast/UnichainSepoliaPool.s.sol/1301/pool-latest.json
# What the rehearsal predicted from nonce 183 (code c006dca, packed storage, runs 1,000,000). A live run that lands anywhere else stops the read.
EXPECT_SOURCE=0xa9C3AaA0bca5f894bD5099Ef0308E28881C21186
EXPECT_HOOK=0xAd281312445679356e73C34De46e36Bf77f628c8
EXPECT_TETH=0xC65975cbF84CF63541F9A512dB88dE6D03b3e2b1
EXPECT_TUSDC=0xd3363D7417921a8dc96C1f5a89405a0C87a3DDAE

stop() { echo "STOP: $*" >&2; exit 1; }
lower() { tr '[:upper:]' '[:lower:]'; }

# forge builds the files on disk, not the commit: a send from a half-edited tree is what the 11-20 test send was
clean() {
  local dirty
  dirty="$(git status --porcelain -- src script/UnichainSepoliaPool.s.sol foundry.toml foundry.lock lib)"
  [ -z "$dirty" ] || stop "uncommitted changes in what gets deployed:
$dirty"
  echo "ok   src, the deploy script and foundry.toml are committed ($(git rev-parse --short HEAD))"
}

guard() {
  local want="$1"
  [ "$(cast chain-id --rpc-url "$RPC")" = 1301 ] || stop "the RPC is not Unichain Sepolia"
  local latest pending
  latest="$(cast nonce "$DEPLOYER" --rpc-url "$RPC")"
  pending="$(cast nonce "$DEPLOYER" --block pending --rpc-url "$RPC")"
  [ "$latest" = "$want" ] && [ "$pending" = "$want" ] || stop "deployer nonce is latest $latest / pending $pending, this stage was rehearsed at $want"
  echo "ok   chain 1301, deployer $DEPLOYER nonce $latest (latest and pending), balance $(cast balance --ether "$DEPLOYER" --rpc-url "$RPC") ETH"
}

confirm() {
  [ -t 0 ] || stop "a live stage needs a terminal"
  printf 'Type SEND to send %s from %s on Unichain Sepolia: ' "$1" "$DEPLOYER"
  read -r word
  [ "$word" = SEND ] || stop "not sent"
}

etherscan_key() {
  local f="${ENV_FILE:-$HOME/.config/estate/etherscan.env}"
  [ -f "$f" ] || stop "no Etherscan key file at $f (verification runs in the same command)"
  set -a; . "$f"; set +a
  [ -n "${ETHERSCAN_API_KEY:-}" ] || stop "ETHERSCAN_API_KEY is empty in $f"
}

# the public half of forge's record, kept in the repo (never the RPC URL, never anything from the cache)
write_state() {
  python3 - "$KIT_RECORD" "$STATE" "${POOL_RECORD}" <<'PY'
import json, os, sys
kit_path, state_path, pool_path = sys.argv[1:4]
kit = json.load(open(kit_path))
r = kit["returns"]
state = {"chainId": 1301, "deployer": kit["transactions"][0]["transaction"]["from"],
         "source": r["source"]["value"], "hook": r["hook"]["value"], "tETH": r["eth"]["value"], "tUSDC": r["usdc"]["value"],
         "libraries": kit.get("libraries", []),
         "kitTransactions": [{"hash": t["hash"], "contract": t.get("contractName"), "address": t.get("contractAddress")} for t in kit["transactions"]]}
if os.path.exists(pool_path):
    pool = json.load(open(pool_path))
    # only a pool record that calls THIS hook: an older run's record must never be written in as this one's pool
    if not any((t["transaction"].get("to") or "").lower() == state["hook"].lower() for t in pool["transactions"]):
        json.dump(state, open(state_path, "w"), indent=2); print("wrote", state_path, "(the pool record is for another hook: left out)"); sys.exit(0)
    state["poolId"] = pool["returns"]["id"]["value"]
    state["poolTransactions"] = [t["hash"] for t in pool["transactions"]]
json.dump(state, open(state_path, "w"), indent=2)
print("wrote", state_path)
PY
}

case "${1:-}" in
  check)
    clean
    guard "$NONCE_KIT"
    bash script/analyze.sh || stop "the analysis gate is not clean"
    forge build >/dev/null
    port=8547
    anvil --fork-url "$RPC" --port "$port" --auto-impersonate --silent & apid=$!
    trap 'kill $apid 2>/dev/null || true' EXIT
    for _ in $(seq 1 40); do cast chain-id --rpc-url "http://127.0.0.1:$port" >/dev/null 2>&1 && break; sleep 0.5; done
    local_rpc="http://127.0.0.1:$port"
    case "$(cast rpc web3_clientVersion --rpc-url "$local_rpc")" in *anvil*) ;; *) stop "the local node is not anvil";; esac
    export FOUNDRY_BROADCAST=broadcast/local FOUNDRY_CACHE_PATH=.forge/cache/local   # a rehearsal never writes into the live records
    out="$(forge script "$SCRIPT" --sig 'kit()' --rpc-url "$local_rpc" --sender "$DEPLOYER" --unlocked --broadcast -vv)"
    echo "$out" | grep -E "SOURCE|HOOK|TETH|TUSDC"
    echo "$out" | grep -qi "HOOK $EXPECT_HOOK" || stop "the fork put the hook somewhere else than $EXPECT_HOOK"
    cast rpc evm_increaseTime 601 --rpc-url "$local_rpc" >/dev/null; cast rpc evm_mine --rpc-url "$local_rpc" >/dev/null
    HOOK=$EXPECT_HOOK TETH=$EXPECT_TETH TUSDC=$EXPECT_TUSDC \
      forge script "$SCRIPT" --sig 'pool()' --rpc-url "$local_rpc" --sender "$DEPLOYER" --unlocked --broadcast -vv | grep -A1 -E "POOL_ID|PAID"
    [ "$(cast nonce "$DEPLOYER" --rpc-url "$local_rpc")" = "$NONCE_END" ] || stop "the fork's nonce after both stages is not $NONCE_END"
    rm -rf broadcast/local/UnichainSepoliaPool.s.sol .forge/cache/local
    echo "check done: both stages pass on a fork; the live stages send 14 then 4 transactions"
    ;;
  live)
    case "${2:-}" in
      kit)
        clean; guard "$NONCE_KIT"; etherscan_key; confirm "stage 1 (libraries, price source, hook, two test tokens, two coins)"
        forge script "$SCRIPT" --sig 'kit()' --rpc-url "$RPC" --account "$ACCOUNT" --sender "$DEPLOYER" --broadcast \
          --verify --verifier etherscan --verifier-url "$VERIFIER_URL" --chain 1301 -vv
        write_state
        echo "stage 1 sent. Wait 10 minutes, then: bash script/unichain-sepolia.sh live pool"
        ;;
      pool)
        clean; guard "$NONCE_POOL"
        [ -f "$STATE" ] || stop "no $STATE: stage 1 has not been recorded"
        hook="$(python3 -c "import json;print(json.load(open('$STATE'))['hook'])")"
        teth="$(python3 -c "import json;print(json.load(open('$STATE'))['tETH'])")"
        tusdc="$(python3 -c "import json;print(json.load(open('$STATE'))['tUSDC'])")"
        confirm "stage 2 (open the pool at Chainlink's price and seed it)"
        HOOK="$hook" TETH="$teth" TUSDC="$tusdc" \
          forge script "$SCRIPT" --sig 'pool()' --rpc-url "$RPC" --account "$ACCOUNT" --sender "$DEPLOYER" --broadcast -vv
        write_state
        bash "$self" read
        ;;
      *) stop "live kit | live pool";;
    esac
    ;;
  read)
    [ -f "$STATE" ] || stop "no $STATE yet"
    python3 -c "import json;d=json.load(open('$STATE'));[print(f'{k:8} {d[k]}') for k in ('source','hook','tETH','tUSDC','poolId') if k in d]"
    hook="$(python3 -c "import json;print(json.load(open('$STATE'))['hook'])")"
    [ "$(echo "$hook" | lower)" = "$(echo "$EXPECT_HOOK" | lower)" ] || echo "NOTE: the hook is not at the rehearsed address $EXPECT_HOOK"
    [ "$(cast codesize "$hook" --rpc-url "$RPC")" -gt 0 ] || stop "no code at the hook"
    [ "$(cast call "$hook" 'poolManager()(address)' --rpc-url "$RPC" | lower)" = 0x00b036b58a818b1bc34d502d3fe730db729e62ac ] || stop "hook's PoolManager"
    echo "ok   hook has code and points at Unichain Sepolia's PoolManager"
    ;;
  *) echo "usage: bash script/unichain-sepolia.sh check | live kit | live pool | read" >&2; exit 2;;
esac
