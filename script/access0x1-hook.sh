#!/usr/bin/env bash
# The Access0x1 Hook (src/Hook.sol, contract Hook), BARE: one transaction per network. The hook is created through CreateX's CREATE3 at one
# address on every network, 0x26d74318430E761643E81B6434b9dC89b9a868c0 (bits 0x28C0; try 5599 of the label "Access0x1Hook", mined
# by script/utils/mine_one_address.py, whose control finds the live hook's own address). It is linked to the six libraries that
# are ALREADY live on the network (read from the live hook's own code and proven to be this build's, script/utils/live_libraries.py) and gets
# the live hook's PoolManager and price sources, read from the chain. Nothing else is deployed.
#
#   bash script/access0x1-hook.sh <net> rehearse   sends nothing: builds the hook linked to the live libraries, asks the node for
#                                                  the creation's gas, creates it on a local anvil fork from the deployer at its
#                                                  live nonce and reads it back; writes .forge/access0x1-hook-rehearsed-<id>.json
#   RPC_URL=https://rpc.flashbots.net/fast bash script/access0x1-hook.sh ethereum live
#   bash script/access0x1-hook.sh <net> live       SENDS one transaction from the keystore account ACCOUNT (default "default");
#                                                  refuses unless the rehearsal matches this commit and the nonce; reads back,
#                                                  writes "access0x1Hook" into the record, then verifies
#   bash script/access0x1-hook.sh <net> record     sends nothing: for a creation that landed while live stopped before the record
#   bash script/access0x1-hook.sh <net> verify     sends no transaction: verifies on the explorer and on Sourcify
#   bash script/access0x1-hook.sh <net> read       sends nothing: reads the hook back
#
# <net>: sepolia (Ethereum's test network: the one test before mainnet), unichain-sepolia, ethereum, base, unichain. If live stops part way, do not run it again: paste the output.
set -euo pipefail
self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
cd "$(dirname "$self")/.."
mkdir -p .forge
stop() { echo "STOP: $*" >&2; exit 1; }
lower() { tr '[:upper:]' '[:lower:]'; }
LOCK=/tmp/claude-502/heavy.lock
locked() { mkdir -p "$(dirname "$LOCK")"; lockf -k "$LOCK" "$@"; }
ALCHEMY=~/Desktop/claude/fleet/scripts/alchemy-rpc.sh
ACCOUNT="${ACCOUNT:-default}"
DEPLOYER=0xA121e1eF31BbF0826aa67dc01e7977e80Af58D73
CREATEX=0xba5Ed099633D3B313e4D5F7bdc1305d3c28ba5Ed
SALT=0xa121e1ef31bbf0826aa67dc01e7977e80af58d73005bd9dd40cbf4a3ef02886e
HOOK=0x26d74318430E761643E81B6434b9dC89b9a868c0
NAME=src/Hook.sol:Hook

NET="${1:-}"; MODE="${2:-}"
case "$NET" in
  ethereum)         ID=1;    PUBLIC_RPC=https://ethereum-rpc.publicnode.com;;
  base)             ID=8453; PUBLIC_RPC=https://mainnet.base.org;;
  unichain)         ID=130;  PUBLIC_RPC=https://mainnet.unichain.org;;
  unichain-sepolia) ID=1301; PUBLIC_RPC=https://sepolia.unichain.org;;
  sepolia)          ID=11155111; PUBLIC_RPC=https://ethereum-sepolia-rpc.publicnode.com;;
  robinhood)        ID=4663; PUBLIC_RPC=https://rpc.mainnet.chain.robinhood.com;;
  *) awk 'NR>1 && /^set -euo pipefail/{exit} NR>1' "$self"; exit 2;;
esac
RECORD=deployments/$ID.mandate.json; [ "$ID" != 11155111 ] || RECORD=deployments/$ID.testnet.json; REHEARSED=.forge/access0x1-hook-rehearsed-$ID.json
[ -f "$RECORD" ] || stop "no $RECORD"
READ_RPC="${READ_RPC_URL:-$( { bash "$ALCHEMY" "$ID" 2>/dev/null || true; } | grep . || echo "$PUBLIC_RPC")}"
[ "$MODE" = live ] || [ "$MODE" = read ] || [ "$MODE" = verify ] && READ_RPC="${READ_RPC_URL:-$PUBLIC_RPC}"
RPC="${RPC_URL:-$PUBLIC_RPC}"
redact() { sed "s#${READ_RPC}#<node>#g"; }
[ "$(cast chain-id --rpc-url "$READ_RPC")" = "$ID" ] || stop "the read node is not chain $ID"
export FOUNDRY_OUT=.forge/out-hook-$ID FOUNDRY_CACHE_PATH=.forge/cache-hook-$ID

