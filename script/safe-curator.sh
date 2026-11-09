#!/usr/bin/env bash
# safe-curator.sh — the Safe as a pool's curator on a live chain: the Safe opens the pool, then signs its ranges.
# Predict on a fork with the Safe's real code, then sign, then send, then read back. The chain's config.toml names the
# curator (`curator`, and `curator_cow` for the CoW hook where set); the pool is the chain's pair on the routed hook or
# the CoW hook of deployments/<chainId>.json. On Unichain mainnet the curator is a curator split per hook (config.toml's
# split_file names its private recipients file), owned by the Treasury Safe: the Safe opens the pool by calling the
# split's openPool, the split is the pool's curator for ever, and a range the owners sign is the same Safe message (the
# hook asks the split, the split asks the Safe). The hook holds every coin of the pool; the Safe and the split hold
# none of them, and the pay is fee shares, held by the hook until they vest, then released by the split to its
# recipients. read then also checks that the pool's curator is the split, the split's owner the Safe, and its
# recipients and shares those of the private file.
#
#   script/safe-curator.sh <chain> <sender> <routed|cow> plan          what the owners sign to open the pool: the Safe
#                                                                      transaction and its safeTxHash, from the Safe
#   script/safe-curator.sh <chain> <sender> <routed|cow> rehearse      a fork at the latest block: the Safe opens the
#                                                                      pool on its real code (its owners approve the
#                                                                      hash on the fork), then signs the next range;
#                                                                      custody is read before and after each. A pass is
#                                                                      stamped: commit, Safe nonce, safeTxHash, time
#   script/safe-curator.sh <chain> <sender> <routed|cow> sign <ks>     an owner signs the stamped safeTxHash with his
#                                                                      keystore <ks>: no transaction, no gas. Prints the
#                                                                      signature (65 bytes, not a secret) and its owner
#   script/safe-curator.sh <chain> <sender> <routed|cow> open <ks> <sig>
#                                                                      the sender, an owner with gas, executes the
#                                                                      opening from keystore <ks> with the other owner's
#                                                                      signature: rehearsed again on a fork with that
#                                                                      signature, the node's gas checked, then sent and
#                                                                      read back
#   script/safe-curator.sh <chain> <sender> <routed|cow> plan-range    the next range on Chainlink's price and the Safe
#                                                                      message hash its owners sign, stamped (a day to
#                                                                      submit it)
#   script/safe-curator.sh <chain> <sender> <routed|cow> sign-range <ks>
#                                                                      an owner signs the stamped message hash
#   script/safe-curator.sh <chain> <sender> <routed|cow> range <ks> <sig> <sig> ...
#                                                                      submits the range with as many owners' signatures
#                                                                      as the threshold, rehearsed first on a fork with
#                                                                      them; anyone may submit, the sender pays the gas
#   script/safe-curator.sh <chain> <sender> <routed|cow> read          the pool, its curator, and custody, from the chain
#
# <sender> is an owner's address for open (it executes and counts as one owner); for the rest, any address with gas.
# A signature is `cast wallet sign --no-hash` over the Safe's own hash: the Safe's checkNSignatures reads v = 27 or 28
# as ECDSA over the hash itself. Live, nothing is sent until the Safe has checked every signature (checkSignatures).
# On the mainnet, open also needs the phrase below typed in full instead of SEND. No key appears in a file, an
# environment variable or a command line: each keystore asks for its password itself.
set -euo pipefail
self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
cd "$(dirname "$self")/.."

usage() { sed -n '2,/^set -euo/p' "$self" | sed '$d' >&2; exit 2; }
[ $# -ge 4 ] || usage
CHAIN_NAME=$1 SENDER=$2 HOOK_MODE=$3 MODE=$4
shift 4
MAINNET=0
case "$CHAIN_NAME" in
  unichain)         CHAIN=130;    RPC=https://mainnet.unichain.org; MAINNET=1 ;;
  unichain-sepolia) CHAIN=1301;   RPC=https://sepolia.unichain.org ;;
  base-sepolia)     CHAIN=84532;  RPC=https://sepolia.base.org ;;
  arbitrum-sepolia) CHAIN=421614; RPC=https://sepolia-rollup.arbitrum.io/rpc ;;
  *) echo "STOP: unichain (mainnet), unichain-sepolia, base-sepolia or arbitrum-sepolia" >&2; exit 2 ;;
