#!/usr/bin/env bash
# Every deployed contract must fit 24,576 bytes. `forge build --sizes` leaves out libraries with external
# functions, so each one is measured with `forge inspect`.
set -eu
cd "$(dirname "$0")/.."
bad=0
for c in src/Mandate.sol:Mandate src/libraries/Opening.sol:Opening src/libraries/Money.sol:Money \
  src/libraries/Curation.sol:Curation src/libraries/Swapping.sol:Swapping src/libraries/Orders.sol:Orders src/libraries/Waits.sol:Waits src/helpers/StockDoor.sol:StockDoor src/helpers/MandateStats.sol:MandateStats \
  src/price/ChainlinkSource.sol:ChainlinkSource src/price/PriceRelay.sol:PriceRelay \
  src/price/PriceMirror.sol:PriceMirrorSender src/price/PriceMirror.sol:PriceMirrorReceiver; do
  hex=$(forge inspect "$c" deployedBytecode | tail -1)
  bytes=$(( (${#hex} - 2) / 2 ))
  echo "$bytes $c"
  if [ "$bytes" -gt 24576 ] || [ "$bytes" -lt 100 ]; then bad=1; fi
done
[ "$bad" -eq 0 ]
