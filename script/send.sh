#!/usr/bin/env bash
# MOVE THE OWNER'S OWN MONEY between his wallets, one command per move. The owner runs it in his own terminal; it signs with the
# Foundry keystore (it asks for the password), never with a key in a file. Every live mode prints what it will do, checks the
# node accepts it (eth_estimateGas from the real sender), and sends only after the typed word SEND.
#
#   bash script/send.sh read
#        balances of both wallets: ETH on Ethereum and Robinhood Chain, USDG / NVDA / TSLA on Robinhood Chain, and the alias
#   bash script/send.sh bridge <eth>
#        Ethereum -> Robinhood Chain from the deployer 0xA121 (keystore "default"), Robinhood's Delayed Inbox depositEth().
#        The deployer carries an EIP-7702 delegation on Ethereum, so the ETH lands at its ALIAS 0xb232…9e84 about 20 minutes later
#        (measured 2026-11-28). Then run `land`.
#   bash script/send.sh land <eth> [to]
#        moves <eth> from the alias on Robinhood Chain to [to] (default the NFTeria wallet 0x19E5, which swaps in a browser wallet),
#        by the inbox's sendContractTransaction, sent on Ethereum by the deployer. Arrives about 20 minutes later. Leave about
#        0.0005 ETH at the alias: it pays that transfer's gas on Robinhood Chain (300000 gas at 1 gwei at most).
#   bash script/send.sh give <USDG|NVDA|TSLA|ETH> <amount> [from-account]
#        on Robinhood Chain, sends <amount> (in whole coins, e.g. 20 or 0.08) to the deployer 0xA121, from the keystore account
#        [from-account] (default "0x19", the NFTeria wallet 0x19E5).
#
# Nothing here buys or sells: buying USDG, NVDA and TSLA is the owner's own step in his wallet app.
set -euo pipefail
self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
cd "$(dirname "$self")/.."

ETH_RPC="${ETH_RPC_URL:-https://ethereum-rpc.publicnode.com}"
RH_RPC="${RH_RPC_URL:-https://rpc.mainnet.chain.robinhood.com}"
INBOX=0x1A07cc4BD17E0118BdB54D70990D2158AbAD7a2D
DEPLOYER=0xA121e1eF31BbF0826aa67dc01e7977e80Af58D73
NFTERIA=0x19E56831a10d43CfF5d77f886c799C6b916da7Ae
ALIAS=0xb232e1ef31bbf0826aa67dc01e7977e80af59e84
USDG=0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168
NVDA=0xd0601CE157Db5bdC3162BbaC2a2C8aF5320D9EEC
TSLA=0x322F0929c4625eD5bAd873c95208D54E1c003b2d

stop() { echo "STOP: $*" >&2; exit 1; }
is_amount() { [[ "$1" =~ ^[0-9]+(\.[0-9]+)?$ ]] || stop "'$1' is not an amount (use digits, e.g. 0.033)"; }
confirm() {
  [ -t 0 ] || stop "needs a terminal: run it yourself"
  printf 'Type SEND to send it, anything else stops: '; read -r word; [ "$word" = SEND ] || stop "not sent"
}
coin_of() { case "$1" in USDG) echo "$USDG 6";; NVDA) echo "$NVDA 18";; TSLA) echo "$TSLA 18";; *) stop "coin is USDG, NVDA, TSLA or ETH";; esac; }
bal() { cast call "$1" 'balanceOf(address)(uint256)' "$2" --rpc-url "$RH_RPC" | awk '{print $1}'; }
show() { python3 -c "import sys;from decimal import Decimal as D;print(D(sys.argv[1])/D(10)**int(sys.argv[2]))" "$1" "$2"; }

read_all() {
  for w in "deployer $DEPLOYER" "NFTeria $NFTERIA" "alias $ALIAS"; do
    set -- $w
    printf '%-9s %s  Ethereum ETH %s | Robinhood ETH %s  USDG %s  NVDA %s  TSLA %s\n' "$1" "$2" \
      "$(cast balance "$2" --rpc-url "$ETH_RPC" --ether)" "$(cast balance "$2" --rpc-url "$RH_RPC" --ether)" \
      "$(show "$(bal $USDG "$2")" 6)" "$(show "$(bal $NVDA "$2")" 18)" "$(show "$(bal $TSLA "$2")" 18)"
  done
}