esac
[[ "$SENDER" =~ ^0x[0-9a-fA-F]{40}$ ]] || { echo "STOP: <sender> must be an address" >&2; exit 2; }
case "$HOOK_MODE" in routed) COW=false ;; cow) COW=true ;; *) echo "STOP: the hook is routed or cow" >&2; exit 2 ;; esac
REC=deployments/$CHAIN.json
[ -f "$REC" ] || { echo "STOP: no $REC: deploy first (script/deploy.sh)" >&2; exit 1; }
MULT=200
FORK_PORT=8571
STAMP=cache/rehearsal/SAFE-OPEN-$CHAIN-$HOOK_MODE
RANGE=cache/rehearsal/SAFE-RANGE-$CHAIN-$HOOK_MODE
PHRASE="open the pool with the Treasury Safe on Unichain mainnet"

sum() { cast to-check-sum-address "$1"; }
ks_name() { [[ "$1" =~ ^[A-Za-z0-9_.-]+$ ]] || { echo "STOP: keystore name must be letters, digits, . _ -" >&2; exit 2; }; }
is_sig() { [[ "$1" =~ ^0x[0-9a-fA-F]{130}$ ]] || { echo "STOP: a signature is 0x and 130 hex digits (65 bytes): $1" >&2; exit 2; }; }
on_chain() { [ "$(cast chain-id --rpc-url "$1" 2>/dev/null)" = "$CHAIN" ] || { echo "STOP: the node at $1 is not chain $CHAIN" >&2; exit 1; }; }
cfg() { # <section> <key>: a value from this chain's [<id>.<section>] of config.toml; empty when it is not there
  awk -v s="[$CHAIN.$1]" -v k="$2" '$0 == s {p=1; next} /^\[/ {p=0} p && $1 == k {gsub(/"/, "", $3); print $3}' config.toml
}
# The pool's curator: config.toml's curator_cow for the CoW hook where it is set, else curator. Where config.toml names
# a split_file (Unichain mainnet) the curator is a curator split (one per hook) and the Safe that signs is its owner,
# which must be config.toml's owner; otherwise the curator is the Safe itself.
curator() {
  local c=""
  [ "$HOOK_MODE" = routed ] || c=$(cfg address curator_cow)
  [ -n "$c" ] || c=$(cfg address curator)
  [ -n "$c" ] || { echo "STOP: config.toml names no curator for chain $CHAIN" >&2; exit 1; }
  sum "$c"
}
CURATOR=$(curator)
SPLIT_FILE=$(cfg string split_file)
if [ -n "$SPLIT_FILE" ]; then
  [ "$(cast code "$CURATOR" --rpc-url "$RPC")" != 0x ] || { echo "STOP: the curator split $CURATOR has no code on chain $CHAIN: deploy first" >&2; exit 1; }
  SAFE=$(sum "$(cast call "$CURATOR" 'owner()(address)' --rpc-url "$RPC")")
  [ "$SAFE" = "$(sum "$(cfg address owner)")" ] || { echo "STOP: the split's owner $SAFE is not config.toml's owner" >&2; exit 1; }
else
  SAFE=$CURATOR
fi
safe_nonce() { cast call "$SAFE" 'nonce()(uint256)' --rpc-url "$1" | cut -d' ' -f1; }
owners() { cast call "$SAFE" 'getOwners()(address[])' --rpc-url "$RPC" | tr -d '[] ' | tr ',' ' '; }
logs() { awk '/== Logs ==/ {p=1; next} p' <<<"$1"; }
say() { logs "$1" | grep -E "$2" | sed 's/^ */  /'; }

