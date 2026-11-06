#!/usr/bin/env bash
# deploy.sh — puts Access0x1V4Hook on a chain: predict, then send, then prove. Public testnets, and one mainnet: Unichain.
#
#   script/deploy.sh <chain> <sender> check      the live chain: chain id, nonce, balance, a dry run, and the NODE's own
#                                                gas estimate for every transaction against the limit forge will send.
#                                                On the mainnet also every company's tools (script/tools-current.sh),
#                                                the owner's Safe and the Etherscan key
#   script/deploy.sh <chain> <sender> rehearse   on a local fork of the chain at its latest block, the sender impersonated:
#                                                the deploy and the same read-back the live run ends with, then the pool's
#                                                life (01 to 05). A pass on a clean tree is stamped with the commit, the
#                                                sender, its nonce and every address the deploy will create
#   script/deploy.sh <chain> <sender> send [ks]  signs from the Foundry keystore [ks] (default `deployer`), in a real terminal
#                                                only, when the commit, a clean tree, the sender and its nonce all match a
#                                                rehearsal of the last hour and check passes again; then reads back,
#                                                compares every address with the rehearsal's, and verifies; it first
#                                                refuses a [ks] that `cast wallet list` does not show
#   script/deploy.sh <chain> <sender> read       cast calls against the chain: code, permission bits of both hooks (routed
#                                                0x28C0, CoW 0x2888), PoolManager, the price source's owner, sequencer and
#                                                every feed of the list, the registry; ends in PASS or DIFFERENT
#   script/deploy.sh <chain> <sender> verify     every contract the deploy created, verified on Sourcify and on Etherscan
#                                                (where Etherscan lists the chain) from the commit the record names, then
#                                                each one asked of both; ends in VERIFIED or NOT ALL VERIFIED
#
# The mainnet send also needs a version tag at this commit, pushed to origin; the tools CURRENT; config.toml's owner a
# Safe; and the phrase below typed in full instead of SEND. Etherscan's key is read from ~/.config/estate/etherscan.env
# (ENV_FILE overrides the path) into the environment of forge and curl only: never a command line, never printed.
#
# send writes deployments/<chainId>.deploy.json, the public half of forge's record (libraries, every contract created,
# every receipt, the commit), to be committed beside deployments/<chainId>.json: forge's own broadcast/ is gitignored,
# and a local cleanup once deleted a live chain's copy (2026-11-05). verify reads it first.
#
# <chain> is unichain (mainnet, 130), unichain-sepolia, base-sepolia, arbitrum-sepolia, sepolia or robinhood-testnet
# (keyless public endpoints). <sender> is the keystore's address: `cast wallet address --account deployer` prints it.
# The price source is born pricing the chain's list and the registry born listing the strategy, both the owner's from
# the first block; then 01 to 05 run the pool's life, each with the same --account (script/pool-life.sh on a testnet).
# The deploy makes the hook twice, one per mode, sharing the price source, registry, lens, strategy and the libraries:
# `hook` (routed, 0x28C0) and `cowHook` (CoW, 0x2888) in the record. The rehearsal runs the pool's life on each.
# Nothing else is read from the environment, and no key appears in a file or a command line.
set -euo pipefail
self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
cd "$(dirname "$self")/.."

usage() { sed -n '2,/^set -euo/p' "$self" | sed '$d' >&2; exit 2; }
[ $# = 3 ] || [ $# = 4 ] || usage
CHAIN_NAME=$1 SENDER=$2 MODE=$3
# ETHERSCAN=1: Etherscan's V2 chain list carries the chain (read 2026-11-05: 130, 1301, 84532 and 421614; not 46630).
MAINNET=0 ETHERSCAN=0
case "$CHAIN_NAME" in
  unichain)         CHAIN=130;      RPC=https://mainnet.unichain.org;     MAINNET=1; ETHERSCAN=1 ;;
  unichain-sepolia) CHAIN=1301;     RPC=https://sepolia.unichain.org;     ETHERSCAN=1 ;;
  base-sepolia)     CHAIN=84532;    RPC=https://sepolia.base.org;         ETHERSCAN=1 ;;
  sepolia)
    # Measured 2026-11-04: the node prices the hook's creation at 36,205,255 gas (Sepolia charges creation far above
    # forge's model), over twice EIP-7825's 16,777,216 cap on one transaction. Sepolia keeps its feed list for reads.
    echo "STOP: the hook cannot be created on Sepolia (36,205,255 gas against the 16,777,216 per-transaction cap)" >&2
    exit 2 ;;
  arbitrum-sepolia) CHAIN=421614;   RPC=https://sepolia-rollup.arbitrum.io/rpc; ETHERSCAN=1 ;;
  robinhood-testnet) CHAIN=46630;   RPC=https://rpc.testnet.chain.robinhood.com ;;
  *) echo "STOP: unichain (the one mainnet) or a testnet (unichain-sepolia, base-sepolia, arbitrum-sepolia, sepolia, robinhood-testnet)" >&2; exit 2 ;;
esac
[[ "$SENDER" =~ ^0x[0-9a-fA-F]{40}$ ]] || { echo "STOP: <sender> must be an address" >&2; exit 2; }