case "${1:-}" in
  read) read_all ;;
  bridge)
    amt="${2:-}"; is_amount "$amt"
    n="$(cast nonce $DEPLOYER --rpc-url "$ETH_RPC")"; p="$(cast nonce $DEPLOYER --rpc-url "$ETH_RPC" --block pending)"
    [ "$n" = "$p" ] || stop "the deployer has a transaction waiting on Ethereum (nonce $n, pending $p)"
    gas="$(cast estimate $INBOX 'depositEth()' --value "${amt}ether" --from $DEPLOYER --rpc-url "$ETH_RPC")"
    echo "plan  Ethereum: $DEPLOYER sends $amt ETH into Robinhood Chain's inbox (nonce $n, node estimate $gas gas)"
    echo "plan  it lands at the alias $ALIAS on Robinhood Chain in about 20 minutes; then: bash script/send.sh land <eth>"
    confirm
    cast send $INBOX 'depositEth()' --value "${amt}ether" --account default --nonce "$n" --gas-limit $((gas * 12 / 10)) --rpc-url "$ETH_RPC"
    ;;
  land)
    amt="${2:-}"; is_amount "$amt"; to="${3:-$NFTERIA}"
    [[ "$to" =~ ^0x[0-9a-fA-F]{40}$ ]] || stop "'$to' is not an address"
    wei="$(cast to-wei "$amt" ether)"; have="$(cast balance $ALIAS --rpc-url "$RH_RPC")"
    python3 -c "import sys;sys.exit(0 if int(sys.argv[1])+300000*10**9<=int(sys.argv[2]) else 1)" "$wei" "$have" \
      || stop "the alias holds $(cast from-wei "$have") ETH: $amt ETH plus 0.0003 ETH for the transfer's gas is more than that (has the bridge landed yet?)"
    n="$(cast nonce $DEPLOYER --rpc-url "$ETH_RPC")"; p="$(cast nonce $DEPLOYER --rpc-url "$ETH_RPC" --block pending)"
    [ "$n" = "$p" ] || stop "the deployer has a transaction waiting on Ethereum (nonce $n, pending $p)"
    sig='sendContractTransaction(uint256,uint256,address,uint256,bytes)'
    gas="$(cast estimate $INBOX "$sig" 300000 1000000000 "$to" "$wei" 0x --from $DEPLOYER --rpc-url "$ETH_RPC")"
    echo "plan  Ethereum: $DEPLOYER tells the inbox to move $amt ETH from the alias to $to on Robinhood Chain (nonce $n, $gas gas)"
    echo "plan  it arrives in about 20 minutes; check with: bash script/send.sh read"
    confirm
    cast send $INBOX "$sig" 300000 1000000000 "$to" "$wei" 0x --account default --nonce "$n" --gas-limit $((gas * 12 / 10)) --rpc-url "$ETH_RPC"
    ;;
  give)
    coin="${2:-}"; amt="${3:-}"; acct="${4:-0x19}"; is_amount "$amt"
    from="$(cast wallet address --account "$acct")"
    n="$(cast nonce "$from" --rpc-url "$RH_RPC")"
    if [ "$coin" = ETH ]; then
      cast estimate $DEPLOYER --value "${amt}ether" --from "$from" --rpc-url "$RH_RPC" >/dev/null
      echo "plan  Robinhood Chain: $from sends $amt ETH to the deployer $DEPLOYER (nonce $n)"; confirm
      cast send $DEPLOYER --value "${amt}ether" --account "$acct" --nonce "$n" --rpc-url "$RH_RPC"
    else
      read -r addr dec <<<"$(coin_of "$coin")"
      raw="$(python3 -c "import sys;from decimal import Decimal as D;v=D(sys.argv[1])*D(10)**int(sys.argv[2]);assert v==int(v),'too many decimals';print(int(v))" "$amt" "$dec")"
      [ "$(bal "$addr" "$from")" -ge "$raw" ] || stop "$from holds $(show "$(bal "$addr" "$from")" "$dec") $coin, less than $amt"
      cast estimate "$addr" 'transfer(address,uint256)' $DEPLOYER "$raw" --from "$from" --rpc-url "$RH_RPC" >/dev/null
      echo "plan  Robinhood Chain: $from sends $amt $coin ($raw raw) to the deployer $DEPLOYER (nonce $n)"; confirm
      cast send "$addr" 'transfer(address,uint256)' $DEPLOYER "$raw" --account "$acct" --nonce "$n" --rpc-url "$RH_RPC"
    fi
    ;;
  *) sed -n 2,22p "$self"; exit 1 ;;
esac
