#!/usr/bin/env bash
# RangeDesk on any network where Uniswap v4 and Chainlink both run (owner 2026-11-30: "Arrakis chooses ... one at a time ... any
# chain that uniswap and chainlink do same for"). Ethereum first, then Base. The kit is script/RangeDeskKit.s.sol.
#
#   bash script/range-desk.sh doors                      sends nothing: for Ethereum, Base, Unichain and Robinhood Chain, which door a
#                                                        desk would have there (Arrakis's executor, Chainlink CRE's forwarder), read
#                                                        on chain; a network with neither is refused by every other mode
#   bash script/range-desk.sh <net> check                sends nothing: the desk's own tests, Arrakis's live executor choosing a desk
#                                                        pool's width on a fork of <net> (test/fork/Arrakis.fork.t.sol), both doors read
#                                                        on chain, where the desk lands (one address, CreateX's CREATE3), the node's gas
#   bash script/range-desk.sh <net> rehearse             sends nothing: on a local anvil fork of <net> at its head, from the deployer at
#                                                        its live nonce, the desk (stage 1) and the desk's pool with its first deposit
#                                                        and the pot's terms (stage 2), each read back; then Arrakis's live executor
#                                                        chooses 600 on the fork's desk pool and the desk forwards; writes
#                                                        .forge/range-desk-rehearsed-<id>.json (nonce, desk, commit), which live needs
#   RPC_URL=https://rpc.flashbots.net/fast bash script/range-desk.sh ethereum live desk
#   bash script/range-desk.sh base live desk             SENDS stage 1 (one transaction: CreateX's CREATE3 of the desk) from the keystore
#                                                        account ACCOUNT; refuses unless the rehearsal matches this commit and the nonce;
#                                                        verifies the desk on the explorer the hooklist reads AND on Sourcify in the same
#                                                        run; writes "rangeDesk" into deployments/<id>.mandate.json
#   [RPC_URL=…] SEED1=<raw USDC> bash script/range-desk.sh <net> live pool
#                                                        SENDS stage 2: the desk opens its pool (the same lists as the live pool, from the
#                                                        private split file), the deployer's first deposit (at most SEED1 USDC and its
#                                                        worth of ETH at Chainlink's price), through the Safe the pot's terms; records it
#   bash script/range-desk.sh <net> verify               sends no transaction: verifies the recorded desk again
#   bash script/range-desk.sh <net> read                 sends nothing: reads the recorded desk and its pool back
#
# Ethereum's reads and forks go to Alchemy (~/Desktop/claude/fleet/scripts/alchemy-rpc.sh <id>; the keyed URL is never printed), its
# sends to Flashbots Protect, never the public mempool. Base reads and forks through Alchemy too, sends to its public endpoint.
# One heavy job at a time on this Mac: every forge run waits for /tmp/claude-502/heavy.lock. If live stops part way, do not run it
# again: paste the output.
set -euo pipefail
self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
cd "$(dirname "$self")/.."
mkdir -p .forge

stop() { echo "STOP: $*" >&2; exit 1; }
lower() { tr '[:upper:]' '[:lower:]'; }
LOCK=/tmp/claude-502/heavy.lock
locked() { mkdir -p "$(dirname "$LOCK")"; lockf -k "$LOCK" "$@"; }
ALCHEMY=~/Desktop/claude/fleet/scripts/alchemy-rpc.sh
FLASHBOTS_RE='^https://rpc\.flashbots\.net(/fast)?/?(\?.*)?$'
ACCOUNT="${ACCOUNT:-default}"
DEPLOYER=0xA121e1eF31BbF0826aa67dc01e7977e80Af58D73
SCRIPT=script/RangeDeskKit.s.sol:RangeDeskKit
CREATEX=0xba5Ed099633D3B313e4D5F7bdc1305d3c28ba5Ed

net_of() {  # <name>: ID, PUBLIC_RPC, EXPLORER_URL for a network name
  case "$1" in
    ethereum)  ID=1;    PUBLIC_RPC=https://ethereum-rpc.publicnode.com; EXPLORER_URL=https://etherscan.io;;
    base)      ID=8453; PUBLIC_RPC=https://mainnet.base.org; EXPLORER_URL=https://basescan.org;;
    unichain)  ID=130;  PUBLIC_RPC=https://mainnet.unichain.org; EXPLORER_URL=https://uniscan.xyz;;
    robinhood) ID=4663; PUBLIC_RPC=https://rpc.mainnet.chain.robinhood.com; EXPLORER_URL=https://explorer.mainnet.chain.robinhood.com;;
    *) return 1;;
  esac
}