ACCOUNT=${4:-deployer}
[[ "$ACCOUNT" =~ ^[A-Za-z0-9_.-]+$ ]] || { echo "STOP: keystore name must be letters, digits, . _ -" >&2; exit 2; }
# A keystore name that is not in the Foundry keystore folder fails only at the first signature, after SEND is typed
# (2026-11-06: the default `deployer` does not exist on the owner's Mac; nothing was signed). send refuses it first and
# names the keystores that do exist. `cast wallet list` prints one "<name> (Local)" line per keystore.
keystore_here() {
  local names; names=$(cast wallet list 2>/dev/null | awk '{print $1}') || names=""
  grep -Fxq -- "$ACCOUNT" <<<"$names" && return 0
  echo "STOP: no Foundry keystore named $ACCOUNT. The keystores here: $(tr '\n' ' ' <<<"$names")" >&2
  echo "      name one as the last argument, for example: send <keystore>" >&2
  return 1
}
SCRIPT=script/00_DeployHook.s.sol
MULT=200   # forge's gas estimate × 2: testnets price contract creation above forge's own EVM (tx-handoff, 2026-10-06)
REC=broadcast/00_DeployHook.s.sol/$CHAIN
DRY=$REC/dry-run/run-latest.json
FORK_PORT=8561
DEP=deployments/$CHAIN.deploy.json
STAMP=cache/rehearsal/DEPLOY-$CHAIN   # a rehearsal's pass: commit, sender, nonce, time, every address it created
PHRASE="deploy Access0x1V4Hook to Unichain mainnet"
ZERO=0x0000000000000000000000000000000000000000
LIFE="01_OpenPoolAndDeposit 02_Deposit 03_Swap 04_Withdraw 05_Rebalance"
# On the CoW hook the life also has coincidence of wants, through the chain's own v4 router: a swap waits, a swap the
# other way with no hook data is filled from it, and its owner takes it back. Between the swap and the withdrawal.
COW_LIFE="06_CoW:wait 06_CoW:cross 06_CoW:takeBack"
# On the routed hook the life has a limit order after the swap: an ask placed above the price, a plain swap with no
# hook data that carries the price past it (the hook fills it in afterSwap), and its owner taking the proceeds.
LIMIT_LIFE="07_Limit:place 07_Limit:cross 07_Limit:take"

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
sum() { cast to-check-sum-address "$1"; }

# A value from this chain's [<id>.address] section of config.toml; empty when it is not there.
cfg_address() {
  awk -v s="[$CHAIN.address]" -v k="$1" '$0 == s {f = 1; next} /^\[/ {f = 0} f && $1 == k {gsub(/"/, "", $3); print $3}' config.toml
}
# The pair config.toml names for this chain, as words ("ETH USDC"); empty when none. A chain with no pair (Robinhood
# testnet) must give empty, not a failed pipeline: under pipefail grep's "no match" would end the wrapper silently.
cfg_pair() {
  awk -v s="[$CHAIN.string]" '$0 == s {f = 1; next} /^\[/ {f = 0} f && $1 == "pair" {print}' config.toml \
    | { grep -o '"[^"]*"' || true; } | tr -d '"' | paste -sd ' ' -
}

on_chain() {
  [ "$(cast chain-id --rpc-url "$1")" = "$CHAIN" ] || { echo "STOP: the node at $1 is not chain $CHAIN" >&2; exit 1; }
}

# The owner's Etherscan key into this shell's environment, for forge and curl; nothing is printed.
etherscan_key() {
  local f=${ENV_FILE:-$HOME/.config/estate/etherscan.env} line k
  [ -f "$f" ] || { echo "STOP: no Etherscan key file at $f" >&2; exit 1; }
  line=$(grep -m1 '^ETHERSCAN_API_KEY=' "$f") || { echo "STOP: $f has no ETHERSCAN_API_KEY= line" >&2; exit 1; }
  k=${line#ETHERSCAN_API_KEY=}; k=${k%\"}; k=${k#\"}; line=
  [[ "$k" =~ ^[A-Za-z0-9]{20,64}$ ]] || { echo "STOP: the key in $f is not shaped like an Etherscan key" >&2; exit 1; }
  export ETHERSCAN_API_KEY=$k
  ES_FILE=$f
}
# The contract name Etherscan holds for an address, empty when it holds none. The key reaches curl in a config read from
# stdin (printf is a shell builtin), never on a command line.
es_name() {
  printf 'url = "https://api.etherscan.io/v2/api?chainid=%s&module=contract&action=getsourcecode&address=%s&apikey=%s"\n' \
    "$CHAIN" "$1" "$ETHERSCAN_API_KEY" | curl -fsS -K - 2>/dev/null | jq -r '.result[0].ContractName // empty' || true
}
# Sourcify's match for an address ("exact_match" or "match"), empty when it holds none.
sourcify_match() { curl -fsS "https://sourcify.dev/server/v2/contract/$CHAIN/$1" 2>/dev/null | jq -r '.match // empty' || true; }

# The owner on the mainnet must be a Safe: code at the address, and a threshold its owners can meet.
safe_owner() { # <rpc> <address>
  local rpc=$1 o=$2 t owners n
  [ "$(cast code "$o" --rpc-url "$rpc")" != 0x ] || { echo "  FAIL the owner $o has no code: on the mainnet it must be the Safe"; return 1; }
  t=$(cast call "$o" 'getThreshold()(uint256)' --rpc-url "$rpc" 2>/dev/null) || { echo "  FAIL $o answers no getThreshold(): not a Safe"; return 1; }
  t=${t%% *}
  owners=$(cast call "$o" 'getOwners()(address[])' --rpc-url "$rpc")
  n=$(( $(tr -cd ',' <<<"$owners" | wc -c) + 1 ))
  [ "$t" -ge 1 ] && [ "$t" -le "$n" ] || { echo "  FAIL the Safe's threshold $t of $n owners"; return 1; }
  echo "  ok   the owner is a Safe $(cast call "$o" 'VERSION()(string)' --rpc-url "$rpc" | tr -d '"'), $t of $n: $owners"
}

# Every receipt of a forge record, asked of the node: status 1. Prints the gas they used in all.
receipts_ok() { # <record> <rpc>
  # A missing or empty record is a stop, never a pass: a jq failure inside `for ... in $(...)` does not trip set -e,
  # and once let a record forge had filed under another name pass as 0 gas (2026-11-05).
  local tx used=0 hashes
  [ -f "$1" ] || { echo "STOP: no record at $1" >&2; exit 1; }
  hashes=$(jq -r '.receipts[].transactionHash' "$1")
  [ -n "$hashes" ] || { echo "STOP: no receipts in $1" >&2; exit 1; }
  for tx in $hashes; do
    case "$(cast receipt "$tx" status --rpc-url "$2")" in 1*|true) ;; *) echo "STOP: $tx failed" >&2; exit 1 ;; esac
    used=$(( used + $(cast receipt "$tx" gasUsed --rpc-url "$2") ))
  done
  echo "$used"
}

