#!/usr/bin/env bash
# The Mandate hook and its public test pool on Unichain Sepolia (chain 1301), for the pages at access0x1.com/hook.
#
# This deploys the hook as it is on main, at a new address. The first deployment (hook 0xAd28...68c8 and a pool of two demo coins,
# sent 2026-11-20 at the deployer's nonces 183-200) was built before the hook's changes of that night; it stays on chain, immutable,
# and is named in uhi11 from-scratch/README.md, "What is what". Nothing here talks to it.
#
#   bash script/unichain-sepolia.sh check       sends nothing: committed tree, chain, nonce, balances, the analysis gate, both stages on a
#                                               local fork of the live chain (every address checked), the live node's gas for stage 1
#   bash script/unichain-sepolia.sh check pool  sends nothing: stage 2 on a fork of the live chain at its head with the real split file,
#                                               then the live node's gas for opening the pool
#   bash script/unichain-sepolia.sh live kit    SENDS stage 1 (8 transactions): four linked libraries, the price source, the hook at an
#                                               address mined for 0x28C8, native ETH and Circle's USDC added to the source; verifies
#                                               every new contract on Uniscan in the same run
#   (wait 10 minutes: the price source's public wait before an added coin counts)
#   bash script/unichain-sepolia.sh live pool   SENDS stage 2 (3 transactions): opens the ETH/USDC pool with every setting on (it
#                                               names the registry and the stats helper already on chain), approves the seed's USDC,
#                                               and seeds it; it creates no contract, so there is nothing to verify
#   bash script/unichain-sepolia.sh read        sends nothing: reads the deployment back from the chain
#   bash script/unichain-sepolia.sh etherscan   sends nothing: asks Etherscan v2 whether the key works for 1301 (every stage does this)
#
# The split (the wallets and their basis points) is read from a PRIVATE file, never from this repository:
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
NONCE_KIT=201      # stage 1 used 201..208 on 11-21 (183..200 went to the first deployment, 11-20); its check now refuses at the nonce
NONCE_KIT_END=209
NONCE_POOL=214     # stage 2 uses 214..216: the pool with the wide range. 209..213 opened the first ETH/USDC pool, whose range of 400 ticks
NONCE_END=217      # Chainlink's price left on 11-21 (the-hook.md T35); it stays on chain, named in uhi11 from-scratch/README.md
SPLIT_FILE="${SPLIT_FILE:-$HOME/.config/estate/mandate-split-1301.json}"
USDC=0x31d0220469e10c4E71834a79b1f276d740d3768F
SCRIPT=script/UnichainSepoliaPool.s.sol:UnichainSepoliaPool
# Where forge verifies: Etherscan's v2 API for chain 1301. It is forge 1.8.3's own default for 1301 (alloy-chains 0.2.38, chains.json,
# etherscanApiUrl); it is passed explicitly so forge and etherscan_check below ask the same address.
VERIFIER_URL="https://api.etherscan.io/v2/api?chainid=1301"
STATE=deployments/1301.mandate.json
KIT_RECORD=broadcast/UnichainSepoliaPool.s.sol/1301/kit-latest.json
LIVE_RECORD=broadcast/UnichainSepoliaPool.s.sol/1301/ethUsdc-latest.json  # holds the split's addresses: never committed
# What the rehearsal predicted (fork of the live chain at block 68408214, the deployer's nonce 201). forge 1.8.3 puts each linked
# library at its CREATE2 address (salt 0, the 0x4e59...956C factory) and skips one whose address already has code: Curation
# (0x2D1d...4F27) and Opening (0xe0a7...35C8) are byte for byte the first deployment's (their address is the hash of today's code)
# and already verified, so only Waits, Orders, Swapping and Money are sent (nonces 201-204). The source is a plain create at nonce 205;
# the hook's address follows from the libraries' (linked into its code) and the source's (its constructor argument), mined for 0x28C8.
# A send from any other nonce or tree lands elsewhere: the read and the pool stage stop.
EXPECT_SOURCE=0xEb058222b2BA213696D1E03CC0B96a7849Db4970
EXPECT_HOOK=0x2a66693F77B68fefAF8C4d4f5646FEa3618968C8
# the pool id is its key's hash (native ETH, USDC, the changing-fee flag, spacing 20, the hook):
#   cast keccak $(cast abi-encode 'f(address,address,uint24,int24,address)' 0x0 <USDC> 8388608 20 <hook>)
# (with spacing 10 the same line gives the first ETH/USDC pool's id, 0x82c5...e4a9). The registry and the stats helper are the ones
# the deployer's nonces 209 and 210 created; the pool stage names them and creates nothing. On a fork at the deployer's nonce 214
# (2026-11-21, Chainlink at 1,690.74) the seed took 2351447814999798 wei and 4045420 USDC units, and the live node estimated 616,209
# gas for the open against forge's limit of 883,760.
EXPECT_POOL=0x28c72b0e782b37cc59b91fae109b1aaec7e767ba38a6ba9a658a852349ad0150
EXPECT_REGISTRY=0xbDfE238CDf0c5497Af008ba9CeC5dE8a1034f236
EXPECT_STATS=0x3140fC44ab369853D633e39e10698Dc14AA5628F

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

