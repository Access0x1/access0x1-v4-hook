#!/usr/bin/env bash
# G-RH4: what Robinhood Chain's own node charges to create StockGate (Arbitrum-style chains price the L1 data in gas,
# so forge's figure is not the one a deploy pays). StockGate's constructor reads door.hook() and door.manager(), and no
# StockDoor exists on 4663 yet, so the estimate puts a stand-in door at a fixed address through eth_estimateGas's state
# override: its code answers every call with the PoolManager's address. The control runs first: without the stand-in
# the creation must revert, which proves the override is what the figure rests on. Sends nothing; needs no key.
#   bash script/robinhood-create-gas.sh            (ROBINHOOD_RPC defaults to the public endpoint)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
RPC="${ROBINHOOD_RPC:-https://rpc.mainnet.chain.robinhood.com}"
PM=8366a39CC670B4001A1121B8F6A443A643e40951
DOOR=0x00000000000000000000000000000000000d00d0
FROM=0x000000000000000000000000000000000000dEaD
DOORCODE="0x73${PM}60005260206000f3" # PUSH20 manager, MSTORE at 0, RETURN 32 bytes
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT

[ "$(cast chain-id --rpc-url "$RPC")" = 4663 ] || { echo "not Robinhood Chain (4663)"; exit 1; }
init="$(forge inspect src/helpers/StockGate.sol:StockGate bytecode)"
# owner, wait one hour (RobinhoodChain.s.sol WAIT; one day before 2026-11-29), door, window 3600 s, jump 25%, band 2%
args="$(cast abi-encode "f(address,uint256,address,uint256,uint256,uint256)" "$FROM" 3600 "$DOOR" 3600 2500 200)"
data="${init}${args#0x}"
echo "StockGate initcode $(( (${#init} - 2) / 2 )) bytes, runtime $(( ($(forge inspect src/helpers/StockGate.sol:StockGate deployedBytecode | wc -c) - 3) / 2 )) bytes"

ask() { # $1 = extra params (a state override or nothing)
  printf '{"jsonrpc":"2.0","id":1,"method":"eth_estimateGas","params":[{"from":"%s","data":"%s"},"latest"%s]}' \
    "$FROM" "$data" "$1" > "$work/req.json"
  curl -s -X POST -H 'content-type: application/json' --data @"$work/req.json" "$RPC"
}

control="$(ask "")"
case "$control" in
  *'"error"'*) echo "control: without the stand-in door the creation reverts (as it must)";;
  *) echo "CONTROL FAILED: the creation did not revert without a door: $control"; exit 1;;
esac
got="$(ask ",{\"$DOOR\":{\"code\":\"$DOORCODE\"}}")"
hex="$(python3 -c 'import json,sys; r=json.loads(sys.argv[1]); print(r["result"]) if "result" in r else sys.exit("estimate failed: "+sys.argv[1])' "$got")"
echo "block $(cast block-number --rpc-url "$RPC"): the node estimates $((hex)) gas to create StockGate"