# The proof: every claim the deploy made, asked of the chain itself.
read_back() {
  local rpc=$1 record=$2 ok=1
  [ -f "$record" ] || { echo "NOT YET: no record at $record"; return 1; }
  local hook cow pm lens price strategy registry owner list want i n t f e have
  hook=$(field hook "$record") cow=$(field cowHook "$record") pm=$(field poolManager "$record") lens=$(field lens "$record")
  price=$(field price "$record") strategy=$(field strategy "$record") registry=$(field registry "$record")
  owner=$(field owner "$record")
  [ -n "$owner" ] || owner=$SENDER   # a record from before the owner was recorded: the sender was the owner
  owner=$(sum "$owner")
  check() { if [ "$2" = "$3" ]; then echo "  ok   $1"; else echo "  FAIL $1: $2, expected $3"; ok=0; fi; }
  for c in hook pm lens price strategy; do
    [ "$(cast code "${!c}" --rpc-url "$rpc")" != 0x ] && echo "  ok   code at $c ${!c}" || { echo "  FAIL no code at $c ${!c}"; ok=0; }
  done
  check "permission bits of $hook" "$(printf '%x' $(( 0x${hook: -4} & 0x3fff )))" 28c0
  [ -z "$(cfg_address pool_manager)" ] || check "the PoolManager is config.toml's" "$(sum "$pm")" "$(sum "$(cfg_address pool_manager)")"
  check "hook.poolManager()" "$(cast call "$hook" 'poolManager()(address)' --rpc-url "$rpc")" "$(sum "$pm")"
  check "hook.referencePrice()" "$(cast call "$hook" 'referencePrice()(address)' --rpc-url "$rpc")" "$(sum "$price")"
  if [ -n "$cow" ] && [ "$cow" != "$ZERO" ]; then
    [ "$(cast code "$cow" --rpc-url "$rpc")" != 0x ] && echo "  ok   code at cowHook $cow" || { echo "  FAIL no code at cowHook $cow"; ok=0; }
    check "permission bits of $cow" "$(printf '%x' $(( 0x${cow: -4} & 0x3fff )))" 2888
    check "cowHook.poolManager()" "$(cast call "$cow" 'poolManager()(address)' --rpc-url "$rpc")" "$(sum "$pm")"
    check "cowHook.referencePrice()" "$(cast call "$cow" 'referencePrice()(address)' --rpc-url "$rpc")" "$(sum "$price")"
  elif [ $MAINNET = 1 ]; then echo "  FAIL the record names no CoW hook"; ok=0
  else echo "  --   no CoW hook in this record (deployed before CoW mode)"; fi
  check "price.owner()" "$(cast call "$price" 'owner()(address)' --rpc-url "$rpc")" "$owner"
  [ $MAINNET = 0 ] || safe_owner "$rpc" "$owner" || ok=0
  # A chain with no Chainlink list (Robinhood testnet has no Data Feeds at all) gets a price source with no feeds:
  # the hook is live, and no pool can open until Chainlink lists the chain.
  list=feeds/$CHAIN.json want=$ZERO
  [ -f "$list" ] && want=$(sum "$(jq -r --arg z $ZERO '.ethUsd // $z' "$list")")
  check "price.ethUsd()" "$(cast call "$price" 'ethUsd()(address)' --rpc-url "$rpc")" "$want"
  if [ -f "$list" ]; then
    check "price.sequencer()" "$(cast call "$price" 'sequencer()(address)' --rpc-url "$rpc")" \
      "$(sum "$(jq -r --arg z $ZERO '.sequencer // $z' "$list")")"
    # Every token of the list with its own feed: native ETH by the ETH/USD feed, then each checked token.
    if [ "$want" != "$ZERO" ]; then
      check "native ETH priced by ETH/USD" "$(cast call "$price" 'feeds(address)(address,bool,uint8)' $ZERO --rpc-url "$rpc" | head -1)" "$want"
    fi
    n=$(jq '.register.tokens | length' "$list")
    for i in $(seq 0 $((n - 1))); do
      t=$(jq -r ".register.tokens[$i]" "$list") f=$(jq -r ".register.feeds[$i]" "$list") e=$(jq -r ".register.inEth[$i]" "$list")
      have=$(cast call "$price" 'feeds(address)(address,bool,uint8)' "$t" --rpc-url "$rpc" | head -2 | tr '\n' ' ')
      check "token $t priced by $f (in ETH: $e)" "$have" "$(sum "$f") $e "
    done
  fi
  if [ -n "$registry" ] && [ "$registry" != "$ZERO" ]; then
    [ "$(cast code "$registry" --rpc-url "$rpc")" != 0x ] && echo "  ok   code at registry $registry" || { echo "  FAIL no code at registry $registry"; ok=0; }
    check "registry.safe() is the owner" "$(cast call "$registry" 'safe()(address)' --rpc-url "$rpc")" "$owner"
    check "registry.isListed(strategy)" "$(cast call "$registry" 'isListed(address)(bool)' "$strategy" --rpc-url "$rpc")" true
  elif [ $MAINNET = 1 ]; then echo "  FAIL the record names no registry"; ok=0
  else echo "  --   no registry in this record (deployed before registries were)"; fi
  # Nothing in the kit can be upgraded (owner, 2026-11-05): read from the code at every address, and at every library
  # a hook's code names. The same rule, with its controls, is test/NoUpgrade.t.sol.
  local nu=(hook="$hook" lens="$lens" price="$price" strategy="$strategy")
  [ -z "$cow" ] || [ "$cow" = "$ZERO" ] || nu+=(cowHook="$cow")
  [ -z "$registry" ] || [ "$registry" = "$ZERO" ] || nu+=(registry="$registry")
  python3 -I script/no-upgrade.py "$rpc" "${nu[@]}" || ok=0
  [ $ok = 1 ] && echo "PASS: Access0x1V4Hook is live on chain $CHAIN at $hook${cow:+ (routed) and $cow (CoW)}" || { echo "DIFFERENT: paste this output"; return 1; }
}