# The request forge makes before it broadcasts (getabi of the zero address, with the key). forge sends it once, and on any answer other
# than "not verified" or "invalid key" (a rate limit, an error page, a dropped connection) it prints "verifier credential check
# inconclusive, proceeding anyway" without saying what came back. Asked here first, up to three times, with the answer shown. The key
# goes to curl on its standard input, not on its command line.
etherscan_check() {
  local body="" try
  for try in 1 2 3; do
    body="$(printf 'url = "%s&module=contract&action=getabi&address=0x0000000000000000000000000000000000000000&apikey=%s"\n' \
      "$VERIFIER_URL" "$ETHERSCAN_API_KEY" | curl -sS --max-time 10 -K - 2>&1)" || true
    case "$(echo "$body" | lower)" in
      *"invalid api key"*|*invalid_api_key*) stop "Etherscan refuses the key in ${ENV_FILE:-$HOME/.config/estate/etherscan.env}";;
      *"contract source code not verified"*|*"contract not found"*|*"contract was not found"*)
        echo "ok   Etherscan v2 accepts the key for chain 1301 (try $try of 3)"
        return 0;;
    esac
    sleep 2
  done
  stop "Etherscan did not accept the key check 3 times; its last answer: $(echo "$body" | sed "s/$ETHERSCAN_API_KEY/<key>/g" | head -c 300)"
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

# stage 1's public record into deployments/1301.mandate.json (replaces the first deployment's record; that one stays in git history)
write_kit() {
  python3 - "$KIT_RECORD" "$STATE" "$EXPECT_HOOK" <<'PY2'
import json, sys
rec_path, state_path, expect = sys.argv[1:4]
rec = json.load(open(rec_path))
r = rec["returns"]
hook = r["hook"]["value"]
if hook.lower() != expect.lower():
    sys.exit(f"STOP: stage 1's record names the hook {hook}, the rehearsal predicted {expect}; nothing written")
state = {"chainId": 1301, "deployer": rec["transactions"][0]["transaction"]["from"], "commit": rec.get("commit"),
         "source": r["source"]["value"], "hook": hook, "libraries": rec.get("libraries", []),
         "kitTransactions": [{"hash": t["hash"], "contract": t.get("contractName"), "address": t.get("contractAddress")}
                             for t in rec["transactions"]]}
json.dump(state, open(state_path, "w"), indent=2)
print("wrote", state_path)
PY2
}

# the public test pool's addresses into deployments/1301.mandate.json (never the split's addresses: those are on chain only); it
# replaces the first ETH/USDC pool's entry, which stays in git history and in uhi11 from-scratch/README.md, "What is what"
write_live() {
  python3 - "$LIVE_RECORD" "$STATE" <<'PY2'
import json, sys
rec_path, state_path = sys.argv[1:3]
rec = json.load(open(rec_path))
r = rec["returns"]
state = json.load(open(state_path))
state["ethUsdc"] = {"poolId": r["id"]["value"], "registry": r["registry"]["value"], "stats": r["stats"]["value"],
                    "currency0": "0x0000000000000000000000000000000000000000", "currency1": "0x31d0220469e10c4E71834a79b1f276d740d3768F",
                    "fee": "0x800000", "tickSpacing": 20, "transactions": [t["hash"] for t in rec["transactions"]]}
json.dump(state, open(state_path, "w"), indent=2)
print("wrote", state_path)
PY2
}

# a local fork of the live chain at its head; a rehearsal never writes into the live records
fork_up() {
  local port=8547
  anvil --fork-url "$RPC" --port "$port" --auto-impersonate --silent & apid=$!
  trap 'kill $apid 2>/dev/null || true' EXIT
  for _ in $(seq 1 40); do cast chain-id --rpc-url "http://127.0.0.1:$port" >/dev/null 2>&1 && break; sleep 0.5; done
  local_rpc="http://127.0.0.1:$port"
  case "$(cast rpc web3_clientVersion --rpc-url "$local_rpc")" in *anvil*) ;; *) stop "the local node is not anvil";; esac
  export FOUNDRY_BROADCAST=broadcast/local FOUNDRY_CACHE_PATH=.forge/cache/local
}

