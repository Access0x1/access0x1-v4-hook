#!/usr/bin/env bash
# deploy.sh — puts Access0x1V4Hook on a public testnet: predict, then send, then prove. Testnets only.
#
#   script/deploy.sh <chain> <sender> check      the live chain: chain id, nonce, balance, a dry run, and the NODE's own
#                                                gas estimate for every transaction against the limit forge will send
#   script/deploy.sh <chain> <sender> rehearse   the same deploy on a local fork of that chain, the sender impersonated;
#                                                ends with the same read-back the live run ends with
#   script/deploy.sh <chain> <sender> send [ks]  signs from the Foundry keystore [ks] (default `deployer`), in a real terminal only,
#                                                after you type SEND; then reads back
#   script/deploy.sh <chain> <sender> read       cast calls against the chain: code, permission bits, PoolManager,
#                                                price owner and feeds; ends in PASS or DIFFERENT
#   script/deploy.sh <chain> <sender> verify     every contract the deploy created, checked on Sourcify and verified if not
#                                                (send already verifies with --verify; this finishes what did not)
#
# send writes deployments/<chainId>.deploy.json, the public half of forge's record (libraries, every contract created,
# every receipt), to be committed beside deployments/<chainId>.json: forge's own broadcast/ is gitignored, and a local
# cleanup once deleted a live chain's copy (2026-11-05). verify reads it first.
#
# <chain> is unichain-sepolia, base-sepolia, arbitrum-sepolia, sepolia or robinhood-testnet (aliases in foundry.toml,
# keyless public endpoints).
# <sender> is the keystore's address: `cast wallet address --account deployer` prints it (it asks for the password).
# Then AddTokens registers the chain's list, and 01 to 04 run the pool's life, each with the same --account.
# Nothing is read from the environment, and no key appears in a file or a command line.
set -euo pipefail
self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
cd "$(dirname "$self")/.."

usage() { sed -n '2,21p' "$self" >&2; exit 2; }
[ $# = 3 ] || [ $# = 4 ] || usage
CHAIN_NAME=$1 SENDER=$2 MODE=$3
case "$CHAIN_NAME" in
  unichain-sepolia) CHAIN=1301;     RPC=https://sepolia.unichain.org ;;
  base-sepolia)     CHAIN=84532;    RPC=https://sepolia.base.org ;;
  sepolia)
    # Measured 2026-11-04: the node prices the hook's creation at 36,205,255 gas (Sepolia charges creation far above
    # forge's model), over twice EIP-7825's 16,777,216 cap on one transaction. Sepolia keeps its feed list for reads.
    echo "STOP: the hook cannot be created on Sepolia (36,205,255 gas against the 16,777,216 per-transaction cap)" >&2
    exit 2 ;;
  arbitrum-sepolia) CHAIN=421614;   RPC=https://sepolia-rollup.arbitrum.io/rpc ;;
  robinhood-testnet) CHAIN=46630;   RPC=https://rpc.testnet.chain.robinhood.com ;;
  *) echo "STOP: testnets only (unichain-sepolia, base-sepolia, arbitrum-sepolia, sepolia, robinhood-testnet)" >&2; exit 2 ;;
esac
[[ "$SENDER" =~ ^0x[0-9a-fA-F]{40}$ ]] || { echo "STOP: <sender> must be an address" >&2; exit 2; }

ACCOUNT=${4:-deployer}
[[ "$ACCOUNT" =~ ^[A-Za-z0-9_.-]+$ ]] || { echo "STOP: keystore name must be letters, digits, . _ -" >&2; exit 2; }
SCRIPT=script/00_DeployHook.s.sol
MULT=200   # forge's gas estimate × 2: testnets price contract creation above forge's own EVM (tx-handoff, 2026-10-06)
REC=broadcast/00_DeployHook.s.sol/$CHAIN
DRY=$REC/dry-run/run-latest.json
FORK_PORT=8561

DEP=deployments/$CHAIN.deploy.json