# Fork only: a balance written straight into a token's storage. The balance mapping's slot is found by trying each slot
# and asking balanceOf; a wrong guess is put back at once.
deal() { # <fork rpc> <token> <holder> <amount>
  local rpc=$1 t=$2 who=$3 amt=$4 want slot key old
  want=$(cast to-uint256 "$amt")
  for slot in $(seq 0 99); do
    key=$(cast index address "$who" "$slot")
    old=$(cast storage "$t" "$key" --rpc-url "$rpc")
    cast rpc anvil_setStorageAt "$t" "$key" "$want" --rpc-url "$rpc" >/dev/null
    if [ "$(cast call "$t" 'balanceOf(address)(uint256)' "$who" --rpc-url "$rpc" | cut -d' ' -f1)" = "$amt" ]; then
      echo "  fork only: $who holds $amt of $t (balance slot $slot)"; return 0
    fi
    cast rpc anvil_setStorageAt "$t" "$key" "$old" --rpc-url "$rpc" >/dev/null
  done
  echo "STOP: no balance slot for $t in slots 0 to 99" >&2; exit 1
}

# The pool's life on the fork, after the deploy was rehearsed exactly as it will run: open the config's pair and
# deposit, deposit again, swap, sell half, and the curator's rebalance (05 stands an ERC-1271 approver in for the
# curator on the fork). The sender is given 10 ETH and 50,000 of each other token of the pair, on the fork only.
# Each hook's life starts from the same snapshot of the fork, taken after that funding: 05 leaves the approver's code
# at the curator's address, the sender here, and a contract with no receive() refuses the next life's ETH refund
# (measured 2026-11-05: EthRefundFailed in the CoW hook's 01 after the routed hook's 05). Live, the sender has no code.
#
# A chain whose config.toml names a `curator` (the Treasury Safe, on the mainnet) lives the Safe's life instead, the
# one it will live: the Safe opens the pool (SafeCurator rehearseOpen: as many owners as its threshold approve the
# hash on the fork, impersonated, and the sender executes, as an owner will), an LP that is nobody's (an address made
# from a hash, no key) deposits by 01, deposits again, swaps and sells half, and the Safe signs the next range in place
# of 05 (SafeCurator rehearseIntent, answered by the Safe's own fallback handler under ERC-1271). Before the pool opens
# and after every step, SafeCurator custody: the hook holds every coin of the pool, as its range and its claims in the
# PoolManager, and the Safe's coins are the ones it had before the pool opened. The sender is never an LP there.
FORK_LP_SEED="access0x1-v4-hook fork-only LP"
life() { # <fork rpc>
  local fork=$1 pair sym tok s out curator who
  pair=$(cfg_pair)
  if [ -z "$pair" ] || [ ! -f "feeds/$CHAIN.json" ] || [ -z "$(cfg_address swap_router)" ]; then
    echo "no pool's life on chain $CHAIN: config.toml names no pair or swap router, or there is no feed list"; return 0
  fi
  echo "the pool's life, $pair:"
  curator=$(cfg_address curator) who=$SENDER
  if [ -n "$curator" ]; then
    [ "$(cast code "$curator" --rpc-url "$fork")" != 0x ] || { echo "STOP: the curator $curator has no code: not a Safe" >&2; exit 1; }
    who=$(sum "0x$(cast keccak "$FORK_LP_SEED" | cut -c27-)")
    [ "$(cast code "$who" --rpc-url "$fork")" = 0x ] || { echo "STOP: the fork-only LP $who has code" >&2; exit 1; }
    cast rpc anvil_impersonateAccount "$who" --rpc-url "$fork" >/dev/null
    echo "  the curator is $curator (config.toml): the Safe opens the pool and signs its range"
    echo "  fork only: the LP is $who, an address made from a hash, no key; the sender is never an LP"
  fi
  cast rpc anvil_setBalance "$who" 0x8ac7230489e80000 --rpc-url "$fork" >/dev/null
  echo "  fork only: $who holds 10 ETH"
  for sym in $pair; do
    [ "$sym" = ETH ] && continue
    tok=$(jq -r --arg s "$sym" '.tokens[] | select(.symbol == $s) | .token' "feeds/$CHAIN.json")
    [ -n "$tok" ] || { echo "STOP: $sym is not in feeds/$CHAIN.json" >&2; exit 1; }
    deal "$fork" "$tok" "$who" "$(cast parse-units 50000 "$(cast call "$tok" 'decimals()(uint8)' --rpc-url "$fork")")"
  done
  local mode cow snap steps base now
  snap=$(cast rpc evm_snapshot --rpc-url "$fork" | tr -d '"')
  # The same life on each hook: 01 (or the Safe) opens the pair on it and records which, and the rest follow the record.
  for mode in routed cow; do
    [ $mode = routed ] || [ -n "$(field cowHook "deployments/anvil-$CHAIN.json")" ] || continue
    cow=$([ $mode = cow ] && echo true || echo false)
    if [ $mode != routed ]; then
      [ "$(cast rpc evm_revert "$snap" --rpc-url "$fork")" = true ] || { echo "STOP: the fork did not go back to its snapshot" >&2; exit 1; }
      [ "$(cast code "$who" --rpc-url "$fork")" = 0x ] || { echo "STOP: $who has code on the fork" >&2; exit 1; }
    fi
    echo "  on the $mode hook:"
    if [ -n "$curator" ]; then
      steps="SafeCurator:rehearseOpen 01_OpenPoolAndDeposit 02_Deposit 03_Swap 04_Withdraw SafeCurator:rehearseIntent"
      if [ $mode = routed ]; then steps=${steps/03_Swap/03_Swap $LIMIT_LIFE}; else steps=${steps/03_Swap/03_Swap $COW_LIFE}; fi
      base=$(custody "$fork" "$cow") || exit 1
      echo "    before: $base"
    else
      steps=$LIFE
      if [ $mode = routed ]; then steps=${steps/03_Swap/03_Swap $LIMIT_LIFE}; else steps=${steps/03_Swap/03_Swap $COW_LIFE}; fi
    fi
    for s in $steps; do
      life_step "$fork" "$s" "$cow" "$who" "$mode"
      if [ -n "$curator" ]; then
        now=$(custody "$fork" "$cow") || { echo "STOP: custody failed after $s on the $mode hook" >&2; exit 1; }
        [ "$now" = "$base" ] || { echo "STOP: the Safe's coins moved at $s on the $mode hook: $base, then $now" >&2; exit 1; }
      fi
    done
    [ -z "$curator" ] || echo "    custody: after every step the hook held every coin and the Safe's coins were unchanged ($base)"
  done
}

