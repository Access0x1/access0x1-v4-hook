#!/usr/bin/env bash
# The Mandate hook and its public test pool on Unichain Sepolia (chain 1301), for the pages at access0x1.com/hook.
#
# This deploys the hook as it is on main, at a new address. The first deployment (hook 0xAd28...68c8 and a pool of two demo coins,
# sent 2026-11-20 at the deployer's nonces 183-200) was built before the hook's changes of that night; it stays on chain, immutable,
# and is named in docs/ON-CHAIN.md. Nothing here talks to it.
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
#   bash script/unichain-sepolia.sh check pot   sends nothing: the verified-human pot (script/UnichainSepoliaPot.s.sol) on a fork of the live
#                                               chain at its head and the deployer's nonce now, with the real split; then on that fork a
#                                               stranger's swaps pay nothing back, COLLECT fills the pot, a listed human is paid what
#                                               rebateOf says, the Safe's RETIRE gives it nothing, the exit stays open; the node's gas
#   bash script/unichain-sepolia.sh live pot    first runs check pot itself when its record is missing or stale (the pot stage's files
#                                               changed, or the nonce moved); then SENDS 7 transactions at the rehearsed nonce: the estate Safe, HumanRebate (the
#                                               pot, with NO human check named: it pays only World ID verified people, so it fills and
#                                               pays nobody until the Safe names a World ID check), the pool that replaces the record's
#                                               (the pot at 1,000 of 10,000 on both lists), the Safe's setTerms;
#                                               verifies every new contract on Uniscan in the same run; then writes the record and the
#                                               pages' record from what the chain answers
#   bash script/unichain-sepolia.sh verify pot  sends nothing: verifies on Uniscan every contract the pot stage created and proves each
#                                               (live kit and live pot end by this same step; run it alone only to finish a gap)
#   bash script/unichain-sepolia.sh selftest    sends nothing: no live broadcast carries forge's --verify, each ends in verify_stage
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
NONCE_END=217      # Chainlink's price left on 11-21; it stays on chain, named in docs/ON-CHAIN.md
SPLIT_FILE="${SPLIT_FILE:-$HOME/.config/estate/mandate-split-1301.json}"
USDC=0x31d0220469e10c4E71834a79b1f276d740d3768F
SCRIPT=script/UnichainSepoliaPool.s.sol:UnichainSepoliaPool
POT_SCRIPT=script/UnichainSepoliaPot.s.sol:UnichainSepoliaPot
POT_RECORD=broadcast/UnichainSepoliaPot.s.sol/1301/pot-latest.json  # holds the split's addresses (the lists): never committed
POT_REHEARSED=.forge/pot-rehearsed.json  # what check pot saw: the nonce, the commit, the addresses; live pot refuses anything else
APP_RECORD=app/deployment.json
STRANGER=0x50000000000000000000000000000000000000aa  # a stand-in wallet with no badge, funded on the fork only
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
for i, x in enumerate(w, 1):  # the weights only: the wallets stay in the private file and on chain, never in a terminal log
    print(f"echo 'ok   split {i}: {x['bps']} bps ({x.get('role', '')})' >&2")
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
# replaces the first ETH/USDC pool's entry, which stays in git history and in docs/ON-CHAIN.md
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
  python3 - "broadcast/local/${2:-UnichainSepoliaPool.s.sol}/1301/$1-latest.json" "$RPC" "$DEPLOYER" "${local_rpc:-}" <<'PY2'
