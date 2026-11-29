#!/usr/bin/env bash
# Mandate on Ethereum, Base, Unichain, Arc and Ink, the main networks (Robinhood Chain has its own kit, script/robinhood.sh): the Safe, the price source it owns, the hook, the stats helper,
# then the chain's pool. script/MainnetKit.s.sol holds what is sent; this file decides when (plan 08 part Q).
#
#   bash script/mainnet.sh <chain> check        sends nothing: committed tree, chain, the deployer's nonce now, stage 1 on a local
#                                               fork of the live chain, the live node's gas for it; writes what the rehearsal put
#                                               where into deployments/<id>.rehearsal.json (commit it before the live stage)
#   bash script/mainnet.sh <chain> check pool   sends nothing: stage 1 (or the live kit, once sent and built from this tree's src), a
#                                               day passed, stage 2 with the real split file (the pool opened AND given its first
#                                               deposit in one run), a swap each way through the new pool, the pot's share, the
#                                               pages' reads, and last the same read-back live pool ends by, all on a local fork
#                                               (live kit runs check itself, and commits the new pin, when the pin is missing or stale:
#                                               what gets deployed changed since it)
#                                               check prints the hook's address and STOPS unless it is the one address of
#                                               script/utils/OneAddress.sol (HOOK), the same on Ethereum, Base, Unichain and Robinhood
#   bash script/mainnet.sh <chain> live kit     SENDS stage 1 (14 transactions, 15 on Ethereum and Base): six linked libraries,
#                                               the Safe, then through CreateX's CREATE3 (one address per contract type on every
#                                               network, nothing upgradeable) the source, the hook at its one address, the stats helper, through the Safe
#                                               the pool's two coins with their Chainlink feeds, the pot (HumanRebate, plan 08 part
#                                               R), which the pool's lists name at open, and last the tip jar (TipJar: the daily
#                                               draw on Ethereum and Base, DONATE only on Unichain, Arc, Ink) and, on Ethereum and
#                                               Base, the floor helper (FloorToDollars). The send carries no verification: right after
#                                               it the wrapper checks every receipt and writes the record, THEN submits every contract to
#                                               Sourcify and to the chain's Etherscan, Blockscout on Ink (the explorers the Uniswap
#                                               hooklist reads; HOOKLIST.md), retrying through rate limits and challenge pages for up to
#                                               30 minutes; what is left is carried on by `sourcify` / `explorer` (never a STOP)
#   (wait WAIT, one hour (MainnetKit.WAIT, fixed in the source for ever): a coin the source lists counts that long after it is added)
#   SEED1=<raw> bash script/mainnet.sh <chain> live pool
#                                               SENDS stage 2 (4 transactions with ETH, 5 on Arc): the pool opened with the pot at
#                                               1,000 of 10,000 on both lists, the coins' approvals and the first deposit, in ONE run
#                                               (fix round S8: never an open and empty pool), then through the Safe the pot's terms (a
#                                               tenth of the lowest fee, 5 dollars' worth of each coin a day). Refuses, before the
#                                               SEND prompt, a key already open under another curator (and names the next free
#                                               spacing: run again with KIT_SPACING set to it), a base fee under 50 pips, a spacing
#                                               under 10 with a fee of 500 pips or more, and a first deposit the hook would refuse
#   bash script/mainnet.sh ethereum check human sends nothing: World ID's payback on its own, before the draw (owner, 2026-11-26).
#                                               Refuses when the pot already names a check, the record holds "human", or a live
#                                               send's record exists. On a local fork of Ethereum: the 4 sends of live human (the
#                                               badges, the Safe's grant of ISSUER_ROLE to the KMS issuer, HumanCheck, the Safe's
#                                               setHuman on the pot; the deployer is the Safe's one owner, so it signs both Safe calls
#                                               in the same run); a second setHuman refused; a voucher the server's own code signs with
#                                               the KMS key claimed and counted; a stand-in provider joins the empty pool, a stranger's
#                                               swaps pay nothing, the pot collects, a badge holder is paid what rebateOf said, replays
#                                               refused, a renounced badge stops counting (script/EthereumHuman.s.sol); the record
#                                               written into a copy; both verification payloads built. Writes .forge/human-rehearsed.json
#   RPC_URL=https://rpc.flashbots.net/fast bash script/mainnet.sh ethereum live human
#                                               SENDS those 4, through Flashbots Protect only; proves them from the chain; writes
#                                               "human" into deployments/1.mandate.json; verifies both contracts on Etherscan and
#                                               Sourcify. Refuses unless check human ran at this nonce and commit
#   bash script/mainnet.sh ethereum verify human | read human
#                                               send no transaction: verify the badges and the check again | read the pot's check
#                                               and the issuer's role back from the chain against the record
#   bash script/mainnet.sh <chain> read         sends nothing: reads the deployment back from the chain
#   bash script/mainnet.sh <chain> sourcify     sends no transaction: submits to Sourcify every contract of stage 1 not verified there
#                                               yet, and asks again, retrying for up to VERIFY_MINUTES (default 30); safe to run again
#   bash script/mainnet.sh <chain> explorer     sends no transaction: verifies on Etherscan (Blockscout on Ink) any contract of
#                                               stage 1 not verified there yet, retrying the same way (or, where the key's plan does not cover the
#                                               chain, writes the files for Etherscan's own Verify and Publish page into
#                                               .forge/verify-json/<id>/)
#   FUND_WEI=<wei> bash script/mainnet.sh ethereum check draw
#                                               sends nothing (plan 08 R4, G-D1, G-D2). Refuses when any earlier live draw exists
#                                               (the record's "draw", a live send's record, a subscription of the deployer's on the
#                                               jar's coordinator) and FUND_WEI under the floor the coordinator's config gives. On a
#                                               local fork of Ethereum: one whole day simulated (script/EthereumDraw.s.sol rehearseDraw);
#                                               two live draws stopped part way (after human(), after newSubscription()) and finished
#                                               by resume draw's own steps; the 5 sends of live draw; the Safe's batch file (4 calls:
#                                               the pot too) sent from the Safe; the record written into a copy; both verification
#                                               payloads built; last, the subscription cancelled back to the deployer. Refuses once
#                                               the record holds "human": the draw must then reuse those badges and that check. Writes
#                                               .forge/draw-rehearsed.json (nonce plan, gas, spend ceiling, floor). Needs AWS (the KMS
#                                               issuer) and the Access0x1 repository (the badge)
#   RPC_URL=https://rpc.flashbots.net/fast FUND_WEI=<wei> bash script/mainnet.sh ethereum live draw
#                                               SENDS 5 (G-D5), through Flashbots Protect only: CredentialSbt (admin the Safe),
#                                               HumanCheck, createSubscription, fundSubscriptionWithNative{FUND_WEI}, addConsumer(the
#                                               tip jar); proves the end from the chain; writes "draw" into deployments/1.mandate.json;
#                                               verifies both contracts on Etherscan and Sourcify; prints the Safe's batch. Refuses
#                                               unless check draw ran at this nonce and commit, and when any earlier live draw exists
#   RPC_URL=https://rpc.flashbots.net/fast FUND_WEI=<wei> bash script/mainnet.sh ethereum resume draw
#                                               SENDS only what is left of a live draw that stopped part way: each step skipped only
#                                               when the chain proves it done, sent only when the chain proves it not sent (the
#                                               deployer's nonce counts exactly the sends proven done); then as live draw
#   bash script/mainnet.sh ethereum verify draw sends no transaction: verifies the badges and the check again
#   bash script/mainnet.sh ethereum safe draw   sends nothing: the Safe's batch (grant ISSUER_ROLE, the jar's setHuman and
#                                               setSubscription, the pot's setHuman) as the Transaction Builder's file
#                                               .forge/draw-safe-batch.json, from the live addresses
#   bash script/mainnet.sh ethereum read draw   sends nothing: the jar's human(), subId(), payInNative(), the pot's human() and the
#                                               issuer's role, read from the chain against the record
# <chain> is ethereum, base, unichain, arc or ink.
#
# The split (the wallets and their basis points) is read from a PRIVATE file, never from this repository:
#   SPLIT_FILE (default ~/.config/estate/mandate-split-<id>.json), shaped like script/mandate-split.example.json.
# The first deposit is the deployer's: SEED1, the most it may take of coin1 in raw units (USDC, or EURC on Arc, 6 decimals), set by the
# owner for live pool (no default there; Ethereum's is the owner's 5 dollars, plan 16 part G: SEED1=2500000 and its worth of ETH), and
# coin0's worth of it at Chainlink's price, read in the run (MainnetKit.seed() prints both most-amounts before the SEND prompt). A check
# without SEED1 rehearses REHEARSAL_SEED1 (2.5 coins of coin1). The deployer is the keystore account ACCOUNT (default "default", 0xA121...8D73).
# REHEARSE_UNCOMMITTED=1 lets a check (never a live stage) run on an uncommitted tree; the pin it writes says "uncommitted": true, and
# every live stage takes such a pin as stale (what it rehearsed is no commit, so nothing may be held to it): live kit rehearses again
# from the committed tree first.
# The live kit refuses unless the pin's hook is the one address (OneAddress.HOOK), no code is at that address on the network yet, and
# no record of an earlier stage 1 is in deployments/; the deployer's nonce, latest AND pending, must agree (no send pending), but
# need not be the rehearsal's: with CREATE3 no address follows from it (2026-11-29). The run itself stops before sending if the
# source, the hook, the stats helper, the pot, the tip jar or the floor helper would land anywhere else. Each live stage needs a
# terminal, the typed word SEND, then the keystore password.
# If a live stage stops part way, do not run it again: paste the output.
set -euo pipefail
self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
cd "$(dirname "$self")/.."

CHAIN="${1:-}"
shift || true
case "$CHAIN" in
  ethereum) ID=1;    DEFAULT_RPC=https://ethereum-rpc.publicnode.com; COIN=ETH;  OP=0
            MANAGER=0x000000000004444c5dc75cB358380D2e3dE08A90; C0=0x0000000000000000000000000000000000000000; C1=0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48
            REHEARSAL_SEED1=2500000; STANDIN_JOIN="JOIN0=30000000000000000 JOIN1=60000000";;
  base)     ID=8453; DEFAULT_RPC=https://mainnet.base.org; COIN=ETH; OP=1
            MANAGER=0x498581fF718922c3f8e6A244956aF099B2652b2b; C0=0x0000000000000000000000000000000000000000; C1=0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913
            REHEARSAL_SEED1=2500000; STANDIN_JOIN="JOIN0=30000000000000000 JOIN1=60000000";;
  unichain) ID=130;  DEFAULT_RPC=https://mainnet.unichain.org; COIN=ETH; OP=1
            MANAGER=0x1F98400000000000000000000000000000000004; C0=0x0000000000000000000000000000000000000000; C1=0x078D782b760474a361dDA0AF3839290b0EF57AD6
            REHEARSAL_SEED1=2500000; STANDIN_JOIN="JOIN0=30000000000000000 JOIN1=60000000";;
  arc)      ID=5042; DEFAULT_RPC=https://rpc.mainnet.arc.io; COIN=USDC; OP=0
            MANAGER=0x8366a39CC670B4001A1121B8F6A443A643e40951; C0=0x3600000000000000000000000000000000000000; C1=0xbEf5f6d51CB62b58e6A8f77868681825C6fe21c1
            REHEARSAL_SEED1=2500000; STANDIN_JOIN="JOIN0=50000000 JOIN1=50000000";;
  ink)      ID=57073; DEFAULT_RPC=https://rpc-gel.inkonchain.com; COIN=ETH; OP=1
            MANAGER=0x360E68faCcca8cA495c1B759Fd9EEe466db9FB32; C0=0x0000000000000000000000000000000000000000; C1=0x2D270e6886d130D724215A266106e6832161EAEd
            REHEARSAL_SEED1=2500000; STANDIN_JOIN="JOIN0=30000000000000000 JOIN1=60000000";;
  *) echo "usage: bash script/mainnet.sh ethereum|base|unichain|arc|ink check | check pool | live kit | finish kit | live pool | read | sourcify | explorer; ethereum only: check human | live human | verify human | read human | check draw | live draw | resume draw | verify draw | safe draw | read draw" >&2; exit 2;;
esac

EXPLORER=Etherscan; [ "$ID" = 57073 ] && EXPLORER=Blockscout  # Etherscan's API does not list Ink (57073)
RPC="${RPC_URL:-$DEFAULT_RPC}"
ACCOUNT="${ACCOUNT:-default}"
DEPLOYER=0xA121e1eF31BbF0826aa67dc01e7977e80Af58D73
SPLIT_FILE="${SPLIT_FILE:-$HOME/.config/estate/mandate-split-$ID.json}"
SCRIPT=script/MainnetKit.s.sol:MainnetKit
PIN=deployments/$ID.rehearsal.json         # what the rehearsal put where (public: addresses, nonces, gas)
STATE=deployments/$ID.mandate.json         # what the live stages sent (public: addresses, pool id, hashes)
KIT_RECORD=broadcast/MainnetKit.s.sol/$ID/kit-latest.json
POOL_RECORD=broadcast/MainnetKit.s.sol/$ID/pool-latest.json  # holds the split's addresses: never committed
LOCAL_DIR=broadcast/local/MainnetKit.s.sol/$ID
# the hook's one address on every network (script/utils/OneAddress.sol HOOK, mined once): read from the source, never typed here
ONE_HOOK="$(grep -oE 'address internal constant HOOK = 0x[0-9a-fA-F]{40}' script/utils/OneAddress.sol | grep -oE '0x[0-9a-fA-F]{40}')"

stop() { echo "STOP: $*" >&2; exit 1; }
lower() { tr '[:upper:]' '[:lower:]'; }
same() { [ "$(echo "$1" | lower)" = "$(echo "$2" | lower)" ]; }
add() { python3 -c "import sys;print(sum(int(x) for x in sys.argv[1:]))" "$@"; }  # token amounts pass bash's 64 bits
jget() { python3 -c "import json,sys;print(json.load(open(sys.argv[1]))[sys.argv[2]])" "$1" "$2"; }

# forge builds the files on disk, not the commit: a send from a half-edited tree deploys code no commit holds
clean() {
  local dirty
  dirty="$(git status --porcelain -- src script/MainnetKit.s.sol script/utils script/mainnet.sh foundry.toml foundry.lock lib remappings.txt "$@")"
  [ -z "$dirty" ] || stop "uncommitted changes in what gets deployed:
$dirty"
  echo "ok   src, the deploy script and foundry.toml are committed ($(git rev-parse --short HEAD))"
}

on_chain() {
  [ "$(cast chain-id --rpc-url "$1")" = "$ID" ] || stop "the RPC is not $CHAIN ($ID)"
}

nonce_now() {
  local latest pending
  latest="$(cast nonce "$DEPLOYER" --rpc-url "$RPC")"
  pending="$(cast nonce "$DEPLOYER" --block pending --rpc-url "$RPC")"
  [ "$latest" = "$pending" ] || stop "deployer nonce is latest $latest / pending $pending: wait for the pending send"
  echo "$latest"
}

# Stage 1 landed whole: every transaction of its record has a receipt with status 1 on the chain, as many as the rehearsal
# sent, and the deployer's nonce is where the record's own nonces end. Reads only. Run right after every live send, and by finish
# kit (on 2026-11-29 Unichain's kit landed 14 of 14 while forge ended on "Not all (9 / 11) contracts were verified!", so the wrapper
# stopped before it wrote the record: the send now carries no verification, and this check decides).
kit_landed() {
  python3 - "$KIT_RECORD" "$PIN" "$1" "$DEPLOYER" <<'PY2'
import json, subprocess, sys
rec_path, pin_path, rpc, deployer = sys.argv[1:5]
rec, pin = json.load(open(rec_path)), json.load(open(pin_path))
want = int(pin["nonceKitEnd"]) - int(pin["nonceKit"])
txs = rec["transactions"]
if len(txs) != want:
    sys.exit(f"STOP: stage 1's record holds {len(txs)} transactions, the rehearsal sent {want}")
bad = []
for t in txs:
    p = subprocess.run(["cast", "receipt", t["hash"], "--rpc-url", rpc, "--json"], capture_output=True, text=True)
    status = json.loads(p.stdout).get("status") if p.returncode == 0 and p.stdout.strip() else None
    if status not in ("0x1", 1):
        bad.append(f"{t['hash']} ({t.get('contractName') or t.get('function')}): {status}")
if bad:
    sys.exit("STOP: not every stage-1 transaction is on the chain with status 1:\n" + "\n".join(bad))
n = int(subprocess.run(["cast", "nonce", deployer, "--rpc-url", rpc], capture_output=True, text=True).stdout.strip())
first = int(str(txs[0]["transaction"]["nonce"]), 0)
if n != first + len(txs):
    sys.exit(f"STOP: the deployer's nonce is {n}, stage 1's {len(txs)} transactions from nonce {first} end at {first + len(txs)}")
print(f"ok   stage 1 landed whole: {len(txs)} of {len(txs)} transactions with status 1, nonces {first} to {n - 1}")
PY2
}

# why the pin no longer describes what live kit would send, or nothing when it still does: no pin, a pin from before the one address,
# or a change in what gets deployed since the rehearsal. The deployer's nonce is not compared (2026-11-29): with CREATE3 no address
# follows from it, and the send's own record is held to its consecutive nonces after the send (kit_landed)
pin_stale() {
  local commit
  [ -f "$PIN" ] || { echo "no $PIN yet"; return; }
  same "$(jget "$PIN" hook)" "$ONE_HOOK" || { echo "the pin's hook $(jget "$PIN" hook) is not the one address $ONE_HOOK"; return; }
  python3 -c "import json,sys;sys.exit(1 if json.load(open(sys.argv[1])).get('uncommitted') else 0)" "$PIN" \
    || { echo "the pin was rehearsed on an uncommitted tree"; return; }
  commit="$(jget "$PIN" rehearsedAtCommit)"
  git cat-file -e "$commit^{commit}" 2>/dev/null || { echo "the pin's commit ${commit:0:7} is not in this repository"; return; }
  git diff --quiet "$commit" HEAD -- src script/MainnetKit.s.sol script/utils script/mainnet.sh foundry.toml foundry.lock lib remappings.txt \
    || { echo "what gets deployed changed since the rehearsal at ${commit:0:7}"; return; }
}

# WAIT in words, from the source's own wait() as the rehearsal read it (deployments/<id>.rehearsal.json "wait", seconds)
wait_words() {
  python3 -c "import json,sys;w=int(json.load(open(sys.argv[1])).get('wait',0));print(f'{w // 3600} hour' + ('s' if w // 3600 != 1 else '') if w and w % 3600 == 0 else f'{w} s')" "$PIN"
}

# every contract of stage 1 on Sourcify, then on the explorer, each retried through rate limits and challenge pages for up to
# VERIFY_MINUTES (default 30); never a STOP: what is left is named with the command that carries on
verify_kit() {
  local src="$1" left=""
  python3 script/utils/explorer_verify.py sourcify "$src" "$ID" "${VERIFY_MINUTES:-30}" || left="$left sourcify"
  python3 script/utils/explorer_verify.py verify "$src" "$ID" "${VERIFY_MINUTES:-30}" || left="$left explorer"
  if [ -z "$left" ]; then
    echo "ok   every contract of stage 1 is verified on Sourcify and on $EXPLORER"
  else
    for m in $left; do echo "NOTE not every contract is verified yet ($m): carry on any time with  bash script/mainnet.sh $CHAIN $m"; done
  fi
}

# the deployer's gas coin against the most stage 1 may cost: the fork's gas at twice the live gas price, plus the L1 data fee's
# allowance on Base and Unichain (refused below it on the live chain, so a send never stops half way for gas)
ceiling() {
  local gas="$1" wei price need
  wei="$(cast balance "$DEPLOYER" --rpc-url "$RPC")"
  price="$(cast gas-price --rpc-url "$RPC")"
  need="$(python3 -c "print($gas * $price * 2 + ($OP * 300000000000000))")"
  echo "ok   deployer holds $(cast from-wei "$wei") $COIN on $CHAIN; stage 1 may cost up to $(cast from-wei "$need") $COIN ($gas gas at twice $(cast from-wei "$price" gwei) gwei$([ "$OP" = 1 ] && echo ', plus 0.0003 ETH for the L1 data fee'))"
  [ "$(python3 -c "print(int($wei >= $need))")" = 1 ] || {
    [ "${2:-}" = live ] && stop "the deployer holds under $(cast from-wei "$need") $COIN on $CHAIN: send $COIN to $DEPLOYER on $CHAIN first"
    echo "NOTE the deployer holds under that on $CHAIN: the live stage refuses until $COIN is sent to it there (the fork gives itself gas)"
  }
}

