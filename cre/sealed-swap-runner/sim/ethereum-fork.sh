#!/usr/bin/env bash
# The sealed swap runner simulated against ETHEREUM, end to end, on a local anvil fork of Ethereum at its head (Alchemy; the keyed URL is
# never printed). Sends nothing to Ethereum.
#
#   bash cre/sealed-swap-runner/sim/ethereum-fork.sh [out dir, default /tmp/claude-502/push/crops/eth-sealed]
#
# On the fork: PrivateSwap is created beside the LIVE Mandate hook (its issuer is anvil's second dev account, so anvil can sign the
# binding; the live deploy's issuer is the record's World ID badge issuer); a person binds, then the workflow is simulated with the
# order and salt as vault values: before the seal it must say no-seal and leak nothing; after the seal it must say ready and return
# the run call; that call is then sent on the fork and the recipient must be paid USDC by the LIVE ETH/USDC pool.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$here/../../.."                                           # the hook repository
OUT="${1:-/tmp/claude-502/push/crops/eth-sealed}"; mkdir -p "$OUT"
PORT=8562; RPC="http://127.0.0.1:$PORT"
REC=deployments/1.mandate.json
DEPLOYER_DEV=0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266      # anvil dev accounts: funded and unlocked on the fork only
ISSUER_DEV=0x70997970C51812dc3A010C7d01b50e0d17dc79C8
PERSON=0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC
PAYEE=0x90F79bf6EB2c4f870365E785982E1f101E93b906
stop() { echo "STOP: $*" >&2; exit 1; }
lower() { tr '[:upper:]' '[:lower:]'; }

eval "$(python3 -c "
import json; r=json.load(open('$REC')); p=r['pool']
print(f'HOOK={r[\"hook\"]} SAFE={r[\"safe\"]} C0={p[\"currency0\"]} C1={p[\"currency1\"]} FEE={int(str(p[\"fee\"]),0)} SPACING={p[\"tickSpacing\"]}')")"

FORK_URL="$(bash ~/Desktop/claude/fleet/scripts/alchemy-rpc.sh 1)"
anvil --fork-url "$FORK_URL" --port "$PORT" --auto-impersonate --silent --compute-units-per-second 300 & APID=$!
trap 'kill $APID 2>/dev/null || true' EXIT
for _ in $(seq 1 60); do cast chain-id --rpc-url "$RPC" >/dev/null 2>&1 && break; sleep 0.5; done
[ "$(cast chain-id --rpc-url "$RPC")" = 1 ] || stop "the fork is not chain 1"