import json, subprocess, sys
path, rpc, sender, fork = sys.argv[1:5]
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
    if p.returncode != 0 and tx.get("to") is None and fork and "execution reverted" in p.stderr:
        # a creation whose constructor needs a contract an earlier creation of this run makes (on a fork, the stand-in HumanCheck needs its TestBadges): the live
        # node cannot run it yet, so the fork's measured gas stands in, held to the same fifth of headroom
        r = subprocess.run(["cast", "receipt", t["hash"], "gasUsed", "--rpc-url", fork], capture_output=True, text=True)
        used = int(r.stdout.split()[0]) if r.returncode == 0 and r.stdout.strip() else None
        if used is None:
            print(f"STOP no fork receipt for {t.get('contractName')}"); bad = 1; continue
        fits = used * 12 // 10 <= limit
        bad |= not fits
        print(f"{'ok  ' if fits else 'STOP'} fork gas {used:>9,} for {t.get('contractName')} (nonce {int(tx['nonce'], 16)}; it needs an earlier creation, so the node cannot estimate it yet), forge sends a limit of {limit:,}")
        continue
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

# ---- the verified-human pot (plan 08 part R): nothing below names an address or a nonce by hand; check pot rehearses at the chain's
# own nonce and writes what it saw, live pot refuses unless the chain and the tree are still exactly that, and the records are written
# from the chain's answers after the send.

clean_pot() {
  local dirty
  dirty="$(git status --porcelain -- src script/UnichainSepoliaPot.s.sol script/UnichainSepoliaPool.s.sol script/utils foundry.toml foundry.lock lib)"
  [ -z "$dirty" ] || stop "uncommitted changes in what gets deployed:
$dirty"
  echo "ok   src, the pot script and foundry.toml are committed ($(git rev-parse --short HEAD))"
}

# the record's hook, registry, stats and pool, as the pot script reads them
pot_env() {
  python3 - "$STATE" <<'PY2'
import json, sys
d = json.load(open(sys.argv[1])); e = d["ethUsdc"]
print(f"export HOOK={d['hook']} REGISTRY={e['registry']} STATS={e['stats']} OLD_POOL={e['poolId']}")
PY2
}

pot_on_fork() {
  forge script "$POT_SCRIPT" --sig 'pot()' --rpc-url "$local_rpc" --sender "$DEPLOYER" --unlocked --broadcast -vv \
    > .forge/pot.out || { cat .forge/pot.out; stop "the pot stage failed on the fork"; }
  grep -E "^\s*(SAFE|POT) 0x" .forge/pot.out
  grep -A1 POOL_ID .forge/pot.out | tail -1
}

rehearse_on_fork() {
  cast rpc anvil_setBalance "$STRANGER" 0x16345785D8A0000 --rpc-url "$local_rpc" >/dev/null   # 0.1 test ETH, on the fork only
  FORK=true POT="$1" STRANGER="$STRANGER" forge script "$POT_SCRIPT" --sig 'rehearse()' --rpc-url "$local_rpc" --sender "$DEPLOYER" \
    --unlocked --broadcast -vv > .forge/rehearse.out || { cat .forge/rehearse.out; stop "the rehearsal failed on the fork"; }
  grep -E "POT_HELD|REBATE_PAID|REHEARSED" .forge/rehearse.out
  grep -q "REHEARSED:" .forge/rehearse.out || stop "the rehearsal did not finish"
}

# what the fork's run returned, with the nonce and commit it ran at, for live pot to hold the chain to
write_rehearsed() {
  python3 - "broadcast/local/UnichainSepoliaPot.s.sol/1301/pot-latest.json" "$POT_REHEARSED" "$1" "$(git rev-parse HEAD)" <<'PY2'
import json, sys
src, out, nonce, commit = sys.argv[1:5]
r = json.load(open(src))["returns"]
json.dump({"nonce": int(nonce), "commit": commit, "pot": r["rebate"]["value"], "safe": r["safe"]["value"], "poolId": r["id"]["value"],
           "transactions": len(json.load(open(src))["transactions"])}, open(out, "w"), indent=2)
print(f"ok   rehearsed at nonce {nonce}, commit {commit[:7]}: pot {r['rebate']['value']}, Safe {r['safe']['value']}, pool {r['id']['value']}")
PY2
}