confirm() {
  [ -t 0 ] || stop "a live stage needs a terminal"
  printf 'Type SEND to send %s from %s on %s (%s, the MAIN network): ' "$1" "$DEPLOYER" "$CHAIN" "$ID"
  read -r word
  [ "$word" = SEND ] || stop "not sent"
}

# the split from the private file, checked, as the three variables the script reads (or five stand-ins for a rehearsal)
split_env() {
  python3 - "$SPLIT_FILE" "${1:-live}" <<'PY2'
import json, os, re, sys
path, mode = sys.argv[1:3]
if not os.path.exists(path):
    if mode == "live":
        sys.exit(f"STOP: no split file at {path} (see script/mandate-split.example.json)")
    print("export SPLIT_TO=" + ",".join(f"0x50000000000000000000000000000000000000{i:02x}" for i in range(1, 6)))
    print("export SPLIT_BPS=2000,2000,2000,2000,2000 SHARE_BPS=1000")
    print("echo 'note the rehearsal uses five STAND-IN wallets: the live stage refuses without the split file' >&2")
    sys.exit(0)
d = json.load(open(path))
w = d.get("wallets") or []
share = d.get("shareBps")
bad = []
if not 1 <= len(w) <= 8: bad.append(f"{len(w)} wallets (1 to 8)")
seen = set()
for i, x in enumerate(w, 1):
    a, b = str(x.get("to", "")), x.get("bps")
    if not re.fullmatch(r"0x[0-9a-fA-F]{40}", a) or int(a, 16) == 0: bad.append(f"wallet {i}: {a!r} is not an address")
    elif a.lower() in seen: bad.append(f"wallet {i} repeats {a}")
    seen.add(a.lower())
    if not isinstance(b, int) or b <= 0: bad.append(f"wallet {i}: bps {b!r}")
if sum(x.get("bps", 0) for x in w if isinstance(x.get("bps"), int)) != 10000: bad.append("the bps do not sum to 10,000")
if not isinstance(share, int) or not 1 <= share <= 3000: bad.append(f"shareBps {share!r} (1 to 3,000)")
if bad: sys.exit("STOP: split file " + path + ": " + "; ".join(bad))
print("export SPLIT_TO=" + ",".join(x["to"] for x in w))
print("export SPLIT_BPS=" + ",".join(str(x["bps"]) for x in w) + f" SHARE_BPS={share}")
print(f"echo 'ok   split: {len(w)} wallets from {path}, {share} bps of the swap fees to the same wallets' >&2")
PY2
}

# the first deposit: SEED1 (raw coin1) from the owner on a live stage, REHEARSAL_SEED1 on a check when unset; coin0 follows from it at
# Chainlink's price in the run, never typed. A pool is never opened empty (fix round S8).
seeds() {
  if [ -z "${SEED1:-}" ]; then
    [ "${1:-}" = live ] && stop "set SEED1, the most the first deposit may take of coin1 in raw units (the pool opens with its first deposit, never empty)"
    SEED1="$REHEARSAL_SEED1"
    echo "note the rehearsal's first deposit is SEED1=$SEED1 raw units of coin1 and its worth of coin0 at Chainlink's price"
  fi
  case "$SEED1" in ''|*[!0-9]*|0) stop "SEED1 must be a whole number of raw units above 0";; esac
  export SEED1
}

# the first deposit's most-amounts now, from the kit's own plan (MainnetKit.seed(): SEED1 and Chainlink's price on this node); sends nothing
seed_plan() {
  local rpc="$1" hook="$2" out=.forge/mn-seed.out
  HOOK="$hook" forge script "$SCRIPT" --sig 'seed()' --rpc-url "$rpc" > "$out" 2>&1 || { cat "$out"; stop "the first deposit cannot be planned (above)"; }
  MAX0="$(awk '$1=="MAX0"{print $2}' "$out")"; MAX1="$(awk '$1=="MAX1"{print $2}' "$out")"
  [ -n "$MAX0" ] && [ -n "$MAX1" ] || { cat "$out"; stop "the plan printed no most-amounts"; }
  echo "ok   the first deposit takes at most $MAX0 of coin0 and $MAX1 of coin1 (shares $(awk '$1=="SHARES"{print $2}' "$out"), range $(awk '$1=="LOWER"{print $2}' "$out")..$(awk '$1=="UPPER"{print $2}' "$out"), at Chainlink's price now)"
  rm -f "$out"
}

# the fork's stand-in for any provider (check human: a later join beside the first deposit, so the payback's swaps have depth): an
# address no key of ours controls (keccak of a label), impersonated on the fork only, with STANDIN_JOIN's amounts
STRANGER="0x$(cast keccak 'mandate.any-provider' | cut -c27-66)"
fund_stranger() {
  eval "$STANDIN_JOIN"; export JOIN0 JOIN1
  cast rpc anvil_setBalance "$STRANGER" 0x8AC7230489E80000 --rpc-url "$local_rpc" >/dev/null
  if ! same "$C0" 0x0000000000000000000000000000000000000000; then
    cast send "$C0" 'transfer(address,uint256)' "$STRANGER" "$JOIN0" --from "$MANAGER" --unlocked --rpc-url "$local_rpc" >/dev/null \
      || stop "the fork could not move coin0 to the stand-in provider"
  fi
  cast send "$C1" 'transfer(address,uint256)' "$STRANGER" "$JOIN1" --from "$MANAGER" --unlocked --rpc-url "$local_rpc" >/dev/null \
    || stop "the fork could not move coin1 to the stand-in provider"
  echo "note the fork gives the stand-in provider its coins from the PoolManager (fork only)"
}

# the deployer's coins against the first deposit's most-amounts (refused below them on the live chain, before the SEND prompt)
holdings() {
  local rpc="$1" have
  if same "$C0" 0x0000000000000000000000000000000000000000; then
    have="$(cast balance "$DEPLOYER" --rpc-url "$rpc")"
  else
    have="$(cast call "$C0" 'balanceOf(address)(uint256)' "$DEPLOYER" --rpc-url "$rpc" | cut -d' ' -f1)"
  fi
  [ "$(python3 -c "print(int($have >= $MAX0))")" = 1 ] || stop "the deployer holds $have of coin0, the first deposit may take $MAX0"
  have="$(cast call "$C1" 'balanceOf(address)(uint256)' "$DEPLOYER" --rpc-url "$rpc" | cut -d' ' -f1)"
  [ "$(python3 -c "print(int($have >= $MAX1))")" = 1 ] || stop "the deployer holds $have of coin1, the first deposit may take $MAX1"
  echo "ok   deployer holds the first deposit: at least $MAX0 of coin0 and $MAX1 of coin1"
}

# a local fork of the live chain at its head; a rehearsal never writes into the live records
fork_up() {
  local port=8551
  anvil --fork-url "$RPC" --port "$port" --auto-impersonate --silent & apid=$!
  trap 'kill $apid 2>/dev/null || true; rm -rf broadcast/local/MainnetKit.s.sol .forge/cache/local' EXIT
  for _ in $(seq 1 60); do cast chain-id --rpc-url "http://127.0.0.1:$port" >/dev/null 2>&1 && break; sleep 0.5; done
  local_rpc="http://127.0.0.1:$port"
  case "$(cast rpc web3_clientVersion --rpc-url "$local_rpc")" in *anvil*) ;; *) stop "the local node is not anvil";; esac
  on_chain "$local_rpc"
  # the pot's credits are read from the fork's first own block on (gate G-R3): every block in that range is local, so the read never
  # goes to the public endpoint (mainnet.base.org answered 429 to a range starting at the forked block, 2026-11-21)
  fork_block="$(( $(cast block-number --rpc-url "$local_rpc") + 1 ))"
  export FOUNDRY_BROADCAST=broadcast/local FOUNDRY_CACHE_PATH=.forge/cache/local
  # the fork gives the deployer gas (on the fork only: the live stage refuses without the deployer's own)
  cast rpc anvil_setBalance "$DEPLOYER" 0x8AC7230489E80000 --rpc-url "$local_rpc" >/dev/null
  echo "note the fork gives the deployer 10 $COIN of gas (fork only)"
}

# stage 1 on the fork, from the deployer's nonce now; prints what landed where, and STOPS unless the hook is at its one address
kit_on_fork() {
  local start out=.forge/mn-kit.out
  start="$(cast nonce "$DEPLOYER" --rpc-url "$local_rpc")"
  forge script "$SCRIPT" --sig 'kit()' --rpc-url "$local_rpc" --sender "$DEPLOYER" --unlocked --broadcast --slow -vv \
    > "$out" 2>&1 || { cat "$out"; stop "stage 1 failed on the fork"; }
  grep -E "^ *(CHAIN|SAFE|SOURCE|HOOK|STATS|POT|TIPJAR|FLOOR|CREATE3) " "$out"
  fork_safe="$(awk '$1=="SAFE"{print $2}' "$out")"; fork_source="$(awk '$1=="SOURCE"{print $2}' "$out")"
  fork_hook="$(awk '$1=="HOOK"{print $2}' "$out")"; fork_stats="$(awk '$1=="STATS"{print $2}' "$out")"
  fork_pot="$(awk '$1=="POT"{print $2}' "$out")"; fork_tipjar="$(awk '$1=="TIPJAR"{print $2}' "$out")"
  fork_floor="$(awk '$1=="FLOOR"{print $2}' "$out")"
  [ -n "$fork_tipjar" ] && [ -n "$fork_floor" ] || stop "stage 1 on the fork did not print the tip jar and the floor helper"
  rm -f "$out"
  echo "HOOK ADDRESS on $CHAIN ($ID): $fork_hook"
  same "$fork_hook" "$ONE_HOOK" || stop "the hook landed at $fork_hook on the fork, not at its one address $ONE_HOOK (script/utils/OneAddress.sol)"
  echo "ok   the hook is at its one address $ONE_HOOK, the same on Ethereum, Base, Unichain and Robinhood Chain"
  fork_wait="$(cast call "$fork_source" 'wait()(uint256)' --rpc-url "$local_rpc" | cut -d' ' -f1)"
  echo "ok   the source's wait is $fork_wait s (MainnetKit.WAIT, fixed for ever once sent): the pool stage can go out that long after stage 1"
  fork_start="$start"; fork_end="$(cast nonce "$DEPLOYER" --rpc-url "$local_rpc")"
  kit_txs="$(python3 -c "import json,sys;print(len(json.load(open(sys.argv[1]))['transactions']))" "$LOCAL_DIR/kit-latest.json")"
  [ "$((fork_end - fork_start))" = "$kit_txs" ] || stop "the deployer's nonce moved $((fork_end - fork_start)) on the fork, the record holds $kit_txs transactions"
  echo "ok   stage 1 on the fork: $kit_txs transactions from nonce $fork_start (one more where no library is on the chain yet, one fewer where the estate Safe already is)"
}

# The gas each stage-1 transaction may use, against the limit actually sent (read from the node by hash: forge's record shows the
# wrong limit for the Safe's calls). The need is the LIVE node's estimate for a transaction that needs nothing earlier ones leave (the
# libraries, the Safe), and the fork's own gas used for the rest. Stops if need x 1.2 > the limit sent. Prints the stage's total.
node_gas() {
  python3 - "$LOCAL_DIR/$1-latest.json" "$RPC" "$local_rpc" "$DEPLOYER" <<'PY2'
import json, subprocess, sys
path, rpc, fork, sender = sys.argv[1:5]
def rpc_call(url, method, params):
    p = subprocess.run(["cast", "rpc", method, *params, "--rpc-url", url], capture_output=True, text=True)
    return json.loads(p.stdout) if p.returncode == 0 else None
bad, total = 0, 0
txs = json.load(open(path))["transactions"]
# the first call to CreateX (the source, through CREATE3): the libraries and the Safe come before it
first_source = next(i for i, t in enumerate(txs) if (t["transaction"].get("to") or "").lower() == "0xba5ed099633d3b313e4d5f7bdc1305d3c28ba5ed")
for i, t in enumerate(txs):
    tx = rpc_call(fork, "eth_getTransactionByHash", [t["hash"]])
    rc = rpc_call(fork, "eth_getTransactionReceipt", [t["hash"]])
    if not tx or not rc or rc.get("status") != "0x1":
        print(f"STOP the fork has no good receipt for transaction {i}"); bad = 1; continue
    limit, used = int(tx["gas"], 16), int(rc["gasUsed"], 16)
    total += used
    what = t.get("function") or t.get("contractName") or t["transactionType"]
    need, src = used, "fork used"
    if i < first_source:  # the libraries and the Safe: nothing they need is made earlier in the stage, so the live node prices them
        where = ["--create", t["transaction"]["input"]] if t["transaction"].get("to") is None else [t["transaction"]["to"], t["transaction"]["input"]]
        p = subprocess.run(["cast", "estimate", "--from", sender, "--rpc-url", rpc, *where], capture_output=True, text=True)
        if p.returncode != 0:
            print(f"STOP the live node refused {what} (transaction {i}): {p.stderr.strip()[:160]}"); bad = 1; continue
        need, src = max(int(p.stdout.strip()), used), "live node"
    fits = need * 12 // 10 <= limit
    bad |= not fits
    print(f"{'ok  ' if fits else 'STOP'} tx {i:>2} {what[:34]:34} needs {need:>9,} ({src}), limit sent {limit:>9,}")
print(f"ok   stage total {total:,} gas")
print(f"GAS_TOTAL {total}")
sys.exit(bad)
PY2
}

# the gas each transaction of a fork stage used, read from the fork's receipts (what a live stage pays at the chain's gas price)
used_gas() {
  python3 - "$LOCAL_DIR/$1-latest.json" "$local_rpc" <<'PY2'
import json, subprocess, sys
path, fork = sys.argv[1:3]
total = 0
for t in json.load(open(path))["transactions"]:
    p = subprocess.run(["cast", "rpc", "eth_getTransactionReceipt", t["hash"], "--rpc-url", fork], capture_output=True, text=True)
    used = int(json.loads(p.stdout)["gasUsed"], 16)
    total += used
    print(f"ok   {(t.get('function') or t.get('contractName') or '')[:40]:40} used {used:>9,} gas")
print(f"ok   stage total {total:,} gas")
print(f"GAS_TOTAL {total}")
PY2
}

# the rehearsal's addresses, nonces and gas, for the live stage to hold itself to
write_pin() {
  python3 - "$PIN" "$ID" "$CHAIN" "$(git rev-parse HEAD)" "$(cast block-number --rpc-url "$RPC")" "$DEPLOYER" \
    "$fork_start" "$fork_end" "$fork_safe" "$fork_source" "$fork_hook" "$fork_stats" "$fork_pot" "$fork_tipjar" "$fork_floor" "$1" \
    .forge/mn-code.json "$fork_wait" "$ONE_HOOK" "${NO_PIN:-}" <<'PY2'
import json, sys
path, cid, name, commit, block, deployer, n0, n1, safe, source, hook, stats, pot, tipjar, floor, gas, code, wait, one, dirty = sys.argv[1:]
json.dump({"chainId": int(cid), "chain": name, "rehearsedAtCommit": commit, **({"uncommitted": True} if dirty else {}),
           "rehearsedAtBlock": int(block), "deployer": deployer,
           "nonceKit": int(n0), "nonceKitEnd": int(n1), "oneAddressHook": one, "wait": int(wait), "safe": safe, "source": source,
           "hook": hook, "stats": stats, "pot": pot, "tipJar": tipjar, "floor": floor, "kitGas": int(gas), "code": json.load(open(code))},
          open(path, "w"), indent=2)
open(path, "a").write("\n")
print("wrote", path)
PY2
}

# stage 1's public record into deployments/<id>.mandate.json, with every contract's name, address and constructor arguments from the
# stage's own manifest (each held to its CreateX call: script/utils/explorer_verify.py manifest), for the verification step
write_kit() {
  python3 script/utils/explorer_verify.py manifest "$KIT_RECORD" "$ID" > .forge/mn-manifest.json || stop "the stage's manifest does not match its record (above)"
  python3 - "$KIT_RECORD" "$STATE" "$PIN" .forge/mn-manifest.json <<'PY2'
import json, sys
rec_path, state_path, pin_path, man_path = sys.argv[1:5]
rec, pin, man = json.load(open(rec_path)), json.load(open(pin_path)), json.load(open(man_path))
r = rec["returns"]
got = {k: r[k]["value"] for k in ("safe", "source", "hook", "stats", "pot", "tipJar", "floor")}
for k, g in got.items():
    if g.lower() != pin[k].lower():
        sys.exit(f"STOP: stage 1's record names the {k} {g}, the rehearsal put it at {pin[k]}; nothing written")
state = {"chainId": pin["chainId"], "chain": pin["chain"], "deployer": rec["transactions"][0]["transaction"]["from"],
         "commit": rec.get("commit"), **got, "wait": pin.get("wait"), "libraries": rec.get("libraries", []),
         "contracts": man["contracts"],
         "kitTransactions": [{"hash": t["hash"], "contract": t.get("contractName"), "address": t.get("contractAddress"),
                              "function": t.get("function")} for t in rec["transactions"]]}
json.dump(state, open(state_path, "w"), indent=2)
open(state_path, "a").write("\n")
print("wrote", state_path)
PY2
  rm -f .forge/mn-manifest.json
}

# the pool's id into deployments/<id>.mandate.json (never the split's addresses: those are on chain only)
write_pool() {
  python3 - "$POOL_RECORD" "$STATE" "$C0" "$C1" "${KIT_SPACING:-10}" <<'PY2'
import json, sys
rec_path, state_path, c0, c1 = sys.argv[1:5]
spacing = int(sys.argv[5])
rec = json.load(open(rec_path))
state = json.load(open(state_path))
state["pool"] = {"poolId": rec["returns"]["id"]["value"], "currency0": c0, "currency1": c1, "fee": "0x800000", "tickSpacing": spacing,
                 "transactions": [t["hash"] for t in rec["transactions"]]}
json.dump(state, open(state_path, "w"), indent=2)
open(state_path, "a").write("\n")
print("wrote", state_path)
PY2
}

# the source's WAIT (its own wait(), MainnetKit.WAIT) and a minute later on the fork, and every feed with a fresh answer: a feed that
# printed more than an hour before the fork's clock is given script/utils/FreshFeed.sol's code at its address holding that feed's own
# last answer (FORK ONLY, said aloud)
fresh_feeds() {
  local code feed answer dec round updated now source desc wait
  source="$(cast call "$1" 'sources()(address)' --rpc-url "$local_rpc")"
  wait="$(cast call "$source" 'wait()(uint256)' --rpc-url "$local_rpc" | cut -d' ' -f1)"
  cast rpc evm_increaseTime "$((wait + 60))" --rpc-url "$local_rpc" >/dev/null
  cast rpc evm_mine --rpc-url "$local_rpc" >/dev/null
  echo "note the fork's clock moves $((wait + 60)) s ahead: the source's wait ($wait s) and a minute (fork only)"
  code="$(forge inspect script/utils/FreshFeed.sol:FreshFeed deployedBytecode)"
  now="$(cast block latest --field timestamp --rpc-url "$local_rpc")"
  for coin in "$C0" "$C1"; do
    feed="$(cast call "$source" 'feeds(address)(address,uint8,uint8,uint40,uint32)' "$coin" --rpc-url "$local_rpc" | head -1)"
    read -r round answer _ updated _ <<< "$(cast call "$feed" 'latestRoundData()(uint80,int256,uint256,uint256,uint80)' --rpc-url "$local_rpc" | awk '{print $1}' | tr '\n' ' ')"
    if [ $((now - updated)) -le 3600 ]; then echo "ok   feed $feed printed $((now - updated)) s ago on the fork: kept"; continue; fi
    dec="$(cast call "$feed" 'decimals()(uint8)' --rpc-url "$local_rpc")"
    desc="$(cast call "$feed" 'description()(string)' --rpc-url "$local_rpc" | tr -d '"')"
    cast rpc anvil_setCode "$feed" "$code" --rpc-url "$local_rpc" >/dev/null
    cast rpc anvil_setStorageAt "$feed" 0x3 "$(python3 -c "import sys;b=sys.argv[1].encode();assert len(b)<32;print('0x'+(b.ljust(31,b'\\0')+bytes([2*len(b)])).hex())" "$desc")" --rpc-url "$local_rpc" >/dev/null
    cast rpc anvil_setStorageAt "$feed" 0x0 "$(cast to-uint256 "$answer")" --rpc-url "$local_rpc" >/dev/null
    cast rpc anvil_setStorageAt "$feed" 0x1 "$(cast to-uint256 "$dec")" --rpc-url "$local_rpc" >/dev/null
    cast rpc anvil_setStorageAt "$feed" 0x2 "$(cast to-uint256 "$round")" --rpc-url "$local_rpc" >/dev/null
    echo "NOTE feed $feed ($desc) last printed $((now - updated)) s before the fork's clock (moved $((wait + 60)) s ahead): the FORK ONLY answers its last real answer $answer now"
  done
}