LIVE="$(python3 -c "import json;print(json.load(open('$RECORD'))['hook'])")"
# The live hook's six libraries, read from the chain and proven to be this build's (script/utils/live_libraries.py)
LIB_LINES="$(python3 script/utils/live_libraries.py "$READ_RPC" "$LIVE")" || exit 1
LIBS=(); while IFS= read -r l; do LIBS+=(--libraries "$l"); done <<< "$LIB_LINES"
[ "${#LIBS[@]}" = 12 ] || stop "the live hook does not name six libraries"

build() {
  [ -z "$(git status --porcelain -- src script/access0x1-hook.sh script/utils/live_libraries.py)" ] || stop "uncommitted changes in what gets deployed"
  locked forge build src/Hook.sol "${LIBS[@]}" > .forge/access0x1-hook-build.out 2>&1 || { tail -20 .forge/access0x1-hook-build.out; stop "the build failed"; }
  CODE="$(python3 -c "import json;print(json.load(open('$FOUNDRY_OUT/Hook.sol/Hook.json'))['bytecode']['object'])")"
  case "$CODE" in *__\$*) stop "the creation code still has an unlinked library";; esac
  MANAGER="$(cast call "$LIVE" 'poolManager()(address)' --rpc-url "$READ_RPC")"; SOURCES="$(cast call "$LIVE" 'sources()(address)' --rpc-url "$READ_RPC")"
  ARGS="$(cast abi-encode 'f(address,address)' "$MANAGER" "$SOURCES")"
  DATA="$(cast calldata 'deployCreate3(bytes32,bytes)' "$SALT" "${CODE}${ARGS#0x}")"
  echo "ok   built at $(git rev-parse --short HEAD), linked to the six live libraries of $NET (each proven on chain to be this build's); PoolManager $MANAGER, sources $SOURCES (the live hook's own)"
}

read_back() {  # <rpc>
  local code p
  code="$(cast code "$HOOK" --rpc-url "$1")"; [ "${#code}" -gt 1000 ] || stop "no code at $HOOK"
  [ "$(cast call "$HOOK" 'poolManager()(address)' --rpc-url "$1")" = "$MANAGER" ] || stop "the hook's PoolManager is not $MANAGER"
  [ "$(cast call "$HOOK" 'sources()(address)' --rpc-url "$1")" = "$SOURCES" ] || stop "the hook's sources are not $SOURCES"
  p="$(cast call "$HOOK" 'getHookPermissions()((bool,bool,bool,bool,bool,bool,bool,bool,bool,bool,bool,bool,bool,bool))' --rpc-url "$1")"
  [ "$p" = "(true, false, true, false, false, false, true, true, false, false, false, false, false, false)" ] || stop "the hook's permissions are not 0x28C0's: $p"
  # park is refused by the hook itself; a join on a pool that does not exist reaches the live Money library and comes back with its own error
  # a refused call makes cast exit non-zero, so its words are taken first and searched after (pipefail would hide a match)
  local key="(0x0000000000000000000000000000000000000000,$SOURCES,500,10,$HOOK)" said
  said="$(cast call "$HOOK" 'park((address,address,uint24,int24,address),bool,uint128,uint160,uint40)' "$key" true 1 0 0 --rpc-url "$1" 2>&1 || true)"
  case "$said" in *"$(cast sig 'NoParkingInThisHook()')"*|*NoParkingInThisHook*) ;; *) stop "park is not refused with NoParkingInThisHook: ${said:0:160}";; esac
  said="$(cast call "$HOOK" 'join((address,address,uint24,int24,address),uint256,uint256,uint256,address,uint256)' "$key" 1 1 1 "$DEPLOYER" 99999999999 --from "$DEPLOYER" --rpc-url "$1" 2>&1 || true)"
  case "$said" in *"$(cast sig 'UnknownPool()')"*|*UnknownPool*) ;; *) stop "a join on an unknown pool did not come back with UnknownPool from the Money library: ${said:0:160}";; esac
  echo "ok   $HOOK reads back: $(( (${#code} - 2) / 2 )) bytes, PoolManager, sources, permissions 0x28C0, park refused, the Money library answers"
}