# VERIFY: forge script broadcasts WITHOUT --verify, because forge's --verify first sends one credential request of its own and, on any
# answer but "valid" or "invalid" (a rate limit right after etherscan_check), prints "verifier credential check inconclusive, proceeding
# anyway" (owner, 11-22: "this should not be an issue"). Verification then runs here, in the same command, over every contract the
# stage's broadcast record says was created: ours by forge verify-contract (constructor arguments read from the creation transaction,
# libraries from the record), the Safe (made by Safe's factory, not by us) by the explorer's match to Safe's own verified proxy. Then
# every address is PROVEN verified by the explorer's getsourcecode, and the line "verified N of N" closes it. Any gap exits non-zero
# with the one command that finishes it, which sends nothing: bash script/unichain-sepolia.sh verify <stage>.

stage_record() {
  case "$1" in
    kit) echo "$KIT_RECORD";;
    pot) echo "$POT_RECORD";;
    *) stop "verify kit | verify pot (stage 2, the pool, creates no contract)";;
  esac
}

# one line per created contract: "OURS <address> <path:Name> [--libraries path:Name:address ...]" or "EXTERNAL <address> <name>"
verify_plan() {
  local out
  out="$(forge config --json | python3 -c 'import json,sys;print(json.load(sys.stdin)["out"])')"  # foundry.toml's out, not a guess
  python3 - "$1" "$out" <<'PY2'
import glob, json, sys
rec = json.load(open(sys.argv[1])); out = sys.argv[2]
libs = [f"--libraries {l}" for l in rec.get("libraries", [])]
def target(name):
    found = set()
    for f in glob.glob(f"{out}/*/{name}.json"):
        ct = json.load(open(f)).get("metadata", {}).get("settings", {}).get("compilationTarget", {})
        found |= {f"{k}:{v}" for k, v in ct.items() if v == name and not k.startswith("test/")}
    if len(found) != 1: sys.exit(f"STOP: {name}: {len(found)} build artifacts outside test/ ({sorted(found)}); run forge build")
    return found.pop()
seen = set()
for t in rec["transactions"]:
    if t.get("transactionType") in ("CREATE", "CREATE2") and t.get("contractAddress") and t.get("contractName"):
        a = t["contractAddress"]
        if a.lower() in seen: continue
        seen.add(a.lower())
        print(" ".join(["OURS", a, target(t["contractName"]), *libs]))
    for x in t.get("additionalContracts") or []:
        a = x.get("address")
        if a and a.lower() not in seen:
            seen.add(a.lower())
            print("EXTERNAL", a, x.get("contractName") or "made by a factory")
if not seen: sys.exit("STOP: the record names no created contract")
PY2
}

# the explorer's own answer: source present (or a proxy whose implementation it names). Shows why when it is not.
explorer_has_source() {
  local a="$1" body try why=""
  for try in 1 2 3 4 5 6 7 8 9 10 11 12; do
    body="$(printf 'url = "%s&module=contract&action=getsourcecode&address=%s&apikey=%s"\n' "$VERIFIER_URL" "$a" "$ETHERSCAN_API_KEY" \
      | curl -sS --max-time 15 -K - 2>&1)" || true
    why="$(python3 -c '
import json, sys
try:
    d = json.loads(sys.argv[1])
except Exception:
    print("not JSON: " + sys.argv[1][:120]); sys.exit(0)
r = d.get("result")
if isinstance(r, list) and r and (r[0].get("SourceCode") or r[0].get("Implementation")):
    print("OK"); sys.exit(0)
print(r if isinstance(r, str) else "no source yet")
' "$body")"
    [ "$why" = OK ] && return 0
    echo "     $a: $why (try $try of 12, again in 10 s)" >&2
    sleep 10
  done
  return 1
}