# the deployer's first deposit on the fork: ETH by the fork's own balance, the coins from the PoolManager's balance (FORK ONLY: the live stage
# needs the owner's own coins)
fund_on_fork() {
  cast rpc anvil_setBalance "$MANAGER" 0xDE0B6B3A7640000 --rpc-url "$local_rpc" >/dev/null
  if ! same "$C0" 0x0000000000000000000000000000000000000000; then
    cast send "$C0" 'transfer(address,uint256)' "$DEPLOYER" "$(add "$MAX0" 10000000)" --from "$MANAGER" --unlocked --rpc-url "$local_rpc" >/dev/null \
      || stop "the fork could not move coin0 from the PoolManager"
  fi
  cast send "$C1" 'transfer(address,uint256)' "$DEPLOYER" "$(add "$MAX1" 10000000)" --from "$MANAGER" --unlocked --rpc-url "$local_rpc" >/dev/null \
    || stop "the fork could not move coin1 from the PoolManager"
  echo "note the fork moves the first deposit, and a little for the swaps, from the PoolManager to the deployer (fork only)"
}

pool_on_fork() {
  local out=.forge/mn-pool.out
  HOOK="$1" forge script "$SCRIPT" --sig 'pool()' --rpc-url "$local_rpc" --sender "$DEPLOYER" --unlocked --broadcast --slow -vv \
    > "$out" 2>&1 || { cat "$out"; stop "stage 2 failed on the fork"; }
  grep -A1 POOL_ID "$out"
  grep -E "^ *(SHARES|PAID0|PAID1|HOLD0|HOLD1|LOWER|UPPER|POT_CAP0|POT_CAP1) " "$out"
  pool_id="$(grep -A1 POOL_ID "$out" | tail -1 | tr -d ' ')"
  used_gas pool > "$out.gas"
  grep -v '^GAS_TOTAL' "$out.gas"
  pool_gas="$(awk '$1=="GAS_TOTAL"{print $2}' "$out.gas")"; rm -f "$out.gas"
  [ ! -f "$PIN" ] || [ -n "${NO_PIN:-}" ] || python3 - "$PIN" "$pool_gas" <<'PY2'
import json, sys
path, gas = sys.argv[1], int(sys.argv[2])
pin = json.load(open(path))
pin["poolGas"] = gas
json.dump(pin, open(path, "w"), indent=2)
open(path, "a").write("\n")
print(f"ok   wrote poolGas {gas:,} into {path}")
PY2
  echo "ok   the deployer's nonce after stage 2 on the fork: $(cast nonce "$DEPLOYER" --rpc-url "$local_rpc")"
  HOOK="$1" forge script "$SCRIPT" --sig 'swaps()' --rpc-url "$local_rpc" --sender "$DEPLOYER" --unlocked --broadcast --slow -vv \
    > "$out" 2>&1 || { cat "$out"; stop "a swap through the new pool failed on the fork"; }
  grep -q "SWAPS 2" "$out" || stop "the swaps did not both run"
  # gate G-R3 (plan 08 part R2): SETTLE UP credits the share list from the swaps' fees; the pot's COLLECT must move exactly what
  # the hook logged for it, and the node must show nothing more owed to it
  FROM_BLOCK="$fork_block" HOOK="$1" forge script "$SCRIPT" --sig 'collectShare()' --rpc-url "$local_rpc" --sender "$DEPLOYER" --unlocked \
    --broadcast --slow -vv > "$out" 2>&1 || { cat "$out"; stop "gate G-R3 failed on the fork: the output above says which check"; }
  grep -E "POT_CREDIT_LOGS|POT_COLLECTED" "$out"
  local pid owed
  pid="$(grep -A1 POOL_ID "$out" | tail -1 | tr -d ' ')"
  owed="$(cast call "$1" 'owedOf(bytes32,address)(uint256,uint256)' "$pid" "$POT" --rpc-url "$local_rpc" | awk '{print $1}' | tr '\n' ' ')"
  [ "$owed" = "0 0 " ] || stop "after COLLECT the fork's hook still owes the pot $owed"
  rm -f "$out"
  echo "ok   stage 2 on the fork: the pool opened with its first deposit in one run, every switch on, a swap each way through it, and the pot collected exactly its credited share (gate G-R3)"
}

# plan 13 M4: the pages' own reads on this fork, held to the contracts' answers at the same block
# (app/extend/tests/partr.fork.test.ts). The facts file names only what the kit put on the fork: no split, no key; it goes with the fork.
pages_on_fork() {
  local facts=.forge/mn-pages.json out=.forge/mn-pages.out
  if [ ! -d app/node_modules ]; then
    echo "NOTE the pages' own reads were NOT run: this tree has no app/node_modules (npm ci in app/ first; a live stage does not run them)"
    pages_note=" (the pages' own reads NOT run: no app/node_modules)"
    return 0
  fi
  # the facts are addresses and the fork's first own block only: the test reads the pool's key from the PoolManager's own Initialize log
  # from that block on (every block in that range is local, so the read never goes to the public endpoint)
  python3 - "$facts" "$ID" "$CHAIN" "$MANAGER" "$@" "$C0" "$C1" "$fork_block" <<'PY2'
import json, sys
path, cid, chain, manager, hook, pot, tipjar, floor, stats, source, safe, c0, c1, start = sys.argv[1:]
json.dump({"chainId": int(cid), "chainName": chain.capitalize() + " (a local fork)", "poolManager": manager, "hook": hook, "pot": pot,
           "tipJar": tipjar, "floor": floor, "stats": stats, "source": source, "safe": safe, "coin0": c0, "coin1": c1,
           "fromBlock": int(start)}, open(path, "w"), indent=2)
PY2
  (cd app && MANDATE_RPC_URL="$local_rpc" MANDATE_FORK_FACTS="../$facts" npx vitest run extend/tests/partr.fork.test.ts --silent=false) > "$out" 2>&1 \
    || { cat "$out"; rm -f "$facts"; stop "the pages' reads disagree with the contracts on the fork: the test above says which"; }
  grep -E "Tests |✓" "$out" | sed -E 's/0x[0-9a-fA-F]{40}/<addr>/g'
  rm -f "$facts" "$out"
  echo "ok   the pages' own reads, sentences and calls agree with the kit's contracts on the fork (plan 13 M4)"
}

read_back() {
  local rpc="$1" safe="$2" source="$3" hook="$4" stats="$5" pot="$6" tipjar="$7" floor="$8"
  [ "$(cast codesize "$hook" --rpc-url "$rpc")" -gt 0 ] || stop "no code at the hook"
  [ "$(python3 -c "print(hex(int('$hook',16) & 0x3fff))")" = 0x28c8 ] || stop "the hook's address bits are not 0x28C8"
  same "$(cast call "$hook" 'poolManager()(address)' --rpc-url "$rpc")" "$MANAGER" || stop "the hook's PoolManager"
  same "$(cast call "$hook" 'sources()(address)' --rpc-url "$rpc")" "$source" || stop "the hook's price source"
  same "$(cast call "$source" 'owner()(address)' --rpc-url "$rpc")" "$safe" || stop "the source's owner is not the Safe"
  same "$(cast call "$stats" 'hook()(address)' --rpc-url "$rpc")" "$hook" || stop "the stats helper's hook"
  echo "ok   the hook (bits 0x28C8, $CHAIN's PoolManager) names the source; the Safe owns the source; the stats helper names the hook"
  [ "$(cast codesize "$pot" --rpc-url "$rpc")" -gt 0 ] || stop "no code at the pot"
  same "$(cast call "$pot" 'hook()(address)' --rpc-url "$rpc")" "$hook" || stop "the pot's hook"
  same "$(cast call "$pot" 'safe()(address)' --rpc-url "$rpc")" "$safe" || stop "the pot's Safe"
  echo "ok   the pot $pot swaps through the hook; the Safe sets its terms; human check $(cast call "$pot" 'human()(address)' --rpc-url "$rpc")"
  # the tip jar and the floor helper, held to the kit's own read-back (MainnetKit.readParts) against this node's state
  forge script "$SCRIPT" --sig 'readParts(address,address,address,address)' "$tipjar" "$floor" "$hook" "$safe" --rpc-url "$rpc" \
    > .forge/mn-parts.out 2>&1 || { cat .forge/mn-parts.out; stop "the tip jar or the floor helper does not read back as the kit built them"; }
  grep -q PARTS_OK .forge/mn-parts.out || { cat .forge/mn-parts.out; stop "the read-back of the tip jar and the floor helper did not finish"; }
  rm -f .forge/mn-parts.out
  echo "ok   the tip jar $tipjar donates through the hook; draw coordinator $(cast call "$tipjar" 'coordinator()(address)' --rpc-url "$rpc"), confirmations $(cast call "$tipjar" 'confirmations()(uint16)' --rpc-url "$rpc"), prize coins $(cast call "$tipjar" 'coins()(address[])' --rpc-url "$rpc"); human check $(cast call "$tipjar" 'human()(address)' --rpc-url "$rpc"), VRF subscription $(cast call "$tipjar" 'subId()(uint256)' --rpc-url "$rpc" | cut -d' ' -f1)"
  if same "$floor" 0x0000000000000000000000000000000000000000; then
    echo "ok   no floor helper on $CHAIN (NFTX's flETH is not on this chain)"
  else
    echo "ok   the floor helper $floor sells into the hook's pools and unwraps flETH $(cast call "$floor" 'flEth()(address)' --rpc-url "$rpc")"
  fi
  echo "ok   the Safe $safe: owners $(cast call "$safe" 'getOwners()(address[])' --rpc-url "$rpc"), threshold $(cast call "$safe" 'getThreshold()(uint256)' --rpc-url "$rpc")"
  echo "ok   the source waits $(cast call "$source" 'wait()(uint256)' --rpc-url "$rpc" | cut -d' ' -f1) s; sequencer feed $(cast call "$source" 'sequencer()(address)' --rpc-url "$rpc")"
  for coin in "$C0" "$C1"; do
    echo "ok   source coin $coin: $(cast call "$source" 'feeds(address)(address,uint8,uint8,uint40,uint32)' "$coin" --rpc-url "$rpc" | tr '\n' ' ')"
  done
  # the pool: the record's, or the fork's (a ninth argument); a pool open and empty is a STOP (fix round S8)
  pid="${9:-}"
  if [ -z "$pid" ] && [ -f "$STATE" ] && python3 -c "import json,sys;sys.exit(0 if 'pool' in json.load(open('$STATE')) else 1)"; then
    pid="$(python3 -c "import json;print(json.load(open('$STATE'))['pool']['poolId'])")"
  fi
  if [ -n "$pid" ]; then
    supply="$(cast call "$hook" 'totalSupply(uint256)(uint256)' "$(cast to-dec "$pid")" --rpc-url "$rpc" | cut -d' ' -f1)"
    [ "$supply" != 0 ] || stop "pool $pid is open and EMPTY: no first deposit"
    echo "ok   pool $pid: $supply shares (1,000 locked for ever), deployer shares $(cast call "$hook" 'balanceOf(address,uint256)(uint256)' "$DEPLOYER" "$(cast to-dec "$pid")" --rpc-url "$rpc" | cut -d' ' -f1)"
    echo "ok   the pot's terms for the pool (rate, cap0, cap1): $(cast call "$pot" 'termsOf(bytes32)(uint16,uint112,uint112)' "$pid" --rpc-url "$rpc" | tr '\n' ' ')"
  fi
}

# what the verification step reads: the live record when it names its contracts (every kit since the one address), else the send's record
verify_source() {
  if [ -f "$STATE" ] && python3 -c "import json,sys;sys.exit(0 if 'contracts' in json.load(open(sys.argv[1])) else 1)" "$STATE"; then echo "$STATE"
  else echo "$KIT_RECORD"; fi
}

# ------------------------------------------------------------------------------------------------------------------------------
# The draw on Ethereum (plan 08 R4, gates G-D1, G-D2, G-D5): stage 1's tip jar names no human check and no VRF subscription. The
# deployer sends 5 transactions in three steps (human(): CredentialSbt with the Safe as its admin, HumanCheck; newSubscription():
# createSubscription; fundSubscription(id): fundSubscriptionWithNative, addConsumer); the Safe then signs one batch (grant
# ISSUER_ROLE to the KMS issuer, the jar's setHuman, the jar's setSubscription, the pot's setHuman). script/EthereumDraw.s.sol holds
# what is sent. FUND_WEI is the subscription's balance in wei, the owner's number: no default, and never under the floor the
# coordinator's own config gives (EthereumDraw.fundFloorOnChain).
DRAW_SCRIPT=script/EthereumDraw.s.sol:EthereumDraw
DRAW_REHEARSED=.forge/draw-rehearsed.json  # what check draw saw: nonce, both commits, issuer, balance, addresses, gas, ceiling
DRAW_DIR=broadcast/EthereumDraw.s.sol/$ID
DRAW_LOCAL=broadcast/local/EthereumDraw.s.sol/$ID
DRAW_SAFE_JSON=.forge/draw-safe-batch.json
DRAW_STATE_COPY=.forge/draw-state-copy.json  # check draw's write_draw writes into this copy; the real record is never touched by check
ACCESS0X1_REPO="${ACCESS0X1_REPO:-$HOME/Desktop/access0x1/Access0x1}"
CRED_ARTIFACT="$ACCESS0X1_REPO/out/CredentialSbt.sol/CredentialSbt.json"
CHECK_ARTIFACT=.forge/out/HumanCheck.sol/HumanCheck.json
ISSUER_KMS_KEY_ID=75041140-3f9c-42e3-adba-e297515147a0  # alias/mandate-human-issuer, us-east-1 (toolkit knowledge/aws/kms-keys.md)
ZERO=0x0000000000000000000000000000000000000000
# reads after a live send go to the public node: Flashbots Protect (the Ethereum RPC_URL) refused the wrapper's post-send read on
# 2026-11-24 ("rpc method is not whitelisted"), so nothing after the sends reads through it
READ_RPC="${READ_RPC_URL:-$DEFAULT_RPC}"
# a public node is load-balanced and can lag the send by a block or more: every read the draw decides on is tried this often
DRAW_TRIES="${DRAW_TRIES:-20}"
DRAW_DELAY="${DRAW_DELAY:-3}"

draw_only() {
  [ "$ID" = 1 ] || stop "the draw stage is Ethereum's only (plan 08 R4)"
  [ -f "$STATE" ] || stop "no $STATE: stage 1 is not recorded"
}

# every RPC URL (and a key-shaped part of its path) and the Etherscan key out of what is printed
redact() {
  python3 -c '
import sys
t = sys.stdin.read()
for u in sys.argv[1:]:
    if len(u) < 8:
        continue
    for p in [u] + [x for x in u.split("?")[0].rstrip("/").split("/")[3:] if len(x) >= 16]:
        t = t.replace(p, "<redacted>")
sys.stdout.write(t)' "${RPC:-}" "${READ_RPC:-}" "${RPC_URL:-}" "${READ_RPC_URL:-}" "${ETHERSCAN_API_KEY:-}"
}

# a read that may lag: tried DRAW_TRIES times DRAW_DELAY s apart; prints the answer. A revert is an answer, not a lag: returns 2 at once
rread() {  # <what> <cast args...>
  local what="$1" i out=""; shift
  for i in $(seq 1 "$DRAW_TRIES"); do
    if out="$(cast "$@" 2>&1)"; then echo "$out"; return 0; fi
    case "$out" in *"execution reverted"*) return 2;; esac
    [ "$i" = "$DRAW_TRIES" ] || sleep "$DRAW_DELAY"
  done
  echo "STOP: $what: no answer after $DRAW_TRIES tries $DRAW_DELAY s apart ($(echo "$out" | tail -1 | redact))" >&2
  return 1
}

# live human, live draw and resume draw send only through Flashbots Protect (G-D5); the reads after the sends go to READ_RPC, the
# public node
draw_flashbots_only() {
  local re='^https://rpc\.flashbots\.net(/fast)?/?(\?.*)?$'
  [[ "$RPC" =~ $re ]] || stop "RPC_URL is not Flashbots Protect: Ethereum's sends go private. Run it with  RPC_URL=https://rpc.flashbots.net/fast"
  [[ "$READ_RPC" =~ $re ]] && stop "READ_RPC_URL is Flashbots Protect: the reads after the sends need a public node (unset READ_RPC_URL)"
  echo "ok   the sends go through Flashbots Protect; the reads after them through the public node"
}

clean_access0x1() {
  local dirty
  dirty="$(git -C "$ACCESS0X1_REPO" status --porcelain -- src foundry.toml foundry.lock lib remappings.txt)"
  [ -z "$dirty" ] || stop "uncommitted changes in the badge's repository $ACCESS0X1_REPO:
$dirty"
  echo "ok   the badge's repository is committed ($(git -C "$ACCESS0X1_REPO" rev-parse --short HEAD))"
}

# the issuer's address from the key service's own public key: the last 64 bytes of the key's DER form, hashed (never typed)
kms_issuer() {
  local der h
  der="$(aws kms get-public-key --region us-east-1 --key-id "$ISSUER_KMS_KEY_ID" --query PublicKey --output text | base64 -d | xxd -p | tr -d '\n')" \
    || stop "could not read the issuer key's public half from KMS"
  [ "${#der}" -ge 130 ] && [ "${der: -130:2}" = 04 ] || stop "KMS did not return an uncompressed secp256k1 key"
  h="$(cast keccak "0x${der: -128}")"
  echo "0x${h: -40}"
}

# the badge's creation code, built in its own repository
cred_code() {
  local code
  code="$(cd "$ACCESS0X1_REPO" && env -u FOUNDRY_CACHE_PATH -u FOUNDRY_BROADCAST forge inspect src/CredentialSbt.sol:CredentialSbt bytecode 2>/dev/null | grep -E '^0x[0-9a-fA-F]+$' | tail -1)"
  [ "${#code}" -gt 1000 ] || stop "could not build CredentialSbt in $ACCESS0X1_REPO"
  echo "$code"
}

# what every draw command reads: the jar, the Safe and the pot from stage 1's record, the issuer from KMS, the badge's code, the balance,
# the jar's coordinator and the block the jar was created in (the subscriptions are searched from it on)
draw_env() {
  local h
  TIPJAR="$(jget "$STATE" tipJar)"; SAFE="$(jget "$STATE" safe)"
  POT="$(python3 -c "import json,sys;print(json.load(open(sys.argv[1])).get('pot') or '$ZERO')" "$STATE")"
  [[ "${FUND_WEI:-}" =~ ^[1-9][0-9]*$ ]] || stop "FUND_WEI: the subscription's balance in wei (never under the floor check draw prints)"
  ISSUER="$(kms_issuer)"
  [[ "$ISSUER" =~ ^0x[0-9a-fA-F]{40}$ ]] || stop "the issuer from KMS is not an address: $ISSUER"
  ! same "$ISSUER" "$DEPLOYER" && ! same "$ISSUER" "$SAFE" || stop "the issuer is the deployer or the Safe"
  CRED_CODE="$(cred_code)"
  DRAW_CO="$(rread "the jar's coordinator" call "$TIPJAR" 'coordinator()(address)' --rpc-url "$READ_RPC")" || stop "the jar's coordinator could not be read"
  h="$(python3 -c "import json,sys;s=json.load(open(sys.argv[1]));print([t['hash'] for t in s['kitTransactions'] if (t.get('address') or '').lower()==s['tipJar'].lower()][0])" "$STATE")" \
    || stop "no tip jar creation among $STATE's kitTransactions"
  DRAW_FROM="$(rread "the tip jar's creation receipt" receipt "$h" blockNumber --rpc-url "$READ_RPC")" || stop "the tip jar's creation block could not be read"
  DRAW_FROM="$(python3 -c "import sys;print(int(sys.argv[1].split()[0], 0))" "$DRAW_FROM")"
  export TIPJAR SAFE POT ISSUER CRED_CODE FUND_WEI
  echo "ok   tip jar $TIPJAR, Safe $SAFE, pot $POT (from $STATE); issuer $ISSUER (from KMS); subscription balance $(cast from-wei "$FUND_WEI") ETH"
  echo "ok   the jar's coordinator $DRAW_CO; the deployer's subscriptions are searched from block $DRAW_FROM (the jar's creation) on"
}

# the jar must still name nothing: human() and subId() both zero (the Safe's batch has not run)
draw_untouched() {  # <rpc>
  local h s
  h="$(rread "the jar's human()" call "$TIPJAR" 'human()(address)' --rpc-url "$1")" || stop "the jar's human() could not be read"
  s="$(rread "the jar's subId()" call "$TIPJAR" 'subId()(uint256)' --rpc-url "$1")" || stop "the jar's subId() could not be read"
  same "$h" "$ZERO" || stop "the tip jar already names the human check $h"
  [ "$(echo "$s" | awk '{print $1}')" = 0 ] || stop "the tip jar already names the subscription $s"
  echo "ok   the tip jar names no human check and no subscription yet"
}

