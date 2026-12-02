#!/usr/bin/env bash
# Moves the deployer's first deposit out of the full hook's pool (contract Mandate), never all of it (finding S-1: the wrapper and
# the script refuse more than 95% of the shares, and check both sides of the pool's hold basket are still above zero after).
#
#   bash script/hook-move.sh ethereum rehearse     a fork of Ethereum from the real balances: EXIT of 95% of the shares, then what it
#                                                  paid goes into Hook's pool (approval, JOIN): three sends
#   RPC_URL=https://rpc.flashbots.net/fast bash script/hook-move.sh ethereum live
#   bash script/hook-move.sh base|unichain rehearse   a fork: the EXIT alone (one send); the coins stay in the deployer's wallet there
#   bash script/hook-move.sh base|unichain live
#
# EXIT_BPS (default 9500) is the part of the shares taken out, in basis points; at most 9500.
set -euo pipefail
self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
cd "$(dirname "$self")/.."
mkdir -p .forge
stop() { echo "STOP: $*" >&2; exit 1; }
LOCK=/tmp/claude-502/heavy.lock
locked() { mkdir -p "$(dirname "$LOCK")"; lockf -k "$LOCK" "$@"; }
ALCHEMY=~/Desktop/claude/fleet/scripts/alchemy-rpc.sh
ACCOUNT="${ACCOUNT:-default}"
DEPLOYER=0xA121e1eF31BbF0826aa67dc01e7977e80Af58D73
SCRIPT=script/HookPool.s.sol:HookPool
NET="${1:-}"; MODE="${2:-}"
case "$NET" in
  ethereum) ID=1;    PUBLIC_RPC=https://ethereum-rpc.publicnode.com; SIG='move()'; SENDS=3;;
  base)     ID=8453; PUBLIC_RPC=https://mainnet.base.org;            SIG='mandateExit()'; SENDS=1;;
  unichain) ID=130;  PUBLIC_RPC=https://mainnet.unichain.org;        SIG='mandateExit()'; SENDS=1;;
  *) awk 'NR>1 && /^set -euo pipefail/{exit} NR>1' "$self"; exit 2;;
esac
RECORD=deployments/$ID.mandate.json; REHEARSED=.forge/hook-move-rehearsed-$ID.json
jrec() { python3 -c "import json,sys;d=json.load(open('$RECORD'));[d:=d[k] for k in sys.argv[1].split('.')];print(d)" "$1"; }
export MANDATE MANDATE_POOL KIT_SPACING EXIT_BPS="${EXIT_BPS:-9500}"
MANDATE="$(jrec hook)"; MANDATE_POOL="$(jrec pool.poolId)"; KIT_SPACING="$(jrec pool.tickSpacing)"
[ "$ID" != 1 ] || { export HOOK; HOOK="$(jrec access0x1Hook.address)"; }
[ "$EXIT_BPS" -ge 1 ] && [ "$EXIT_BPS" -le 9500 ] || stop "EXIT_BPS: 1 to 9500 (finding S-1: the deposit never leaves completely)"
READ_RPC="${READ_RPC_URL:-$( { bash "$ALCHEMY" "$ID" 2>/dev/null || true; } | grep . || echo "$PUBLIC_RPC")}"
[ "$MODE" = live ] && READ_RPC="${READ_RPC_URL:-$PUBLIC_RPC}"
RPC="${RPC_URL:-$PUBLIC_RPC}"
redact() { sed "s#${READ_RPC}#<node>#g"; }
[ "$(cast chain-id --rpc-url "$READ_RPC")" = "$ID" ] || stop "the read node is not chain $ID"
clean() { [ -z "$(git status --porcelain -- src script/HookPool.s.sol script/hook-move.sh script/MainnetKit.s.sol script/utils)" ] || stop "uncommitted changes in what gets sent"; }
nonce_both() { local l p; l="$(cast nonce "$DEPLOYER" --rpc-url "$1" --block latest)"; p="$(cast nonce "$DEPLOYER" --rpc-url "$1" --block pending)"
  [ "$l" = "$p" ] || stop "the deployer's nonce: latest $l, pending $p (a send is waiting)"; echo "$l"; }