# DRY=1: build each contract's verification payload (standard JSON) offline and print the command, submitting nothing (the fork's
# addresses mean nothing to the explorer); the proof is then exercised on a contract already verified.
verify_stage() {
  local stage="$1" rec plan line kind addr what args n=0 ok=0 failed=""
  rec="$(stage_record "$stage")"
  [ -f "$rec" ] || stop "no broadcast record $rec"
  plan="$(verify_plan "$rec")" || exit 1
  while IFS= read -r line; do
    kind="${line%% *}"; line="${line#* }"; addr="${line%% *}"; what="${line#* }"
    n=$((n + 1))
    if [ "$kind" = OURS ]; then
      # shellcheck disable=SC2086 # the path and each --libraries pair are separate words on purpose
      args=($what)
      if [ -n "${DRY:-}" ]; then
        forge verify-contract "$addr" "${args[@]}" --chain 1301 --show-standard-json-input > .forge/verify-payload.json \
          || stop "could not build the verification payload of ${args[0]}"
        echo "ok   payload built for ${args[0]} ($(wc -c < .forge/verify-payload.json | tr -d ' ') bytes): forge verify-contract $addr ${args[*]} --verifier etherscan --guess-constructor-args --watch"
        rm -f .forge/verify-payload.json
        continue
      fi
      echo "     verifying ${args[0]} at $addr"
      forge verify-contract "$addr" "${args[@]}" --verifier etherscan --verifier-url "$VERIFIER_URL" --chain 1301 \
        --guess-constructor-args --rpc-url "$RPC" --watch --retries 10 --delay 6 > .forge/verify.out 2>&1 \
        || { sed -E "s/${ETHERSCAN_API_KEY:-nokey}/<key>/g" .forge/verify.out | tail -4 >&2; }
    else
      [ -n "${DRY:-}" ] && { echo "ok   $addr ($what) is made by Safe's factory: the explorer matches it to Safe's verified proxy, checked after the send"; continue; }
    fi
    [ "$kind" = OURS ] && what="${what%% *}"   # the source path alone; the library links were passed above
    if explorer_has_source "$addr"; then ok=$((ok + 1)); echo "ok   verified on Uniscan: $addr ($what)"; else failed="$failed $addr"; fi
  done <<< "$plan"
  rm -f .forge/verify.out
  [ -n "${DRY:-}" ] && { echo "ok   $n contracts would be verified for stage $stage"; return 0; }
  echo "verified $ok of $n"
  [ "$ok" = "$n" ] || stop "not verified:$failed. Nothing needs resending; finish it with:  bash script/unichain-sepolia.sh verify $stage"
}

pot_addresses() { python3 -c "import json;p=json.load(open('$STATE'))['pot'];print(p['address'],p['humanCheck'],p['badges'],p['safe'])"; }

rehearsed() { python3 -c "import json;print(json.load(open('$POT_REHEARSED'))['$1'])"; }

# why check pot's record no longer describes what live pot would send, or nothing when it still does: no record, a change in what
# the stage builds and runs (other commits, pages and docs, may land between), or a deployer nonce that moved (every address follows)
pot_stale() {
  local commit n
  [ -f "$POT_REHEARSED" ] || { echo "no rehearsal on this machine yet"; return; }
  commit="$(rehearsed commit)"
  git cat-file -e "$commit^{commit}" 2>/dev/null || { echo "the rehearsal's commit ${commit:0:7} is not in this repository"; return; }
  git diff --quiet "$commit" HEAD -- src script/UnichainSepoliaPot.s.sol script/utils script/unichain-sepolia.sh foundry.toml foundry.lock lib \
    || { echo "the pot stage's files changed since the rehearsal at ${commit:0:7}"; return; }
  n="$(cast nonce "$DEPLOYER" --block pending --rpc-url "$RPC")"
  [ "$n" = "$(rehearsed nonce)" ] || echo "the deployer's nonce is $n, the rehearsal ran at $(rehearsed nonce)"
}