# FUND_WEI against the floor from the chain: (gasAfterPaymentCalculation + 101,660 measured + the jar's callback gas) * the lane's max gas
# price * (100 + the native premium) / 100, each read by EthereumDraw.fundFloorOnChain; a lane the coordinator never registered is refused
draw_floor() {
  local out f
  out="$(forge script "$DRAW_SCRIPT" --sig 'fundFloorOnChain()' --rpc-url "$READ_RPC" -vv 2>&1)" \
    || { echo "$out" | redact | tail -20; stop "the floor could not be read from the coordinator (above)"; }
  f="$(echo "$out" | awk '$1=="FLOOR_WEI"{print $2}')"
  [[ "$f" =~ ^[1-9][0-9]*$ ]] || stop "no FLOOR_WEI from the coordinator"
  echo "$out" | awk '$1 ~ /^FLOOR_/ && $1 != "FLOOR_WEI" {printf "     %s %s\n", $1, $2}'
  [ "$(python3 -c "import sys;print(int(int(sys.argv[1]) >= int(sys.argv[2])))" "$FUND_WEI" "$f")" = 1 ] \
    || stop "FUND_WEI $FUND_WEI wei ($(cast from-wei "$FUND_WEI") ETH) is under the floor $f wei ($(cast from-wei "$f") ETH): one answer at the lane's max gas price with the coordinator's premium"
  echo "ok   FUND_WEI $FUND_WEI wei ($(cast from-wei "$FUND_WEI") ETH), the floor $f wei ($(cast from-wei "$f") ETH)"
  DRAW_FLOOR="$f"
}

# the deployer's live subscriptions on the jar's coordinator, created since the jar's block (SubscriptionCreated logs, the owner in the
# data), each still alive (getSubscription answers) and still the deployer's: one line "<id> <native wei> <consumers, comma separated>".
# Every read tried DRAW_TRIES times; a cancelled subscription (getSubscription reverts) is left out and named on standard error. The logs
# are asked DRAW_LOG_CHUNK blocks at a time (default 5,000; lower it if a node refuses the range). On the fork the scan starts at the
# fork's first own block (DRAW_SCAN_FROM): the live chain before it was scanned by draw_none_earlier, and anvil would hand the older
# range to the forked node
draw_chain_subs() {  # <rpc>
  python3 - "$1" "$DRAW_CO" "$DEPLOYER" "$(cast keccak 'SubscriptionCreated(uint256,address)')" "${DRAW_SCAN_FROM:-$DRAW_FROM}" "$DRAW_TRIES" "$DRAW_DELAY" \
    "${DRAW_LOG_CHUNK:-5000}" <<'PY2'
import json, subprocess, sys, time
rpc, co, deployer, topic, frm, tries, delay, chunk = sys.argv[1:9]
frm, tries, delay, chunk = int(frm), int(tries), float(delay), int(chunk)
def run(what, *args):
    last = ""
    for i in range(tries):
        p = subprocess.run(["cast", *args, "--rpc-url", rpc], capture_output=True, text=True)
        if p.returncode == 0:
            return p.stdout.strip(), False
        last = (p.stderr or "").strip().splitlines()[-1:] or [""]
        last = last[0]
        if "execution reverted" in last:
            return last, True
        if i < tries - 1:
            time.sleep(delay)
    sys.exit(f"STOP: {what}: no answer after {tries} tries {delay:g} s apart ({last.replace(rpc, '<redacted>')[:160]})")
head = int(run("the head block", "block-number")[0].split()[0])
ids, b = [], frm
while b <= head:
    e = min(b + chunk - 1, head)
    out, rev = run(f"SubscriptionCreated logs {b}..{e}", "logs", "--from-block", str(b), "--to-block", str(e), "--address", co, topic, "--json")
    if rev:
        sys.exit(f"STOP: the logs {b}..{e} reverted")
    for l in json.loads(out or "[]"):
        if l["topics"][0].lower() == topic.lower() and int(l["data"][2:66], 16) == int(deployer, 16):
            ids.append(int(l["topics"][1], 16))
    b = e + 1
for i in dict.fromkeys(ids):
    out, rev = run(f"getSubscription({i})", "call", co, "getSubscription(uint256)(uint96,uint96,uint64,address,address[])", str(i))
    if rev:
        print(f"note the deployer's subscription {i} is cancelled", file=sys.stderr)
        continue
    lines = out.splitlines()
    native, owner = int(lines[1].split()[0]), lines[3].strip()
    consumers = lines[4].strip().strip("[]").replace(" ", "")
    if owner.lower() == deployer.lower():
        print(i, native, consumers or "-")
PY2
}