# --- doors: which partner a desk would answer to, on each network ---------------------------------------------------------------
if [ "${1:-}" = doors ]; then
  for n in ethereum base unichain robinhood; do
    net_of "$n"
    out="$(locked forge script "$SCRIPT" --sig 'checkDoors()' --rpc-url "$PUBLIC_RPC" 2>&1 || true)"
    if grep -q RANGE_DESK <<<"$out"; then
      echo "$n ($ID): $(grep -E 'ARRAKIS_EXECUTOR|CRE_FORWARDER|RANGE_DESK' <<<"$out" | sed 's/^ *//' | tr '\n' ';' | sed 's/;$//')"
    else
      echo "$n ($ID): no desk: $(grep -Eo 'neither [^"]*|no Uniswap v4 PoolManager here' <<<"$out" | head -1)"
    fi
  done
  exit 0
fi

NET="${1:-}"; MODE="${2:-}"; STAGE="${3:-}"
net_of "$NET" || { sed -n '2,30p' "$self"; exit 2; }
case "$NET" in
  unichain|robinhood) stop "$NET has neither Arrakis nor a Chainlink CRE write forwarder today: a desk there could choose nothing. Its pools re-centre by the hook itself when the price leaves the range (bash script/range-desk.sh doors)";;
esac
RECORD=deployments/$ID.mandate.json
REHEARSED=.forge/range-desk-rehearsed-$ID.json
SPLIT_FILE="${SPLIT_FILE:-$HOME/.config/estate/mandate-split-$ID.json}"
[ -f "$RECORD" ] || stop "no $RECORD"

# where reads and forks go (READ_RPC: Alchemy, never printed) and where a send goes (RPC)
if [ "$MODE" = live ] || [ "$MODE" = read ] || [ "$MODE" = verify ]; then READ_RPC="${READ_RPC_URL:-$PUBLIC_RPC}"
else READ_RPC="${READ_RPC_URL:-$(bash "$ALCHEMY" "$ID")}"; fi
[[ "$READ_RPC" =~ $FLASHBOTS_RE ]] && stop "READ_RPC_URL is Flashbots Protect: reads need a node that answers eth_call"
RPC="${RPC_URL:-$PUBLIC_RPC}"
redact() { if [ "$READ_RPC" != "$PUBLIC_RPC" ]; then sed "s#${READ_RPC}#<alchemy>#g"; else cat; fi; }
[ "$(cast chain-id --rpc-url "$READ_RPC")" = "$ID" ] || stop "the read node is not chain $ID"

eval "$(python3 - "$RECORD" <<'EOF'
import json, sys
r = json.load(open(sys.argv[1]))
print(f'HOOK={r["hook"]} SAFE={r["safe"]} POT={r["pot"]} REC_DESK={(r.get("rangeDesk") or {}).get("address", "")}')
EOF
)"
export HOOK POT

what_ships() { git status --porcelain -- src script/RangeDeskKit.s.sol script/MainnetKit.s.sol script/utils; }

# the split from the private file (or five stand-ins on a rehearsal), as the kit's pool reads it
split_env() {
  python3 - "$SPLIT_FILE" "${1:-live}" <<'PY'
import json, os, re, sys
path, mode = sys.argv[1:3]
if not os.path.exists(path):
    if mode == "live":
        sys.exit(f"STOP: no split file at {path} (see script/mandate-split.example.json)")
    print("export SPLIT_TO=" + ",".join(f"0x50000000000000000000000000000000000000{i:02x}" for i in range(1, 6)))
    print("export SPLIT_BPS=2000,2000,2000,2000,2000 SHARE_BPS=1000")
    print("echo 'note the rehearsal uses five STAND-IN wallets: live refuses without the split file' >&2")
    sys.exit(0)
d = json.load(open(path))
w, share = d.get("wallets") or [], d.get("shareBps")
bad = []
if not 1 <= len(w) <= 8: bad.append(f"{len(w)} wallets (1 to 8)")
for i, x in enumerate(w, 1):
    if not re.fullmatch(r"0x[0-9a-fA-F]{40}", str(x.get("to", ""))): bad.append(f"wallet {i} is not an address")
if sum(x.get("bps", 0) for x in w) != 10000: bad.append("the bps do not sum to 10,000")
if not isinstance(share, int) or not 1 <= share <= 3000: bad.append(f"shareBps {share!r} (1 to 3,000)")
if bad: sys.exit("STOP: split file " + path + ": " + "; ".join(bad))
print("export SPLIT_TO=" + ",".join(x["to"] for x in w))
print("export SPLIT_BPS=" + ",".join(str(x["bps"]) for x in w) + f" SHARE_BPS={share}")
print(f"echo 'ok   split: {len(w)} wallets from the private file, {share} bps of the swap fees to the same wallets' >&2")
PY
}

