#!/usr/bin/env bash
# Rehearsal on a copy of Robinhood Chain at a Friday block (TSLA price fresh): 0x19E5 opens TSLA's hook pool with half its TSLA,
# lends 1 USDG, then brings the other half borrowing from the pot. Nothing is sent to the network.
set -uo pipefail
F="$(bash "$HOME/Desktop/claude/fleet/scripts/alchemy-rpc.sh" 4663)"
anvil --fork-url "$F" --fork-block-number "${BLOCK:-130140000}" --port 8599 --auto-impersonate --silent >/dev/null 2>&1 &
PID=$!; trap 'kill $PID 2>/dev/null' EXIT
R=http://127.0.0.1:8599
for _ in $(seq 1 60); do cast chain-id --rpc-url $R >/dev/null 2>&1 && break; sleep 1; done
W=0x19E56831a10d43CfF5d77f886c799C6b916da7Ae
T=0x322f0929c4625ed5bad873c95208d54e1c003b2d
U=0x5fc5360d0400a0fd4f2af552add042d716f1d168
ST=0x9c9b0dA6D44a22019324fc70Cc4E7Ad34ca9964E
L=0x994011fF20DF033FB35E67FEdFb17F647Bf66635
HOOK=0x0e35514B94E46FBd75Db57606173f72B3E0628c8
TSLA_FROM=0x8366a39cc670b4001a1121b8f6a443a643e40951
s(){ cast send "$@" --from "${FROM:-$W}" --unlocked --rpc-url $R 2>&1 | grep -E '^status|Error|revert' | head -2; }
D=$(( $(cast block latest --field timestamp --rpc-url $R) + 3600 ))
echo "block $(cast block-number --rpc-url $R) at $(date -u -r $(cast block latest --field timestamp --rpc-url $R))"
cast rpc anvil_setBalance $TSLA_FROM 0x56BC75E2D63100000 --rpc-url $R >/dev/null
echo "-- give 0x19E5 its 0.001 TSLA as on Saturday"; FROM=$TSLA_FROM s $T 'transfer(address,uint256)' $W 1000000000000000
echo "-- give 0x19E5 1 USDG as before its Saturday lend"; FROM=$TSLA_FROM s $U 'transfer(address,uint256)' $W 1000000
echo "TSLA $(cast call $T 'balanceOf(address)(uint256)' $W --rpc-url $R) USDG $(cast call $U 'balanceOf(address)(uint256)' $W --rpc-url $R)"
echo "gate price: $(cast call 0x9a087eFd1fec79aF1E41F22BAA57967F5d095CeE 'price(address,address)(uint160,uint256)' $T $U --rpc-url $R | tr '\n' ' ')"
if [ "$(cast call $U 'balanceOf(address)(uint256)' $W --rpc-url $R | awk '{print $1}')" -ge 1000000 ]; then
  echo "-- lend 1 USDG"; s $U 'approve(address,uint256)' $L 1000000; s $L 'lend(uint256,address)' 1000000 $W
fi
echo "pot $(cast call $L 'totalAssets()(uint256)' --rpc-url $R)"
HALF=${HALF:-500000000000000}
echo "-- start TSLA's pool with $HALF TSLA"; s $T 'approve(address,uint256)' $ST $HALF
cast call $ST 'start(address,address,uint256,uint256,address,uint256)(bytes32,uint256)' $T $T $HALF 1 $W $D --from $W --rpc-url $R 2>&1 | head -3
s $ST 'start(address,address,uint256,uint256,address,uint256)' $T $T $HALF 1 $W $D
KEY="($(cast call $ST 'keyOf(address)((address,address,uint24,int24,address))' $T --rpc-url $R | tr -d '()' | sed 's/ \[[^]]*\]//g'))"
echo "key $KEY"
REST=$(cast call $T 'balanceOf(address)(uint256)' $W --rpc-url $R | awk '{print $1}')
echo "-- bring $REST TSLA, borrow at most 0.3 USDG"; s $T 'approve(address,uint256)' $L $REST
cast call $L 'bring((address,address,uint24,int24,address),uint256,uint256,uint256,uint256)(uint256)' "$KEY" $REST 300000 1 $D --from $W --rpc-url $R 2>&1 | head -3
s $L 'bring((address,address,uint24,int24,address),uint256,uint256,uint256,uint256)' "$KEY" $REST 300000 1 $D
echo "after: TSLA $(cast call $T 'balanceOf(address)(uint256)' $W --rpc-url $R) USDG $(cast call $U 'balanceOf(address)(uint256)' $W --rpc-url $R) pot cash $(cast call $L 'cash()(uint256)' --rpc-url $R) nextId $(cast call $L 'nextId()(uint256)' --rpc-url $R)"