# Finding 1 (2026-11-24): check draw and live draw refuse when any earlier live draw exists: the record says "draw", a live send's
# forge record is on disk, the deployer owns a live subscription on the jar's coordinator created since the jar (the jar its consumer
# or not), or code already sits where the last rehearsal put the badges or the check
draw_none_earlier() {  # <read rpc>
  local found="" f subs id native cons a
  if python3 -c "import json,sys;sys.exit(0 if 'human' in json.load(open(sys.argv[1])) else 1)" "$STATE"; then
    stop "$STATE holds \"human\": World ID's payback named the pot's badges and check on its own. The draw must reuse them (the jar's
setHuman naming that check, no second badge contract, no second grant, the pot left as it is); script/EthereumDraw.s.sol still sends
its own, so it is rebuilt before it runs"
  fi
  if python3 -c "import json,sys;sys.exit(0 if 'draw' in json.load(open(sys.argv[1])) else 1)" "$STATE"; then
    found="$found
  - $STATE holds \"draw\""
  fi
  for f in "$DRAW_DIR"/*-latest.json; do
    if [ -e "$f" ]; then found="$found
  - a live send's record: $f"; fi
  done
  subs="$(draw_chain_subs "$1")" || exit 1
  if [ -n "$subs" ]; then
    while read -r id native cons; do
      case ",$(echo "$cons" | lower)," in *",$(echo "$TIPJAR" | lower),"*) a="the tip jar IS its consumer";; *) a="consumers $cons";; esac
      found="$found
  - the deployer owns subscription $id on $DRAW_CO: $native wei, $a"
    done <<< "$subs"
  fi
  if [ -f "$DRAW_REHEARSED" ]; then
    for a in "$(draw_rehearsed badges)" "$(draw_rehearsed check)"; do
      f="$(rread "the code at $a" codesize "$a" --rpc-url "$1")" || stop "the code at $a could not be read"
      [ "$f" = 0 ] || found="$found
  - code at $a, where the last rehearsal put the badges or the check"
    done
  fi
  [ -z "$found" ] || stop "an earlier live draw exists:$found
Paste this output; a hand finish follows. (A live draw that stopped part way is finished by: bash script/mainnet.sh ethereum resume draw)"
  echo "ok   no earlier live draw: no \"draw\" in $STATE, no record in $DRAW_DIR, no subscription of the deployer's on $DRAW_CO since block $DRAW_FROM"
}

# a forge run to a file (the fork), or to the terminal (live: the keystore asks for its password there)
run_to() {  # <file or -> <command...>
  local out="$1"; shift
  if [ "$out" = - ]; then "$@"; else "$@" > "$out" 2>&1 || { cat "$out"; return 1; }; fi
}

# the subscription id the chain gave, from the receipt's SubscriptionCreated log (owner = the deployer): the coordinator derives it from
# the previous block's hash, so the id a script simulates is not the one a mined send gets
draw_sub_id() {  # <record> <coordinator>
  python3 - "$1" "$2" "$DEPLOYER" "$(cast keccak 'SubscriptionCreated(uint256,address)')" <<'PY2'
import json, sys
path, co, deployer, topic = sys.argv[1:5]
rec = json.load(open(path))
ids = [int(l["topics"][1], 16) for r in rec.get("receipts", []) for l in r.get("logs", [])
       if l["address"].lower() == co.lower() and l["topics"][0].lower() == topic.lower()
       and int(l["data"][2:66], 16) == int(deployer, 16)]
if len(ids) != 1: sys.exit(f"STOP: {len(ids)} SubscriptionCreated logs for the deployer in {path}")
print(ids[0])
PY2
}

DRAW_FINISH="paste this output; finish it with  RPC_URL=https://rpc.flashbots.net/fast FUND_WEI=${FUND_WEI:-<the same>} bash script/mainnet.sh ethereum resume draw  (it sends only what the chain proves not sent)"

# the three steps; each forge run sends, and each refuses in its own simulation (before sending) what the chain does not allow
draw_step_human() {  # <send rpc> <record dir> <out prefix or -> <signer args...>: 2 sends, the badges and the check
  local rpc="$1" dir="$2" out="$3" o; shift 3
  o="$out"; [ "$out" = - ] || o="$out-human.out"
  run_to "$o" forge script "$DRAW_SCRIPT" --sig 'human()' --rpc-url "$rpc" --sender "$DEPLOYER" "$@" --broadcast --slow -vv \
    || stop "human() failed (above): $DRAW_FINISH"
  draw_badges="$(python3 -c "import json,sys;print(json.load(open(sys.argv[1]))['returns']['badges']['value'])" "$dir/human-latest.json")"
  draw_check="$(python3 -c "import json,sys;print(json.load(open(sys.argv[1]))['returns']['check']['value'])" "$dir/human-latest.json")"
}
draw_step_new() {  # <send rpc> <record dir> <out prefix or -> <signer args...>: 1 send, createSubscription
  local rpc="$1" dir="$2" out="$3" o; shift 3
  o="$out"; [ "$out" = - ] || o="$out-new.out"
  run_to "$o" forge script "$DRAW_SCRIPT" --sig 'newSubscription()' --rpc-url "$rpc" --sender "$DEPLOYER" "$@" --broadcast --slow -vv \
    || stop "newSubscription() failed (above): $DRAW_FINISH"
  draw_sub="$(draw_sub_id "$dir/newSubscription-latest.json" "$DRAW_CO")" || stop "no subscription id in the receipt: $DRAW_FINISH"
  echo "ok   subscription $draw_sub created, owned by the deployer (from the receipt's log)"
}
draw_step_fund() {  # <send rpc> <record dir> <out prefix or -> <signer args...>: 2 sends, FUND_WEI in and the jar its consumer
  local rpc="$1" out="$3" o; shift 3
  o="$out"; [ "$out" = - ] || o="$out-fund.out"
  run_to "$o" forge script "$DRAW_SCRIPT" --sig 'fundSubscription(uint256)' "$draw_sub" --rpc-url "$rpc" --sender "$DEPLOYER" "$@" \
    --broadcast --slow -vv || stop "fundSubscription($draw_sub) failed (above): $DRAW_FINISH"
}

# the 5 sends, in three forge runs: human() (2), newSubscription() (1), fundSubscription(the receipt's id) (2)
draw_send() {  # <send rpc> <record dir> <out prefix or -> <signer args...>
  draw_step_human "$@"
  draw_step_new "$@"
  draw_step_fund "$@"
}

# the code at an address against this build's runtime code, byte for byte outside its immutables (set by the constructor, read back by
# the callers): prints built, none or other. The badge's artifact must be the build CRED_CODE came from
draw_code() {  # <rpc> <address> <artifact json> [creation code the artifact must hold]
  python3 - "$1" "$2" "$3" "${4:-}" "$DRAW_TRIES" "$DRAW_DELAY" <<'PY2'
import json, os, subprocess, sys, time
rpc, addr, art, creation, tries, delay = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], int(sys.argv[5]), float(sys.argv[6])
if not os.path.exists(art):
    sys.exit(f"STOP: no build artifact {art}")
a = json.load(open(art))
if creation and a["bytecode"]["object"].lower().removeprefix("0x") != creation.lower().removeprefix("0x"):
    sys.exit(f"STOP: {art} is not the build CRED_CODE came from (run forge build in its repository)")
for i in range(tries):
    p = subprocess.run(["cast", "code", addr, "--rpc-url", rpc], capture_output=True, text=True)
    if p.returncode == 0:
        break
    if i < tries - 1:
        time.sleep(delay)
else:
    sys.exit(f"STOP: the code at {addr}: no answer after {tries} tries")
live = p.stdout.strip().lower().removeprefix("0x")
if not live:
    print("none")
    sys.exit(0)
dep = a["deployedBytecode"]
built = dep["object"].lower().removeprefix("0x")
def masked(h):
    b = list(h)
    for refs in (dep.get("immutableReferences") or {}).values():
        for r in refs:
            b[2 * r["start"]: 2 * (r["start"] + r["length"])] = "0" * (2 * r["length"])
    return "".join(b)
print("built" if len(live) == len(built) and masked(live) == masked(built) else "other")
PY2
}

# step 1 proven from the chain: "done" when the badges and the check sit at the rehearsed addresses with this build's code and read what
# human() gives them, "todo" when neither has code; anything else stops
draw_human_state() {  # <rpc> <badges> <check>
  local kb kc
  kb="$(draw_code "$1" "$2" "$CRED_ARTIFACT" "$CRED_CODE")" || exit 1
  kc="$(draw_code "$1" "$3" "$CHECK_ARTIFACT")" || exit 1
  case "$kb $kc" in
    "none none") echo todo;;
    "built built")
      same "$(rread "the check's badges()" call "$3" 'badges()(address)' --rpc-url "$1")" "$2" || stop "the check at $3 reads other badges: a hand finish follows"
      [ "$(rread "the check's credType()" call "$3" 'credType()(bytes32)' --rpc-url "$1")" = "$(cast keccak access0x1.human)" ] || stop "the check at $3 reads another credential: a hand finish follows"
      same "$(rread "the check's addressBook()" call "$3" 'addressBook()(address)' --rpc-url "$1")" "$ZERO" || stop "the check at $3 reads an Address Book: a hand finish follows"
      [ "$(rread "the badge's admin" call "$2" 'hasRole(bytes32,address)(bool)' 0x0000000000000000000000000000000000000000000000000000000000000000 "$SAFE" --rpc-url "$1")" = true ] \
        || stop "the Safe is not the badges' admin at $2: a hand finish follows"
      echo done;;
    *) stop "the badges at $2: $kb, the check at $3: $kc (built = this build's code, none = no code): not the pair human() sends. Paste this output; a hand finish follows";;
  esac
}

# the deployer's nonce, latest and pending equal, through the given node
draw_nonce() {  # <rpc>
  local latest pending
  latest="$(rread "the deployer's nonce" nonce "$DEPLOYER" --rpc-url "$1")" || exit 1
  pending="$(rread "the deployer's pending nonce" nonce "$DEPLOYER" --block pending --rpc-url "$1")" || exit 1
  [ "$latest" = "$pending" ] || stop "deployer nonce is latest $latest / pending $pending: wait for the pending send, then run it again"
  echo "$latest"
}

# The end, proven from the chain (retried while the node lags): the deployer's nonce moved by exactly 5 from the rehearsed one, the
# deployer owns exactly one subscription on the coordinator since the jar, the one the receipt named, holding at least FUND_WEI, and
# the jar is its one consumer
draw_prove_end() {  # <read rpc> <rehearsed nonce>
  local i n subs id native cons why=""
  for i in $(seq 1 "$DRAW_TRIES"); do
    why=""
    n="$(rread "the deployer's nonce" nonce "$DEPLOYER" --rpc-url "$1")" || exit 1
    subs="$(draw_chain_subs "$1")" || exit 1
    read -r id native cons <<< "$subs"
    if [ "$n" != "$(($2 + 5))" ]; then why="the deployer's nonce is $n, not $(($2 + 5)) (5 sends from $2)"
    elif [ "$(echo "$subs" | grep -c .)" != 1 ]; then why="the deployer owns $(echo "$subs" | grep -c .) subscriptions since the jar, not 1"
    elif [ -n "${draw_sub:-}" ] && [ "$id" != "$draw_sub" ]; then why="the chain's subscription is $id, the receipt's $draw_sub"
    elif ! same "$cons" "$TIPJAR"; then why="the subscription's consumers are $cons, not the tip jar alone"
    elif [ "$(python3 -c "import sys;print(int(int(sys.argv[1]) >= int(sys.argv[2])))" "$native" "$FUND_WEI")" != 1 ]; then why="the subscription holds $native wei, under FUND_WEI"
    fi
    [ -z "$why" ] && break
    [ "$i" = "$DRAW_TRIES" ] || sleep "$DRAW_DELAY"
  done
  [ -z "$why" ] || stop "the draw's end is not on chain: $why. If the public node lags, $DRAW_FINISH; else a hand finish follows"
  draw_sub="$id"
  echo "ok   from the chain: 5 sends in all (nonce $2 to $n), one subscription $id of the deployer's, $native wei, the tip jar its one consumer"
}

# Finding 1: a stop part way, finished. Each step is skipped only when the chain proves it done, and sent only when the chain proves it
# not sent: the deployer's nonce must count exactly the sends proven done (2 for human, 1 for newSubscription, 2 for fundSubscription).
# Never decides from files alone, never sends a step twice; anything else stops for a hand finish.
draw_resume() {  # <send rpc> <read rpc> <record dir> <out prefix or -> <rehearsed nonce> <badges> <check> <signer args...>
  local srpc="$1" rrpc="$2" dir="$3" out="$4" n0="$5" b="$6" c="$7" s1 s2 s3 subs native cons want nonce left=""
  shift 7
  s1="$(draw_human_state "$rrpc" "$b" "$c")" || exit 1
  subs="$(draw_chain_subs "$rrpc")" || exit 1
  case "$(echo "$subs" | grep -c .)" in
    0) s2=todo; s3=todo;;
    1) s2=done; read -r draw_sub native cons <<< "$subs"
       if [ "$native" != 0 ] && same "$cons" "$TIPJAR" \
         && [ "$(python3 -c "import sys;print(int(int(sys.argv[1]) >= int(sys.argv[2])))" "$native" "$FUND_WEI")" = 1 ]; then s3=done
       elif [ "$native" = 0 ] && [ "$cons" = - ]; then s3=todo
       else stop "the deployer's subscription $draw_sub holds $native wei with consumers $cons: neither unfunded nor done. Paste this output; a hand finish follows"
       fi
       if [ -f "$dir/newSubscription-latest.json" ]; then
         [ "$(draw_sub_id "$dir/newSubscription-latest.json" "$DRAW_CO")" = "$draw_sub" ] || stop "the record's subscription is not the chain's $draw_sub: a hand finish follows"
       fi;;
    *) stop "the deployer owns $(echo "$subs" | grep -c .) subscriptions on $DRAW_CO since the jar:
$subs
Paste this output; a hand finish follows";;
  esac
  [ "$s1" = todo ] && [ "$s2" = done ] && stop "a subscription exists but the badges and the check do not: a hand finish follows"
  want="$n0"
  [ "$s1" = done ] && want=$((want + 2))
  [ "$s2" = done ] && want=$((want + 1))
  [ "$s3" = done ] && want=$((want + 2))
  nonce="$(draw_nonce "$srpc")" || exit 1
  [ "$nonce" = "$want" ] || stop "the deployer's nonce is $nonce; the steps the chain proves done (human $s1, newSubscription $s2, fundSubscription $s3) put it at $want. If a node lags, run it again in a minute; otherwise paste this output: a hand finish follows"
  echo "ok   from the chain: human() $s1, newSubscription() $s2, fundSubscription() $s3; the deployer's nonce $nonce agrees"
  [ "$s1" = todo ] && left="$left human() (2 sends: the badges, the check);"
  [ "$s2" = todo ] && left="$left newSubscription() (1 send);"
  [ "$s3" = todo ] && left="$left fundSubscription() (2 sends: $(cast from-wei "$FUND_WEI") ETH in, the tip jar its consumer);"
  if [ -n "$left" ] && [ "$out" = - ]; then
    draw_ceiling "$(draw_rehearsed gas)" live "$([ "$s3" = todo ] && echo "$FUND_WEI" || echo 0)"
    confirm "what is left of the draw:$left"
  fi
  if [ "$s1" = todo ]; then
    EXPECT_BADGES="$b" EXPECT_CHECK="$c" draw_step_human "$srpc" "$dir" "$out" "$@"
  else
    draw_badges="$b"; draw_check="$c"; echo "ok   human() is on chain: skipped"
  fi
  if [ "$s2" = todo ]; then draw_step_new "$srpc" "$dir" "$out" "$@"; else echo "ok   newSubscription() is on chain ($draw_sub): skipped"; fi
  if [ "$s3" = todo ]; then draw_step_fund "$srpc" "$dir" "$out" "$@"; else echo "ok   fundSubscription($draw_sub) is on chain: skipped"; fi
  [ -n "$left" ] || echo "ok   nothing left to send"
  draw_prove_end "$rrpc" "$n0"
}

# each of the 5 sends' gas, from the receipts in the three records; prints DRAW_GAS <total>
draw_gas() {  # <record dir>
  python3 - "$1" <<'PY2'
import json, sys
total = n = 0
for s in ("human", "newSubscription", "fundSubscription"):
    rec = json.load(open(f"{sys.argv[1]}/{s}-latest.json"))
    for t, r in zip(rec["transactions"], rec["receipts"]):
        used = int(r["gasUsed"], 16) if isinstance(r["gasUsed"], str) else int(r["gasUsed"])
        total += used; n += 1
        print(f"ok   {s:17} {(t.get('function') or t.get('contractName') or 'create')[:40]:40} used {used:>9,} gas")
print(f"ok   the draw's {n} sends used {total:,} gas")
print(f"DRAW_GAS {total} {n}")
PY2
}

# the Safe's batch from the chain's own state, through safeBatch(), as the Transaction Builder's file: 4 calls with the pot, 3 without
draw_safe_json() {  # <rpc> <badges> <check> <issuer> <subId>
  BADGES="$2" CHECK="$3" ISSUER="$4" SUB_ID="$5" forge script "$DRAW_SCRIPT" --sig 'safeBatch()' --rpc-url "$1" -vv \
    > .forge/draw-safe.out 2>&1 || { redact < .forge/draw-safe.out; stop "safeBatch() refused (above)"; }
  python3 - .forge/draw-safe.out "$DRAW_SAFE_JSON" "$ID" "$POT" <<'PY2'
import json, re, sys, time
out, path, cid, pot = sys.argv[1:5]
text = open(out).read()
safe = re.search(r"^\s*SAFE (0x[0-9a-fA-F]{40})", text, re.M).group(1)
n = int(re.search(r"^\s*CALLS (\d+)", text, re.M).group(1))
calls = re.findall(r"^\s*CALL (\d+) (0x[0-9a-fA-F]{40}) (\d+) (0x[0-9a-fA-F]*)", text, re.M)
want = 3 if int(pot, 16) == 0 else 4
if n != want or [c[0] for c in calls] != [str(i) for i in range(want)]:
    sys.exit(f"STOP: safeBatch printed {len(calls)} calls (CALLS {n}), not {want} in order")
json.dump({"version": "1.0", "chainId": cid, "createdAt": int(time.time() * 1000),
           "meta": {"name": "Mandate draw: issuer, human check, subscription" + (", the pot's check" if want == 4 else ""), "description":
                    "grantRole(ISSUER_ROLE, the KMS issuer) on the badges; setHuman(the check) and setSubscription(id, true) on the tip jar"
                    + ("; setHuman(the check) on the pot" if want == 4 else ""),
                    "txBuilderVersion": "1.18.0", "createdFromSafeAddress": safe, "createdFromOwnerAddress": "", "checksum": ""},
           "transactions": [{"to": to, "value": v, "data": d, "contractMethod": None, "contractInputsValues": None} for _, to, v, d in calls]},
          open(path, "w"), indent=2)
print(f"ok   the Safe's batch ({safe}): {want} calls written to {path}")
PY2
  rm -f .forge/draw-safe.out
}

draw_rehearsed() { python3 -c "import json,sys;print(json.load(open(sys.argv[1])).get(sys.argv[2], ''))" "$DRAW_REHEARSED" "$1"; }

HUMAN_PKG="${HUMAN_PKG:-$HOME/Desktop/claude/fleet/packages/@access0x1/human}"
DRAW_PROBE_SUBJECT=0x50000000000000000000000000000000000000bb  # a stand-in wallet the real key's voucher is for, on the fork only

# setHuman is once for ever (TipJar and HumanRebate: HumanAlreadySet): the Safe naming the check again is refused. Asked by eth_call
# from the Safe's address, as script/unichain-sepolia.sh does for the pot (a broadcast from the Safe would need the Safe to hold gas)
draw_once_on_fork() {  # <target: the jar or the pot> <check> <what>
  local out want
  want="$(cast sig 'HumanAlreadySet()')"
  if out="$(cast call "$1" 'setHuman(address)' "$2" --from "$SAFE" --rpc-url "$local_rpc" 2>&1)"; then
    stop "a second setHuman on $3 went through on the fork"
  fi
  case "$out" in *"$want"*) echo "ok   a second setHuman on $3 is refused (HumanAlreadySet, $want), even naming the same check";;
    *) stop "a second setHuman on $3 failed for another reason: $out";; esac
}

# G-D1's "a KMS voucher for chain 1 mints one badge": the server's own code (issueBadge with the real KMS key, World's answer stood in
# by a fork-only nullifier, fleet scripts/human-probe/probe-voucher.ts) signs a voucher for Ethereum's badges (EIP-712 chainId 1); a fork
# wallet sends the claim it returns and then counts as human for <counter> (the jar for the draw, the pot for the human stage); the
# same voucher again is refused
draw_kms_probe_on_fork() {  # <badges> [counter, default the tip jar] [its name]
  local now out data nullifier counter="${2:-$TIPJAR}" what="${3:-the jar}"
  [ -d "$HUMAN_PKG/node_modules/@aws-sdk/client-kms" ] || stop "the human package at $HUMAN_PKG has no node_modules (npm ci there)"
  [ -f "$HUMAN_PKG/../../../scripts/human-probe/probe-voucher.ts" ] || stop "no fleet scripts/human-probe beside $HUMAN_PKG"
  now="$(cast block latest --field timestamp --rpc-url "$local_rpc")"
  nullifier="$(cast keccak "fork only: the KMS probe's nullifier")"
  out="$(cd "$HUMAN_PKG/../../.." && AWS_REGION=us-east-1 ISSUER_KMS_KEY_ID="$ISSUER_KMS_KEY_ID" ISSUER_ADDRESS="$ISSUER" \
    node --experimental-strip-types --no-warnings --import ./scripts/human-probe/ts-ext.mjs scripts/human-probe/probe-voucher.ts \
    "$1" 1 "$DRAW_PROBE_SUBJECT" "$nullifier" "$now" "$(cast keccak access0x1.human)")" \
    || stop "the server's code did not sign a voucher for chain 1 with the KMS key"
  data="$(echo "$out" | python3 -c 'import json,sys;print(json.load(sys.stdin)["data"])')"
  [ "$(cast call "$counter" 'isHuman(address)(bool)' "$DRAW_PROBE_SUBJECT" --rpc-url "$local_rpc")" = false ] || stop "the probe wallet counts before claiming"
  cast rpc anvil_setBalance "$DRAW_PROBE_SUBJECT" 0x2386F26FC10000 --rpc-url "$local_rpc" >/dev/null   # 0.01 ETH, on the fork only
  cast send "$1" "$data" --from "$DRAW_PROBE_SUBJECT" --unlocked --rpc-url "$local_rpc" >/dev/null || stop "the fork refused the real key's voucher"
  [ "$(cast call "$counter" 'isHuman(address)(bool)' "$DRAW_PROBE_SUBJECT" --rpc-url "$local_rpc")" = true ] || stop "a badge from the real key's voucher does not count for $what"
  if cast send "$1" "$data" --from "$DRAW_PROBE_SUBJECT" --unlocked --rpc-url "$local_rpc" >/dev/null 2>&1; then stop "the real key's voucher minted twice"; fi
  echo "ok   the server's code signed with the KMS key ($ISSUER) for chain 1; a fork wallet claimed it and counts as human for $what; the same voucher again was refused"
}

# why check draw's record no longer describes what live draw would send, or nothing when it still does; with "any-nonce" (resume draw)
# the deployer's nonce is not compared: resume proves each step from the chain instead
draw_stale() {  # [any-nonce]
  local commit n
  [ -f "$DRAW_REHEARSED" ] || { echo "no rehearsal on this machine yet"; return; }
  commit="$(draw_rehearsed commit)"
  git cat-file -e "$commit^{commit}" 2>/dev/null || { echo "the rehearsal's commit ${commit:0:7} is not in this repository"; return; }
  git diff --quiet "$commit" HEAD -- src script/EthereumDraw.s.sol script/mainnet.sh foundry.toml foundry.lock lib remappings.txt \
    || { echo "the draw's files changed since the rehearsal at ${commit:0:7}"; return; }
  [ "$(git -C "$ACCESS0X1_REPO" rev-parse HEAD)" = "$(draw_rehearsed access0x1Commit)" ] || { echo "the badge's repository moved since the rehearsal"; return; }
  [ "$(cast keccak "$CRED_CODE")" = "$(draw_rehearsed credCodeHash)" ] || { echo "the badge's creation code is not the rehearsed one"; return; }
  same "$ISSUER" "$(draw_rehearsed issuer)" || { echo "the issuer is $ISSUER, the rehearsal's $(draw_rehearsed issuer)"; return; }
  [ "$FUND_WEI" = "$(draw_rehearsed fundWei)" ] || { echo "FUND_WEI is $FUND_WEI, the rehearsal funded $(draw_rehearsed fundWei)"; return; }
  same "$POT" "$(draw_rehearsed pot)" || { echo "the pot is $POT, the rehearsal's $(draw_rehearsed pot)"; return; }
  [ "${1:-}" = any-nonce ] && return
  n="$(nonce_now)" || { echo "the deployer has a send pending"; return; }
  [ "$n" = "$(draw_rehearsed nonce)" ] || echo "the deployer's nonce is $n, the rehearsal ran at $(draw_rehearsed nonce)"
}

# the most the sends may cost: their fork gas at twice the live gas price, plus what goes into the subscription (read on the public node)
draw_ceiling() {  # <gas> <check|live> [wei into the subscription, default FUND_WEI]
  local wei price need fund="${3:-$FUND_WEI}"
  wei="$(rread "the deployer's balance" balance "$DEPLOYER" --rpc-url "$READ_RPC")" || stop "the deployer's balance could not be read"
  price="$(rread "the gas price" gas-price --rpc-url "$READ_RPC")" || stop "the gas price could not be read"
  need="$(python3 -c "print($1 * $price * 2 + $fund)")"
  draw_need="$need"; draw_price="$price"
  echo "ok   deployer holds $(cast from-wei "$wei") ETH; the sends may cost up to $(cast from-wei "$need") ETH ($1 gas at twice $(cast from-wei "$price" gwei) gwei$([ "$fund" = 0 ] || echo ", plus $(cast from-wei "$fund") ETH into the subscription"))"
  [ "$(python3 -c "print(int($wei >= $need))")" = 1 ] || {
    [ "$2" = live ] && stop "the deployer holds under $(cast from-wei "$need") ETH: send ETH to $DEPLOYER on Ethereum first"
    echo "NOTE the deployer holds under that: live draw refuses until it holds it (the fork gives itself gas)"
  }
}

write_draw_rehearsed() {  # <nonce> <gas> <txs> <subId on the fork>
  python3 - "$DRAW_REHEARSED" "$1" "$2" "$3" "$4" "$(git rev-parse HEAD)" "$(git -C "$ACCESS0X1_REPO" rev-parse HEAD)" "$ISSUER" \
    "$(cast keccak "$CRED_CODE")" "$FUND_WEI" "$draw_badges" "$draw_check" "$draw_price" "$draw_need" \
    "$(rread "the head block" block-number --rpc-url "$READ_RPC")" "$POT" "$DRAW_FLOOR" <<'PY2'
import json, sys
out, nonce, gas, txs, sub, commit, acommit, issuer, codehash, fund, badges, check, price, need, block, pot, floor = sys.argv[1:18]
n = int(nonce)
json.dump({"chainId": 1, "rehearsedAtBlock": int(block), "commit": commit, "access0x1Commit": acommit, "issuer": issuer,
           "credCodeHash": codehash, "fundWei": fund, "floorWei": floor, "pot": pot, "nonce": n, "transactions": int(txs),
           "noncePlan": {"CredentialSbt": n, "HumanCheck": n + 1, "createSubscription": n + 2, "fundSubscriptionWithNative": n + 3,
                         "addConsumer": n + 4},
           "badges": badges, "check": check, "subIdOnFork": sub, "gas": int(gas), "gasPriceWei": price, "spendCeilingWei": need},
          open(out, "w"), indent=2)
print(f"ok   rehearsed at nonce {n}, commit {commit[:7]} (badge repository {acommit[:7]}): badges {badges}, check {check}, {txs} sends, ceiling {need} wei")
PY2
}

# Finding 2: the live answers into the record under "draw", each read through <read rpc> tried DRAW_TRIES times DRAW_DELAY s apart (a
# lagging node is not a failure); after the last try it STOPS naming the step and every send's hash, and writes nothing. check draw
# rehearses it against a copy of the record in .forge/ (DRAW_STATE_COPY), never the record itself
write_draw() {  # <read rpc> <record dir> <state file> <badges> <check> <subId>
  python3 - "$@" "$TIPJAR" "$DEPLOYER" "$ISSUER" "$FUND_WEI" "$DRAW_TRIES" "$DRAW_DELAY" <<'PY2'
import json, os, subprocess, sys, time
rpc, d, state_path, badges, check, sub, jar, deployer, issuer, fund, tries, delay = sys.argv[1:13]
tries, delay = int(tries), float(delay)
hashes = []
def stop(step, why):
    sys.exit((f"STOP: write_draw, {step}: {why}. Nothing was written to {state_path}. The sends: {' '.join(hashes) or 'none read'}. "
              "Once the node answers, finish it with  RPC_URL=https://rpc.flashbots.net/fast FUND_WEI=<the same> bash script/mainnet.sh "
              "ethereum resume draw  (it sends nothing that the chain proves sent, then writes this record); else paste this output: a "
              "hand finish follows").replace(rpc, "<redacted>"))
def read(step, *args):
    last = ""
    for i in range(tries):
        p = subprocess.run(["cast", *args, "--rpc-url", rpc], capture_output=True, text=True)
        if p.returncode == 0 and p.stdout.strip():
            return p.stdout.strip()
        last = ((p.stderr or "").strip().splitlines() or [""])[-1]
        if i < tries - 1:
            time.sleep(delay)
    stop(step, f"no answer after {tries} tries {delay:g} s apart ({last[:160]})")
txs = []
for s in ("human", "newSubscription", "fundSubscription"):
    path = f"{d}/{s}-latest.json"
    if not os.path.exists(path):
        stop(f"the record of {s}()", f"no {path}")
    rec = json.load(open(path))
    mined = {r["transactionHash"].lower(): r for r in rec.get("receipts", [])}
    for t in rec["transactions"]:
        h = (t.get("hash") or "").lower()
        if h in mined:
            txs.append({"hash": t["hash"], "step": s, "function": t.get("function"), "address": t.get("contractAddress")})
            hashes.append(t["hash"])
    if s == "human":
        ret = rec["returns"]
        if ret["badges"]["value"].lower() != badges.lower() or ret["check"]["value"].lower() != check.lower():
            stop("the record of human()", f"it returned {ret['badges']['value']} and {ret['check']['value']}, not {badges} and {check}")
if [t["step"] for t in txs] != ["human", "human", "newSubscription", "fundSubscription", "fundSubscription"]:
    stop("the records", f"{len(txs)} mined sends ({', '.join(t['step'] for t in txs)}), not the draw's 5 in order")
for t in txs:
    st = read(f"the receipt of {t['hash']} ({t['step']})", "receipt", t["hash"], "status")
    fr = read(f"the sender of {t['hash']} ({t['step']})", "receipt", t["hash"], "from")
    if st.split()[0].lower() not in ("1", "0x1", "true") or fr.lower() != deployer.lower():  # cast 1.8.3 prints "true"
        stop(f"the receipt of {t['hash']}", f"status {st}, from {fr}")
for a, what in ((badges, "the badges"), (check, "the check")):
    if read(f"the code at {what} {a}", "codesize", a) == "0":
        stop(f"the code at {what}", f"no code at {a}")
if read("the check's badges()", "call", check, "badges()(address)").lower() != badges.lower():
    stop("the check's badges()", "the check reads other badges")
co = read("the jar's coordinator()", "call", jar, "coordinator()(address)")
lines = read(f"getSubscription({sub})", "call", co, "getSubscription(uint256)(uint96,uint96,uint64,address,address[])", sub).splitlines()
native, owner, consumers = int(lines[1].split()[0]), lines[3].strip(), lines[4].strip().strip("[]").replace(" ", "").lower().split(",")
if owner.lower() != deployer.lower() or consumers != [jar.lower()] or native < int(fund):
    stop(f"getSubscription({sub})", f"owner {owner}, consumers {consumers}, {native} wei: not the deployer's, the jar alone, at least FUND_WEI")
state = json.load(open(state_path))
if "draw" in state:
    stop("the record", f"{state_path} already holds \"draw\"")
state["draw"] = {"badges": badges, "humanCheck": check, "subId": str(sub), "issuer": issuer, "fundWei": str(fund), "transactions": txs}
tmp = state_path + ".tmp"
with open(tmp, "w") as f:
    json.dump(state, f, indent=2)
    f.write("\n")
os.replace(tmp, state_path)
print(f"wrote {state_path}: badges {badges}, humanCheck {check}, subscription {sub}, {len(txs)} sends read back by hash; the Safe's batch is next (safe draw)")
PY2
}

# Finding 2, rehearsed on the fork: write_draw against a COPY of the record in .forge/, first through a node that never answers (it must
# stop, name the step and the hashes, and write nothing), then through the fork; the copy is compared field by field, the record untouched
draw_write_on_fork() {
  local h0
  h0="$(shasum -a 256 "$STATE" | awk '{print $1}')"
  cp "$STATE" "$DRAW_STATE_COPY"
  if ( DRAW_TRIES=2; DRAW_DELAY=0; write_draw http://127.0.0.1:9 "$DRAW_LOCAL" "$DRAW_STATE_COPY" "$draw_badges" "$draw_check" "$draw_sub" ) \
    > .forge/draw-write.out 2>&1; then
    cat .forge/draw-write.out; stop "write_draw wrote through a node that never answers"
  fi
  grep -q "STOP: write_draw, the receipt of 0x" .forge/draw-write.out && grep -q "The sends: 0x" .forge/draw-write.out \
    || { cat .forge/draw-write.out; stop "write_draw's stop does not name the step and the hashes"; }
  cmp -s "$STATE" "$DRAW_STATE_COPY" || stop "write_draw changed the copy although it stopped"
  echo "ok   write_draw through a node that never answers: stopped after 2 tries naming the step and the 5 hashes, wrote nothing"
  rm -f .forge/draw-write.out
  write_draw "$local_rpc" "$DRAW_LOCAL" "$DRAW_STATE_COPY" "$draw_badges" "$draw_check" "$draw_sub" | sed "s#$DRAW_STATE_COPY#the copy#"
  python3 - "$STATE" "$DRAW_STATE_COPY" "$DRAW_LOCAL" "$draw_badges" "$draw_check" "$draw_sub" "$ISSUER" "$FUND_WEI" <<'PY2'
import json, sys
orig_path, copy_path, d, badges, check, sub, issuer, fund = sys.argv[1:9]
orig, copy = json.load(open(orig_path)), json.load(open(copy_path))
draw = copy.pop("draw", None)
bad = []
if draw is None: sys.exit("STOP: the copy holds no \"draw\"")
if copy != orig: bad.append("write_draw changed fields besides \"draw\"")
want = {"badges": badges, "humanCheck": check, "subId": sub, "issuer": issuer, "fundWei": fund}
if set(draw) != set(want) | {"transactions"}: bad.append(f"fields {sorted(draw)}")
for k, v in want.items():
    if str(draw.get(k, "")).lower() != str(v).lower(): bad.append(f"{k} is {draw.get(k)!r}, not {v}")
sent = []
for s in ("human", "newSubscription", "fundSubscription"):
    rec = json.load(open(f"{d}/{s}-latest.json"))
    sent += [(t["hash"], s) for t in rec["transactions"]]
got = [(t["hash"], t["step"]) for t in draw.get("transactions", [])]
if got != sent or len(got) != 5: bad.append(f"transactions {got} are not the fork's 5 sends {sent}")
if bad: sys.exit("STOP: write_draw's record on the fork: " + "; ".join(bad))
print(f"ok   write_draw on the fork, into a copy of the record: badges, humanCheck, subId, issuer, fundWei and the 5 hashes field by field; nothing else changed")
PY2
  [ "$(shasum -a 256 "$STATE" | awk '{print $1}')" = "$h0" ] || stop "check draw changed $STATE"
  rm -f "$DRAW_STATE_COPY"
  echo "ok   $STATE is untouched (sha256 ${h0:0:12})"
}

# Finding 4 (G-D2 "stays refundable"), the last step of check draw: the deployer cancels the live-path subscription to itself on the fork,
# and its balance rises by exactly FUND_WEI less that send's gas (gasUsed x effectiveGasPrice from the receipt)
draw_refund_on_fork() {  # <subId>
  local before after rc
  before="$(cast balance "$DEPLOYER" --rpc-url "$local_rpc")"
  rc="$(cast send "$DRAW_CO" 'cancelSubscription(uint256,address)' "$1" "$DEPLOYER" --from "$DEPLOYER" --unlocked --rpc-url "$local_rpc" --json)" \
    || stop "the deployer could not cancel subscription $1 on the fork"
  after="$(cast balance "$DEPLOYER" --rpc-url "$local_rpc")"
  echo "$rc" | python3 -c '
import json, sys
r = json.load(sys.stdin)
before, after, fund = int(sys.argv[1]), int(sys.argv[2]), int(sys.argv[3])
if int(str(r["status"]), 0) != 1: sys.exit("STOP: cancelSubscription reverted on the fork")
fee = int(str(r["gasUsed"]), 0) * int(str(r["effectiveGasPrice"]), 0)
if after - before != fund - fee:
    sys.exit(f"STOP: the deployer got {after - before} wei back, not FUND_WEI {fund} less the cancel gas {fee}")
print(f"ok   refundable (G-D2): cancelSubscription returned {fund} wei to the deployer; its balance rose by {after - before} wei, FUND_WEI less the cancel send ({fee} wei)")
' "$before" "$after" "$FUND_WEI"
  if cast call "$DRAW_CO" 'getSubscription(uint256)(uint96,uint96,uint64,address,address[])' "$1" --rpc-url "$local_rpc" >/dev/null 2>&1; then
    stop "subscription $1 is still alive after its cancel"
  fi
}

# Finding 8: the draw read back from the chain (the public node) against the record: the jar's human(), subId(), payInNative(), the pot's
# human() and the issuer's role. Before the Safe signs, each reads zero (WAIT); anything else that differs is a MISMATCH
read_draw() {
  local d_badges d_check d_issuer d_sub v bad=0 pending=0 role
  python3 -c "import json,sys;sys.exit(0 if 'draw' in json.load(open(sys.argv[1])) else 1)" "$STATE" || stop "no draw in $STATE: live draw has not run"
  read -r d_badges d_check d_issuer d_sub <<< "$(python3 -c "import json,sys;d=json.load(open(sys.argv[1]))['draw'];print(d['badges'], d['humanCheck'], d['issuer'], d['subId'])" "$STATE")"
  TIPJAR="$(jget "$STATE" tipJar)"
  POT="$(python3 -c "import json,sys;print(json.load(open(sys.argv[1])).get('pot') or '$ZERO')" "$STATE")"
  role="$(cast keccak ISSUER_ROLE)"
  draw_is() {  # <what> <read> <want> <the zero it reads before the Safe's batch>
    if same "$2" "$3"; then echo "ok   $1: $2"
    elif same "$2" "$4"; then echo "WAIT $1: $2 (the Safe's batch is not applied yet; the record says $3)"; pending=1
    else echo "MISMATCH $1: $2, the record says $3"; bad=1; fi
  }
  v="$(rread "the jar's human()" call "$TIPJAR" 'human()(address)' --rpc-url "$READ_RPC")" || exit 1
  draw_is "the jar's human()" "$v" "$d_check" "$ZERO"
  v="$(rread "the jar's subId()" call "$TIPJAR" 'subId()(uint256)' --rpc-url "$READ_RPC")" || exit 1
  draw_is "the jar's subId()" "$(echo "$v" | awk '{print $1}')" "$d_sub" 0
  v="$(rread "the jar's payInNative()" call "$TIPJAR" 'payInNative()(bool)' --rpc-url "$READ_RPC")" || exit 1
  draw_is "the jar's payInNative()" "$v" true false
  if ! same "$POT" "$ZERO"; then
    v="$(rread "the pot's human()" call "$POT" 'human()(address)' --rpc-url "$READ_RPC")" || exit 1
    draw_is "the pot's human()" "$v" "$d_check" "$ZERO"
  fi
  v="$(rread "the issuer's role" call "$d_badges" 'hasRole(bytes32,address)(bool)' "$role" "$d_issuer" --rpc-url "$READ_RPC")" || exit 1
  draw_is "ISSUER_ROLE of $d_issuer on the badges $d_badges" "$v" true false
  [ "$bad" = 0 ] || stop "the chain disagrees with $STATE (MISMATCH above)"
  [ "$pending" = 0 ] || stop "the Safe's batch is not applied yet (WAIT above): bash script/mainnet.sh ethereum safe draw prints it"
  echo "read draw done: the jar and the pot name the check, the jar names subscription $d_sub paid in ETH, the issuer holds the role"
}

# Sourcify's own answer for one address, asked again while it is still indexing (10 tries 6 s apart): prints the match or what it said
sourcify_draw() {  # <address>
  local i s=""
  for i in $(seq 1 10); do
    s="$(curl -sS --max-time 15 "https://sourcify.dev/server/v2/contract/1/$1" 2>/dev/null \
      | python3 -c "import json,sys;d=json.load(sys.stdin);print(d.get('match') or d.get('customCode') or d.get('message') or 'none')" 2>/dev/null || echo unreachable)"
    case "$s" in exact_match|match) echo "$s"; return 0;; esac
    [ "$i" = 10 ] || sleep 6
  done
  echo "$s"; return 1
}

# the badges and the check verified on Etherscan AND on Sourcify, each from its own repository, each proven by the service's own answer
# (Finding 6); DRY=1 builds both payloads offline only. Every tool's output goes through the same redaction (no RPC URL, no key).
# <stage> is the record's key that names them ("human" or "draw"), and the mode that runs this again
verify_badge_pair() {  # <stage> [badges] [check]
  local stage="$1" badges="${2:-}" check="${3:-}" one addr where what n=0 ok=0 sok=0 s failed="" url="https://api.etherscan.io/v2/api?chainid=1"
  [ -n "$badges" ] || badges="$(python3 -c "import json;print(json.load(open('$STATE'))['$stage']['badges'])")"
  [ -n "$check" ] || check="$(python3 -c "import json;print(json.load(open('$STATE'))['$stage']['humanCheck'])")"
  if [ -z "${DRY:-}" ]; then
    local f="${ENV_FILE:-$HOME/.config/estate/etherscan.env}"
    [ -f "$f" ] || stop "no Etherscan key file at $f"
    set -a; . "$f"; set +a
    [ -n "${ETHERSCAN_API_KEY:-}" ] || stop "ETHERSCAN_API_KEY is empty in $f"
  fi
  for one in "$check|.|src/helpers/HumanCheck.sol:HumanCheck" "$badges|$ACCESS0X1_REPO|src/CredentialSbt.sol:CredentialSbt"; do
    IFS='|' read -r addr where what <<< "$one"
    n=$((n + 1))
    if [ -n "${DRY:-}" ]; then
      (cd "$where" && env -u FOUNDRY_CACHE_PATH -u FOUNDRY_BROADCAST forge verify-contract "$addr" "$what" --chain 1 --show-standard-json-input) > .forge/verify-payload.json \
        || stop "could not build the verification payload of $what"
      echo "ok   payload built for $what in $where ($(wc -c < .forge/verify-payload.json | tr -d ' ') bytes)"
      rm -f .forge/verify-payload.json
      continue
    fi
    echo "     verifying $what at $addr (from $where)"
    (cd "$where" && env -u FOUNDRY_CACHE_PATH -u FOUNDRY_BROADCAST forge verify-contract "$addr" "$what" --verifier sourcify --chain 1 --guess-constructor-args --rpc-url "$READ_RPC" \
      --watch) > .forge/verify.out 2>&1 || { redact < .forge/verify.out | tail -4 >&2; }
    (cd "$where" && env -u FOUNDRY_CACHE_PATH -u FOUNDRY_BROADCAST forge verify-contract "$addr" "$what" --verifier etherscan --verifier-url "$url" --chain 1 \
      --guess-constructor-args --rpc-url "$READ_RPC" --watch --retries 10 --delay 6) > .forge/verify.out 2>&1 \
      || { redact < .forge/verify.out | tail -4 >&2; }
    if printf 'url = "%s&module=contract&action=getsourcecode&address=%s&apikey=%s"\n' "$url" "$addr" "$ETHERSCAN_API_KEY" \
      | curl -sS --max-time 15 -K - 2>/dev/null | python3 -c 'import json,sys;r=json.load(sys.stdin).get("result");sys.exit(0 if isinstance(r,list) and r and r[0].get("SourceCode") else 1)' 2>/dev/null; then
      ok=$((ok + 1)); echo "ok   verified on Etherscan: $addr ($what)"
    else
      failed="$failed Etherscan:$addr"
    fi
    if s="$(sourcify_draw "$addr")"; then
      sok=$((sok + 1)); echo "ok   verified on Sourcify: $addr ($what, $s)"
    else
      failed="$failed Sourcify:$addr($s)"
    fi
  done
  rm -f .forge/verify.out
  [ -n "${DRY:-}" ] && { echo "ok   $n contracts would be verified for the $stage stage (Etherscan and Sourcify)"; return 0; }
  echo "verified on Etherscan $ok of $n, on Sourcify $sok of $n"
  [ "$ok" = "$n" ] && [ "$sok" = "$n" ] || stop "not verified:$failed. Nothing needs resending; finish it with:  bash script/mainnet.sh ethereum verify $stage"
}
verify_draw() { verify_badge_pair draw "$@"; }

# ------------------------------------------------------------------------------------------------------------------------------
# World ID's payback on Ethereum, on its own and before the draw (owner, 2026-11-26: "do the split, world id payback first"). Stage 1's
# pot fills from its 1,000 of 10,000 on both payout lists and names no human check, so it pays nobody back. The deployer, the Safe's one
# owner (threshold 1), sends 4 transactions in one forge run (script/EthereumHuman.s.sol human(), whose body is script/HumanStage.sol,
# the same stage Unichain Sepolia ran on 2026-11-22): CredentialSbt with the Safe as its admin, the Safe's grant of ISSUER_ROLE to the
# KMS issuer, HumanCheck, the Safe's setHuman on the pot. setHuman is once for ever. A stop part way is never run again: paste it.
HUMAN_SCRIPT=script/EthereumHuman.s.sol:EthereumHuman
HUMAN_REHEARSED=.forge/human-rehearsed.json  # what check human saw: nonce, both commits, issuer, addresses, gas, ceiling
HUMAN_DIR=broadcast/EthereumHuman.s.sol/$ID
HUMAN_LOCAL=broadcast/local/EthereumHuman.s.sol/$ID
HUMAN_STATE_COPY=.forge/human-state-copy.json  # check human's write_human writes into this copy; the real record is never touched by check

human_only() {
  [ "$ID" = 1 ] || stop "the human stage in this file is Ethereum's (Unichain Sepolia's is script/unichain-sepolia.sh)"
  [ -f "$STATE" ] || stop "no $STATE: stage 1 is not recorded"
  python3 -c "import json,sys;sys.exit(0 if json.load(open(sys.argv[1])).get('pool') else 1)" "$STATE" || stop "no pool in $STATE: stage 2 is not recorded"
}

human_rehearsed() { python3 -c "import json,sys;print(json.load(open(sys.argv[1])).get(sys.argv[2], ''))" "$HUMAN_REHEARSED" "$1"; }

# the pot, the Safe and the hook from stage 1's record, the issuer from KMS, the badge's creation code from its own repository
human_env() {
  SAFE="$(jget "$STATE" safe)"; HOOK="$(jget "$STATE" hook)"; POT="$(jget "$STATE" pot)"
  [[ "$POT" =~ ^0x[0-9a-fA-F]{40}$ ]] && ! same "$POT" "$ZERO" || stop "no pot in $STATE"
  ISSUER="$(kms_issuer)"
  [[ "$ISSUER" =~ ^0x[0-9a-fA-F]{40}$ ]] || stop "the issuer from KMS is not an address: $ISSUER"
  ! same "$ISSUER" "$DEPLOYER" && ! same "$ISSUER" "$SAFE" || stop "the issuer is the deployer or the Safe"
  CRED_CODE="$(cred_code)"
  export SAFE HOOK POT ISSUER CRED_CODE
  echo "ok   pot $POT, Safe $SAFE, hook $HOOK (from $STATE); issuer $ISSUER (from KMS)"
}

# the deployer signs the Safe's two calls in the same run: it must be the Safe's one owner, threshold 1
human_safe_one_owner() {  # <rpc>
  local owners threshold
  owners="$(rread "the Safe's owners" call "$SAFE" 'getOwners()(address[])' --rpc-url "$1")" || stop "the Safe's owners could not be read"
  threshold="$(rread "the Safe's threshold" call "$SAFE" 'getThreshold()(uint256)' --rpc-url "$1")" || stop "the Safe's threshold could not be read"
  same "$owners" "[$DEPLOYER]" && [ "$(echo "$threshold" | awk '{print $1}')" = 1 ] \
    || stop "the Safe's owners are $owners, threshold $threshold: not the deployer alone at 1 (the stage signs the Safe's calls itself)"
  echo "ok   the Safe $SAFE: the deployer its one owner, threshold 1"
}

# refuses any earlier World ID stage: the record's "human", a live send's record, a pot that names a check, code where the rehearsal
# put the badges or the check
human_none_earlier() {  # <read rpc>
  local found="" h a c
  if python3 -c "import json,sys;sys.exit(0 if 'human' in json.load(open(sys.argv[1])) else 1)" "$STATE"; then found="$found
  - $STATE holds \"human\""; fi
  [ ! -e "$HUMAN_DIR/human-latest.json" ] || found="$found
  - a live send's record: $HUMAN_DIR/human-latest.json"
  h="$(rread "the pot's human()" call "$POT" 'human()(address)' --rpc-url "$1")" || stop "the pot's human() could not be read"
  same "$h" "$ZERO" || found="$found
  - the pot already names the check $h"
  if [ -f "$HUMAN_REHEARSED" ]; then
    for a in "$(human_rehearsed badges)" "$(human_rehearsed check)"; do
      c="$(rread "the code at $a" codesize "$a" --rpc-url "$1")" || stop "the code at $a could not be read"
      [ "$c" = 0 ] || found="$found
  - code at $a, where the last rehearsal put the badges or the check"
    done
  fi
  [ -z "$found" ] || stop "World ID's stage ran before:$found
Paste this output; a hand finish follows"
  echo "ok   no earlier World ID stage: no \"human\" in $STATE, no record in $HUMAN_DIR, the pot names no check"
}

# the 4 sends in one forge run; the simulation forge runs first refuses what the chain does not allow, before anything is sent
human_send() {  # <send rpc> <record dir> <out file or -> <signer args...>
  local rpc="$1" dir="$2" out="$3"; shift 3
  run_to "$out" forge script "$HUMAN_SCRIPT" --sig 'human()' --rpc-url "$rpc" --sender "$DEPLOYER" "$@" --broadcast --slow -vv \
    || stop "human() failed (above). If anything was sent, do not run it again: paste this output; a hand finish follows"
  human_badges="$(python3 -c "import json,sys;print(json.load(open(sys.argv[1]))['returns']['badges']['value'])" "$dir/human-latest.json")"
  human_check="$(python3 -c "import json,sys;print(json.load(open(sys.argv[1]))['returns']['check']['value'])" "$dir/human-latest.json")"
}

# the end, proven from the chain (retried while the node lags): the deployer's nonce moved by exactly 4, the pot names the check, the
# check reads the badges and the World ID credential with no Address Book, the Safe is the badges' admin, the issuer holds its role
human_prove() {  # <read rpc> <nonce before> <badges> <check>
  local i n why="" role
  role="$(cast keccak ISSUER_ROLE)"
  for i in $(seq 1 "$DRAW_TRIES"); do
    why=""
    n="$(rread "the deployer's nonce" nonce "$DEPLOYER" --rpc-url "$1")" || exit 1
    if [ "$n" != "$(($2 + 4))" ]; then why="the deployer's nonce is $n, not $(($2 + 4)) (4 sends from $2)"
    elif ! same "$(rread "the pot's human()" call "$POT" 'human()(address)' --rpc-url "$1")" "$4"; then why="the pot does not name the check $4"
    elif ! same "$(rread "the check's badges()" call "$4" 'badges()(address)' --rpc-url "$1")" "$3"; then why="the check reads other badges"
    elif [ "$(rread "the check's credType()" call "$4" 'credType()(bytes32)' --rpc-url "$1")" != "$(cast keccak access0x1.human)" ]; then why="the check reads another credential"
    elif ! same "$(rread "the check's addressBook()" call "$4" 'addressBook()(address)' --rpc-url "$1")" "$ZERO"; then why="the check reads an Address Book"
    elif [ "$(rread "the badges' admin" call "$3" 'hasRole(bytes32,address)(bool)' "0x$(printf '0%.0s' $(seq 1 64))" "$SAFE" --rpc-url "$1")" != true ]; then why="the Safe is not the badges' admin"
    elif [ "$(rread "the issuer's role" call "$3" 'hasRole(bytes32,address)(bool)' "$role" "$ISSUER" --rpc-url "$1")" != true ]; then why="the issuer does not hold ISSUER_ROLE"
    elif [ "$(rread "the deployer's role" call "$3" 'hasRole(bytes32,address)(bool)' "$role" "$DEPLOYER" --rpc-url "$1")" != false ]; then why="the deployer holds ISSUER_ROLE"
    fi
    [ -z "$why" ] && break
    [ "$i" = "$DRAW_TRIES" ] || sleep "$DRAW_DELAY"
  done
  [ -z "$why" ] || stop "World ID's stage is not on chain as sent: $why. If the public node lags, run  bash script/mainnet.sh ethereum read human  in a minute; else paste this output: a hand finish follows"
  echo "ok   from the chain: 4 sends (nonce $2 to $n); the pot names the check $4, which reads the badges $3 (World ID's credential, no Address Book); the Safe is the badges' admin; the issuer $ISSUER alone holds ISSUER_ROLE"
}

# the 4 sends' gas from the receipts; prints HUMAN_GAS <total> <count>
human_gas() {  # <record dir>
  python3 - "$1/human-latest.json" <<'PY2'
import json, sys
rec = json.load(open(sys.argv[1]))
total = n = 0
for t, r in zip(rec["transactions"], rec["receipts"]):
    used = int(r["gasUsed"], 16) if isinstance(r["gasUsed"], str) else int(r["gasUsed"])
    total += used; n += 1
    print(f"ok   {(t.get('function') or t.get('contractName') or 'create')[:60]:60} used {used:>9,} gas")
print(f"ok   World ID's {n} sends used {total:,} gas")
print(f"HUMAN_GAS {total} {n}")
PY2
}

# the live answers into the record under "human", each read through <read rpc> tried DRAW_TRIES times; after the last try it STOPS naming
# the step and every send's hash, and writes nothing. check human rehearses it against a copy of the record in .forge/
write_human() {  # <read rpc> <record dir> <state file> <badges> <check>
  python3 - "$@" "$POT" "$DEPLOYER" "$ISSUER" "$DRAW_TRIES" "$DRAW_DELAY" <<'PY2'
import json, os, subprocess, sys, time
rpc, d, state_path, badges, check, pot, deployer, issuer, tries, delay = sys.argv[1:11]
tries, delay = int(tries), float(delay)
hashes = []
def stop(step, why):
    sys.exit((f"STOP: write_human, {step}: {why}. Nothing was written to {state_path}. The sends: {' '.join(hashes) or 'none read'}. "
              "Do not send again: once the node answers, bash script/mainnet.sh ethereum read human; else paste this output: a hand finish "
              "follows").replace(rpc, "<redacted>"))
def read(step, *args):
    last = ""
    for i in range(tries):
        p = subprocess.run(["cast", *args, "--rpc-url", rpc], capture_output=True, text=True)
        if p.returncode == 0 and p.stdout.strip():
            return p.stdout.strip()
        last = ((p.stderr or "").strip().splitlines() or [""])[-1]
        if i < tries - 1:
            time.sleep(delay)
    stop(step, f"no answer after {tries} tries {delay:g} s apart ({last[:160]})")
path = f"{d}/human-latest.json"
if not os.path.exists(path):
    stop("the record of human()", f"no {path}")
rec = json.load(open(path))
ret = rec["returns"]
if ret["badges"]["value"].lower() != badges.lower() or ret["check"]["value"].lower() != check.lower():
    stop("the record of human()", f"it returned {ret['badges']['value']} and {ret['check']['value']}, not {badges} and {check}")
mined = {r["transactionHash"].lower(): r for r in rec.get("receipts", [])}
txs = []
for t in rec["transactions"]:
    h = (t.get("hash") or "").lower()
    if h in mined:
        txs.append({"hash": t["hash"], "function": t.get("function"), "to": (t.get("transaction") or {}).get("to"), "address": t.get("contractAddress")})
        hashes.append(t["hash"])
if len(txs) != 4 or len(rec["transactions"]) != 4:
    stop("the record", f"{len(txs)} mined sends of {len(rec['transactions'])}, not World ID's 4")
for t in txs:
    st = read(f"the receipt of {t['hash']}", "receipt", t["hash"], "status")
    fr = read(f"the sender of {t['hash']}", "receipt", t["hash"], "from")
    if st.split()[0].lower() not in ("1", "0x1", "true") or fr.lower() != deployer.lower():  # cast 1.8.3 prints "true"
        stop(f"the receipt of {t['hash']}", f"status {st}, from {fr}")
for a, what in ((badges, "the badges"), (check, "the check")):
    if read(f"the code at {what} {a}", "codesize", a) == "0":
        stop(f"the code at {what}", f"no code at {a}")
if read("the pot's human()", "call", pot, "human()(address)").lower() != check.lower():
    stop("the pot's human()", f"the pot does not name {check}")
if read("the check's badges()", "call", check, "badges()(address)").lower() != badges.lower():
    stop("the check's badges()", "the check reads other badges")
state = json.load(open(state_path))
if "human" in state:
    stop("the record", f"{state_path} already holds \"human\"")
state["human"] = {"badges": badges, "humanCheck": check, "issuer": issuer, "transactions": txs}
tmp = state_path + ".tmp"
with open(tmp, "w") as f:
    json.dump(state, f, indent=2)
    f.write("\n")
os.replace(tmp, state_path)
print(f"wrote {state_path}: \"human\" (badges {badges}, humanCheck {check}, issuer {issuer}, {len(txs)} sends read back by hash)")
PY2
}

# write_human rehearsed on the fork into a COPY of the record: first through a node that never answers (it must stop, name the step and
# the hashes, and write nothing), then through the fork; the copy is compared field by field, the record untouched
human_write_on_fork() {
  local h0
  h0="$(shasum -a 256 "$STATE" | awk '{print $1}')"
  cp "$STATE" "$HUMAN_STATE_COPY"
  if ( DRAW_TRIES=2; DRAW_DELAY=0; write_human http://127.0.0.1:9 "$HUMAN_LOCAL" "$HUMAN_STATE_COPY" "$human_badges" "$human_check" ) \
    > .forge/human-write.out 2>&1; then
    cat .forge/human-write.out; stop "write_human wrote through a node that never answers"
  fi
  grep -q "STOP: write_human, the receipt of 0x" .forge/human-write.out && grep -q "The sends: 0x" .forge/human-write.out \
    || { cat .forge/human-write.out; stop "write_human's stop does not name the step and the hashes"; }
  cmp -s "$STATE" "$HUMAN_STATE_COPY" || stop "write_human changed the copy although it stopped"
  echo "ok   write_human through a node that never answers: stopped after 2 tries naming the step and the 4 hashes, wrote nothing"
  rm -f .forge/human-write.out
  write_human "$local_rpc" "$HUMAN_LOCAL" "$HUMAN_STATE_COPY" "$human_badges" "$human_check" | sed "s#$HUMAN_STATE_COPY#the copy#"
  python3 - "$STATE" "$HUMAN_STATE_COPY" "$HUMAN_LOCAL/human-latest.json" "$human_badges" "$human_check" "$ISSUER" <<'PY2'
import json, sys
orig_path, copy_path, rec_path, badges, check, issuer = sys.argv[1:7]
orig, copy = json.load(open(orig_path)), json.load(open(copy_path))
h = copy.pop("human", None)
bad = []
if h is None: sys.exit("STOP: the copy holds no \"human\"")
if copy != orig: bad.append("write_human changed fields besides \"human\"")
want = {"badges": badges, "humanCheck": check, "issuer": issuer}
if set(h) != set(want) | {"transactions"}: bad.append(f"fields {sorted(h)}")
for k, v in want.items():
    if str(h.get(k, "")).lower() != v.lower(): bad.append(f"{k} is {h.get(k)!r}, not {v}")
sent = [t["hash"] for t in json.load(open(rec_path))["transactions"]]
got = [t["hash"] for t in h.get("transactions", [])]
if got != sent or len(got) != 4: bad.append(f"transactions {got} are not the fork's 4 sends {sent}")
if bad: sys.exit("STOP: write_human's record on the fork: " + "; ".join(bad))
print("ok   write_human on the fork, into a copy of the record: badges, humanCheck, issuer and the 4 hashes field by field; nothing else changed")
PY2
  [ "$(shasum -a 256 "$STATE" | awk '{print $1}')" = "$h0" ] || stop "check human changed $STATE"
  rm -f "$HUMAN_STATE_COPY"
  echo "ok   $STATE is untouched (sha256 ${h0:0:12})"
}

write_human_rehearsed() {  # <nonce> <gas>
  python3 - "$HUMAN_REHEARSED" "$1" "$2" "$(git rev-parse HEAD)" "$(git -C "$ACCESS0X1_REPO" rev-parse HEAD)" "$ISSUER" \
    "$(cast keccak "$CRED_CODE")" "$human_badges" "$human_check" "$draw_price" "$draw_need" \
    "$(rread "the head block" block-number --rpc-url "$READ_RPC")" "$POT" <<'PY2'
import json, sys
out, nonce, gas, commit, acommit, issuer, codehash, badges, check, price, need, block, pot = sys.argv[1:14]
n = int(nonce)
json.dump({"chainId": 1, "rehearsedAtBlock": int(block), "commit": commit, "access0x1Commit": acommit, "issuer": issuer,
           "credCodeHash": codehash, "pot": pot, "nonce": n, "transactions": 4,
           "noncePlan": {"CredentialSbt": n, "Safe: grantRole(ISSUER_ROLE, issuer)": n + 1, "HumanCheck": n + 2,
                         "Safe: pot.setHuman(check)": n + 3},
           "badges": badges, "check": check, "gas": int(gas), "gasPriceWei": price, "spendCeilingWei": need},
          open(out, "w"), indent=2)
print(f"ok   rehearsed at nonce {n}, commit {commit[:7]} (badge repository {acommit[:7]}): badges {badges}, check {check}, 4 sends, ceiling {need} wei")
PY2
}

# why check human's record no longer describes what live human would send, or nothing when it still does
human_stale() {
  local commit n
  [ -f "$HUMAN_REHEARSED" ] || { echo "no rehearsal on this machine yet"; return; }
  commit="$(human_rehearsed commit)"
  git cat-file -e "$commit^{commit}" 2>/dev/null || { echo "the rehearsal's commit ${commit:0:7} is not in this repository"; return; }
  git diff --quiet "$commit" HEAD -- src script/EthereumHuman.s.sol script/HumanStage.sol script/MainnetKit.s.sol script/utils script/mainnet.sh \
    foundry.toml foundry.lock lib remappings.txt || { echo "the human stage's files changed since the rehearsal at ${commit:0:7}"; return; }
  [ "$(git -C "$ACCESS0X1_REPO" rev-parse HEAD)" = "$(human_rehearsed access0x1Commit)" ] || { echo "the badge's repository moved since the rehearsal"; return; }
  [ "$(cast keccak "$CRED_CODE")" = "$(human_rehearsed credCodeHash)" ] || { echo "the badge's creation code is not the rehearsed one"; return; }
  same "$ISSUER" "$(human_rehearsed issuer)" || { echo "the issuer is $ISSUER, the rehearsal's $(human_rehearsed issuer)"; return; }
  same "$POT" "$(human_rehearsed pot)" || { echo "the pot is $POT, the rehearsal's $(human_rehearsed pot)"; return; }
  n="$(nonce_now)" || { echo "the deployer has a send pending"; return; }
  [ "$n" = "$(human_rehearsed nonce)" ] || echo "the deployer's nonce is $n, the rehearsal ran at $(human_rehearsed nonce)"
}

# the stage read back from the chain (the public node) against the record: the pot's check, the check's badges, the issuer's role
read_human() {
  local badges check issuer v bad=0 role
  python3 -c "import json,sys;sys.exit(0 if 'human' in json.load(open(sys.argv[1])) else 1)" "$STATE" || stop "no \"human\" in $STATE: live human has not run"
  read -r badges check issuer <<< "$(python3 -c "import json,sys;h=json.load(open(sys.argv[1]))['human'];print(h['badges'], h['humanCheck'], h['issuer'])" "$STATE")"
  POT="$(jget "$STATE" pot)"; SAFE="$(jget "$STATE" safe)"
  role="$(cast keccak ISSUER_ROLE)"
  human_is() {  # <what> <read> <want>
    if same "$2" "$3"; then echo "ok   $1: $2"; else echo "MISMATCH $1: $2, the record says $3"; bad=1; fi
  }
  v="$(rread "the pot's human()" call "$POT" 'human()(address)' --rpc-url "$READ_RPC")" || exit 1
  human_is "the pot's human()" "$v" "$check"
  v="$(rread "the check's badges()" call "$check" 'badges()(address)' --rpc-url "$READ_RPC")" || exit 1
  human_is "the check's badges()" "$v" "$badges"
  v="$(rread "the issuer's role" call "$badges" 'hasRole(bytes32,address)(bool)' "$role" "$issuer" --rpc-url "$READ_RPC")" || exit 1
  human_is "ISSUER_ROLE of $issuer on the badges" "$v" true
  v="$(rread "the badges' admin" call "$badges" 'hasRole(bytes32,address)(bool)' "0x$(printf '0%.0s' $(seq 1 64))" "$SAFE" --rpc-url "$READ_RPC")" || exit 1
  human_is "the Safe $SAFE is the badges' admin" "$v" true
  v="$(rread "the deployer counts" call "$POT" 'isHuman(address)(bool)' "$DEPLOYER" --rpc-url "$READ_RPC")" || exit 1
  human_is "the deployer counts as human for the pot (no badge)" "$v" false
  [ "$bad" = 0 ] || stop "the chain disagrees with $STATE (MISMATCH above)"
  echo "read human done: the pot pays World ID badge holders back; badges $badges, check $check, issuer $issuer"
}

case "${1:-}" in
  check)
    if [ "${REHEARSE_UNCOMMITTED:-}" = 1 ]; then
      NO_PIN=1
      echo "note REHEARSE_UNCOMMITTED=1: rehearsing the tree on disk ($(git status --porcelain -- src script | wc -l | tr -d ' ') paths uncommitted); the pin it writes is marked uncommitted (stale for every live stage)"
    else
      clean
    fi
    forge build >/dev/null
    on_chain "$RPC"
    case "${2:-kit}" in
      kit)
        n="$(nonce_now)"
        echo "ok   chain $ID ($CHAIN), deployer $DEPLOYER nonce $n (latest and pending)"
        mark=".forge/analyze-ok-$(git rev-parse HEAD)"
        if [ -f "$mark" ]; then
          echo "ok   the analysis gate passed at this commit already"
        else
          bash script/analyze.sh > .forge/mn-analyze.out 2>&1 || { tail -40 .forge/mn-analyze.out; stop "the analysis gate is not clean"; }
          rm -f .forge/mn-analyze.out; touch "$mark"
          echo "ok   the analysis gate is clean"
        fi
        fork_up
        kit_on_fork
        node_gas kit > .forge/mn-gas.out || { cat .forge/mn-gas.out; stop "a stage-1 transaction's limit is too tight"; }
        grep -v '^GAS_TOTAL' .forge/mn-gas.out
        gas="$(awk '$1=="GAS_TOTAL"{print $2}' .forge/mn-gas.out)"; rm -f .forge/mn-gas.out
        [ -n "$gas" ] || stop "no gas total from the fork"
        ceiling "$gas" check
        read_back "$local_rpc" "$fork_safe" "$fork_source" "$fork_hook" "$fork_stats" "$fork_pot" "$fork_tipjar" "$fork_floor"
        python3 script/utils/explorer_verify.py json "$LOCAL_DIR/kit-latest.json" "$ID" > .forge/mn-explorer.out 2>&1 \
          || { cat .forge/mn-explorer.out; stop "the $EXPLORER files for stage 1 could not be built from the fork's record"; }
        echo "ok   $EXPLORER's files for every stage-1 contract build from the fork's record (constructor arguments = the bytes sent)"
        rm -rf .forge/mn-explorer.out ".forge/verify-json/$ID"
        python3 script/utils/explorer_verify.py free "$MANAGER" "$ID" || stop "verification on $EXPLORER is not free on $CHAIN today (above)"
        # every contract CREATE3 made (forge's record shows them as calls to CreateX), by the stage's own manifest
        extras="$(python3 script/utils/explorer_verify.py manifest "$LOCAL_DIR/kit-latest.json" "$ID" | python3 -c "import json,sys;print(' '.join(c['name'] + '=' + c['address'] for c in json.load(sys.stdin)['contracts']))")" \
          || stop "the fork's stage named no contracts in its manifest"
        # shellcheck disable=SC2086  # one Name=address word each
        python3 script/utils/code_match.py "$LOCAL_DIR/kit-latest.json" "$local_rpc" $extras > .forge/mn-code.json \
          || stop "the fork's code is not this commit's build"
        if [ -n "${NO_PIN:-}" ]; then
          write_pin "$gas"
          echo "check done: stage 1 passes on a fork of $CHAIN from nonce $n; the hook at its one address $fork_hook. The pin is marked uncommitted: commit, and live kit rehearses again first"
        else
          write_pin "$gas"
          echo "check done: stage 1 passes on a fork of $CHAIN from nonce $n; the hook at its one address $fork_hook. Commit $PIN; the live kit sends $kit_txs transactions"
        fi
        ;;
      pool)
        [ "$CHAIN" = arc ] && stop "a local copy of Arc refuses every token transfer (measured 2026-10-12): Arc's pool is rehearsed on Arc's test network (plan 08 part Q, G-MN3)"
        envs="$(split_env check)" || exit 1; eval "$envs"
        seeds check
        fork_up
        # the live kit is the start only when it is this tree's build: a kit sent from older src (Ethereum's 2026-11-24 kit, before the
        # fix round) is replaced by a new one, so stage 1 runs on the fork first
        live_kit=0
        if [ -f "$STATE" ]; then
          kc="$(jget "$STATE" commit)"
          git cat-file -e "$kc^{commit}" 2>/dev/null && git diff --quiet "$kc" -- src && same "$(jget "$STATE" hook)" "$ONE_HOOK" && live_kit=1
          [ "$live_kit" = 1 ] || echo "note the live kit in $STATE (hook $(jget "$STATE" hook), built from $kc) is not this tree's kit at the one address $ONE_HOOK: stage 1 runs on the fork first"
        fi
        if [ "$live_kit" = 1 ]; then
          hook="$(jget "$STATE" hook)"; pot="$(jget "$STATE" pot)"
          tipjar="$(jget "$STATE" tipJar)"; floor="$(jget "$STATE" floor)"; stats="$(jget "$STATE" stats)"
          source="$(jget "$STATE" source)"; safe="$(jget "$STATE" safe)"
          echo "ok   the live kit is on chain: the fork starts from it"
        else
          echo "note stage 1 is not on chain yet: the fork runs it first"
          kit_on_fork
          hook="$fork_hook"; pot="$fork_pot"; tipjar="$fork_tipjar"; floor="$fork_floor"; stats="$fork_stats"
          source="$fork_source"; safe="$fork_safe"
        fi
        export POT="$pot"
        fresh_feeds "$hook"
        seed_plan "$local_rpc" "$hook"
        fund_on_fork
        holdings "$local_rpc"
        pool_on_fork "$hook"
        pages_on_fork "$hook" "$pot" "$tipjar" "$floor" "$stats" "$source" "$safe"
        # the read-back live pool ends by (bash script/mainnet.sh <chain> read), against the fork's kit and pool
        read_back "$local_rpc" "$safe" "$source" "$hook" "$stats" "$pot" "$tipjar" "$floor" "$pool_id"
        pages_ran=", the pages' own reads"
        echo "check pool done: stage 2 (open and first deposit in one run), a swap each way through the pool${pages_note:-$pages_ran} and the read-back pass on a fork of $CHAIN"
        ;;
      draw)
        draw_only
        clean script/EthereumDraw.s.sol
        clean_access0x1
        on_chain "$READ_RPC"
        draw_env
        draw_none_earlier "$READ_RPC"
        draw_untouched "$READ_RPC"
        draw_floor
        n="$(nonce_now)"
        echo "ok   chain 1 (ethereum), deployer $DEPLOYER nonce $n (latest and pending)"
        fork_up
        trap 'kill $apid 2>/dev/null || true; rm -rf broadcast/local/MainnetKit.s.sol broadcast/local/EthereumDraw.s.sol .forge/cache/local "$DRAW_STATE_COPY"' EXIT
        DRAW_SCAN_FROM="$fork_block"
        # every fork run of the sends starts from this one state (anvil: a revert drops the snapshot, so a new one is taken each time)
        snap="$(cast rpc evm_snapshot --rpc-url "$local_rpc" | tr -d '"')"
        fork_again() {
          [ "$(cast rpc evm_revert "$snap" --rpc-url "$local_rpc")" = true ] || stop "the fork did not go back to its first state"
          snap="$(cast rpc evm_snapshot --rpc-url "$local_rpc" | tr -d '"')"
          rm -rf "$DRAW_LOCAL"
          [ "$(cast nonce "$DEPLOYER" --rpc-url "$local_rpc")" = "$n" ] || stop "the fork's deployer nonce is not $n after going back"
        }
        # 1. one whole day, simulated on the fork (time moves): the 5 sends, the Safe's batch impersonated (4 calls: the pot too), two
        #    badge holders, a stranger refused, a tip, close, the coordinator's word, the winner's claim
        FORK=true forge script "$DRAW_SCRIPT" --sig 'rehearseDraw()' --rpc-url "$local_rpc" --sender "$DEPLOYER" -vv \
          > .forge/draw-rehearse.out 2>&1 || { cat .forge/draw-rehearse.out; stop "the draw rehearsal failed on the fork"; }
        grep -E "REHEARSED:" .forge/draw-rehearse.out
        grep -q "REHEARSED: the draw" .forge/draw-rehearse.out || stop "the draw rehearsal did not finish"
        sim_badges="$(awk '/REHEARSED: badges/{print $NF}' .forge/draw-rehearse.out)"
        sim_check="$(awk '/REHEARSED: check/{print $NF}' .forge/draw-rehearse.out)"
        rm -f .forge/draw-rehearse.out
        # 2. a live draw that stops part way, finished by resume draw's own steps (Finding 1), each run from the fork's first state:
        #    A stops after human(), B after newSubscription(); each must end with 5 sends in all and one subscription, and a resume
        #    with everything on chain must send nothing
        fork_again
        EXPECT_BADGES="$sim_badges" EXPECT_CHECK="$sim_check" draw_step_human "$local_rpc" "$DRAW_LOCAL" .forge/draw-a --unlocked
        echo "note fork run A: stopped after human() (2 sends); resume draw finishes it"
        draw_resume "$local_rpc" "$local_rpc" "$DRAW_LOCAL" .forge/draw-a "$n" "$sim_badges" "$sim_check" --unlocked
        fork_again
        EXPECT_BADGES="$sim_badges" EXPECT_CHECK="$sim_check" draw_step_human "$local_rpc" "$DRAW_LOCAL" .forge/draw-b --unlocked
        draw_step_new "$local_rpc" "$DRAW_LOCAL" .forge/draw-b --unlocked
        echo "note fork run B: stopped after newSubscription() (3 sends); resume draw finishes it"
        draw_resume "$local_rpc" "$local_rpc" "$DRAW_LOCAL" .forge/draw-b "$n" "$sim_badges" "$sim_check" --unlocked
        echo "note fork run B again: resume draw with all 5 on chain"
        draw_resume "$local_rpc" "$local_rpc" "$DRAW_LOCAL" .forge/draw-b "$n" "$sim_badges" "$sim_check" --unlocked
        rm -f .forge/draw-a-*.out .forge/draw-b-*.out
        fork_again
        # 3. the live path itself, broadcast on the fork exactly as live draw sends it (the id from the receipt, not the simulation)
        EXPECT_BADGES="$sim_badges" EXPECT_CHECK="$sim_check" draw_send "$local_rpc" "$DRAW_LOCAL" .forge/draw-fork --unlocked
        rm -f .forge/draw-fork-*.out
        same "$draw_badges" "$sim_badges" && same "$draw_check" "$sim_check" \
          || stop "the sends put the badges at $draw_badges and the check at $draw_check, the rehearsal at $sim_badges and $sim_check"
        draw_prove_end "$local_rpc" "$n"
        draw_gas "$DRAW_LOCAL" > .forge/draw-gas.out || { cat .forge/draw-gas.out; stop "no gas from the fork's receipts"; }
        grep -v '^DRAW_GAS' .forge/draw-gas.out
        read -r gas txs <<< "$(awk '$1=="DRAW_GAS"{print $2, $3}' .forge/draw-gas.out)"; rm -f .forge/draw-gas.out
        [ "$txs" = 5 ] || stop "the fork's records hold $txs sends, not 5"
        # 4. the Safe's batch: the very file safe draw prints, each call sent from the Safe's address on the fork
        draw_safe_json "$local_rpc" "$draw_badges" "$draw_check" "$ISSUER" "$draw_sub"
        cast rpc anvil_setBalance "$SAFE" 0xDE0B6B3A7640000 --rpc-url "$local_rpc" >/dev/null   # 1 ETH of gas, on the fork only
        while read -r to data; do
          cast send "$to" "$data" --from "$SAFE" --unlocked --rpc-url "$local_rpc" >/dev/null || stop "the Safe's call to $to failed on the fork"
        done < <(python3 -c "import json,sys;[print(t['to'], t['data']) for t in json.load(open(sys.argv[1]))['transactions']]" "$DRAW_SAFE_JSON")
        same "$(cast call "$TIPJAR" 'human()(address)' --rpc-url "$local_rpc")" "$draw_check" || stop "after the batch the jar does not name the check"
        [ "$(cast call "$TIPJAR" 'subId()(uint256)' --rpc-url "$local_rpc" | awk '{print $1}')" = "$draw_sub" ] || stop "after the batch the jar does not name the subscription"
        [ "$(cast call "$TIPJAR" 'payInNative()(bool)' --rpc-url "$local_rpc")" = true ] || stop "after the batch the jar does not pay in ETH"
        [ "$(cast call "$draw_badges" 'hasRole(bytes32,address)(bool)' "$(cast keccak ISSUER_ROLE)" "$ISSUER" --rpc-url "$local_rpc")" = true ] \
          || stop "after the batch the issuer does not hold ISSUER_ROLE"
        if ! same "$POT" "$ZERO"; then
          same "$(cast call "$POT" 'human()(address)' --rpc-url "$local_rpc")" "$draw_check" || stop "after the batch the pot does not name the check"
          echo "ok   the Safe's batch file (4 calls), sent from the Safe on the fork: the jar and the pot name the check, the jar names subscription $draw_sub (in ETH), the issuer holds the role"
        else
          echo "ok   the Safe's batch file (3 calls, no pot), sent from the Safe on the fork: the jar names the check and subscription $draw_sub (in ETH), the issuer holds the role"
        fi
        draw_once_on_fork "$TIPJAR" "$draw_check" "the tip jar"
        if ! same "$POT" "$ZERO"; then draw_once_on_fork "$POT" "$draw_check" "the pot"; fi
        draw_kms_probe_on_fork "$draw_badges"
        # 5. the record live draw writes, written here into a copy (Finding 2)
        draw_write_on_fork
        DRY=1 verify_draw "$draw_badges" "$draw_check"
        draw_ceiling "$gas" check
        # 6. last on the fork: the subscription's ETH comes back to the deployer (Finding 4, G-D2 "stays refundable")
        draw_refund_on_fork "$draw_sub"
        write_draw_rehearsed "$n" "$gas" "$txs" "$draw_sub"
        rm -f "$DRAW_SAFE_JSON"
        echo "check draw done: the draw passes on a fork of Ethereum from nonce $n. live draw sends 5 transactions from nonce $n"
        ;;
      human)
        human_only
        clean script/EthereumHuman.s.sol script/HumanStage.sol
        clean_access0x1
        on_chain "$READ_RPC"
        human_env
        human_none_earlier "$READ_RPC"
        human_safe_one_owner "$READ_RPC"
        n="$(nonce_now)"
        echo "ok   chain 1 (ethereum), deployer $DEPLOYER nonce $n (latest and pending)"
        fork_up
        trap 'kill $apid 2>/dev/null || true; rm -rf broadcast/local/MainnetKit.s.sol broadcast/local/EthereumHuman.s.sol .forge/cache/local "$HUMAN_STATE_COPY"' EXIT
        # 1. the 4 sends, broadcast on the fork exactly as live human sends them, each at the address its nonce gives
        want_badges="$(cast compute-address "$DEPLOYER" --nonce "$n" | awk '{print $NF}')"
        want_check="$(cast compute-address "$DEPLOYER" --nonce "$((n + 2))" | awk '{print $NF}')"
        EXPECT_BADGES="$want_badges" EXPECT_CHECK="$want_check" human_send "$local_rpc" "$HUMAN_LOCAL" .forge/human-fork.out --unlocked
        grep -E "^ *(BADGES|CHECK) " .forge/human-fork.out || true
        rm -f .forge/human-fork.out
        same "$human_badges" "$want_badges" && same "$human_check" "$want_check" \
          || stop "the sends put the badges at $human_badges and the check at $human_check, the nonces give $want_badges and $want_check"
        human_prove "$local_rpc" "$n" "$human_badges" "$human_check"
        human_gas "$HUMAN_LOCAL" > .forge/human-gas.out || { cat .forge/human-gas.out; stop "no gas from the fork's receipts"; }
        grep -v '^HUMAN_GAS' .forge/human-gas.out
        read -r gas txs <<< "$(awk '$1=="HUMAN_GAS"{print $2, $3}' .forge/human-gas.out)"; rm -f .forge/human-gas.out
        [ "$txs" = 4 ] || stop "the fork's record holds $txs sends, not 4"
        # 2. once and for ever; a voucher the server signs with the real KMS key mints a badge that counts for the pot
        draw_once_on_fork "$POT" "$human_check" "the pot"
        draw_kms_probe_on_fork "$human_badges" "$POT" "the pot"
        # 3. the payback itself on the live pool: a stand-in provider joins it beside what it holds, a stranger swaps and the pot fills
        #    from both lists, a badge holder is paid back from the pot, the stranger is not, refused and replayed vouchers fail
        fund_stranger
        HOOK="$HOOK" forge script "$SCRIPT" --sig 'joinAny()' --rpc-url "$local_rpc" --sender "$STRANGER" --unlocked --broadcast --slow -vv \
          > .forge/human-join.out 2>&1 || { cat .forge/human-join.out; stop "the stand-in provider could not join the pool on the fork"; }
        grep -A1 JOINED .forge/human-join.out || true
        rm -f .forge/human-join.out
        FORK=true BADGES="$human_badges" CHECK="$human_check" STRANGER="$STRANGER" forge script "$HUMAN_SCRIPT" --sig 'rehearseHuman()' \
          --rpc-url "$local_rpc" --sender "$DEPLOYER" --unlocked --broadcast --slow -vv > .forge/human-rehearse.out 2>&1 \
          || { cat .forge/human-rehearse.out; stop "the payback rehearsal failed on the fork"; }
        grep -E "POT_HELD|REBATE_PAID|REHEARSED:" .forge/human-rehearse.out
        grep -q "REHEARSED:" .forge/human-rehearse.out || stop "the payback rehearsal did not finish"
        rm -f .forge/human-rehearse.out
        # 4. the record live human writes, written here into a copy; the verification payloads; the ceiling
        human_write_on_fork
        DRY=1 verify_badge_pair human "$human_badges" "$human_check"
        draw_ceiling "$gas" check 0
        write_human_rehearsed "$n" "$gas"
        echo "check human done: World ID's payback passes on a fork of Ethereum from nonce $n. live human sends 4 transactions from nonce $n"
        ;;
      *) stop "check | check pool | check human | check draw";;
    esac
    ;;
  live)
    [ "${2:-}" = kit ] || [ -f "$PIN" ] || stop "no $PIN: stage 1 has not been rehearsed on this machine"
    case "${2:-}" in
      kit)
        clean "$PIN"
        on_chain "$RPC"
        [ ! -f "$STATE" ] || stop "$STATE exists: stage 1 was sent already"
        # a stale pin is rehearsed again here, on a fork of the live head (it sends nothing), and committed; the live stage goes on
        # only from a fresh one, so every address it prints before SEND is the address it lands on
        why="$(pin_stale)"
        if [ -n "$why" ]; then
          echo "note the pin is stale ($why): rehearsing stage 1 again now, on a fork of $CHAIN (sends nothing)"
          bash "$self" "$CHAIN" check || stop "the fresh rehearsal failed (above): nothing was sent"
          git add -- "$PIN" && git commit -q -m "$CHAIN pin, rehearsed again by live kit: $why" -- "$PIN" || stop "could not commit the new $PIN"
          why="$(pin_stale)"; [ -z "$why" ] || stop "still stale after the fresh rehearsal: $why"
          echo "ok   the new pin is committed ($(git rev-parse --short HEAD)): on to the live stage"
        fi
        n="$(nonce_now)"   # latest and pending agree: no send of the deployer's is pending
        echo "ok   chain $ID ($CHAIN), deployer nonce $n (the addresses do not follow from it: CREATE3)"
        same "$(jget "$PIN" hook)" "$ONE_HOOK" || stop "the pin's hook $(jget "$PIN" hook) is not the one address $ONE_HOOK"
        [ "$(cast codesize "$ONE_HOOK" --rpc-url "$READ_RPC")" = 0 ] || stop "code is at the hook's one address $ONE_HOOK on $CHAIN already: stage 1 was sent here (a second run is refused)"
        echo "ok   no code at the hook's one address $ONE_HOOK on $CHAIN yet"
        ceiling "$(jget "$PIN" kitGas)" live
        [ "$EXPLORER" != Etherscan ] || [ -f "${ENV_FILE:-$HOME/.config/estate/etherscan.env}" ] || stop "no Etherscan key file: verification on Etherscan runs in this command"
        confirm "stage 1 (libraries, the Safe, through CreateX the source, the hook at its one address $ONE_HOOK, the stats helper, the source's two coins, the pot, the tip jar$([ "$ID" = 1 ] || [ "$ID" = 8453 ] && echo ', the floor helper'))"
        # the send carries no verification: forge ends non-zero only when a send failed, and every receipt is checked next either way
        EXPECT_SOURCE="$(jget "$PIN" source)" EXPECT_HOOK="$(jget "$PIN" hook)" EXPECT_STATS="$(jget "$PIN" stats)" EXPECT_POT="$(jget "$PIN" pot)" \
          EXPECT_TIPJAR="$(jget "$PIN" tipJar)" EXPECT_FLOOR="$(jget "$PIN" floor)" \
          forge script "$SCRIPT" --sig 'kit()' --rpc-url "$RPC" --account "$ACCOUNT" --sender "$DEPLOYER" --broadcast --slow \
          --chain "$ID" -vv \
          || echo "NOTE forge ended with an error: checking the chain"
        kit_landed "$READ_RPC"
        write_kit
        RPC_URL="$READ_RPC" bash "$self" "$CHAIN" read   # as live pool: the 2026-11-28 kit ended on a STOP from this read through the private endpoint
        verify_kit "$STATE"
        echo "stage 1 sent. After $(wait_words) (the source's wait): bash script/mainnet.sh $CHAIN check pool, then live pool"
        ;;
      pool)
        clean "$STATE"
        on_chain "$RPC"
        [ -f "$STATE" ] || stop "no $STATE: stage 1 has not been recorded"
        envs="$(split_env live)" || exit 1; eval "$envs"   # a refusal must stop here, not pass as an empty eval
        seeds live
        seed_plan "$RPC" "$(jget "$STATE" hook)"
        holdings "$READ_RPC"   # eth_call: the private send endpoint refuses it (403, 2026-11-28)
        confirm "stage 2 (the pool with every switch on and the pot on both lists, its approvals and its first deposit of at most $MAX0 of coin0 and $MAX1 of coin1 in one run, the pot's terms)"
        HOOK="$(jget "$STATE" hook)" POT="$(jget "$STATE" pot)" forge script "$SCRIPT" --sig 'pool()' --rpc-url "$RPC" --account "$ACCOUNT" --sender "$DEPLOYER" \
          --broadcast --slow --chain "$ID" -vv
        write_pool
        RPC_URL="$READ_RPC" bash "$self" "$CHAIN" read   # the read-back goes to the public node (the private endpoint refuses reads)
        ;;
      draw)
        draw_only
        clean script/EthereumDraw.s.sol
        clean_access0x1
        draw_flashbots_only
        on_chain "$RPC"
        on_chain "$READ_RPC"
        draw_env
        draw_none_earlier "$READ_RPC"
        draw_untouched "$READ_RPC"
        draw_floor
        why="$(draw_stale)"
        [ -z "$why" ] || stop "the draw's rehearsal is stale ($why): run  FUND_WEI=$FUND_WEI bash script/mainnet.sh ethereum check draw  first"
        n="$(nonce_now)"
        echo "ok   chain 1 (ethereum), deployer nonce $n, as rehearsed"
        draw_ceiling "$(draw_rehearsed gas)" live
        [ -f "${ENV_FILE:-$HOME/.config/estate/etherscan.env}" ] || stop "no Etherscan key file: verification on Etherscan runs in this command"
        confirm "the draw (5 transactions: CredentialSbt with the Safe as admin, HumanCheck, a VRF subscription created, funded with $(cast from-wei "$FUND_WEI") ETH, the tip jar added as its consumer)"
        EXPECT_BADGES="$(draw_rehearsed badges)" EXPECT_CHECK="$(draw_rehearsed check)" \
          draw_send "$RPC" "$DRAW_DIR" - --account "$ACCOUNT"
        draw_prove_end "$READ_RPC" "$n"
        write_draw "$READ_RPC" "$DRAW_DIR" "$STATE" "$draw_badges" "$draw_check" "$draw_sub"
        verify_draw
        bash "$self" ethereum safe draw
        echo "the draw's 5 sends are done. The Safe signs the batch in $DRAW_SAFE_JSON (Transaction Builder, import); then: bash script/mainnet.sh ethereum read draw"
        ;;
      human)
        human_only
        clean script/EthereumHuman.s.sol script/HumanStage.sol
        clean_access0x1
        draw_flashbots_only
        on_chain "$RPC"
        on_chain "$READ_RPC"
        human_env
        human_none_earlier "$READ_RPC"
        human_safe_one_owner "$READ_RPC"
        why="$(human_stale)"
        [ -z "$why" ] || stop "World ID's rehearsal is stale ($why): run  bash script/mainnet.sh ethereum check human  first"
        n="$(nonce_now)"
        echo "ok   chain 1 (ethereum), deployer nonce $n, as rehearsed"
        draw_ceiling "$(human_rehearsed gas)" live 0
        [ -f "${ENV_FILE:-$HOME/.config/estate/etherscan.env}" ] || stop "no Etherscan key file: verification on Etherscan runs in this command"
        confirm "World ID's payback (4 transactions: CredentialSbt with the Safe as admin, the Safe's grant of ISSUER_ROLE to $ISSUER, HumanCheck, the Safe's setHuman on the pot $POT, once for ever)"
        EXPECT_BADGES="$(human_rehearsed badges)" EXPECT_CHECK="$(human_rehearsed check)" \
          human_send "$RPC" "$HUMAN_DIR" - --account "$ACCOUNT"
        human_prove "$READ_RPC" "$n" "$human_badges" "$human_check"
        write_human "$READ_RPC" "$HUMAN_DIR" "$STATE" "$human_badges" "$human_check"
        verify_badge_pair human
        bash "$self" ethereum read human
        echo "World ID's 4 sends are done: the pot pays back every wallet that holds the badge (access0x1.com/hook/human hands it out)"
        ;;
      *) stop "live kit | live pool | live human | live draw";;
    esac
    ;;
  finish)
    # SENDS NOTHING. For a stage 1 that landed whole while its run stopped before the record was written: checks every receipt,
    # writes deployments/<id>.mandate.json from the send's own record, reads the kit back, and submits what is not yet verified.
    [ "${2:-}" = kit ] || stop "usage: bash script/mainnet.sh $CHAIN finish kit"
    [ -f "$KIT_RECORD" ] || stop "no $KIT_RECORD: stage 1 has not been sent"
    [ ! -f "$STATE" ] || stop "$STATE exists: stage 1 is recorded already"
    on_chain "$READ_RPC"
    kit_landed "$READ_RPC"
    write_kit
    RPC_URL="$READ_RPC" bash "$self" "$CHAIN" read
    verify_kit "$STATE"
    echo "stage 1 recorded. After $(wait_words) (the source's wait): bash script/mainnet.sh $CHAIN check pool, then live pool"
    ;;
  read)
    [ -f "$STATE" ] || stop "no $STATE yet"
    if [ "${2:-}" = draw ]; then draw_only; on_chain "$READ_RPC"; read_draw; exit 0; fi
    if [ "${2:-}" = human ]; then human_only; on_chain "$READ_RPC"; read_human; exit 0; fi
    read_back "$RPC" "$(jget "$STATE" safe)" "$(jget "$STATE" source)" "$(jget "$STATE" hook)" "$(jget "$STATE" stats)" "$(jget "$STATE" pot)" "$(jget "$STATE" tipJar)" "$(jget "$STATE" floor)"
    ;;
  sourcify)
    # sends no transaction; safe to run any number of times: what is verified already is skipped
    src="$(verify_source)"; [ -f "$src" ] || stop "no $STATE and no $KIT_RECORD: stage 1 has not been sent"
    forge build >/dev/null
    python3 script/utils/explorer_verify.py sourcify "$src" "$ID" "${VERIFY_MINUTES:-30}" \
      || echo "NOTE not every contract is on Sourcify yet: run bash script/mainnet.sh $CHAIN sourcify again later"
    ;;
  explorer)
    src="$(verify_source)"; [ -f "$src" ] || stop "no $STATE and no $KIT_RECORD: stage 1 has not been sent"
    forge build >/dev/null
    python3 script/utils/explorer_verify.py verify "$src" "$ID" "${VERIFY_MINUTES:-30}" \
      || echo "NOTE not every contract is on $EXPLORER yet: run bash script/mainnet.sh $CHAIN explorer again later (the hooklist reads $EXPLORER, not Sourcify)"
    ;;
  verify)
    case "${2:-}" in
      human)
        human_only
        python3 -c "import json;json.load(open('$STATE'))['human']" 2>/dev/null || stop "no human in $STATE: live human has not run"
        verify_badge_pair human
        ;;
      draw)
        draw_only
        python3 -c "import json;json.load(open('$STATE'))['draw']" 2>/dev/null || stop "no draw in $STATE: live draw has not run"
        verify_draw
        ;;
      *) stop "verify human | verify draw";;
    esac
    ;;
  safe)
    [ "${2:-}" = draw ] || stop "safe draw"
    draw_only
    on_chain "$READ_RPC"
    python3 -c "import json;json.load(open('$STATE'))['draw']" 2>/dev/null || stop "no draw in $STATE: live draw has not run"
    TIPJAR="$(jget "$STATE" tipJar)"; SAFE="$(jget "$STATE" safe)"
    POT="$(python3 -c "import json,sys;print(json.load(open(sys.argv[1])).get('pot') or '$ZERO')" "$STATE")"
    export TIPJAR SAFE POT
    read -r d_badges d_check d_issuer d_sub <<< "$(python3 -c "import json;d=json.load(open('$STATE'))['draw'];print(d['badges'], d['humanCheck'], d['issuer'], d['subId'])")"
    draw_safe_json "$READ_RPC" "$d_badges" "$d_check" "$d_issuer" "$d_sub"
    cat "$DRAW_SAFE_JSON"
    ;;
  resume)
    [ "${2:-}" = draw ] || stop "resume draw"
    draw_only
    clean script/EthereumDraw.s.sol
    clean_access0x1
    draw_flashbots_only
    on_chain "$RPC"
    on_chain "$READ_RPC"
    forge build >/dev/null
    draw_env
    if python3 -c "import json,sys;sys.exit(0 if 'draw' in json.load(open(sys.argv[1])) else 1)" "$STATE"; then
      stop "$STATE holds \"draw\": the draw's sends are recorded, nothing to resume (bash script/mainnet.sh ethereum read draw)"
    fi
    draw_untouched "$READ_RPC"
    draw_floor
    why="$(draw_stale any-nonce)"
    [ -z "$why" ] || stop "the draw's rehearsal does not describe this run ($why): paste this output; a hand finish follows"
    [ -f "${ENV_FILE:-$HOME/.config/estate/etherscan.env}" ] || stop "no Etherscan key file: verification on Etherscan runs in this command"
    draw_resume "$RPC" "$READ_RPC" "$DRAW_DIR" - "$(draw_rehearsed nonce)" "$(draw_rehearsed badges)" "$(draw_rehearsed check)" --account "$ACCOUNT"
    write_draw "$READ_RPC" "$DRAW_DIR" "$STATE" "$draw_badges" "$draw_check" "$draw_sub"
    verify_draw
    bash "$self" ethereum safe draw
    echo "the draw's 5 sends are on chain and recorded. The Safe signs the batch in $DRAW_SAFE_JSON; then: bash script/mainnet.sh ethereum read draw"
    ;;
  *) echo "usage: bash script/mainnet.sh ethereum|base|unichain|arc|ink check | check pool | live kit | finish kit | live pool | read | sourcify | explorer; ethereum only: check human | live human | verify human | read human | check draw | live draw | resume draw | verify draw | safe draw | read draw" >&2; exit 2;;
esac
