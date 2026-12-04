#!/usr/bin/env bash
# THE SWAP ROUTER THE PAGES USE TO PUT A POOL'S PRICE BACK BEFORE A JOIN (app/extend/restore.ts): v4-core's PoolSwapTest, unchanged,
# built from lib/, given the network's PoolManager. It has no owner and keeps no coins between calls; the page approves exact amounts only.
# Proof on copies of the networks: test/fork/Restore.fork.t.sol. The hook's contracts are not touched.
#
#   bash script/swap-router.sh <net> check   sends nothing: builds, asks the node for the creation's gas, shows balance and cost
#   bash script/swap-router.sh <net> live    SENDS one transaction (type SEND, then the keystore password); reads it back, writes
#                                            "swapRouter" into deployments/<id>.mandate.json, verifies on Sourcify
#   <net>: ethereum, unichain, base, ink
set -euo pipefail
cd "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
stop() { echo "STOP: $*" >&2; exit 1; }
NET="${1:-}"; MODE="${2:-}"
case "$NET" in
  ethereum) ID=1; RPC=https://ethereum-rpc.publicnode.com; SEND_RPC=https://rpc.flashbots.net/fast; MANAGER=0x000000000004444c5dc75cB358380D2e3dE08A90;;
  base) ID=8453; RPC=https://mainnet.base.org; SEND_RPC=$RPC; MANAGER=0x498581fF718922c3f8e6A244956aF099B2652b2b;;
  unichain) ID=130; RPC=https://mainnet.unichain.org; SEND_RPC=$RPC; MANAGER=0x1F98400000000000000000000000000000000004;;
  ink) ID=57073; RPC=https://rpc-gel.inkonchain.com; SEND_RPC=$RPC; MANAGER=0x360E68faCcca8cA495c1B759Fd9EEe466db9FB32;;
  *) stop "usage: bash script/swap-router.sh ethereum|base|unichain|ink check|live";;
esac
DEPLOYER=0xA121e1eF31BbF0826aa67dc01e7977e80Af58D73
SRC=lib/uniswap-hooks/lib/v4-core/src/test/PoolSwapTest.sol
[ -f "$SRC" ] || SRC="$(find lib -path '*v4-core/src/test/PoolSwapTest.sol' | head -1)"
REC="deployments/$ID.mandate.json"
[ "$(cast chain-id --rpc-url "$RPC")" = "$ID" ] || stop "the node is not chain $ID"
python3 -c "import json,sys;sys.exit(1 if json.load(open('$REC')).get('swapRouter') else 0)" || stop "$REC already names a swap router"
mkdir -p /tmp/claude-502; lockf -k /tmp/claude-502/heavy.lock forge build "$SRC" >/dev/null
CODE="$(forge inspect "$SRC:PoolSwapTest" bytecode)"
ARGS="$(cast abi-encode 'c(address)' "$MANAGER")"
GAS="$(cast estimate --rpc-url "$RPC" --from "$DEPLOYER" --create "$CODE${ARGS#0x}")"
PRICE="$(cast gas-price --rpc-url "$RPC")"; BAL="$(cast balance "$DEPLOYER" --rpc-url "$RPC")"
echo "ok   $NET: PoolSwapTest for PoolManager $MANAGER needs $GAS gas; at twice today's price about $(python3 -c "print($GAS*$PRICE*2/1e18)") ETH; $DEPLOYER holds $(cast from-wei "$BAL") ETH"
[ "$(python3 -c "print(int($BAL > $GAS*$PRICE*2))")" = 1 ] || stop "not enough ETH on $NET"
[ "$MODE" = check ] && exit 0
[ "$MODE" = live ] || stop "mode: check or live"
[ -t 0 ] || stop "a live send needs a terminal"
printf 'Type SEND to create the swap router from %s on %s (the MAIN network): ' "$DEPLOYER" "$NET"; read -r word; [ "$word" = SEND ] || stop "not sent"
OUT="$(forge create "$SRC:PoolSwapTest" --rpc-url "$SEND_RPC" --account "${ACCOUNT:-default}" --broadcast --constructor-args "$MANAGER")" || stop "the send failed; do not run again before checking the nonce"
echo "$OUT"
ADDR="$(echo "$OUT" | awk '/Deployed to:/{print $3}')"; [ -n "$ADDR" ] || stop "no address in the output: paste it"
for i in $(seq 1 30); do [ "$(cast code "$ADDR" --rpc-url "$RPC")" != 0x ] && break; sleep 5; done
[ "$(cast call "$ADDR" 'manager()(address)' --rpc-url "$RPC")" = "$MANAGER" ] || stop "read-back: the router does not name the PoolManager"
python3 - "$REC" "$ADDR" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); d["swapRouter"] = sys.argv[2]
json.dump(d, open(sys.argv[1], "w"), indent=2); open(sys.argv[1], "a").write("\n")
PY
echo "ok   swap router $ADDR read back and written into $REC"
forge verify-contract --chain "$ID" --verifier sourcify "$ADDR" "$SRC:PoolSwapTest" || echo "NOTE Sourcify did not finish; safe to run that command again"