# The public half of forge's record of the deploy, kept in the repository: no RPC URL, no key, nothing from cache/.
record_deploy() {
  jq --arg commit "$(git rev-parse HEAD)" '{
    chainId: .chain,
    commit: $commit,
    source: "forge broadcast record of script/00_DeployHook.s.sol (run-latest.json), public half",
    libraries: (.libraries // []),
    contracts: [.transactions[] | select(.contractName != null and .contractAddress != null)
                | {name: .contractName, address: .contractAddress, tx: .hash}],
    receipts: [(.receipts // [])[] | {tx: .transactionHash, block: .blockNumber, status, gasUsed, from, to}]
  }' "$1" > "$DEP"
  echo "record: $DEP ($(jq '.contracts | length' "$DEP") contracts, $(jq '.receipts | length' "$DEP") receipts); commit it"
}

field() { sed -n "s/.*\"$1\": *\"\\(0x[0-9a-fA-F]\\{40\\}\\)\".*/\\1/p" "$2"; }

on_chain() {
  [ "$(cast chain-id --rpc-url "$1")" = "$CHAIN" ] || { echo "STOP: the node at $1 is not chain $CHAIN" >&2; exit 1; }
}

# The proof: every claim the deploy made, asked of the chain itself.
read_back() {
  local rpc=$1 record=$2 ok=1
  [ -f "$record" ] || { echo "NOT YET: no record at $record"; return 1; }
  local hook pm lens price strategy
  hook=$(field hook "$record") pm=$(field poolManager "$record") lens=$(field lens "$record")
  price=$(field price "$record") strategy=$(field strategy "$record")
  check() { if [ "$2" = "$3" ]; then echo "  ok   $1"; else echo "  FAIL $1: $2, expected $3"; ok=0; fi; }
  for c in hook pm lens price strategy; do
    [ "$(cast code "${!c}" --rpc-url "$rpc")" != 0x ] && echo "  ok   code at $c ${!c}" || { echo "  FAIL no code at $c ${!c}"; ok=0; }
  done
  check "permission bits of $hook" "$(printf '%x' $(( 0x${hook: -4} & 0x3fff )))" 2880
  check "hook.poolManager()" "$(cast call "$hook" 'poolManager()(address)' --rpc-url "$rpc")" "$pm"
  check "hook.referencePrice()" "$(cast call "$hook" 'referencePrice()(address)' --rpc-url "$rpc")" "$price"
  check "price.owner()" "$(cast call "$price" 'owner()(address)' --rpc-url "$rpc")" "$(cast to-check-sum-address "$SENDER")"
  # A chain with no Chainlink list (Robinhood testnet has no Data Feeds at all) gets a price source with no feeds:
  # the hook is live, and no pool can open until Chainlink lists the chain.
  local want=0x0000000000000000000000000000000000000000
  [ -f "feeds/$CHAIN.json" ] && want=$(cast to-check-sum-address "$(field ethUsd "feeds/$CHAIN.json")")
  check "price.ethUsd()" "$(cast call "$price" 'ethUsd()(address)' --rpc-url "$rpc")" "$want"
  [ $ok = 1 ] && echo "PASS: Access0x1V4Hook is live on chain $CHAIN at $hook" || { echo "DIFFERENT: paste this output"; return 1; }
}

case "$MODE" in
  check)
    on_chain "$RPC"
    echo "chain $CHAIN, block $(cast block-number --rpc-url "$RPC"), sender $SENDER"
    echo "nonce latest $(cast nonce "$SENDER" --rpc-url "$RPC"), pending $(cast nonce "$SENDER" --block pending --rpc-url "$RPC")"
    forge script "$SCRIPT" --rpc-url "$RPC" --sender "$SENDER" --gas-estimate-multiplier $MULT >/dev/null 2>&1 \
      || { echo "STOP: the dry run against the live chain failed; run it by hand to see why:"; \
           echo "  forge script $SCRIPT --rpc-url $CHAIN_NAME --sender $SENDER"; exit 1; }
    n=$(jq '.transactions | length' "$DRY"); total=0
    for i in $(seq 0 $((n - 1))); do
      to=$(jq -r ".transactions[$i].transaction.to // empty" "$DRY")
      input=$(jq -r ".transactions[$i].transaction.input" "$DRY")
      limit=$(( $(jq -r ".transactions[$i].transaction.gas" "$DRY") )); total=$(( total + limit ))
      if [ -n "$to" ]; then node=$(cast estimate "$to" "$input" --from "$SENDER" --rpc-url "$RPC" 2>/dev/null || echo "")
      else node=$(cast estimate --create "$input" --from "$SENDER" --rpc-url "$RPC" 2>/dev/null || echo ""); fi
      if [ -z "$node" ]; then echo "  tx $i: limit $limit; the node cannot price it alone (it needs an earlier one; rehearse runs it)"
      else
        echo "  tx $i: node $node, node + 1/5 $(( node * 6 / 5 )), forge limit $limit"
        [ $(( node * 6 / 5 )) -le "$limit" ] || { echo "STOP: the node needs more gas than forge will send for tx $i"; exit 1; }
      fi
    done
    fee=$(( $(cast gas-price --rpc-url "$RPC") * 2 )); need=$(( total * fee )); bal=$(cast balance "$SENDER" --rpc-url "$RPC")
    echo "$n transactions, worst case $(cast from-wei "$need") ETH at twice today's gas price, balance $(cast from-wei "$bal") ETH"
    [ "$bal" -ge "$need" ] || { echo "STOP: not enough testnet ETH for the worst case"; exit 1; }
    echo "READY: run rehearse, then send"
    ;;
  rehearse)
    on_chain "$RPC"
    while (exec 3<>"/dev/tcp/127.0.0.1/$FORK_PORT") 2>/dev/null; do FORK_PORT=$((FORK_PORT + 1)); done
    FORK=http://127.0.0.1:$FORK_PORT
    # A fork run is filed under the live chain id: keep the live record and put it back afterwards.
    KEEP=$(mktemp -d); cp -p "$REC"/run-*.json "$KEEP"/ 2>/dev/null || true
    anvil --fork-url "$RPC" --port "$FORK_PORT" --silent & PID=$!
    trap 'kill $PID 2>/dev/null; rm -f "$REC"/run-*.json; cp -p "$KEEP"/run-*.json "$REC"/ 2>/dev/null || true; rm -rf "$KEEP" cache/00_DeployHook.s.sol/'"$CHAIN"' deployments/anvil-'"$CHAIN"'.json' EXIT
    for _ in $(seq 1 120); do cast chain-id --rpc-url "$FORK" >/dev/null 2>&1 && break; sleep 1; done
    on_chain "$FORK"
    case "$(cast rpc web3_clientVersion --rpc-url "$FORK")" in *anvil*) ;; *) echo "STOP: not anvil" >&2; exit 1 ;; esac
    cast rpc anvil_impersonateAccount "$SENDER" --rpc-url "$FORK" >/dev/null
    # check proves the live balance; an empty sender is topped up on the fork only, so a rehearsal can run before funding.
    [ "$(cast balance "$SENDER" --rpc-url "$FORK")" != 0 ] \
      || { cast rpc anvil_setBalance "$SENDER" 0xde0b6b3a7640000 --rpc-url "$FORK" >/dev/null; echo "fork only: sender given 1 ETH"; }
    before=$(cast nonce "$SENDER" --rpc-url "$FORK")
    forge script "$SCRIPT" --rpc-url "$FORK" --sender "$SENDER" --unlocked --broadcast --slow \
      --gas-estimate-multiplier $MULT >/dev/null
    used=0
    for tx in $(jq -r '.receipts[].transactionHash' "$REC"/run-latest.json); do
      case "$(cast receipt "$tx" status --rpc-url "$FORK")" in 1*|true) ;; *) false ;; esac || { echo "STOP: $tx failed on the fork"; exit 1; }
      used=$(( used + $(cast receipt "$tx" gasUsed --rpc-url "$FORK") ))
    done
    echo "fork: $(( $(cast nonce "$SENDER" --rpc-url "$FORK") - before )) transactions, all status 1, gasUsed $used in all"
    read_back "$FORK" "deployments/anvil-$CHAIN.json"
    ;;
  send)
    [ -t 0 ] || { echo "STOP: run this in a real terminal"; exit 1; }
    on_chain "$RPC"
    [ ! -f "deployments/$CHAIN.json" ] || { echo "STOP: deployments/$CHAIN.json exists: already deployed? Run read"; exit 1; }
    [ "$(cast nonce "$SENDER" --rpc-url "$RPC")" = "$(cast nonce "$SENDER" --block pending --rpc-url "$RPC")" ] \
      || { echo "STOP: the sender has a transaction pending"; exit 1; }
    echo "Deploying Access0x1V4Hook on chain $CHAIN from $SENDER with the keystore '$ACCOUNT'."
    printf "Type SEND to sign: "; read -r word; [ "$word" = SEND ] || { echo "not sent"; exit 1; }
    # --verify: every contract the run creates (libraries, price source, hook, lens, strategy) is source-verified on
    # Sourcify as it lands, keyless. `verify` below re-runs it for anything that did not finish.
    forge script "$SCRIPT" --rpc-url "$RPC" --sender "$SENDER" --account "$ACCOUNT" --broadcast --slow \
      --gas-estimate-multiplier $MULT --verify --verifier sourcify
    record_deploy "$REC/run-latest.json"
    read_back "$RPC" "deployments/$CHAIN.json"
    # The hook went out through the CREATE2 deployer, which --verify does not see; verify finishes it and re-checks all.
    bash "$self" "$CHAIN_NAME" "$SENDER" verify
    ;;
  read)
    on_chain "$RPC"
    read_back "$RPC" "deployments/$CHAIN.json"
    ;;
  verify)
    on_chain "$RPC"
    read_back "$RPC" "deployments/$CHAIN.json" >/dev/null || { echo "STOP: read does not PASS; deploy first"; exit 1; }
    # What the deploy created: the committed record first, forge's own (gitignored) record only if there is none.
    if [ -f "$DEP" ]; then made=$DEP list='.contracts[] | "\(.name) \(.address)"'
    else made=$REC/run-latest.json list='.transactions[] | select(.contractAddress != null) | "\(.contractName) \(.contractAddress)"'; fi
    [ -f "$made" ] || { echo "STOP: no record of what the deploy created ($DEP or $REC/run-latest.json)"; exit 1; }
    libs=()
    while read -r l; do [ -n "$l" ] && libs+=(--libraries "$l"); done < <(jq -r '.libraries[]?' "$made")
    jq -r "$list" "$made" |
    while read -r name addr; do
      path=$(grep -rl "^\(contract\|library\) $name\b" src | head -1)
      [ -n "$path" ] || { echo "skip $name $addr (not in src)"; continue; }
      # Already verified: Sourcify answers for the address. Otherwise verify it now.
      if curl -fsS "https://sourcify.dev/server/v2/contract/$CHAIN/$addr" >/dev/null 2>&1; then echo "verified  $name $addr"; continue; fi
      echo "verifying $name $addr"
      forge verify-contract "$addr" "$path:$name" --chain "$CHAIN" --verifier sourcify \
        --guess-constructor-args --rpc-url "$RPC" ${libs[@]+"${libs[@]}"} --watch | tail -2
    done
    hook=$(field hook "deployments/$CHAIN.json")
    if curl -fsS "https://sourcify.dev/server/v2/contract/$CHAIN/$hook" >/dev/null 2>&1; then echo "verified  Access0x1V4Hook $hook"
    else
      echo "verifying Access0x1V4Hook $hook"
      forge verify-contract "$hook" src/Access0x1V4Hook.sol:Access0x1V4Hook --chain "$CHAIN" --verifier sourcify \
        --constructor-args "$(cast abi-encode 'f(address,address)' "$(field poolManager "deployments/$CHAIN.json")" \
        "$(field price "deployments/$CHAIN.json")")" ${libs[@]+"${libs[@]}"} --watch | tail -2
    fi
    echo "https://sourcify.dev/#/lookup/$hook"
    ;;
  *) usage ;;
esac