nonce_both() {  # <rpc>
  local l p
  l="$(cast nonce "$DEPLOYER" --rpc-url "$1" --block latest)"; p="$(cast nonce "$DEPLOYER" --rpc-url "$1" --block pending)"
  [ "$l" = "$p" ] || stop "the deployer's nonce: latest $l, pending $p (a send is waiting; let it land first)"
  echo "$l"
}

doors() {  # <rpc>: both partners read, and where the desk lands
  locked forge script "$SCRIPT" --sig 'checkDoors()' --rpc-url "$1" > .forge/range-desk-doors.out 2>&1 \
    || { redact < .forge/range-desk-doors.out | tail -8; stop "the doors check failed"; }
  DESK="$(awk '$1=="RANGE_DESK"{print $2}' .forge/range-desk-doors.out)"
  grep -E "ARRAKIS_EXECUTOR|CRE_FORWARDER|RANGE_DESK" .forge/range-desk-doors.out | sed 's/^ */     /'
  [ -n "$DESK" ] || stop "no desk address printed"
}

# the node's own figure for the one creation (tx-handoff BINDING 2026-10-06: forge's simulation does not stand in for it)
node_gas() {  # <rpc>
  local code args salt data
  code="$(forge inspect src/helpers/RangeDesk.sol:RangeDesk bytecode)"
  args="$(locked forge script "$SCRIPT" --sig 'deskArgs(address)' "$HOOK" --rpc-url "$1" --json 2>/dev/null | python3 -c "import json,sys
for l in sys.stdin:
    try: d=json.loads(l)
    except Exception: continue
    r=d.get('returns') or {}
    for v in r.values(): print(v['value'])")"
  salt="$(locked forge script "$SCRIPT" --sig 'saltOf(string)' RangeDesk --json 2>/dev/null | python3 -c "import json,sys
for l in sys.stdin:
    try: d=json.loads(l)
    except Exception: continue
    for v in (d.get('returns') or {}).values(): print(v['value'])")"
  [ -n "$args" ] && [ -n "$salt" ] || stop "could not build the creation's arguments"
  DESK_ARGS="$args"
  data="$(cast calldata 'deployCreate3(bytes32,bytes)' "$salt" "${code}${args#0x}")"
  NODE_GAS="$(cast estimate --from "$DEPLOYER" "$CREATEX" "$data" --rpc-url "$1" 2>&1 | redact)" || stop "the node refused to estimate the creation"
  [[ "$NODE_GAS" =~ ^[0-9]+$ ]] || stop "the node's estimate is not a number: $NODE_GAS"
  echo "ok   the node's estimate for the desk's creation through CreateX: $NODE_GAS gas"
}

check() {
  [ -z "$(what_ships)" ] || stop "uncommitted changes in what gets deployed"
  locked forge test --match-path test/RangeDesk.t.sol > .forge/range-desk-tests.out 2>&1 || { tail -20 .forge/range-desk-tests.out; stop "the desk's tests failed"; }
  echo "ok   test/RangeDesk.t.sol: $(grep -Eo '[0-9]+ passed' .forge/range-desk-tests.out | head -1)"
  local var=ETHEREUM_RPC; [ "$ID" = 8453 ] && var=BASE_RPC
  env "$var=$READ_RPC" bash -c "lockf -k $LOCK forge test --match-path test/fork/Arrakis.fork.t.sol --match-test 'test_fork_${NET}_arrakisExecutor' -vv" 2>&1 | redact > .forge/range-desk-fork.out \
    || { tail -20 .forge/range-desk-fork.out; stop "the fork test failed"; }
  grep -q '\[PASS\]' .forge/range-desk-fork.out || stop "the fork test did not run"
  echo "ok   on a fork of $NET: Arrakis's live executor chose 600 on a desk pool; out of bounds refused; the provider left in full"
  doors "$READ_RPC"
  [ -z "$(cast code "$DESK" --rpc-url "$READ_RPC" | sed 's/^0x$//')" ] || stop "code is already at $DESK on $NET"
  node_gas "$READ_RPC"
}

rehearse() {
  check
  eval "$(split_env rehearse)"
  local port=8562 local_rpc nonce block commit out
  nonce="$(nonce_both "$READ_RPC")"
  anvil --fork-url "$READ_RPC" --port "$port" --auto-impersonate --silent --compute-units-per-second 300 & apid=$!
  trap 'kill $apid 2>/dev/null || true; rm -rf broadcast/local/RangeDeskKit.s.sol .forge/cache/local-rd' EXIT
  local_rpc="http://127.0.0.1:$port"
  for _ in $(seq 1 60); do cast chain-id --rpc-url "$local_rpc" >/dev/null 2>&1 && break; sleep 0.5; done
  case "$(cast rpc web3_clientVersion --rpc-url "$local_rpc")" in *anvil*) ;; *) stop "the local node is not anvil";; esac
  [ "$(cast chain-id --rpc-url "$local_rpc")" = "$ID" ] || stop "the fork is not chain $ID"
  block="$(cast block-number --rpc-url "$local_rpc")"
  export FOUNDRY_BROADCAST=broadcast/local FOUNDRY_CACHE_PATH=.forge/cache/local-rd
  # stage 1, from the deployer at its live nonce and balance
  out=.forge/range-desk-rehearse-desk.out
  locked forge script "$SCRIPT" --sig 'desk()' --rpc-url "$local_rpc" --sender "$DEPLOYER" --unlocked --broadcast --slow \
    --gas-estimate-multiplier 200 -vv > "$out" 2>&1 || { tail -30 "$out"; stop "stage 1 failed on the fork"; }
  [ "$(awk '$1=="DESK"{print $2}' "$out" | lower)" = "$(echo "$DESK" | lower)" ] || stop "the desk landed elsewhere on the fork"
  [ "$(cast nonce "$DEPLOYER" --rpc-url "$local_rpc")" = "$((nonce + 1))" ] || stop "stage 1 did not take exactly one nonce"
  echo "ok   stage 1 on a fork of $NET at block $block: RangeDesk at $DESK (nonce $nonce), every immutable read back"
  # stage 2: the deployer's first deposit, given on the fork only from the PoolManager's USDC and 10 ETH of gas
  export SEED1="${SEED1:-2500000}"
  locked forge script "$SCRIPT" --sig 'deskSeed()' --rpc-url "$local_rpc" > .forge/range-desk-seed.out 2>&1 || { tail -10 .forge/range-desk-seed.out; stop "the first deposit's plan failed"; }
  local max1 c1 pm
  max1="$(awk '$1=="MAX1"{print $2}' .forge/range-desk-seed.out)"
  c1="$(python3 -c "import json;print(json.load(open('$RECORD'))['pool']['currency1'])")"
  pm="$(cast call "$HOOK" 'poolManager()(address)' --rpc-url "$local_rpc")"
  cast rpc anvil_setBalance "$DEPLOYER" 0x8AC7230489E80000 --rpc-url "$local_rpc" >/dev/null
  cast rpc anvil_setBalance "$pm" 0xDE0B6B3A7640000 --rpc-url "$local_rpc" >/dev/null
  cast send "$c1" 'transfer(address,uint256)' "$DEPLOYER" "$((max1 + 10000000))" --from "$pm" --unlocked --rpc-url "$local_rpc" >/dev/null
  echo "note the fork gives the deployer 10 ETH and $max1 + 10 USDC raw units (fork only)"
  out=.forge/range-desk-rehearse-pool.out
  locked forge script "$SCRIPT" --sig 'deskPool()' --rpc-url "$local_rpc" --sender "$DEPLOYER" --unlocked --broadcast --slow \
    --gas-estimate-multiplier 200 -vv > "$out" 2>&1 || { tail -30 "$out"; stop "stage 2 failed on the fork"; }
  local spacing pool_id
  spacing="$(awk '$1=="SPACING"{print $2}' "$out")"; pool_id="$(grep -A1 POOL_ID "$out" | tail -1 | tr -d ' ')"
  echo "ok   stage 2 on the fork: the desk's pool $pool_id (spacing $spacing) opened with the lists and seeded; the pot's terms set through the Safe"
  # Arrakis's live executor chooses on the fork's desk pool, and the desk forwards what it holds
  local exec key
  exec="$(cast call "$(cast call "$DESK" 'arrakis()(address)' --rpc-url "$local_rpc")" 'universalExecutor()(address)' --rpc-url "$local_rpc")"
  key="(0x0000000000000000000000000000000000000000,$c1,8388608,$spacing,$HOOK)"
  cast rpc anvil_mine 0x1 --rpc-url "$local_rpc" >/dev/null
  cast rpc anvil_setBalance "$exec" 0xDE0B6B3A7640000 --rpc-url "$local_rpc" >/dev/null
  cast send "$DESK" 'choose((address,address,uint24,int24,address),int24,uint256)' "$key" 600 "$(( $(date +%s) + 3600 ))" \
    --from "$exec" --unlocked --rpc-url "$local_rpc" >/dev/null || stop "Arrakis's executor could not choose on the fork"
  local width
  # Store.Book's first two words are lower and upper (int24, sign-extended)
  width="$(cast call "$HOOK" 'bookOf(bytes32)' "$pool_id" --rpc-url "$local_rpc" | python3 -c "import sys
