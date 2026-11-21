#!/usr/bin/env bash
# The Mandate hook and its pools on Unichain Sepolia (chain 1301), for the pages at access0x1.com/hook.
#
# SENT on 2026-11-20: stage 1 (the kit: source, hook, demo tokens tETH/tUSDC, nonces 183-196) and stage 2 (the tETH/tUSDC pool,
# nonces 197-200). Only the deployer holds those demo tokens, so that pool stays open for leaving only. Stage 3 is the PUBLIC test
# pool, on the same hook: native ETH and Circle's testnet USDC, which anyone can get.
#
#   bash script/unichain-sepolia.sh check        sends nothing: chain, nonce, balances, the split file, then stage 3 on a local fork
#   bash script/unichain-sepolia.sh live coins   SENDS stage 3a (2 transactions): ETH and USDC added to the price source
#   (wait 10 minutes: the price source's public wait)
#   bash script/unichain-sepolia.sh live pool    SENDS stage 3b (5 transactions): registry, stats, the pool with every setting on,
#                                                and the seed, and verifies the two new contracts on Uniscan
#   bash script/unichain-sepolia.sh read         sends nothing: reads the deployment back from the chain
#
# The split (the five wallets and their basis points) is read from a PRIVATE file, never from this repository:
#   SPLIT_FILE (default ~/.config/estate/mandate-split-1301.json), shaped like script/mandate-split.example.json.
# The deployer is the keystore account ACCOUNT (default "default", 0xA121...8D73). Each live stage refuses unless the deployer's
# nonce, latest AND pending, is the one the stage was rehearsed at, needs a terminal, the typed word SEND, then the keystore password.
# If a live stage stops part way, do not run it again: paste the output.
set -euo pipefail
self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
cd "$(dirname "$self")/.."

RPC="${RPC_URL:-https://sepolia.unichain.org}"
ACCOUNT="${ACCOUNT:-default}"
DEPLOYER=0xA121e1eF31BbF0826aa67dc01e7977e80Af58D73
NONCE_COINS=201 # stage 3a uses 201..202 (183..196 the kit, 197..200 the tETH pool, both sent 11-20)
NONCE_POOL=203  # stage 3b uses 203..207
NONCE_END=208
SPLIT_FILE="${SPLIT_FILE:-$HOME/.config/estate/mandate-split-1301.json}"
USDC=0x31d0220469e10c4E71834a79b1f276d740d3768F
SCRIPT=script/UnichainSepoliaPool.s.sol:UnichainSepoliaPool
# forge 1.8.3 sends chain 1301 to the old api-sepolia.uniscan.xyz/api, which answers an HTML error page (its key probe then prints
# "inconclusive"); Etherscan v2 serves 1301 with the same key (measured 2026-11-20: getabi -> "Contract source code not verified")
VERIFIER_URL="https://api.etherscan.io/v2/api?chainid=1301"
STATE=deployments/1301.mandate.json
LIVE_RECORD=broadcast/UnichainSepoliaPool.s.sol/1301/ethUsdc-latest.json  # holds the split's addresses: never committed
# What stage 1 put on chain (rehearsed from nonce 183, sent 11-20). A hook anywhere else stops the read.
EXPECT_HOOK=0xAd281312445679356e73C34De46e36Bf77f628c8
# What the stage 3 rehearsal predicted from nonce 201 (commit 1fe3cf7): the pool id is its key's hash, the two helpers are the deployer's
# nonces 203 and 204. The seed took 2467379800163393 wei and 4012166 USDC units there.
EXPECT_POOL=0xbe4a839ed0225a0286860a8c5f77809b7d712c03552210299a634bdbc5b99309
EXPECT_REGISTRY=0x2d867DfFA066ceF5614DB92A9138bDda3bE97AFe
EXPECT_STATS=0xDfb6c6c671CA29461d5602d852D7C12922bA4e8C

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