# A forge run of SafeCurator: <rpc> <signature> <args...>, the rest of forge's flags after "--". The function's
# arguments go to forge last, after its own "--": a range's ticks are negative here (ETH/USDC near -199000), and forge
# reads a bare -199800 as a flag ("unexpected argument '-1'", measured 2026-11-05 on forge 1.8.3).
curate() {
  local rpc=$1 sig=$2; shift 2
  local args=() extra=()
  while [ $# -gt 0 ] && [ "$1" != -- ]; do args+=("$1"); shift; done
  [ $# -eq 0 ] || { shift; extra=("$@"); }
  forge script script/SafeCurator.s.sol --sig "$sig" --rpc-url "$rpc" --sender "$SENDER" \
    --gas-estimate-multiplier $MULT ${extra[@]+"${extra[@]}"} -- ${args[@]+"${args[@]}"} 2>&1
}

# The planned opening on the live chain: sets HASH and NONCE.
plan_open() {
  local out
  out=$(curate "$RPC" 'planOpen(bool)' "$COW") || { echo "$out" | tail -12; echo "STOP: planOpen refused" >&2; exit 1; }
  HASH=$(logs "$out" | awk '$1 == "safeTxHash" {print $2}')
  NONCE=$(logs "$out" | awk '$1 == "safe" && $2 == "nonce" {print $3}')
  [[ "$HASH" =~ ^0x[0-9a-fA-F]{64}$ ]] || { echo "$out" | tail -12; echo "STOP: no safeTxHash in the plan" >&2; exit 1; }
  PLAN=$out
}

# The planned range on the live chain, from <lower> <upper> <deadline> (0 0 0: the next range, a day to submit).
plan_range() {
  local out
  out=$(curate "$RPC" 'planIntent(bool,int24,int24,uint256)' "$COW" "$1" "$2" "$3") \
    || { echo "$out" | tail -12; echo "STOP: planIntent refused" >&2; exit 1; }
  read -r LOWER UPPER < <(logs "$out" | awk '$1 == "range" {print $2, $3}')
  DEADLINE=$(logs "$out" | awk '$1 == "deadline" {print $2}')
  MSG=$(logs "$out" | awk '$1 == "safe" && $2 == "message" {print $3}')
  [[ "$MSG" =~ ^0x[0-9a-fA-F]{64}$ ]] || { echo "$out" | tail -12; echo "STOP: no Safe message hash in the plan" >&2; exit 1; }
  PLAN=$out
}

stamped() { awk -v k="$1" '$1 == k {print $2}' "$2"; }

# The owner who made <sig> over <hash>, or nothing.
signer() {
  local o
  for o in $(owners); do
    if cast wallet verify --address "$o" --no-hash "$1" "$2" >/dev/null 2>&1; then echo "$o"; return 0; fi
  done
}

# Runs <function> <args...> of SafeCurator on a local fork of the chain at its latest block, the sender impersonated,
# with custody read before and after; the Safe's coins must not move. In a subshell: the fork's folders and its trap
# never touch the live run that may follow.
on_fork() (
  while (exec 3<>"/dev/tcp/127.0.0.1/$FORK_PORT") 2>/dev/null; do FORK_PORT=$((FORK_PORT + 1)); done
  fork=http://127.0.0.1:$FORK_PORT
  # A fork keeps the live chain's id, and forge caches RPC state by chain id and block number (~/.foundry/cache/rpc),
  # for the local fork too: a second run at a block number the fork reached before, after evm_revert, read an owner's
  # balance from that cache, not the fork (measured 2026-11-05: a Safe owner's approval failed, "Insufficient funds"). No
  # fork run reads or writes that cache.
  export FOUNDRY_BROADCAST=broadcast/rehearsal FOUNDRY_CACHE_PATH=cache/rehearsal FOUNDRY_NO_STORAGE_CACHING=true
  mkdir -p cache/rehearsal
  anvil --fork-url "$RPC" --port "$FORK_PORT" --silent & pid=$!
  trap 'kill $pid 2>/dev/null; rm -rf broadcast/rehearsal/SafeCurator.s.sol/'"$CHAIN"' cache/rehearsal/SafeCurator.s.sol/'"$CHAIN"' deployments/anvil-'"$CHAIN"'.json' EXIT
  for _ in $(seq 1 120); do cast chain-id --rpc-url "$fork" >/dev/null 2>&1 && break; sleep 1; done
  on_chain "$fork"
  case "$(cast rpc web3_clientVersion --rpc-url "$fork")" in *anvil*) ;; *) echo "STOP: not anvil" >&2; exit 1 ;; esac
  cp "$REC" "deployments/anvil-$CHAIN.json"
  cast rpc anvil_impersonateAccount "$SENDER" --rpc-url "$fork" >/dev/null
  echo "fork of chain $CHAIN at block $(cast block-number --rpc-url "$fork"), sender $SENDER"
  base=$(curate "$fork" 'custody(bool)' "$COW") || { echo "$base" | tail -8; echo "STOP: custody refused on the fork" >&2; exit 1; }
  coins=$(logs "$base" | grep 'safe coins' | sed 's/  */ /g')
  echo "  before: $(echo $coins)"
  while [ $# -gt 0 ]; do
    fn=$1 args=$2; shift 2
    # shellcheck disable=SC2086
    out=$(curate "$fork" "$fn" $args -- --unlocked --broadcast --slow) \
      || { echo "$out" | tail -15; echo "STOP: $fn failed on the fork: nothing to sign or send" >&2; exit 1; }
    say "$out" 'opened pool|curator  |safe nonce|owners approved|range after|liquidity'
    now=$(curate "$fork" 'custody(bool)' "$COW") || { echo "$now" | tail -8; echo "STOP: custody failed after $fn" >&2; exit 1; }
    [ "$(logs "$now" | grep 'safe coins' | sed 's/  */ /g')" = "$coins" ] \
      || { echo "STOP: the Safe's coins moved at $fn on the fork" >&2; exit 1; }
    say "$now" 'custody ok'
  done
  echo "  custody: the hook held every coin of the pool after each step, the Safe's coins unchanged ($(echo $coins))"
)

node_gas() { # <dry-run record>: the node's own estimate of every transaction, against forge's limit
  local f=$1 n i to input limit node
  n=$(jq '.transactions | length' "$f")
  for i in $(seq 0 $((n - 1))); do
    to=$(jq -r ".transactions[$i].transaction.to" "$f"); input=$(jq -r ".transactions[$i].transaction.input" "$f")
    limit=$(( $(jq -r ".transactions[$i].transaction.gas" "$f") ))
    node=$(cast estimate "$to" "$input" --from "$SENDER" --rpc-url "$RPC")
    echo "  tx $i to $to: node $node, node + 1/5 $(( node * 6 / 5 )), forge limit $limit"
    [ $(( node * 6 / 5 )) -le "$limit" ] || { echo "STOP: the node needs more gas than forge will send" >&2; exit 1; }
  done
}

# <record>: every receipt of a live run, by hash: succeeded, from the sender. Sets BLOCK, the last receipt's block.
# cast 1.8.3 prints a receipt's status as "true" (measured 2026-11-05); older ones "1 (success)". A missing or empty
# record is a stop, never a pass.
receipts() {
  local f=$1 h st from hashes
  [ -f "$f" ] || { echo "STOP: no record at $f" >&2; exit 1; }
  hashes=$(jq -r '.transactions[].hash' "$f")
  [ -n "$hashes" ] || { echo "STOP: no transactions in $f" >&2; exit 1; }
  for h in $hashes; do
    st=$(cast receipt "$h" status --rpc-url "$RPC"); from=$(cast receipt "$h" from --rpc-url "$RPC")
    BLOCK=$(cast receipt "$h" blockNumber --rpc-url "$RPC")
    echo "  tx $h: status $st, from $from, block $BLOCK"
    case "$st" in 1*|true) ;; *) echo "STOP: $h did not succeed" >&2; exit 1 ;; esac
    [ "$(sum "$from")" = "$(sum "$SENDER")" ] || { echo "STOP: $h was sent from $from, not $SENDER" >&2; exit 1; }
  done
}