h=sys.stdin.read().strip()[2:]
w=lambda i:int(h[64*i:64*i+64],16)
s=lambda v:v-(1<<256) if v>>255 else v
print(s(w(1))-s(w(0)))")"
  [ "$width" = 600 ] || stop "after Arrakis chose 600 the range is $width wide"
  cast send "$DESK" 'forward((address,address,uint24,int24,address))' "$key" --from 0x000000000000000000000000000000000000dEaD --unlocked --rpc-url "$local_rpc" >/dev/null \
    || stop "forward failed on the fork"
  echo "ok   on the fork, Arrakis's live executor $exec chose 600 for the desk's pool; forward ran"
  commit="$(git rev-parse --short HEAD)"
  python3 - "$REHEARSED" "$nonce" "$DESK" "$commit" "$block" "$NODE_GAS" "$spacing" <<'EOF'
import json, sys
f, nonce, desk, commit, block, node, spacing = sys.argv[1:8]
json.dump({"nonce": int(nonce), "rangeDesk": desk, "commit": commit, "forkBlock": int(block), "nodeGas": int(node),
           "spacing": int(spacing)}, open(f, "w"), indent=2)
EOF
  rm -rf cache/RangeDeskKit.s.sol/"$ID" 2>/dev/null || true
  echo "ok   wrote $REHEARSED; live sends this exact creation and refuses if the nonce or the commit moved"
}

