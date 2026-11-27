#!/usr/bin/env bash
# Prints the live Ethereum Mandate pool's settings, field by field, beside what script/MainnetKit.s.sol poolSettings sets, so the
# claim in docs/EARNINGS.md ("the live pool's settings") can be re-read by anyone. Read only: one eth_call, no key, nothing signed.
# The hook and pool id come from deployments/1.mandate.json. Usage: test/measure/live-settings.sh [rpc-url] [block]
# The default RPC is a public node with no key in its address; pass another one that has no key in it either.
set -euo pipefail
cd "$(dirname "$0")/../.."
RPC="${1:-https://ethereum-rpc.publicnode.com}"
BLOCK="${2:-latest}"
HOOK=$(python3 -I -c 'import json;print(json.load(open("deployments/1.mandate.json"))["hook"])')
POOL=$(python3 -I -c 'import json;d=json.load(open("deployments/1.mandate.json"));print(d["poolId"])' 2>/dev/null \
  || grep -o '"poolId": *"0x[0-9a-f]*"' deployments/1.mandate.json | head -1 | grep -o '0x[0-9a-f]*')
SIG='settingsOf(bytes32)((address,uint16,uint32,uint32,address,int24,int24,int24,uint128,uint24,uint24,uint24,uint24,uint8,uint8,address,uint40,uint40,address,uint8,uint16,address,address,uint8,bytes32,address))'
NAMES=(curator feeCapBps vestPeriod maxAge source widthMin widthMax offsetMax capacity feeBase feeCap gapSlope moveSlope flow
  receipts payeeRegistry windowStart windowEnd router standing shareBps registry plugin gate gateRoot gateVerifier)
# poolSettings(curator, source, shareBps) in script/MainnetKit.s.sol: curator, source and shareBps are its arguments
KIT=(argument 2000 86400 90000 argument 600 6000 120 1000000000000000000000000000000 500 10000 10 20 1 1 0x0 0 0 0x0 1 argument
  0x0 0x0 0 0x0 0x0)
if [[ "$BLOCK" == latest ]]; then BLOCK=$(cast block-number --rpc-url "$RPC"); fi
echo "hook $HOOK pool $POOL block $BLOCK"
RAW=$(cast call "$HOOK" "$SIG" "$POOL" --rpc-url "$RPC" --block "$BLOCK")
# cast prints the tuple as (a, b, ...); numbers may carry a bracketed scientific form, which is dropped
VALUES=$(echo "$RAW" | sed -e 's/^(//' -e 's/)$//' -e 's/ \[[^]]*\]//g' | tr ',' '\n' | sed 's/^ *//')
i=0
while IFS= read -r v; do
  k="${KIT[$i]}"
  case "$k" in
    argument) verdict="argument" ;;
    0x0) if [[ "$v" =~ ^0x0+$ ]]; then verdict="same"; else verdict="DIFFERS"; fi ;;
    *) if [[ "$v" == "$k" ]]; then verdict="same"; else verdict="DIFFERS"; fi ;;
  esac
  printf '%-14s live %-68s kit %-34s %s\n' "${NAMES[$i]}" "$v" "$k" "$verdict"
  i=$((i + 1))
done <<<"$VALUES"