stage1_on_fork() {
  forge script "$SCRIPT" --sig 'kit()' --rpc-url "$local_rpc" --sender "$DEPLOYER" --unlocked --broadcast -vv \
    > .forge/stage1.out || { cat .forge/stage1.out; stop "stage 1 failed on the fork"; }
  grep -E "SOURCE|HOOK" .forge/stage1.out
  for want in "SOURCE $EXPECT_SOURCE" "HOOK $EXPECT_HOOK"; do
    grep -qi "$want" .forge/stage1.out || stop "the fork did not give $want"
  done
  rm -f .forge/stage1.out
  [ "$(cast nonce "$DEPLOYER" --rpc-url "$local_rpc")" = "$NONCE_KIT_END" ] || stop "the fork's nonce after stage 1 is not $NONCE_KIT_END"
}

stage2_on_fork() {
  HOOK=$EXPECT_HOOK REGISTRY=$EXPECT_REGISTRY STATS=$EXPECT_STATS \
    forge script "$SCRIPT" --sig 'ethUsdc()' --rpc-url "$local_rpc" --sender "$DEPLOYER" --unlocked --broadcast -vv \
    > .forge/stage2.out || { cat .forge/stage2.out; stop "stage 2 failed on the fork"; }
  grep -A1 -E "POOL_ID|REGISTRY|STATS|PAID" .forge/stage2.out
  for want in "$EXPECT_POOL" "REGISTRY $EXPECT_REGISTRY" "STATS $EXPECT_STATS"; do
    grep -qi "$want" .forge/stage2.out || stop "the fork did not give $want"
  done
  rm -f .forge/stage2.out
  [ "$(cast nonce "$DEPLOYER" --rpc-url "$local_rpc")" = "$NONCE_END" ] || stop "the fork's nonce after stage 2 is not $NONCE_END"
}

# the LIVE node's gas estimate for every contract the fork's record creates, and for its first call (a call after it needs the state the
# earlier ones leave, which only the fork has), against the limit forge will send (forge sizes the limit from its own EVM; a chain that
# prices creation higher mines the send out of gas: Sepolia, 2026-10-06). Stops if node x 1.2 > limit.
node_gas() {
  python3 - "broadcast/local/UnichainSepoliaPool.s.sol/1301/$1-latest.json" "$RPC" "$DEPLOYER" <<'PY2'
import json, subprocess, sys
path, rpc, sender = sys.argv[1:4]
bad = 0
calls = 0
for t in json.load(open(path))["transactions"]:
    if t["transactionType"] == "CALL":
        calls += 1
        if calls > 1:
            continue
    tx = t["transaction"]; limit = int(tx["gas"], 16)
    where = ["--create", tx["input"]] if tx.get("to") is None else [tx["to"], tx["input"]]
    value = ["--value", str(int(tx.get("value") or "0x0", 16))]
    p = subprocess.run(["cast", "estimate", "--from", sender, "--rpc-url", rpc, *value, *where], capture_output=True, text=True)
    if p.returncode != 0:
        print(f"STOP the live node refused {t.get('function') or t.get('contractName')} (nonce {int(tx['nonce'], 16)}): {p.stderr.strip()[:160]}"); bad = 1; continue
    node = int(p.stdout.strip())
    fits = node * 12 // 10 <= limit
    bad |= not fits
    what = t.get("function") or t.get("contractName")
    print(f"{'ok  ' if fits else 'STOP'} node gas {node:>9,} for {what} (nonce {int(tx['nonce'], 16)}), forge sends a limit of {limit:,}")
sys.exit(bad)
PY2
}

state_hook() { python3 -c "import json;print(json.load(open('$STATE'))['hook'])"; }

balances() {
  echo "ok   deployer holds $(cast balance --ether "$DEPLOYER" --rpc-url "$1") ETH and $(cast call "$USDC" 'balanceOf(address)(uint256)' "$DEPLOYER" --rpc-url "$1") USDC units (6 decimals); the seed may take 0.004 ETH and 6 USDC (it takes about 0.0024 ETH and 4 USDC; the rest stays)"
}