# PrivateSwap on the fork, from this tree's build
lockf -k /tmp/claude-502/heavy.lock forge build src/helpers/PrivateSwap.sol > "$OUT/build.out" 2>&1 || { tail -20 "$OUT/build.out"; stop "no build"; }
CODE="$(forge inspect src/helpers/PrivateSwap.sol:PrivateSwap bytecode)"
ARGS="$(cast abi-encode 'constructor(address,address,address,address)' "$HOOK" "$ISSUER_DEV" "$SAFE" 0x0000000000000000000000000000000000000000)"
DESK="$(cast send --from "$DEPLOYER_DEV" --unlocked --rpc-url "$RPC" --json --create "${CODE}${ARGS#0x}" | jq -r .contractAddress)"
[ "$(cast call "$DESK" 'hook()(address)' --rpc-url "$RPC" | lower)" = "$(echo "$HOOK" | lower)" ] || stop "PrivateSwap on the fork does not name the hook"
echo "ok   fork of Ethereum at block $(cast block-number --rpc-url "$RPC"): PrivateSwap at $DESK beside the live hook $HOOK"

# the person binds: anvil signs the EIP-712 PrivateBinding with the dev issuer's key (eth_signTypedData_v4; no key typed here)
NOW="$(cast block latest --field timestamp --rpc-url "$RPC")"; TAG="$(cast keccak "eth-fork-person-$NOW")"
TYPED="$(python3 -c "
import json; print(json.dumps({'types':{'EIP712Domain':[{'name':'name','type':'string'},{'name':'version','type':'string'},{'name':'chainId','type':'uint256'},{'name':'verifyingContract','type':'address'}],
 'PrivateBinding':[{'name':'wallet','type':'address'},{'name':'tag','type':'bytes32'},{'name':'issuedAt','type':'uint64'},{'name':'expiresAt','type':'uint64'}]},
 'primaryType':'PrivateBinding','domain':{'name':'PrivateSwap','version':'1','chainId':1,'verifyingContract':'$DESK'},
 'message':{'wallet':'$PERSON','tag':'$TAG','issuedAt':$NOW,'expiresAt':$((NOW + 86400))}}))")"
SIG="$(cast rpc eth_signTypedData_v4 "$ISSUER_DEV" "$TYPED" --rpc-url "$RPC" | tr -d '"')"
cast send "$DESK" 'bind(bytes32,uint64,uint64,bytes)' "$TAG" "$NOW" "$((NOW + 86400))" "$SIG" --from "$PERSON" --unlocked --rpc-url "$RPC" >/dev/null || stop "bind failed"
[ "$(cast call "$DESK" 'canSeal(address)(bool)' "$PERSON" --rpc-url "$RPC")" = true ] || stop "the person cannot seal after binding"
echo "ok   the person $PERSON is bound (World ID stand-in signed by anvil's dev issuer)"

# the order and its salt: the vault values (fake for this run, set in the environment for the command only)
AMOUNT=100000000000000; DEADLINE=$((NOW + 3600)); SALT="$(cast keccak "eth-fork-salt-$(openssl rand -hex 8)")"
ORDER_JSON="{\"wallet\":\"$PERSON\",\"key\":{\"currency0\":\"$C0\",\"currency1\":\"$C1\",\"fee\":$FEE,\"tickSpacing\":$SPACING,\"hooks\":\"$HOOK\"},\"zeroForOne\":true,\"amountIn\":\"$AMOUNT\",\"minOut\":\"1\",\"to\":\"$PAYEE\",\"deadline\":\"$DEADLINE\"}"
TUPLE="(($C0,$C1,$FEE,$SPACING,$HOOK),true,$AMOUNT,1,$PAYEE,$DEADLINE)"
python3 -c "import json;json.dump({'schedule':'*/30 * * * * *','rpcUrl':'$RPC','chainId':1,'privateSwap':'$DESK','orderSecretId':'SEALED_ORDER','saltSecretId':'SEALED_SALT'},open('$OUT/config.ethereum-fork.json','w'),indent=2)"

simulate() {  # <name>
  (cd cre && MANDATE_SEALED_ORDER="$ORDER_JSON" MANDATE_SEALED_SALT="$SALT" ~/.cre/bin/cre workflow simulate sealed-swap-runner -T local-simulation \
     --config "$OUT/config.ethereum-fork.json" --non-interactive --trigger-index 0) > "$OUT/sim-$1.log" 2>&1 || { tail -30 "$OUT/sim-$1.log"; stop "the $1 simulation failed"; }
  python3 - "$OUT/sim-$1.log" > "$OUT/result-$1.json" <<'EOF'
import json, sys
t = open(sys.argv[1]).read(); i = t.index("Workflow Simulation Result"); j = t.index("{", i); d = 0
for k in range(j, len(t)):
    d += {"{": 1, "}": -1}.get(t[k], 0)
    if d == 0: print(t[j:k + 1]); break
EOF
}
leaks() {  # <file>: the order's fields, the salt and the wallet, as decimal and as hex
  local n=0 s
  for s in "$AMOUNT" "$(printf '%x' "$AMOUNT")" "$DEADLINE" "$(printf '%x' "$DEADLINE")" "${SALT#0x}" "$(echo "${PERSON#0x}" | lower)" "$PERSON" "$(echo "${PAYEE#0x}" | lower)" "$PAYEE"; do
    n=$((n + $(grep -ci -- "$s" "$1" || true)))
  done; echo "$n"
}

simulate no-seal
[ "$(jq -r .status "$OUT/result-no-seal.json")" = no-seal ] || stop "before the seal the workflow did not say no-seal: $(cat "$OUT/result-no-seal.json")"
[ "$(leaks "$OUT/sim-no-seal.log")" = 0 ] || stop "before the seal the simulator's output carries an order field, the salt or the wallet"
echo "ok   before the seal: status no-seal; the whole simulator output holds the amount, the deadline, the salt, the wallet and the recipient 0 times"

C="$(cast call "$DESK" "commitmentOf(((address,address,uint24,int24,address),bool,uint128,uint128,address,uint64),bytes32)(bytes32)" "$TUPLE" "$SALT" --rpc-url "$RPC")"
cast send "$DESK" 'seal(bytes32)' "$C" --from "$PERSON" --unlocked --rpc-url "$RPC" >/dev/null || stop "seal failed"
cast rpc evm_mine --rpc-url "$RPC" >/dev/null
echo "ok   sealed commitment $C on the fork (the order itself is not on chain)"

simulate ready
[ "$(jq -r .status "$OUT/result-ready.json")" = ready ] || stop "after the seal the workflow did not say ready: $(cat "$OUT/result-ready.json")"
TO="$(jq -r .call.to "$OUT/result-ready.json")"; DATA="$(jq -r .call.data "$OUT/result-ready.json")"; VALUE="$(jq -r .call.value "$OUT/result-ready.json")"
[ "$(echo "$TO" | lower)" = "$(echo "$DESK" | lower)" ] && [ "$VALUE" = "$AMOUNT" ] || stop "the run call is not to PrivateSwap with value = amountIn"
echo "ok   after the seal: status ready; the run call to $TO, value $VALUE wei, from the wallet (native input)"

BEFORE="$(cast call "$C1" 'balanceOf(address)(uint256)' "$PAYEE" --rpc-url "$RPC" | awk '{print $1}')"
cast send "$TO" "$DATA" --value "$VALUE" --from "$PERSON" --unlocked --rpc-url "$RPC" >/dev/null || stop "the run call the workflow built failed on the fork"
AFTER="$(cast call "$C1" 'balanceOf(address)(uint256)' "$PAYEE" --rpc-url "$RPC" | awk '{print $1}')"
[ "$AFTER" -gt "$BEFORE" ] || stop "the recipient was not paid"
echo "ok   the run call the workflow built ran on the fork: the live ETH/USDC pool paid the recipient $((AFTER - BEFORE)) USDC units (6 decimals) for 0.0001 ETH"
echo "PASS Ethereum fork simulation of the sealed swap runner. Logs: $OUT"