# the split from the private file, checked, as the three variables the script reads (or five stand-ins for a rehearsal)
split_env() {
  python3 - "$SPLIT_FILE" "$EXPECT_HOOK" "${1:-live}" <<'PY2'
import json, os, re, sys
path, hook, mode = sys.argv[1:4]
if not os.path.exists(path):
    if mode == "live":
        sys.exit(f"STOP: no split file at {path} (see script/mandate-split.example.json)")
    print("export SPLIT_TO=" + ",".join(f"0x50000000000000000000000000000000000000{i:02x}" for i in range(1, 6)))
    print("export SPLIT_BPS=2000,2000,2000,2000,2000 SHARE_BPS=1000")
    print("echo 'note the rehearsal uses five STAND-IN wallets: the live stage refuses without the split file' >&2")
    sys.exit(0)
d = json.load(open(path))
w = d.get("wallets") or []
share = d.get("shareBps")
bad = []
if not 1 <= len(w) <= 8: bad.append(f"{len(w)} wallets (1 to 8)")
seen = set()
for i, x in enumerate(w, 1):
    a, b = str(x.get("to", "")), x.get("bps")
    if not re.fullmatch(r"0x[0-9a-fA-F]{40}", a) or int(a, 16) == 0: bad.append(f"wallet {i}: {a!r} is not an address")
    elif a.lower() == hook.lower(): bad.append(f"wallet {i} is the hook")
    elif a.lower() in seen: bad.append(f"wallet {i} repeats {a}")
    seen.add(a.lower())
    if not isinstance(b, int) or b <= 0: bad.append(f"wallet {i}: bps {b!r}")
if sum(x.get("bps", 0) for x in w if isinstance(x.get("bps"), int)) != 10000: bad.append("the bps do not sum to 10,000")
if not isinstance(share, int) or not 1 <= share <= 3000: bad.append(f"shareBps {share!r} (1 to 3,000)")
if bad: sys.exit("STOP: split file " + path + ": " + "; ".join(bad))
print("export SPLIT_TO=" + ",".join(x["to"] for x in w))
print("export SPLIT_BPS=" + ",".join(str(x["bps"]) for x in w) + f" SHARE_BPS={share}")
for i, x in enumerate(w, 1):
    print(f"echo 'ok   split {i}: {x['to']} {x['bps']} bps ({x.get('role', '')})' >&2")
print(f"echo 'ok   swap-fee share: {share} bps of the swap fees to the same wallets' >&2")
PY2
}

# the public test pool's addresses into deployments/1301.mandate.json (never the split's addresses: those are on chain only)
write_live() {
  python3 - "$LIVE_RECORD" "$STATE" <<'PY2'
import json, sys
rec_path, state_path = sys.argv[1:3]
rec = json.load(open(rec_path))
r = rec["returns"]
state = json.load(open(state_path))
state["ethUsdc"] = {"poolId": r["id"]["value"], "registry": r["registry"]["value"], "stats": r["stats"]["value"],
                    "currency0": "0x0000000000000000000000000000000000000000", "currency1": "0x31d0220469e10c4E71834a79b1f276d740d3768F",
                    "fee": "0x800000", "tickSpacing": 10, "transactions": [t["hash"] for t in rec["transactions"]]}
json.dump(state, open(state_path, "w"), indent=2)
print("wrote", state_path)
PY2
}

balances() {
  echo "ok   deployer holds $(cast balance --ether "$DEPLOYER" --rpc-url "$1") ETH and $(cast call "$USDC" 'balanceOf(address)(uint256)' "$DEPLOYER" --rpc-url "$1") USDC units (6 decimals); the seed may take 0.004 ETH and 6 USDC"
}