case "${1:-}" in
  check)
    clean
    forge build >/dev/null
    case "${2:-kit}" in
      kit)
        guard "$NONCE_KIT"
        balances "$RPC"
        etherscan_key; etherscan_check
        envs="$(split_env check)" || exit 1; eval "$envs"
        bash script/analyze.sh || stop "the analysis gate is not clean"
        fork_up
        stage1_on_fork
        node_gas kit
        rm -rf broadcast/local/UnichainSepoliaPool.s.sol .forge/cache/local
        echo "check done: stage 1 passes on a fork; the node accepts its creations; the live stage sends 8 transactions"
        ;;
      pool)
        guard "$NONCE_POOL"
        balances "$RPC"
        envs="$(split_env live)" || exit 1; eval "$envs"
        [ -f "$STATE" ] || stop "no $STATE: stage 1 has not been recorded"
        [ "$(echo "$(state_hook)" | lower)" = "$(echo "$EXPECT_HOOK" | lower)" ] || stop "$STATE does not name the rehearsed hook"
        fork_up
        stage2_on_fork
        node_gas ethUsdc
        balances "$local_rpc"
        rm -rf broadcast/local/UnichainSepoliaPool.s.sol .forge/cache/local
        echo "check pool done: stage 2 passes on a fork of the live chain with the real split; the node accepts its first call"
        ;;
      *) stop "check | check pool";;
    esac
    ;;
  live)
    case "${2:-}" in
      kit)
        clean; guard "$NONCE_KIT"; etherscan_key; etherscan_check
        confirm "stage 1 (libraries, price source, the hook mined for 0x28C8, ETH and USDC on the source)"
        forge script "$SCRIPT" --sig 'kit()' --rpc-url "$RPC" --account "$ACCOUNT" --sender "$DEPLOYER" --broadcast \
          --verify --verifier etherscan --verifier-url "$VERIFIER_URL" --chain 1301 -vv
        write_kit
        echo "stage 1 sent. Wait 10 minutes, then: bash script/unichain-sepolia.sh live pool"
        ;;
      pool)
        clean; guard "$NONCE_POOL"; balances "$RPC"
        envs="$(split_env live)" || exit 1; eval "$envs"   # a refusal must stop here, not pass as an empty eval
        [ -f "$STATE" ] || stop "no $STATE: stage 1 has not been recorded"
        hook="$(state_hook)"
        [ "$(echo "$hook" | lower)" = "$(echo "$EXPECT_HOOK" | lower)" ] || stop "$STATE names the hook $hook, not the rehearsed $EXPECT_HOOK"
        confirm "stage 2 (the ETH/USDC pool with the wide range and every setting on, its USDC approval, and its seed)"
        HOOK="$hook" REGISTRY="$EXPECT_REGISTRY" STATS="$EXPECT_STATS" \
          forge script "$SCRIPT" --sig 'ethUsdc()' --rpc-url "$RPC" --account "$ACCOUNT" --sender "$DEPLOYER" --broadcast --chain 1301 -vv
        write_live
        bash "$self" read
        ;;
      *) stop "live kit | live pool";;
    esac
    ;;
  etherscan)
    etherscan_key; etherscan_check
    ;;
  read)
    [ -f "$STATE" ] || stop "no $STATE yet"
    python3 -c "import json;d=json.load(open('$STATE'));[print(f'{k:8} {d[k]}') for k in ('source','hook') if k in d];e=d.get('ethUsdc');e and [print(f'{k:8} {e[k]}') for k in ('poolId','registry','stats')]"
    hook="$(state_hook)"
    [ "$(echo "$hook" | lower)" = "$(echo "$EXPECT_HOOK" | lower)" ] || stop "$STATE names the hook $hook, not the rehearsed $EXPECT_HOOK (the first deployment's record?)"
    [ "$(cast codesize "$hook" --rpc-url "$RPC")" -gt 0 ] || stop "no code at the hook"
    [ "$(cast call "$hook" 'poolManager()(address)' --rpc-url "$RPC" | lower)" = 0x00b036b58a818b1bc34d502d3fe730db729e62ac ] || stop "hook's PoolManager"
    [ "$(cast call "$hook" 'sources()(address)' --rpc-url "$RPC" | lower)" = "$(echo "$EXPECT_SOURCE" | lower)" ] || stop "hook's price source"
    echo "ok   hook has code, points at Unichain Sepolia's PoolManager and the rehearsed price source"
    pid="$(python3 -c "import json;e=json.load(open('$STATE')).get('ethUsdc');print(e['poolId'] if e else '')")"
    if [ -n "$pid" ]; then
      curator="$(cast call "$hook" 'settingsOf(bytes32)((address,uint16,uint32,uint32,address,int24,int24,int24,uint128,uint24,uint24,uint24,uint24,uint8,uint8,address,uint40,uint40,address,uint8,uint16,address,address,uint8,bytes32,address))' "$pid" --rpc-url "$RPC" | cut -c2-43)"
      [ "$(echo "$curator" | lower)" = "$(echo "$DEPLOYER" | lower)" ] || stop "the ETH/USDC pool's curator is $curator"
      [ "$(echo "$pid" | lower)" = "$(echo "$EXPECT_POOL" | lower)" ] || echo "NOTE: the pool id is not the rehearsed $EXPECT_POOL"
      echo "ok   the ETH/USDC pool is open, curator $curator; deployer shares $(cast call "$hook" 'balanceOf(address,uint256)(uint256)' "$DEPLOYER" "$(cast to-dec "$pid")" --rpc-url "$RPC")"
    fi
    ;;
  *) echo "usage: bash script/unichain-sepolia.sh check | check pool | live kit | live pool | read | etherscan" >&2; exit 2;;
esac