val() { grep -E "^ *$2 " "$1" | tail -1 | awk '{print $2}'; }
plan() {  # the shares to take out and what the node says they pay now; MIN0 and MIN1 are 99% of that
  local bal c1 out
  bal="$(cast call "$MANDATE" 'balanceOf(address,uint256)(uint256)' "$DEPLOYER" "$MANDATE_POOL" --rpc-url "$1" | awk '{print $1}')"
  SHARES="$(python3 -c "print($bal * $EXIT_BPS // 10000)")"; [ "$SHARES" != 0 ] || stop "the deployer holds no shares of $MANDATE_POOL"
  c1="$(jrec pool.currency1)"
  out="$(cast call "$MANDATE" 'exit((address,address,uint24,int24,address),uint256,uint256,uint256,address,uint256)(uint256,uint256)' \
    "(0x0000000000000000000000000000000000000000,$c1,8388608,$KIT_SPACING,$MANDATE)" "$SHARES" 0 0 "$DEPLOYER" 99999999999 --from "$DEPLOYER" --rpc-url "$1")" || stop "the node refuses the exit"
  NOW0="$(echo "$out" | sed -n 1p | awk '{print $1}')"; NOW1="$(echo "$out" | sed -n 2p | awk '{print $1}')"
  export MIN0 MIN1; MIN0="$(python3 -c "print($NOW0 * 99 // 100)")"; MIN1="$(python3 -c "print($NOW1 * 99 // 100)")"
  echo "ok   $NET: $EXIT_BPS of 10000 of $bal shares = $SHARES shares pay $NOW0 wei and $NOW1 raw USDC now (the send refuses under $MIN0 and $MIN1)"
}
case "$MODE" in
  rehearse)
    clean; nonce="$(nonce_both "$READ_RPC")"; plan "$READ_RPC"
    port=8569; anvil --fork-url "$READ_RPC" --port "$port" --auto-impersonate --silent & apid=$!; trap 'kill $apid 2>/dev/null || true' EXIT
    local_rpc="http://127.0.0.1:$port"; for _ in $(seq 1 60); do cast chain-id --rpc-url "$local_rpc" >/dev/null 2>&1 && break; sleep 0.5; done
    [ "$(cast chain-id --rpc-url "$local_rpc")" = "$ID" ] || stop "the fork is not chain $ID"
    out=.forge/hook-move-rehearse-$ID.out
    locked forge script "$SCRIPT" --sig "$SIG" --rpc-url "$local_rpc" --sender "$DEPLOYER" --unlocked --broadcast --slow -vv > "$out" 2>&1 \
      || { tail -30 "$out" | redact; stop "the run failed on the fork (above), from the deployer's real balances"; }
    [ "$(cast nonce "$DEPLOYER" --rpc-url "$local_rpc")" = "$((nonce + SENDS))" ] || stop "the run did not take exactly $SENDS nonces"
    grep -E "^ *(EXIT_SHARES|OUT0|OUT1|LEFT_HOLD0|LEFT_HOLD1|JOINED_SHARES|PAID0|PAID1) " "$out" | sed 's/^ */     /'
    echo "     wallet after, on the fork: $(cast balance "$DEPLOYER" --rpc-url "$local_rpc") wei, $(cast call "$(jrec pool.currency1)" 'balanceOf(address)(uint256)' "$DEPLOYER" --rpc-url "$local_rpc" | awk '{print $1}') raw USDC"
    python3 -c "import json,sys;json.dump({'nonce':int(sys.argv[1]),'commit':sys.argv[2],'exitBps':sys.argv[3],'shares':sys.argv[4]},open(sys.argv[5],'w'),indent=2)" "$nonce" "$(git rev-parse --short HEAD)" "$EXIT_BPS" "$SHARES" "$REHEARSED"
    echo "ok   rehearsed on a fork of $NET from the real balances: nonce $nonce, $SENDS send(s); wrote $REHEARSED";;
  live)
    clean; [ -f "$REHEARSED" ] || stop "rehearse first"
    nonce="$(nonce_both "$READ_RPC")"; plan "$READ_RPC"
    python3 -c "import json,sys;d=json.load(open(sys.argv[1]));assert (d['commit'],d['nonce'],d['exitBps'],d['shares'])==(sys.argv[2],int(sys.argv[3]),sys.argv[4],sys.argv[5]),'the rehearsal was for commit %s, nonce %s, %s bps, %s shares: rehearse again'%(d['commit'],d['nonce'],d['exitBps'],d['shares'])" \
      "$REHEARSED" "$(git rev-parse --short HEAD)" "$nonce" "$EXIT_BPS" "$SHARES" || exit 1
    [ "$ID" != 1 ] || [[ "$RPC" =~ ^https://rpc\.flashbots\.net ]] || stop "Ethereum sends go through Flashbots Protect: RPC_URL=https://rpc.flashbots.net/fast"
    [ -t 0 ] || stop "live needs a terminal"
    echo "This SENDS $SENDS transaction(s) on $NET (chain $ID) from $DEPLOYER from nonce $nonce: the exit of $SHARES shares from the full hook's pool"
    [ "$ID" != 1 ] || echo "(paid to this wallet), then the USDC approval and the deposit of what it paid into the pool of $HOOK."
    [ "$ID" = 1 ] || echo "(paid to this wallet, where the coins stay)."
    read -r -p "Type SEND to send: " word; [ "$word" = SEND ] || stop "not sent"
    out=.forge/hook-move-live-$ID.out
    forge script "$SCRIPT" --sig "$SIG" --rpc-url "$RPC" --account "$ACCOUNT" --sender "$DEPLOYER" --broadcast --slow --chain "$ID" -vv 2>&1 | tee "$out" \
      || stop "the run stopped: paste the output, do not run it again"
    echo "ok   sent: paste this output back";;
  *) awk 'NR>1 && /^set -euo pipefail/{exit} NR>1' "$self"; exit 2;;
esac
