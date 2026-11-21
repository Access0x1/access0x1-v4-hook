#!/usr/bin/env bash
# NFTX-CHECK: reads, sends nothing. Gate G-R5's first half (plan 08 part R5): is NFTX v4 on the same PoolManager as Mandate on
# Ethereum and Base, and can its flETH be unwrapped, before FloorToDollars (src/helpers/FloorToDollars.sol) is deployed there.
#
# Every address below was copied from NFTX's own address book, https://docs.nftx.io/contracts/addresses.md (read 2026-11-21), and
# the PoolManagers from the same page's "External references (Uniswap V4)" rows. NFTX's docs say to confirm each against the chain
# before integrating; this is that confirmation:
#   1. flETH, NFTXV4Hook and the PoolManager hold code;
#   2. NFTXV4Hook.poolManager() is that chain's PoolManager (so one unlock can swap in NFTX's pool and in Mandate's);
#   3. flETH's runtime code carries the selector of withdraw(uint256) (0x2e1a7d4d), the unwrap FloorToDollars calls.
# The fork test proves the rest: a floor token sold to dollars in one transaction, the quote equal to the execution.
#
#   bash script/nftx-check.sh            both chains on public endpoints
#   ETH_RPC=... BASE_RPC=... bash script/nftx-check.sh
set -euo pipefail
ETH_RPC="${ETH_RPC:-https://ethereum-rpc.publicnode.com}"
BASE_RPC="${BASE_RPC:-https://mainnet.base.org}"
NFTX_HOOK=0xaa49ADaDD33c5E953b645567AFb10CBbba63afC4 # NFTXV4Hook, the same address on every chain (CREATE3)
fail=0

check_chain() { # name rpc chain-id flETH PoolManager
  local name="$1" rpc="$2" id="$3" fleth="$4" pm="$5" got code
  got="$(cast chain-id --rpc-url "$rpc")"
  [ "$got" = "$id" ] || { echo "STOP  $name: the endpoint is chain $got, not $id"; exit 1; }
  for pair in "flETH $fleth" "NFTXV4Hook $NFTX_HOOK" "PoolManager $pm"; do
    set -- $pair
    code="$(cast code "$2" --rpc-url "$rpc")"
    if [ "${#code}" -gt 2 ]; then echo "PASS  $name $1 $2 holds $(( (${#code} - 2) / 2 )) bytes of code"
    else echo "FAIL  $name $1 $2 holds no code"; fail=1; fi
  done
  got="$(cast call "$NFTX_HOOK" 'poolManager()(address)' --rpc-url "$rpc")"
  if [ "$(echo "$got" | tr 'A-F' 'a-f')" = "$(echo "$pm" | tr 'A-F' 'a-f')" ]; then
    echo "PASS  $name NFTXV4Hook.poolManager() = $got, the chain's PoolManager"
  else echo "FAIL  $name NFTXV4Hook.poolManager() = $got, not $pm"; fail=1; fi
  code="$(cast code "$fleth" --rpc-url "$rpc")"
  case "$code" in
    *2e1a7d4d*) echo "PASS  $name flETH carries withdraw(uint256)" ;;
    *) echo "FAIL  $name flETH's code has no withdraw(uint256) selector"; fail=1 ;;
  esac
}

check_chain ethereum "$ETH_RPC" 1 0x000000000bB1f9944965c64066D10038a84F9af2 0x000000000004444c5dc75cB358380D2e3dE08A90
check_chain base "$BASE_RPC" 8453 0x000000000D564D5be76f7f0d28fE52605afC7Cf8 0x498581fF718922c3f8e6A244956aF099B2652b2b
[ "$fail" -eq 0 ] && echo "nftx-check: every check passed" || { echo "nftx-check: a check failed"; exit 1; }