estimate() {  # <rpc>
  [ -z "$(cast code "$HOOK" --rpc-url "$1" | sed 's/^0x$//')" ] || stop "code is already at $HOOK on $NET"
  local got; got="$(cast call "$CREATEX" "$DATA" --from "$DEPLOYER" --rpc-url "$1" | sed 's/^0x0*//')"
  [ "$(echo "$got" | lower)" = "$(echo "${HOOK#0x}" | lower)" ] || stop "the creation would land at 0x$got, not $HOOK"
  NODE_GAS="$(cast estimate --from "$DEPLOYER" "$CREATEX" "$DATA" --rpc-url "$1")"; [[ "$NODE_GAS" =~ ^[0-9]+$ ]] || stop "no gas estimate: $NODE_GAS"
  LIMIT=$((NODE_GAS * 13 / 10))
  echo "ok   the node: the creation lands at $HOOK for $NODE_GAS gas; the send carries a limit of $LIMIT"
}

# A read node can be a block behind the node that took the send (Sepolia, 2026-12-02: the read-back found no code one second after
# a creation that had landed). Wait until the read node has reached the receipt's block before reading anything back.
wait_for_block() {  # <rpc> <block>
  local b; for _ in $(seq 1 90); do b="$(cast block-number --rpc-url "$1" 2>/dev/null || echo 0)"; [ "$b" -ge "$2" ] && return 0; sleep 2; done
  stop "the read node has not reached block $2 after 3 minutes: the send is in .forge/access0x1-hook-live-$ID.json; run '$NET record', do not send again"
}

write_record() {  # <tx hash>
  python3 - "$RECORD" "$HOOK" "$1" "$(git rev-parse --short HEAD)" "$MANAGER" "$SOURCES" "$LIB_LINES" <<'PY'
import json, sys
f, hook, tx, commit, manager, sources, libs = sys.argv[1:8]
d = json.load(open(f)); d["access0x1Hook"] = {"contract": "src/Hook.sol:Hook", "address": hook, "transaction": tx, "commit": commit, "bits": "0x28C0", "poolManager": manager, "sources": sources, "libraries": libs.split("\n")}
json.dump(d, open(f, "w"), indent=2); open(f, "a").write("\n")
PY
  echo "ok   LIVE on $NET: the hook at $HOOK, transaction $1; recorded in $RECORD (commit it)"
}

nonce_both() { local l p; l="$(cast nonce "$DEPLOYER" --rpc-url "$1" --block latest)"; p="$(cast nonce "$DEPLOYER" --rpc-url "$1" --block pending)"
  [ "$l" = "$p" ] || stop "the deployer's nonce: latest $l, pending $p (a send is waiting)"; echo "$l"; }

case "$MODE" in
  rehearse)
    build; estimate "$READ_RPC"; nonce="$(nonce_both "$READ_RPC")"
    port=8567; anvil --fork-url "$READ_RPC" --port "$port" --auto-impersonate --silent & apid=$!; trap 'kill $apid 2>/dev/null || true' EXIT
    local_rpc="http://127.0.0.1:$port"; for _ in $(seq 1 60); do cast chain-id --rpc-url "$local_rpc" >/dev/null 2>&1 && break; sleep 0.5; done
    [ "$(cast chain-id --rpc-url "$local_rpc")" = "$ID" ] || stop "the fork is not chain $ID"
    cast rpc anvil_setBalance "$DEPLOYER" 0x8AC7230489E80000 --rpc-url "$local_rpc" >/dev/null
    cast send "$CREATEX" "$DATA" --from "$DEPLOYER" --unlocked --gas-limit "$LIMIT" --rpc-url "$local_rpc" --json > .forge/access0x1-hook-rehearse.json 2>&1 || { tail -5 .forge/access0x1-hook-rehearse.json | redact; stop "the creation failed on the fork"; }
    used="$(python3 -c "import json;d=json.load(open('.forge/access0x1-hook-rehearse.json'));assert d['status'] in ('0x1',1,'1'),d['status'];print(int(d['gasUsed'],16))")"
    [ "$(cast nonce "$DEPLOYER" --rpc-url "$local_rpc")" = "$((nonce + 1))" ] || stop "the creation did not take exactly one nonce"
    read_back "$local_rpc"
    python3 -c "import json,sys;json.dump({'nonce':int(sys.argv[1]),'hook':sys.argv[2],'commit':sys.argv[3],'nodeGas':int(sys.argv[4]),'gasLimit':int(sys.argv[5]),'gasUsedOnFork':int(sys.argv[6])},open(sys.argv[7],'w'),indent=2)" "$nonce" "$HOOK" "$(git rev-parse --short HEAD)" "$NODE_GAS" "$LIMIT" "$used" "$REHEARSED"
    echo "ok   rehearsed on a fork of $NET: nonce $nonce, $used gas used; wrote $REHEARSED";;
  live)
    [ -f "$REHEARSED" ] || stop "rehearse first"
    build; estimate "$READ_RPC"; nonce="$(nonce_both "$READ_RPC")"
    python3 -c "import json,sys;d=json.load(open(sys.argv[1]));assert d['commit']==sys.argv[2] and d['nonce']==int(sys.argv[3]),'the rehearsal is for commit %s nonce %s: rehearse again'%(d['commit'],d['nonce'])" "$REHEARSED" "$(git rev-parse --short HEAD)" "$nonce" || exit 1
    [ "$ID" != 1 ] || [[ "$RPC" =~ ^https://rpc\.flashbots\.net ]] || stop "Ethereum sends go through Flashbots Protect: RPC_URL=https://rpc.flashbots.net/fast"
    [ -t 0 ] || stop "live needs a terminal"
    echo "This SENDS one transaction on $NET (chain $ID) from $DEPLOYER at nonce $nonce: the creation of Access0x1Hook at $HOOK, gas limit $LIMIT."
    read -r -p "Type SEND to send it: " word; [ "$word" = SEND ] || stop "not sent"
    cast send "$CREATEX" "$DATA" --account "$ACCOUNT" --nonce "$nonce" --gas-limit "$LIMIT" --rpc-url "$RPC" --json > .forge/access0x1-hook-live-$ID.json || stop "the send failed: paste the output, do not run live again"
    read -r tx block < <(python3 -c "import json;d=json.load(open('.forge/access0x1-hook-live-$ID.json'));assert d['status'] in ('0x1',1,'1'),'status '+str(d['status']);print(d['transactionHash'],int(d['blockNumber'],16))")
    wait_for_block "$READ_RPC" "$block"; read_back "$READ_RPC"; write_record "$tx"
    exec bash "$self" "$NET" verify;;
  record)  # for a creation that LANDED while live stopped before writing the record: sends nothing
    read -r tx block < <(python3 -c "import json;d=json.load(open('.forge/access0x1-hook-live-$ID.json'));assert d['status'] in ('0x1',1,'1'),'status '+str(d['status']);print(d['transactionHash'],int(d['blockNumber'],16))")
    MANAGER="$(cast call "$LIVE" 'poolManager()(address)' --rpc-url "$READ_RPC")"; SOURCES="$(cast call "$LIVE" 'sources()(address)' --rpc-url "$READ_RPC")"
    wait_for_block "$READ_RPC" "$block"; read_back "$READ_RPC"; write_record "$tx"
    exec bash "$self" "$NET" verify;;
  verify)
    build; read_back "$READ_RPC"
    set +e; . ~/.config/estate/etherscan.env 2>/dev/null; set -e
    [ "$ID" = 4663 ] || ETHERSCAN_API_KEY="${ETHERSCAN_API_KEY:-}" locked forge verify-contract "$HOOK" "$NAME" --constructor-args "$ARGS" "${LIBS[@]}" --chain "$ID" --watch 2>&1 | redact | tail -4 || echo "note the explorer verification did not finish: run verify again"
    locked forge verify-contract "$HOOK" "$NAME" --constructor-args "$ARGS" "${LIBS[@]}" --chain "$ID" --verifier sourcify --watch 2>&1 | redact | tail -3 || echo "note Sourcify did not finish: run verify again";;
  read) MANAGER="$(cast call "$LIVE" 'poolManager()(address)' --rpc-url "$READ_RPC")"; SOURCES="$(cast call "$LIVE" 'sources()(address)' --rpc-url "$READ_RPC")"; read_back "$READ_RPC";;
  *) awk 'NR>1 && /^set -euo pipefail/{exit} NR>1' "$self"; exit 2;;
esac