# One step of the life. <step> is a script of the life (run, or open(bool) for 01), SafeCurator:<function>(bool), or
# 06_CoW:<function>() or 07_Limit:<function>() (no arguments). The Safe's steps are sent by the sender (an owner, live); every other step by
# <who>, the LP, who is also the CoW trader: a taker may fill its own order.
life_step() { # <fork rpc> <step> <cow> <who> <mode>
  local fork=$1 s=$2 cow=$3 who=$4 mode=$5 file from rec out
  local sig=()
  case "$s" in
    SafeCurator:*) file=SafeCurator from=$SENDER rec=${s#SafeCurator:}; sig=(--sig "$rec(bool)" "$cow") ;;
    06_CoW:*) file=06_CoW from=$who rec=${s#06_CoW:}; sig=(--sig "$rec()") ;;
    07_Limit:*) file=07_Limit from=$who rec=${s#07_Limit:}; sig=(--sig "$rec()") ;;
    01_OpenPoolAndDeposit) file=$s from=$who rec=open; sig=(--sig 'open(bool)' "$cow") ;;
    *) file=$s from=$who rec=run ;;
  esac
  # forge files a run under its function's name: run-latest.json for run(), open-latest.json for open(bool).
  out=$(forge script "script/$file.s.sol" ${sig[@]+"${sig[@]}"} --rpc-url "$fork" --sender "$from" --unlocked --broadcast --slow \
    --gas-estimate-multiplier $MULT 2>&1) || { echo "$out" | tail -15; echo "STOP: the pool's life failed at $s on the $mode hook on the fork" >&2; exit 1; }
  receipts_ok "broadcast/rehearsal/$file.s.sol/$CHAIN/$rec-latest.json" "$fork" >/dev/null
  echo "    $s: $(grep -E 'opened pool|on hook|curator  |safe nonce|owners approved|shares  |paid token|swapped in|pool tick|sold shares|got token|range after|liquidity|order  |waits token|crossed in|taker got|order matched|order earned|took back|owed token|held fell|waiting held|limit (bucket|paid|filled|crossed|took|owed)' <<<"$out" \
    | sed 's/^ *//; s/  */ /g' | paste -sd ';' - | sed 's/;/; /g')"
}

# Read only: SafeCurator custody on the fork; prints its line on the Safe's coins of the pair. --sender is needed:
# without it the read reverted at its first CREATE (the config reader) on a Unichain mainnet fork, and passed with
# the funded sender (measured 2026-11-05).
custody() { # <fork rpc> <cow>
  local out
  out=$(forge script script/SafeCurator.s.sol --sig 'custody(bool)' "$2" --rpc-url "$1" --sender "$SENDER" 2>&1) \
    || { echo "$out" | tail -8 >&2; echo "STOP: SafeCurator custody refused" >&2; return 1; }
  grep -q 'custody ok' <<<"$out" || { echo "$out" | tail -8 >&2; return 1; }
  grep -E 'safe coins' <<<"$out" | sed 's/^ *//; s/  */ /g'
}