# the record and the pages' record from the chain's answers after live pot: the pool that replaced the record's, the pot, its check,
# its badges, its terms, its weight on the lists (never the split's addresses: those are on chain only)
write_pot() {  # [broadcast record] [record] [pages' record] [rpc]: check pot runs it on the fork's run into copies first
  python3 - "${1:-$POT_RECORD}" "${2:-$STATE}" "${3:-$APP_RECORD}" "${4:-$RPC}" "$POT_REHEARSED" <<'PY2'
import json, re, subprocess, sys
rec_path, state_path, app_path, rpc, reh_path = sys.argv[1:6]
rec = json.load(open(rec_path)); r = rec["returns"]; reh = json.load(open(reh_path))
pid, pot, safe = r["id"]["value"], r["rebate"]["value"], r["safe"]["value"]
for k, v in (("poolId", pid), ("pot", pot), ("safe", safe)):
    if v.lower() != reh[k].lower():
        sys.exit(f"STOP: the send returned {k} {v}, the rehearsal {reh[k]}; nothing written")
import time
def call(to, sig, *args):
    last = ""
    for _ in range(15):  # a load-balanced node may not hold the send's block yet: ask again, 2 s apart
        p = subprocess.run(["cast", "call", to, sig, *args, "--rpc-url", rpc], capture_output=True, text=True)
        if p.returncode == 0 and p.stdout.strip() not in ("", "0x"): return p.stdout.strip()
        last = p.stderr.strip()[:200] or p.stdout.strip(); time.sleep(2)
    sys.exit(f"STOP: {sig} on {to} did not answer after 30 s: {last}")
state = json.load(open(state_path))
hook = call(pot, "hook()(address)")
if hook.lower() != state["hook"].lower(): sys.exit(f"STOP: the pot answers to {hook}, the record's hook is {state['hook']}")
check = call(pot, "human()(address)")
if int(check, 16) != 0: sys.exit(f"STOP: the pot names the human check {check}; it must wait for a World ID check")
check, badges, what = None, None, ""
rate, cap0, cap1 = (int(x.split()[0]) for x in call(pot, "termsOf(bytes32)(uint16,uint112,uint112)", pid).splitlines())
opened = [t for t in rec["transactions"] if (t.get("function") or "").startswith("openWith(")]
if len(opened) != 1: sys.exit("STOP: the send holds no single openWith")
key = re.findall(r"0x[0-9a-fA-F]{40}|-?\d+", opened[0]["arguments"][0])
c0, c1, fee, spacing, khook = key[0], key[1], int(key[2]), int(key[3]), key[4]
enc = subprocess.run(["cast", "abi-encode", "f(address,address,uint24,int24,address)", c0, c1, str(fee), str(spacing), khook], capture_output=True, text=True).stdout.strip()
if subprocess.run(["cast", "keccak", enc], capture_output=True, text=True).stdout.strip().lower() != pid.lower():
    sys.exit("STOP: the opened key does not hash to the returned pool id")
low = int(call(pot, "lowestFee((address,address,uint24,int24,address))(uint24)", f"({c0},{c1},{fee},{spacing},{khook})").split()[0])
share = call(state["hook"], "shareOf(bytes32)((address[],uint16[]))", pid)
names = re.findall(r"0x[0-9a-fA-F]{40}", share); weights = [int(x) for x in re.findall(r"\[([\d, ]+)\]", share)[-1].split(",")]
if not names or names[-1].lower() != pot.lower(): sys.exit("STOP: the pot is not the last name on the swap-fee share list")
old = state["ethUsdc"]
state["ethUsdc"] = {"poolId": pid, "registry": old["registry"], "stats": old["stats"], "currency0": c0, "currency1": c1,
                    "fee": hex(fee), "tickSpacing": spacing, "transactions": [t["hash"] for t in rec["transactions"]]}
state["pot"] = {"address": pot, "safe": safe, "humanCheck": check, "badges": badges, "badgesAreTest": what.startswith("TEST ONLY"),
                "commit": rec.get("commit"), "rateBps": rate, "cap0": str(cap0), "cap1": str(cap1), "lowestFeePips": low,
                "listWeightBps": weights[-1]}
json.dump(state, open(state_path, "w"), indent=2); open(state_path, "a").write("\n")
app = json.load(open(app_path)); m = app["mandate"]
label = m["pools"][0]["label"] if m.get("pools") else "ETH / USDC, changing fee"
note = m["pools"][0].get("note") if m.get("pools") else None
m["pools"] = [{"id": pid, "label": label, "note": note, "key": {"currency0": c0, "currency1": c1, "fee": fee, "tickSpacing": spacing}}]
m["pot"], m["humanCheck"], m["badges"], m["badgesTest"] = pot, check, badges, state["pot"]["badgesAreTest"]
json.dump(app, open(app_path, "w"), indent=2); open(app_path, "a").write("\n")
print(f"wrote {state_path} and {app_path}: pool {pid} (spacing {spacing}), pot {pot}, rate {rate} bps of the lowest fee {low} pips, "
      f"daily caps {cap0} wei and {cap1} USDC units, the pot at {weights[-1]} of 10,000 on the lists, badges test: {state['pot']['badgesAreTest']}")
PY2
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
      pot)
        clean_pot
        nonce="$(cast nonce "$DEPLOYER" --rpc-url "$RPC")"
        guard "$nonce"
        balances "$RPC"
        envs="$(split_env live)" || exit 1; eval "$envs"
        [ -f "$STATE" ] || stop "no $STATE"
        [ "$(echo "$(state_hook)" | lower)" = "$(echo "$EXPECT_HOOK" | lower)" ] || stop "$STATE does not name the rehearsed hook"
        envs="$(pot_env)"; eval "$envs"
        fork_up
        pot_on_fork
        node_gas pot UnichainSepoliaPot.s.sol
        write_rehearsed "$nonce"
        cp "$STATE" .forge/state.copy.json; cp "$APP_RECORD" .forge/app.copy.json
        write_pot broadcast/local/UnichainSepoliaPot.s.sol/1301/pot-latest.json .forge/state.copy.json .forge/app.copy.json "$local_rpc"
        rm -f .forge/state.copy.json .forge/app.copy.json
        etherscan_key; etherscan_check
        POT_RECORD=broadcast/local/UnichainSepoliaPot.s.sol/1301/pot-latest.json DRY=1 verify_stage pot
        explorer_has_source "$EXPECT_HOOK" && echo "ok   the proof step reads a verified contract as verified: $EXPECT_HOOK"
        rehearse_on_fork "$(rehearsed pot)"
        rm -rf broadcast/local/UnichainSepoliaPot.s.sol .forge/cache/local .forge/pot.out .forge/rehearse.out
        echo "check pot done: $(rehearsed transactions) transactions pass on a fork at nonce $nonce with the real split, and the rehearsal holds"
        ;;
      *) stop "check | check pool | check pot";;
    esac
    ;;
  live)
    case "${2:-}" in
      kit)
        clean; guard "$NONCE_KIT"; etherscan_key; etherscan_check
        confirm "stage 1 (libraries, price source, the hook mined for 0x28C8, ETH and USDC on the source)"
        forge script "$SCRIPT" --sig 'kit()' --rpc-url "$RPC" --account "$ACCOUNT" --sender "$DEPLOYER" --broadcast --chain 1301 -vv
        write_kit
        verify_stage kit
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
      pot)
        clean_pot
        # what the stage sends must be byte for byte what check pot rehearsed, at this nonce: a stale rehearsal is run again here, on a
        # fork (it sends nothing), and the live stage goes on only from a fresh one
        why="$(pot_stale)"
        if [ -n "$why" ]; then
          echo "note the rehearsal is stale ($why): rehearsing the pot stage again now, on a fork (sends nothing)"
          bash "$self" check pot || stop "the fresh rehearsal failed (above): nothing was sent"
          why="$(pot_stale)"; [ -z "$why" ] || stop "still stale after the fresh rehearsal: $why"
          echo "ok   rehearsed again at $(rehearsed commit | cut -c1-7), nonce $(rehearsed nonce): on to the live stage"
        fi
        guard "$(rehearsed nonce)"; balances "$RPC"
        envs="$(split_env live)" || exit 1; eval "$envs"
        envs="$(pot_env)"; eval "$envs"
        etherscan_key; etherscan_check
        confirm "the pot stage ($(rehearsed transactions) transactions: the Safe, HumanRebate with no human check (it pays nobody until a World ID check is named), the new ETH/USDC pool with the pot on its lists, the Safe's setTerms)"
        forge script "$POT_SCRIPT" --sig 'pot()' --rpc-url "$RPC" --account "$ACCOUNT" --sender "$DEPLOYER" --broadcast --chain 1301 -vv
        write_pot
        verify_stage pot
        bash "$self" read
        ;;
      *) stop "live kit | live pool | live pot";;
    esac
    ;;
  etherscan)
    etherscan_key; etherscan_check
    ;;
  verify)
    etherscan_key; etherscan_check; verify_stage "${2:-}"
    ;;
  selftest)
    # every live broadcast leaves out forge's --verify and is followed by verify_stage; a copy with --verify put back must fail this
    python3 - "${2:-$self}" <<'PY2'