record_desk() {  # <address> <broadcast record>
  python3 - "$RECORD" "$1" "$2" "$ID" <<'EOF'
import json, subprocess, sys
rec_path, desk, bcast, cid = sys.argv[1:5]
text = open(rec_path).read()
d = json.loads(text)
d["rangeDesk"] = {"address": desk, "record": bcast}
open(rec_path, "w").write(json.dumps(d, indent=2) + ("\n" if text.endswith("\n") else ""))
print(f"ok   rangeDesk {desk} written to {rec_path}")
EOF
}

verify_desk() {  # <broadcast record>
  local left=""
  python3 script/utils/explorer_verify.py sourcify "$1" "$ID" "${VERIFY_MINUTES:-30}" || left="$left sourcify"
  python3 script/utils/explorer_verify.py verify "$1" "$ID" "${VERIFY_MINUTES:-30}" || left="$left explorer"
  [ -z "$left" ] || stop "not verified yet on:$left. The desk is live. Resume: bash script/range-desk.sh $NET verify"
  echo "ok   the desk is verified on Sourcify and on $EXPLORER_URL"
}

live_desk() {
  if [ "$ID" = 1 ]; then [[ "$RPC" =~ $FLASHBOTS_RE ]] || stop "RPC_URL is not Flashbots Protect: run it with  RPC_URL=https://rpc.flashbots.net/fast"; fi
  [ "$(cast chain-id --rpc-url "$RPC")" = "$ID" ] || stop "the send endpoint is not chain $ID"
  [ -z "$REC_DESK" ] || stop "$RECORD already names a rangeDesk ($REC_DESK)"
  [ -z "$(what_ships)" ] || stop "uncommitted changes in what gets deployed"
  [ -f "$REHEARSED" ] || stop "no rehearsal: run  bash script/range-desk.sh $NET rehearse  first"
  local nonce r_nonce r_commit r_desk out bcast
  r_nonce="$(python3 -c "import json;print(json.load(open('$REHEARSED'))['nonce'])")"
  r_commit="$(python3 -c "import json;print(json.load(open('$REHEARSED'))['commit'])")"
  r_desk="$(python3 -c "import json;print(json.load(open('$REHEARSED'))['rangeDesk'])")"
  nonce="$(nonce_both "$READ_RPC")"
  [ "$nonce" = "$r_nonce" ] || stop "the deployer's nonce is $nonce; the rehearsal was at $r_nonce: rehearse again"
  git diff --quiet "$r_commit" HEAD -- src script/RangeDeskKit.s.sol script/MainnetKit.s.sol script/utils || stop "what gets deployed changed since the rehearsal at $r_commit: rehearse again"
  doors "$READ_RPC"
  [ "$(echo "$DESK" | lower)" = "$(echo "$r_desk" | lower)" ] || stop "the desk's address moved since the rehearsal"
  [ -z "$(cast code "$DESK" --rpc-url "$READ_RPC" | sed 's/^0x$//')" ] || stop "code is already at $DESK"
  node_gas "$READ_RPC"
  echo "plan one transaction from $DEPLOYER at nonce $nonce on $NET ($ID): CreateX CREATE3 of RangeDesk at $DESK"
  echo "     hook $HOOK; Arrakis chooses; one CRE workflow (mandate-range-chooser) may report; the curator's rest goes to the Safe $SAFE"
  [ -t 0 ] || stop "live needs a terminal"
  printf 'Type SEND to deploy RangeDesk from %s on %s: ' "$DEPLOYER" "$NET"; read -r word; [ "$word" = SEND ] || stop "not sent"
  out=.forge/range-desk-live-desk.out
  locked forge script "$SCRIPT" --sig 'desk()' --rpc-url "$RPC" --account "$ACCOUNT" --sender "$DEPLOYER" --broadcast --slow \
    --chain "$ID" --gas-estimate-multiplier 200 -vv > "$out" 2>&1 || { tail -20 "$out"; stop "the deploy stopped: paste this output, do not run it again"; }
  [ "$(awk '$1=="DESK"{print $2}' "$out" | lower)" = "$(echo "$DESK" | lower)" ] || stop "no desk line in the output: paste $out"
  for _ in $(seq 1 60); do [ -n "$(cast code "$DESK" --rpc-url "$READ_RPC" 2>/dev/null | sed 's/^0x$//')" ] && break; sleep 3; done
  locked forge script "$SCRIPT" --sig 'checkDesk(address,address)' "$DESK" "$HOOK" --rpc-url "$READ_RPC" >/dev/null 2>&1 || stop "the desk did not read back from the public node"
  echo "ok   RangeDesk at $DESK on $NET, every immutable read back from the public node"
  bcast="broadcast/RangeDeskKit.s.sol/$ID/desk-latest.json"
  record_desk "$DESK" "$bcast"
  verify_desk "$bcast"
  echo "DONE RangeDesk on $NET at $DESK. Commit $RECORD and $bcast. Next: SEED1=<raw USDC> bash script/range-desk.sh $NET live pool"
}