# A load-balanced endpoint can answer a receipt before its latest state holds it (measured 2026-10-12, Unichain): read
# a send's result at the receipt's block, then wait for the node's latest to reach it before the read-back.
reach() { # <block>
  local t=0
  until [ "$(cast block-number --rpc-url "$RPC")" -ge "$1" ]; do
    t=$((t + 2)); [ $t -le 90 ] || { echo "the node is still behind block $1 after 90 s; read again later: script/safe-curator.sh $CHAIN_NAME $SENDER $HOOK_MODE read"; return 0; }
    sleep 2
  done
}

on_chain "$RPC"
# forge runs every step as the sender, reads included, and refuses one that cannot pay gas ("lack of funds (0) for max
# fee", measured 2026-11-05 on a Unichain stand-in).
[ "$(cast balance "$SENDER" --rpc-url "$RPC")" != 0 ] \
  || { echo "STOP: $SENDER holds no ETH on chain $CHAIN; forge runs every step as the sender: pick one with gas" >&2; exit 1; }
case "$MODE" in
  plan)
    plan_open
    say "$PLAN" '^ *(safe|threshold|to |pool curator|split pays|value|operation|data|safeTxHash)'
    echo "each owner signs safeTxHash: script/safe-curator.sh $CHAIN_NAME $SENDER $HOOK_MODE sign <keystore>, after rehearse"
    ;;

  rehearse)
    head=$(git rev-parse HEAD)
    plan_open
    say "$PLAN" '^ *(safe|threshold|to |safeTxHash)'
    rm -f "$STAMP"
    on_fork 'rehearseOpen(bool)' "$COW" 'rehearseIntent(bool)' "$COW"
    if [ -z "$(git status --porcelain -- . ':!deployments')" ] && [ "$(git rev-parse HEAD)" = "$head" ]; then
      { echo "commit $head"; echo "safe $SAFE"; echo "nonce $NONCE"; echo "hash $HASH"; echo "time $(date +%s)"; } > "$STAMP"
      echo "REHEARSAL PASS for $(git rev-parse --short HEAD), Safe nonce $NONCE: the owners may sign $HASH for one hour"
    else
      echo "REHEARSAL PASS, not stamped: the tree has changes not committed"
    fi
    ;;

  sign|open)
    [ -f "$STAMP" ] || { echo "STOP: no rehearsal on record; run rehearse first" >&2; exit 1; }
    [ "$(stamped commit "$STAMP")" = "$(git rev-parse HEAD)" ] || { echo "STOP: the rehearsal was for another commit" >&2; exit 1; }
    [ $(( $(date +%s) - $(stamped time "$STAMP") )) -le 3600 ] || { echo "STOP: the rehearsal is over an hour old; rehearse again" >&2; exit 1; }
    plan_open
    [ "$NONCE" = "$(stamped nonce "$STAMP")" ] || { echo "STOP: the Safe's nonce is $NONCE, the rehearsal's $(stamped nonce "$STAMP")" >&2; exit 1; }
    [ "$HASH" = "$(stamped hash "$STAMP")" ] || { echo "STOP: the plan's hash differs from the rehearsal's" >&2; exit 1; }
    [ $# -ge 1 ] || usage
    KS=$1; ks_name "$KS"
    if [ "$MODE" = sign ]; then
      [ -t 0 ] || { echo "STOP: run this in a real terminal (the keystore asks for its password)" >&2; exit 1; }
      echo "signing the Safe's hash $HASH (open the pool on the $HOOK_MODE hook; Safe nonce $NONCE) with keystore $KS"
      sig=$(cast wallet sign --no-hash --account "$KS" "$HASH")
      who=$(signer "$HASH" "$sig")
      [ -n "$who" ] || { echo "STOP: that signature is not from an owner of $SAFE" >&2; exit 1; }
      echo "signed by owner $who; the signature (not a secret):"
      echo "$sig"
      exit 0
    fi
    [ $# = 2 ] || usage
    SIG=$2; is_sig "$SIG"
    [ -t 0 ] || { echo "STOP: run this in a real terminal" >&2; exit 1; }
    [ -z "$(git status --porcelain -- . ':!deployments')" ] || { echo "STOP: the working tree is not clean" >&2; exit 1; }
    who=$(signer "$HASH" "$SIG")
    [ -n "$who" ] || { echo "STOP: the signature is not from an owner of $SAFE" >&2; exit 1; }
    [ "$(sum "$who")" != "$(sum "$SENDER")" ] || { echo "STOP: the signature is the sender's own; the sender executes and counts itself" >&2; exit 1; }
    [ "$(cast call "$SAFE" 'isOwner(address)(bool)' "$SENDER" --rpc-url "$RPC")" = true ] || { echo "STOP: the sender is not an owner of $SAFE" >&2; exit 1; }
    echo "== rehearse, with $who's signature and the sender executing"
    on_fork 'open(bool,bytes)' "$COW $SIG"
    echo "== the node's gas"
    out=$(curate "$RPC" 'open(bool,bytes)' "$COW" "$SIG") || { echo "$out" | tail -12; echo "STOP: the dry run refused" >&2; exit 1; }
    node_gas "broadcast/SafeCurator.s.sol/$CHAIN/dry-run/open-latest.json"
    nonce=$(cast nonce "$SENDER" --rpc-url "$RPC")
    [ "$nonce" = "$(cast nonce "$SENDER" --block pending --rpc-url "$RPC")" ] || { echo "STOP: the sender has a transaction pending" >&2; exit 1; }
    word=SEND; [ $MAINNET = 0 ] || word=$PHRASE
    [ -z "$SPLIT_FILE" ] || { echo "The pool's curator, for ever, is the split $CURATOR; it pays:"; say "$PLAN" 'split pays'; }
    echo "The Safe $SAFE opens the pool on the $HOOK_MODE hook: Safe nonce $NONCE, hash $HASH,"
    echo "signed by $who; executed by $SENDER (nonce $nonce) from keystore $KS."
    printf 'Type "%s" to sign: ' "$word"; read -r typed; [ "$typed" = "$word" ] || { echo "not sent"; exit 1; }
    curate "$RPC" 'open(bool,bytes)' "$COW" "$SIG" -- --account "$KS" --broadcast --slow \
      || { echo "STOPPED: do not run open again. Paste this output; what landed is in broadcast/SafeCurator.s.sol/$CHAIN/open-latest.json" >&2; exit 1; }
    receipts "broadcast/SafeCurator.s.sol/$CHAIN/open-latest.json"
    now=$(cast call "$SAFE" 'nonce()(uint256)' --block "$BLOCK" --rpc-url "$RPC" | cut -d' ' -f1)
    [ "$now" = $((NONCE + 1)) ] || { echo "DIFFERENT: at block $BLOCK the Safe's nonce is $now, not $((NONCE + 1))" >&2; exit 1; }
    rm -f "$STAMP"
    reach "$BLOCK"
    bash "$self" "$CHAIN_NAME" "$SENDER" "$HOOK_MODE" read
    echo "commit $REC: it now names the pool's pair and hook"
    ;;

  plan-range)
    plan_range 0 0 0
    say "$PLAN" '^ *(safe |range|deadline|hook digest|safe message)'
    { echo "commit $(git rev-parse HEAD)"; echo "lower $LOWER"; echo "upper $UPPER"; echo "deadline $DEADLINE"; echo "hash $MSG"; } > "$RANGE"
    echo "each owner signs the Safe message: script/safe-curator.sh $CHAIN_NAME $SENDER $HOOK_MODE sign-range <keystore>"
    echo "submit before $DEADLINE ($(date -r "$DEADLINE" 2>/dev/null || echo "unix time"))"
    ;;

  sign-range|range)
    [ -f "$RANGE" ] || { echo "STOP: no planned range; run plan-range first" >&2; exit 1; }
    plan_range "$(stamped lower "$RANGE")" "$(stamped upper "$RANGE")" "$(stamped deadline "$RANGE")"
    [ "$MSG" = "$(stamped hash "$RANGE")" ] || { echo "STOP: the range's hash moved (another range landed?): plan-range again" >&2; exit 1; }
    [ "$(date +%s)" -lt "$DEADLINE" ] || { echo "STOP: past the deadline; plan-range again" >&2; exit 1; }
    if [ "$MODE" = sign-range ]; then
      [ $# = 1 ] || usage
      ks_name "$1"; [ -t 0 ] || { echo "STOP: run this in a real terminal" >&2; exit 1; }
      echo "signing the Safe message $MSG (range $LOWER $UPPER, deadline $DEADLINE) with keystore $1"
      sig=$(cast wallet sign --no-hash --account "$1" "$MSG")
      who=$(signer "$MSG" "$sig"); [ -n "$who" ] || { echo "STOP: that signature is not from an owner of $SAFE" >&2; exit 1; }
      echo "signed by owner $who; the signature (not a secret):"; echo "$sig"; exit 0
    fi
    [ $# -ge 2 ] || usage
    KS=$1; ks_name "$KS"; shift
    t=$(cast call "$SAFE" 'getThreshold()(uint256)' --rpc-url "$RPC" | cut -d' ' -f1)
    [ $# -ge "$t" ] || { echo "STOP: the Safe needs $t owners' signatures, $# given" >&2; exit 1; }
    sigs=0x seen=""
    for s in "$@"; do
      is_sig "$s"; who=$(signer "$MSG" "$s")
      [ -n "$who" ] || { echo "STOP: a signature is not from an owner: $s" >&2; exit 1; }
      case " $seen " in *" $who "*) echo "STOP: $who signed twice" >&2; exit 1 ;; esac
      seen="$seen $who"; sigs=$sigs${s#0x}; echo "  signed by owner $who"
    done
    [ -t 0 ] || { echo "STOP: run this in a real terminal" >&2; exit 1; }
    echo "== rehearse, with these signatures"
    on_fork 'intent(bool,int24,int24,uint256,bytes)' "$COW $LOWER $UPPER $DEADLINE $sigs"
    echo "== the node's gas"
    out=$(curate "$RPC" 'intent(bool,int24,int24,uint256,bytes)' "$COW" "$LOWER" "$UPPER" "$DEADLINE" "$sigs") \
      || { echo "$out" | tail -12; echo "STOP: the dry run refused" >&2; exit 1; }
    node_gas "broadcast/SafeCurator.s.sol/$CHAIN/dry-run/intent-latest.json"
    printf 'Type SEND to submit the range %s %s from keystore %s: ' "$LOWER" "$UPPER" "$KS"
    read -r typed; [ "$typed" = SEND ] || { echo "not sent"; exit 1; }
    curate "$RPC" 'intent(bool,int24,int24,uint256,bytes)' "$COW" "$LOWER" "$UPPER" "$DEADLINE" "$sigs" -- \
      --account "$KS" --broadcast --slow \
      || { echo "STOPPED: do not run range again. Paste this output" >&2; exit 1; }
    receipts "broadcast/SafeCurator.s.sol/$CHAIN/intent-latest.json"
    rm -f "$RANGE"
    reach "$BLOCK"
    bash "$self" "$CHAIN_NAME" "$SENDER" "$HOOK_MODE" read
    ;;

  read)
    out=$(curate "$RPC" 'custody(bool)' "$COW") || { echo "$out" | tail -12; echo "DIFFERENT: custody refused" >&2; exit 1; }
    say "$out" 'pool  |on hook|curator|safe coins|safe shares|split shares|hook unvested|custody ok'
    echo "  safe nonce     $(safe_nonce "$RPC")"
    if [ -n "$SPLIT_FILE" ]; then
      # The pool's curator is the split, the split's owner the Safe, and it pays the private file's recipients.
      [ -f "$SPLIT_FILE" ] || { echo "DIFFERENT: no $SPLIT_FILE here to compare the split's recipients with" >&2; exit 1; }
      out=$(curate "$RPC" 'splitCheck(bool)' "$COW") || { echo "$out" | tail -12; echo "DIFFERENT: the split check refused" >&2; exit 1; }
      say "$out" 'ok   |split check ok'
    fi
    ;;

  *) usage ;;
esac