import re, sys
text = open(sys.argv[1]).read()
bad = []
for m in re.finditer(r"forge script [^\n]*(?:\\\n[^\n]*)*", text):
    cmd = m.group(0)
    if "--broadcast" in cmd and '"$RPC"' in cmd:
        if re.search(r"--verify(\s|$)", cmd): bad.append("a live broadcast still carries --verify: " + cmd.splitlines()[0][:80])
        after = text[m.end():].splitlines()[1:4]  # the three lines straight after the broadcast
        if "ethUsdc()" not in cmd and not any(re.fullmatch(r"\s*verify_stage (kit|pot)", l) for l in after):
            bad.append("no verify_stage right after: " + cmd.splitlines()[0][:80])
if "explorer_has_source" not in text or "verified $ok of $n" not in text: bad.append("the proof step is missing")
if bad: sys.exit("SELFTEST FAILED: " + "; ".join(bad))
print("selftest ok: live broadcasts carry no --verify; each creating stage ends in verify_stage and its explorer proof")
PY2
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
      [ "$(echo "$pid" | lower)" = "$(echo "$EXPECT_POOL" | lower)" ] || python3 -c "import json,sys;sys.exit(0 if json.load(open('$STATE')).get('pot') else 1)" \
        || echo "NOTE: the pool id is not the rehearsed $EXPECT_POOL"
      echo "ok   the ETH/USDC pool is open, curator $curator; deployer shares $(cast call "$hook" 'balanceOf(address,uint256)(uint256)' "$DEPLOYER" "$(cast to-dec "$pid")" --rpc-url "$RPC")"
    fi
    pot="$(python3 -c "import json;p=json.load(open('$STATE')).get('pot');print(p['address'] if p else '')")"
    if [ -n "$pot" ]; then
      [ "$(cast call "$pot" 'hook()(address)' --rpc-url "$RPC" | lower)" = "$(echo "$hook" | lower)" ] || stop "the pot answers to another hook"
      echo "ok   pot $pot: Safe $(cast call "$pot" 'safe()(address)' --rpc-url "$RPC"), human check $(cast call "$pot" 'human()(address)' --rpc-url "$RPC")"
      echo "ok   terms (rate bps, cap0 wei, cap1 USDC units): $(cast call "$pot" 'termsOf(bytes32)(uint16,uint112,uint112)' "$pid" --rpc-url "$RPC" | awk '{print $1}' | paste -sd, -)"
      echo "ok   the pot holds (wei, USDC units): $(cast call "$pot" 'potOf(bytes32)(uint128,uint128)' "$pid" --rpc-url "$RPC" | awk '{print $1}' | paste -sd, -)"
    fi
    ;;
  *) echo "usage: bash script/unichain-sepolia.sh check | check pool | check pot | live kit | live pool | live pot | read | etherscan | verify kit|pot | selftest" >&2; exit 2;;
esac