live_pool() {
  if [ "$ID" = 1 ]; then [[ "$RPC" =~ $FLASHBOTS_RE ]] || stop "RPC_URL is not Flashbots Protect: run it with  RPC_URL=https://rpc.flashbots.net/fast"; fi
  [ -n "$REC_DESK" ] || stop "$RECORD names no rangeDesk yet: live desk first"
  : "${SEED1:?set SEED1, the most the first deposit may take of USDC in raw units (the pool opens with its first deposit, never empty)}"
  eval "$(split_env live)"
  local out max0 max1 c1 have nonce
  locked forge script "$SCRIPT" --sig 'deskSeed()' --rpc-url "$READ_RPC" > .forge/range-desk-seed.out 2>&1 || { tail -10 .forge/range-desk-seed.out; stop "the first deposit's plan failed"; }
  max0="$(awk '$1=="MAX0"{print $2}' .forge/range-desk-seed.out)"; max1="$(awk '$1=="MAX1"{print $2}' .forge/range-desk-seed.out)"
  c1="$(python3 -c "import json;print(json.load(open('$RECORD'))['pool']['currency1'])")"
  have="$(cast call "$c1" 'balanceOf(address)(uint256)' "$DEPLOYER" --rpc-url "$READ_RPC" | cut -d' ' -f1)"
  [ "$(python3 -c "print(int($have >= $max1))")" = 1 ] || stop "the deployer holds $have USDC raw units; the first deposit may take $max1"
  # gas room: 8000000 gas at twice the node's gas price now (forge put stage 2 at 2685198 on the Ethereum fork; live doubles the limits)
  local room; room="$(python3 -c "print(8000000 * 2 * $(cast gas-price --rpc-url "$READ_RPC"))")"
  [ "$(python3 -c "print(int($(cast balance "$DEPLOYER" --rpc-url "$READ_RPC") >= $max0 + $room))")" = 1 ] || stop "the deployer holds under $max0 wei plus $room wei of gas room"
  nonce="$(nonce_both "$READ_RPC")"
  echo "plan from $DEPLOYER at nonce $nonce on $NET: the desk opens its pool (lists from the private file), the first deposit of at most $max0 wei and $max1 USDC raw units, the pot's terms through the Safe"
  [ -t 0 ] || stop "live needs a terminal"
  printf 'Type SEND to open the desk pool on %s: ' "$NET"; read -r word; [ "$word" = SEND ] || stop "not sent"
  out=.forge/range-desk-live-pool.out
  locked forge script "$SCRIPT" --sig 'deskPool()' --rpc-url "$RPC" --account "$ACCOUNT" --sender "$DEPLOYER" --broadcast --slow \
    --chain "$ID" --gas-estimate-multiplier 200 -vv > "$out" 2>&1 || { tail -20 "$out"; stop "stage 2 stopped: paste this output, do not run it again"; }
  local spacing pool_id
  spacing="$(awk '$1=="SPACING"{print $2}' "$out")"; pool_id="$(grep -A1 POOL_ID "$out" | tail -1 | tr -d ' ')"
  python3 - "$RECORD" "$pool_id" "$spacing" "$c1" <<'EOF'
import json, sys
path, pid, sp, c1 = sys.argv[1:5]
text = open(path).read(); d = json.loads(text)
d["rangeDesk"]["pool"] = {"id": pid, "currency0": "0x0000000000000000000000000000000000000000", "currency1": c1,
                          "fee": "0x800000", "tickSpacing": int(sp), "hooks": d["hook"]}
open(path, "w").write(json.dumps(d, indent=2) + ("\n" if text.endswith("\n") else ""))
print(f"ok   the desk's pool {pid} (spacing {sp}) written to {path}")
EOF
  echo "DONE the desk's pool on $NET. Commit $RECORD and broadcast/RangeDeskKit.s.sol/$ID/deskPool-latest.json."
}

read_back() {
  [ -n "$REC_DESK" ] || stop "$RECORD names no rangeDesk yet"
  locked forge script "$SCRIPT" --sig 'checkDesk(address,address)' "$REC_DESK" "$HOOK" --rpc-url "$READ_RPC" >/dev/null 2>&1 || stop "the desk does not read back"
  echo "ok   RangeDesk $REC_DESK on $NET: hook, opener, Arrakis, forwarder, workflow and payee read back; Arrakis's executor chooses"
}

case "$MODE" in
  check) check ;;
  rehearse) rehearse ;;
  live) case "$STAGE" in desk) live_desk;; pool) live_pool;; *) stop "live desk | live pool";; esac ;;
  verify) [ -n "$REC_DESK" ] || stop "no rangeDesk in $RECORD"; verify_desk "$(python3 -c "import json;print(json.load(open('$RECORD'))['rangeDesk']['record'])")" ;;
  read) read_back ;;
  *) sed -n '2,30p' "$self"; exit 2 ;;
esac