case "$MODE" in
  check)
    on_chain "$RPC"
    echo "chain $CHAIN, block $(cast block-number --rpc-url "$RPC"), sender $SENDER"
    echo "nonce latest $(cast nonce "$SENDER" --rpc-url "$RPC"), pending $(cast nonce "$SENDER" --block pending --rpc-url "$RPC")"
    if [ $MAINNET = 1 ]; then
      echo "== every company's tools, today"
      script/tools-current.sh "$CHAIN" | sed 's/^/  /' || { echo "STOP: the tools are not CURRENT"; exit 1; }
      echo "== the owner"
      o=$(cfg_address owner)
      [ -n "$o" ] || { echo "STOP: config.toml names no owner for chain $CHAIN"; exit 1; }
      [ "$(sum "$o")" != "$(sum "$SENDER")" ] || { echo "STOP: the sender is the owner; the Safe owns, a keystore deploys"; exit 1; }
      safe_owner "$RPC" "$o" || exit 1
      etherscan_key; echo "  ok   an Etherscan key is in $ES_FILE (not shown)"
      echo "== the deploy"
    fi
    forge script "$SCRIPT" --rpc-url "$RPC" --sender "$SENDER" --gas-estimate-multiplier $MULT >/dev/null 2>&1 \
      || { echo "STOP: the dry run against the live chain failed; run it by hand to see why:"; \
           echo "  forge script $SCRIPT --rpc-url $RPC --sender $SENDER"; exit 1; }
    n=$(jq '.transactions | length' "$DRY"); total=0
    for i in $(seq 0 $((n - 1))); do
      to=$(jq -r ".transactions[$i].transaction.to // empty" "$DRY")
      input=$(jq -r ".transactions[$i].transaction.input" "$DRY")
      what=$(jq -r ".transactions[$i] | \"\\(.transactionType) \\(.contractName // \"call\")\"" "$DRY")
      limit=$(( $(jq -r ".transactions[$i].transaction.gas" "$DRY") )); total=$(( total + limit ))
      if [ -n "$to" ]; then node=$(cast estimate "$to" "$input" --from "$SENDER" --rpc-url "$RPC" 2>/dev/null || echo "")
      # cast 1.8.3 takes --create last: every option before it (with --from after it, cast refuses and prices nothing).
      else node=$(cast estimate --from "$SENDER" --rpc-url "$RPC" --create "$input" 2>/dev/null || echo ""); fi
      if [ -z "$node" ]; then echo "  tx $i $what: limit $limit; the node cannot price it alone (it needs an earlier one; rehearse runs it)"
      else
        echo "  tx $i $what: node $node, node + 1/5 $(( node * 6 / 5 )), forge limit $limit"
        [ $(( node * 6 / 5 )) -le "$limit" ] || { echo "STOP: the node needs more gas than forge will send for tx $i"; exit 1; }
      fi
    done
    fee=$(( $(cast gas-price --rpc-url "$RPC") * 2 )); need=$(( total * fee )); bal=$(cast balance "$SENDER" --rpc-url "$RPC")
    echo "$n transactions, worst case $(cast from-wei "$need") ETH at twice today's gas price, balance $(cast from-wei "$bal") ETH"
    [ "$bal" -ge "$need" ] || { echo "STOP: not enough ETH for the worst case"; exit 1; }
    echo "READY: run rehearse, then send"
    ;;
  rehearse)
    on_chain "$RPC"
    head=$(git rev-parse HEAD) clean=1
    [ -z "$(git status --porcelain)" ] || clean=0
    while (exec 3<>"/dev/tcp/127.0.0.1/$FORK_PORT") 2>/dev/null; do FORK_PORT=$((FORK_PORT + 1)); done
    FORK=http://127.0.0.1:$FORK_PORT
    # forge files a fork run under the live chain id: every rehearsal record goes to broadcast/rehearsal and
    # cache/rehearsal instead, never to the folders a live run (and its --resume) reads.
    # A fork keeps the live chain's id, and forge caches RPC state by chain id and block number (~/.foundry/cache/rpc),
    # for the local fork too: a second run at a block number the fork reached before, after evm_revert, read an owner's
    # balance from that cache, not the fork (measured 2026-11-05: a Safe owner's approval failed, "Insufficient funds"). No
    # fork run reads or writes that cache.
    export FOUNDRY_BROADCAST=broadcast/rehearsal FOUNDRY_CACHE_PATH=cache/rehearsal FOUNDRY_NO_STORAGE_CACHING=true
    mkdir -p cache/rehearsal; rm -f "$STAMP"
    anvil --fork-url "$RPC" --port "$FORK_PORT" --silent & PID=$!
    trap 'kill $PID 2>/dev/null; rm -rf broadcast/rehearsal/*/'"$CHAIN"' cache/rehearsal/*.s.sol/'"$CHAIN"' deployments/anvil-'"$CHAIN"'.json deployments/anvil-'"$CHAIN"'-limit.json' EXIT
    for _ in $(seq 1 120); do cast chain-id --rpc-url "$FORK" >/dev/null 2>&1 && break; sleep 1; done
    on_chain "$FORK"
    case "$(cast rpc web3_clientVersion --rpc-url "$FORK")" in *anvil*) ;; *) echo "STOP: not anvil" >&2; exit 1 ;; esac
    block=$(cast block-number --rpc-url "$FORK")
    cast rpc anvil_impersonateAccount "$SENDER" --rpc-url "$FORK" >/dev/null
    # check proves the live balance; an empty sender is topped up on the fork only, so a rehearsal can run before funding.
    [ "$(cast balance "$SENDER" --rpc-url "$FORK")" != 0 ] \
      || { cast rpc anvil_setBalance "$SENDER" 0xde0b6b3a7640000 --rpc-url "$FORK" >/dev/null; echo "fork only: sender given 1 ETH"; }
    before=$(cast nonce "$SENDER" --rpc-url "$FORK")
    echo "fork of chain $CHAIN at block $block, sender $SENDER at nonce $before"
    out=$(forge script "$SCRIPT" --rpc-url "$FORK" --sender "$SENDER" --unlocked --broadcast --slow \
      --gas-estimate-multiplier $MULT 2>&1) || { echo "$out" | tail -20; echo "STOP: the deploy failed on the fork" >&2; exit 1; }
    used=$(receipts_ok "broadcast/rehearsal/00_DeployHook.s.sol/$CHAIN/run-latest.json" "$FORK")
    echo "fork: $(( $(cast nonce "$SENDER" --rpc-url "$FORK") - before )) transactions, all status 1, gasUsed $used in all"
    ANVIL_REC=deployments/anvil-$CHAIN.json
    read_back "$FORK" "$ANVIL_REC"
    made=$(for k in hook cowHook price registry lens strategy; do echo "$k $(field $k "$ANVIL_REC")"; done)
    life "$FORK"
    if [ $clean = 1 ] && [ "$(git rev-parse HEAD)" = "$head" ] && [ -z "$(git status --porcelain)" ]; then
      { echo "commit $head"; echo "sender $(sum "$SENDER")"; echo "nonce $before"; echo "block $block"; echo "time $(date +%s)"
        echo "$made"; } > "$STAMP"
      echo "REHEARSAL PASS for $(git rev-parse --short HEAD) at nonce $before: send is open for one hour"
    else
      echo "REHEARSAL PASS, not stamped: the tree has changes not committed (commit, then rehearse again to open send)"
    fi
    ;;
  send)
    keystore_here || exit 1
    [ -t 0 ] || { echo "STOP: run this in a real terminal"; exit 1; }
    on_chain "$RPC"
    [ ! -f "deployments/$CHAIN.json" ] || { echo "STOP: deployments/$CHAIN.json exists: already deployed? Run read"; exit 1; }
    [ -z "$(git status --porcelain)" ] || { echo "STOP: the working tree is not clean; commit, then rehearse again"; exit 1; }
    [ -f "$STAMP" ] || { echo "STOP: no rehearsal on record; run rehearse first"; exit 1; }
    stamped() { awk -v k="$1" '$1 == k {print $2}' "$STAMP"; }
    [ "$(stamped commit)" = "$(git rev-parse HEAD)" ] || { echo "STOP: the rehearsal was for another commit; rehearse again"; exit 1; }
    [ "$(stamped sender)" = "$(sum "$SENDER")" ] || { echo "STOP: the rehearsal was for another sender; rehearse again"; exit 1; }
    [ $(( $(date +%s) - $(stamped time) )) -le 3600 ] || { echo "STOP: the rehearsal is over an hour old; rehearse again"; exit 1; }
    nonce=$(cast nonce "$SENDER" --rpc-url "$RPC")
    [ "$nonce" = "$(stamped nonce)" ] || { echo "STOP: the sender's nonce is $nonce, the rehearsal's $(stamped nonce): every address would differ; rehearse again"; exit 1; }
    [ "$nonce" = "$(cast nonce "$SENDER" --block pending --rpc-url "$RPC")" ] || { echo "STOP: the sender has a transaction pending"; exit 1; }
    word=SEND
    if [ $MAINNET = 1 ]; then
      # The mainnet deploys one frozen version: a tag at this commit that origin holds too.
      tag=$(git tag --points-at HEAD | grep -E '^v[0-9]' | head -1 || true)
      [ -n "$tag" ] || { echo "STOP: no version tag (v...) at this commit"; exit 1; }
      remote=$(git ls-remote origin "refs/tags/$tag^{}" | cut -f1); [ -n "$remote" ] || remote=$(git ls-remote origin "refs/tags/$tag" | cut -f1)
      [ "$remote" = "$(git rev-parse HEAD)" ] || { echo "STOP: origin does not hold $tag at this commit; push the tag first"; exit 1; }
      word=$PHRASE
    fi
    bash "$self" "$CHAIN_NAME" "$SENDER" check || { echo "STOP: check does not pass today"; exit 1; }
    echo "Deploying Access0x1V4Hook on chain $CHAIN from $SENDER (nonce $nonce) with the keystore '$ACCOUNT'${tag:+, version $tag}."
    echo "The rehearsal created:"; awk '$1 ~ /^(hook|cowHook|price|registry|lens|strategy)$/ {print "  " $1 " " $2}' "$STAMP"
    printf 'Type "%s" to sign: ' "$word"; read -r typed; [ "$typed" = "$word" ] || { echo "not sent"; exit 1; }
    forge script "$SCRIPT" --rpc-url "$RPC" --sender "$SENDER" --account "$ACCOUNT" --broadcast --slow \
      --gas-estimate-multiplier $MULT \
      || { echo "STOPPED part-way: do not run send again. Paste this output; what landed is in $REC/run-latest.json" >&2; exit 1; }
    record_deploy "$REC/run-latest.json"
    read_back "$RPC" "deployments/$CHAIN.json"
    same=1
    while read -r k want; do
      have=$(field "$k" "deployments/$CHAIN.json")
      if [ "$(sum "$have")" = "$(sum "$want")" ]; then echo "  ok   $k $have, as rehearsed"; else echo "  DIFFERENT $k: $have, rehearsed $want"; same=0; fi
    done < <(awk '$1 ~ /^(hook|cowHook|price|registry|lens|strategy)$/' "$STAMP")
    [ $same = 1 ] || echo "DIFFERENT from the rehearsal: paste this output"
    rm -f "$STAMP"
    bash "$self" "$CHAIN_NAME" "$SENDER" verify
    ;;
  read)
    on_chain "$RPC"
    read_back "$RPC" "deployments/$CHAIN.json"
    ;;
  verify)
    on_chain "$RPC"
    read_back "$RPC" "deployments/$CHAIN.json" >/dev/null || { echo "STOP: read does not PASS; deploy first"; exit 1; }
    [ -f "$DEP" ] || { echo "STOP: no record of what the deploy created at $DEP"; exit 1; }
    [ $ETHERSCAN = 0 ] || etherscan_key
    hook=$(field hook "deployments/$CHAIN.json") cow=$(field cowHook "deployments/$CHAIN.json")
    [ "$cow" != "$ZERO" ] || cow=
    # Everything to verify: the contracts the deploy created (the libraries first), then the hooks, which went out
    # through the CREATE2 deployer and are in no creation list.
    targets=$( { jq -r '.contracts[] | select(.name != "Access0x1V4Hook") | "\(.name) \(.address)"' "$DEP"
                 echo "Access0x1V4Hook $hook"; [ -z "$cow" ] || echo "Access0x1V4Hook $cow"; } )
    commit=$(jq -r '.commit // empty' "$DEP")
    root=. submit=1
    if [ -z "$commit" ]; then
      echo "the record names no commit (it was rebuilt by hand): asking only, nothing is submitted"; submit=0
    elif [ "$commit" != "$(git rev-parse HEAD)" ] || [ -n "$(git status --porcelain -- . ':!deployments')" ]; then
      # The source that was deployed: the record's commit in a worktree of its own, with its own pinned libraries.
      root=$(mktemp -d)/at-$commit
      git worktree add --detach "$root" "$commit" >/dev/null 2>&1
      trap 'git worktree remove --force "'"$root"'" 2>/dev/null; git worktree prune' EXIT
      echo "verifying from $commit (a worktree; this tree is at $(git rev-parse --short HEAD))"
      (cd "$root" && ./install-deps.sh >/dev/null) || { echo "STOP: the libraries of $commit did not install"; exit 1; }
    fi
    if [ $submit = 1 ]; then
      libs=()
      while read -r l; do [ -n "$l" ] && libs+=(--libraries "$l"); done < <(jq -r '.libraries[]?' "$DEP")
      verifiers=sourcify; [ $ETHERSCAN = 0 ] || verifiers="sourcify etherscan"
      pm=$(field poolManager "deployments/$CHAIN.json") pr=$(field price "deployments/$CHAIN.json")
      # The constructor's arguments, the mode last; a record from before CoW mode was built with the two-argument one.
      if [ -n "$cow" ]; then
        args=$(cast abi-encode 'f(address,address,bool)' "$pm" "$pr" false)
        cow_args=$(cast abi-encode 'f(address,address,bool)' "$pm" "$pr" true)
      else args=$(cast abi-encode 'f(address,address)' "$pm" "$pr"); fi
      for v in $verifiers; do
        while read -r name addr; do
          path=$(cd "$root" && { grep -rl "^\(contract\|library\) $name\b" src || true; } | head -1)
          [ -n "$path" ] || { echo "  skip $name $addr (not in src)"; continue; }
          if [ "$name" != Access0x1V4Hook ]; then how=(--guess-constructor-args --rpc-url "$RPC")
          elif [ -n "$cow" ] && [ "$(sum "$addr")" = "$(sum "$cow")" ]; then how=(--constructor-args "$cow_args")
          else how=(--constructor-args "$args"); fi
          # forge asks the verifier first and skips a contract it already holds.
          if out=$(cd "$root" && forge verify-contract "$addr" "$path:$name" --chain "$CHAIN" --verifier "$v" \
              "${how[@]}" ${libs[@]+"${libs[@]}"} --watch 2>&1 </dev/null); then
            echo "  $v $name: $(tail -1 <<<"$out")"
          else echo "  $v $name: FAILED: $(tail -2 <<<"$out" | tr '\n' ' ')"; fi
        done <<<"$targets"
      done
    fi
    echo "asked of each:"
    bad=0
    while read -r name addr; do
      s=$(sourcify_match "$addr"); line="  $name $addr  sourcify ${s:-NOT VERIFIED}"
      [ -n "$s" ] || bad=1
      if [ $ETHERSCAN = 1 ]; then
        e=$(es_name "$addr"); line="$line  etherscan ${e:-NOT VERIFIED}"
        [ "$e" = "$name" ] || bad=1
        sleep 0.3   # Etherscan's free tier answers a few calls a second
      fi
      echo "$line"
    done <<<"$targets"
    [ $bad = 0 ] && echo "VERIFIED: $(wc -l <<<"$targets" | tr -d ' ') contracts on chain $CHAIN" || { echo "NOT ALL VERIFIED: run verify again, or paste this output"; exit 1; }
    echo "https://sourcify.dev/#/lookup/$hook"
    ;;
  *) usage ;;
esac