case "${1:-}" in
  check)
    clean
    guard "$NONCE_COINS"
    balances "$RPC"
    envs="$(split_env check)" || exit 1; eval "$envs"
    bash script/analyze.sh || stop "the analysis gate is not clean"
    forge build >/dev/null
    port=8547
    anvil --fork-url "$RPC" --port "$port" --auto-impersonate --silent & apid=$!
    trap 'kill $apid 2>/dev/null || true' EXIT
    for _ in $(seq 1 40); do cast chain-id --rpc-url "http://127.0.0.1:$port" >/dev/null 2>&1 && break; sleep 0.5; done
    local_rpc="http://127.0.0.1:$port"
    case "$(cast rpc web3_clientVersion --rpc-url "$local_rpc")" in *anvil*) ;; *) stop "the local node is not anvil";; esac
    export FOUNDRY_BROADCAST=broadcast/local FOUNDRY_CACHE_PATH=.forge/cache/local   # a rehearsal never writes into the live records
    HOOK=$EXPECT_HOOK forge script "$SCRIPT" --sig 'coins()' --rpc-url "$local_rpc" --sender "$DEPLOYER" --unlocked --broadcast -vv | grep COINS
    cast rpc evm_increaseTime 601 --rpc-url "$local_rpc" >/dev/null; cast rpc evm_mine --rpc-url "$local_rpc" >/dev/null
    HOOK=$EXPECT_HOOK forge script "$SCRIPT" --sig 'ethUsdc()' --rpc-url "$local_rpc" --sender "$DEPLOYER" --unlocked --broadcast -vv \
      > .forge/stage3.out || { cat .forge/stage3.out; stop "stage 3b failed on the fork"; }
    grep -A1 -E "POOL_ID|REGISTRY|STATS|PAID" .forge/stage3.out
    for want in "$EXPECT_POOL" "REGISTRY $EXPECT_REGISTRY" "STATS $EXPECT_STATS"; do
      grep -qi "$want" .forge/stage3.out || stop "the fork did not give $want"
    done
    rm -f .forge/stage3.out
    [ "$(cast nonce "$DEPLOYER" --rpc-url "$local_rpc")" = "$NONCE_END" ] || stop "the fork's nonce after stage 3 is not $NONCE_END"
    balances "$local_rpc"
    rm -rf broadcast/local/UnichainSepoliaPool.s.sol .forge/cache/local
    echo "check done: stage 3 passes on a fork; the live stages send 2 then 5 transactions"
    ;;
  live)
    case "${2:-}" in
      coins)
        clean; guard "$NONCE_COINS"
        confirm "stage 3a (native ETH and Circle's USDC added to the price source, with the real Chainlink feeds)"
        HOOK=$EXPECT_HOOK forge script "$SCRIPT" --sig 'coins()' --rpc-url "$RPC" --account "$ACCOUNT" --sender "$DEPLOYER" --broadcast -vv
        echo "stage 3a sent. Wait 10 minutes, then: bash script/unichain-sepolia.sh live pool"
        ;;
      pool)
        clean; guard "$NONCE_POOL"; balances "$RPC"; etherscan_key
        envs="$(split_env live)" || exit 1; eval "$envs"   # a refusal must stop here, not pass as an empty eval
        [ -f "$STATE" ] || stop "no $STATE: stage 1 has not been recorded"
        confirm "stage 3b (registry, stats, the ETH/USDC pool with every setting on, and its seed)"
        HOOK=$EXPECT_HOOK forge script "$SCRIPT" --sig 'ethUsdc()' --rpc-url "$RPC" --account "$ACCOUNT" --sender "$DEPLOYER" --broadcast \
          --verify --verifier etherscan --verifier-url "$VERIFIER_URL" --chain 1301 -vv
        write_live
        bash "$self" read
        ;;
      *) stop "live coins | live pool";;
    esac
    ;;
  read)
    [ -f "$STATE" ] || stop "no $STATE yet"
    python3 -c "import json;d=json.load(open('$STATE'));[print(f'{k:8} {d[k]}') for k in ('source','hook','tETH','tUSDC','poolId') if k in d];e=d.get('ethUsdc');e and [print(f'{k:8} {e[k]}') for k in ('poolId','registry','stats')]"
    hook="$(python3 -c "import json;print(json.load(open('$STATE'))['hook'])")"
    [ "$(echo "$hook" | lower)" = "$(echo "$EXPECT_HOOK" | lower)" ] || echo "NOTE: the hook is not at the rehearsed address $EXPECT_HOOK"
    [ "$(cast codesize "$hook" --rpc-url "$RPC")" -gt 0 ] || stop "no code at the hook"
    [ "$(cast call "$hook" 'poolManager()(address)' --rpc-url "$RPC" | lower)" = 0x00b036b58a818b1bc34d502d3fe730db729e62ac ] || stop "hook's PoolManager"
    echo "ok   hook has code and points at Unichain Sepolia's PoolManager"
    pid="$(python3 -c "import json;e=json.load(open('$STATE')).get('ethUsdc');print(e['poolId'] if e else '')")"
    if [ -n "$pid" ]; then
      curator="$(cast call "$hook" 'settingsOf(bytes32)((address,uint16,uint32,uint32,address,int24,int24,int24,uint128,uint24,uint24,uint24,uint24,uint8,uint8,address,uint40,uint40,address,uint8,uint16,address,address,uint8,bytes32,address))' "$pid" --rpc-url "$RPC" | cut -c2-43)"
      [ "$(echo "$curator" | lower)" = "$(echo "$DEPLOYER" | lower)" ] || stop "the ETH/USDC pool's curator is $curator"
      [ "$(echo "$pid" | lower)" = "$(echo "$EXPECT_POOL" | lower)" ] || echo "NOTE: the pool id is not the rehearsed $EXPECT_POOL"
      echo "ok   the ETH/USDC pool is open, curator $curator; deployer shares $(cast call "$hook" 'balanceOf(address,uint256)(uint256)' "$DEPLOYER" "$(cast to-dec "$pid")" --rpc-url "$RPC")"
    fi
    ;;
  *) echo "usage: bash script/unichain-sepolia.sh check | live coins | live pool | read" >&2; exit 2;;
esac
