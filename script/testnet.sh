#!/usr/bin/env bash
# Mandate's whole kit on the two TEST networks, pressed end to end in Chrome before anything goes to a main network
# (owner, 2026-11-30; docs/TESTNET-E2E.md). script/TestnetKit.s.sol says what is deployed and what differs from the main networks.
#
#   bash script/testnet.sh <net> rehearse          sends nothing: on a local anvil fork at the head, the deployer at its live nonce: the
#                                                   kit, WAIT, the pools (faucet coins dealt on the fork only), the routes, WAIT, the
#                                                   mirrors pushed (46630), every read back; writes .forge/testnet-<id>-rehearsed.json
#   bash script/testnet.sh <net> live kit           SENDS stage 1 from the keystore ACCOUNT (refuses without a rehearsal of this commit
#                                                   at this nonce); writes deployments/<id>.testnet.json; verifies every contract on
#                                                   Sourcify and the chain's explorer in the same run
#   bash script/testnet.sh <net> live pools         SENDS stage 2, 10 minutes after the kit: each coin's pool against USDG, opened and
#                                                   seeded from the DEPLOYER'S OWN faucet coins (SEED_<COIN>, raw USDG units; 0 skips)
#   bash script/testnet.sh <net> live routes        SENDS stage 3 after the pools: each coin's route to USDG through its own pool
#   bash script/testnet.sh robinhood-testnet live push   SENDS the first mirrors' answers by hand (until the keeper's mirrors apply)
#   bash script/testnet.sh robinhood-testnet rehearse remirror   sends nothing: on a fork, new mirrors signed by the keeper, queued
#                                                   by the Safe, the gate's wait passed, applied, one keeper push; every read back
#   bash script/testnet.sh robinhood-testnet live remirror       SENDS that (refuses without its rehearsal at this commit and nonce):
#                                                   from then on the keeper (fleet scripts/mirror-keeper) keeps every price fresh by itself
#   bash script/testnet.sh <net> rehearse relend    sends nothing: on a fork, a new StockLend and its LenderPot made from this commit (the
#                                                   review fixes of 2026-12-01), each number read against the pair it replaces
#   bash script/testnet.sh <net> live relend        SENDS that (2 creations, no Safe call; refuses without its rehearsal at this commit and
#                                                   nonce); the record names the new pair; both verified on Sourcify and the explorer
#   bash script/testnet.sh <net> read               sends nothing: the record read back from the chain, with each pool and route
#   bash script/testnet.sh <net> verify             sends nothing: Sourcify and the explorer again for the record (safe to repeat)
#
#   <net> is sepolia (Ethereum Sepolia, 11155111) or robinhood-testnet (Robinhood Chain testnet, 46630).
# Every read, fork and send goes to ONE fixed node, Alchemy (~/Desktop/claude/fleet/scripts/alchemy-rpc.sh; owner 11-22: "anon with the
# alchemy or one only"), never a load-balanced public node; the keyed URL is never printed and is scrubbed from forge's cache after each
# run. Privacy, as the README's three layers: visitors' reads on the pages go over Tor (app/extend/anon.ts, fail closed); our own Ethereum
# MAINNET sends go through Flashbots Protect (script/mainnet.sh). Flashbots Protect serves no Sepolia today (rpc-sepolia.flashbots.net has
# no DNS record, read 2026-11-30, and its quick start lists mainnet only), so a Sepolia send goes to the one node; 46630's sequencer has
# no public mempool. Each forge run waits for /tmp/claude-502/heavy.lock: never wrap this script in
# another lockf. If a live stage stops part way, do not run it again: paste the output.
set -euo pipefail
self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
cd "$(dirname "$self")/.."
mkdir -p .forge deployments

NET="${1:-}"; MODE="${2:-}"; STAGE="${3:-}"
ACCOUNT="${ACCOUNT:-default}"
DEPLOYER=0xA121e1eF31BbF0826aa67dc01e7977e80Af58D73
export OWNER_A="$DEPLOYER" OWNER_B=0x19E56831a10d43CfF5d77f886c799C6b916da7Ae
LOCK=/tmp/claude-502/heavy.lock
ALCHEMY=~/Desktop/claude/fleet/scripts/alchemy-rpc.sh
SCRIPT=script/TestnetKit.s.sol:TestnetKit
WAIT=600

stop() { echo "STOP: $*" >&2; exit 1; }
usage() { sed -n '2,26p' "$self"; exit 1; }
lower() { tr '[:upper:]' '[:lower:]'; }
locked() { lockf -k "$LOCK" "$@"; }

case "$NET" in
  sepolia) ID=11155111; COINS="USDC EURC DAI ETH"
           # the same addresses as TestnetKit.coins(), which checks each one's code and feed before the kit is sent
           TOKENS="USDC:0x1c7D4B196Cb0C7B01d743Fbc6116a902379C7238 EURC:0x08210F9170F89Ab7658F0B5E3fF39b0E03C594D4 DAI:0xFF34B3d4Aee8ddCd6F9AFFFB6Fe49bD371b8a357 ETH:0x0000000000000000000000000000000000000000"
           USDG=0xfBb2A78CceEb415b00300925e464C3E44E6e06b0
           # the first deposits' USDG sides (raw, 6 decimals); 20 USDG a pool unless set
           : "${SEED_USDC:=20000000}" "${SEED_EURC:=20000000}" "${SEED_DAI:=20000000}" "${SEED_ETH:=20000000}"
           export SEED_USDC SEED_EURC SEED_DAI SEED_ETH ;;
  robinhood-testnet) ID=46630; COINS="TSLA ETH"
           TOKENS="TSLA:0xC9f9c86933092BbbfFF3CCb4b105A4A94bf3Bd4E ETH:0x0000000000000000000000000000000000000000"
           USDG=0x7E955252E15c84f5768B83c41a71F9eba181802F
           : "${SEED_TSLA:=20000000}" "${SEED_ETH:=10000000}"; export SEED_TSLA SEED_ETH ;;
  *) usage ;;
esac
RECORD="deployments/$ID.testnet.json"
REHEARSED=".forge/testnet-$ID-rehearsed.json"
SPLIT_FILE="${SPLIT_FILE:-$HOME/.config/estate/mandate-split-$ID.json}"

READ_RPC="${READ_RPC_URL:-$(bash "$ALCHEMY" $ID)}"
RPC="${RPC_URL:-$READ_RPC}"
redact() { sed -e "s#${READ_RPC}#<rpc>#g" -e "s#${RPC}#<rpc>#g"; }
# forge files a script run's sensitive record (with the RPC URL) under cache/: the keyed URL never stays on disk
scrub() {
  grep -rlF -e "$READ_RPC" -e "$RPC" cache .forge/cache broadcast 2>/dev/null | while IFS= read -r f; do
    python3 -c 'import sys
f, *urls = sys.argv[1:]
t = open(f).read(); n = t
for u in urls:
    n = n.replace(u, "<rpc>") if u else n
if n != t: open(f, "w").write(n)' "$f" "$READ_RPC" "$RPC"
  done
}
[ "$(cast chain-id --rpc-url "$READ_RPC")" = "$ID" ] || stop "the read node is not chain $ID"

# the swap-fee lists from the private split file (never from this repository), checked
split_env() {
  python3 - "$SPLIT_FILE" <<'EOF'
import json, os, re, sys
p = sys.argv[1]
if not os.path.exists(p):
    sys.exit(f"STOP: no split file at {p} (the same shape as ~/.config/estate/mandate-split-1301.json)")
d = json.load(open(p)); w = d.get("wallets") or []; share = d.get("shareBps")
ok = 1 <= len(w) <= 8 and sum(x.get("bps", 0) for x in w) == 10000 and isinstance(share, int) and 1 <= share <= 3000 \
     and all(re.fullmatch(r"0x[0-9a-fA-F]{40}", str(x.get("to", ""))) for x in w)
if not ok:
    sys.exit(f"STOP: split file {p}: 1 to 8 wallets, bps summing to 10,000, shareBps 1 to 3,000")
print("export SPLIT_TO=" + ",".join(x["to"] for x in w))
print("export SPLIT_BPS=" + ",".join(str(x["bps"]) for x in w) + f" SHARE_BPS={share}")
EOF
}
envs="$(split_env)" || exit 1; eval "$envs"

# 46630: each mirror's answer, read from Chainlink's own feed on Robinhood Chain main network (4663) right now
FEED_4663_USDG=0x61B7e5650328764B076A108EFF5fa7282a1B9aD2
FEED_4663_TSLA=0x4A1166a659A55625345e9515b32adECea5547C38
FEED_4663_ETH=0x78F3556b67E17Df817D51Ef5a990cDaF09E8d3A9
mirrors() {
  [ "$ID" = 46630 ] || return 0
  local main_rpc; main_rpc="$(bash "$ALCHEMY" 4663)"
  [ "$(cast chain-id --rpc-url "$main_rpc")" = 4663 ] || stop "the 4663 node is not chain 4663"
  for c in USDG TSLA ETH; do
    local feed="FEED_4663_$c" a at
    local round; round="$(cast call "${!feed}" 'latestRoundData()(uint80,int256,uint256,uint256,uint80)' --rpc-url "$main_rpc")"
    a="$(echo "$round" | sed -n 2p | awk '{print $1}')"; at="$(echo "$round" | sed -n 4p | awk '{print $1}')"
    [[ "$a" =~ ^[0-9]+$ ]] && [ "$a" -gt 0 ] || stop "Chainlink's $c feed on 4663 gave no answer"
    [[ "$at" =~ ^[0-9]+$ ]] && [ "$at" -gt 0 ] || stop "Chainlink's $c feed on 4663 gave no time"
    export "MIRROR_$c=$a" "MIRROR_${c}_AT=$at"
    echo "ok   mirror $c: $a (8 decimals) at $at, Chainlink 4663 ${!feed}"
  done
}

nonce_both() {
  local l p
  l="$(cast nonce "$DEPLOYER" --rpc-url "$1" --block latest)"; p="$(cast nonce "$DEPLOYER" --rpc-url "$1" --block pending)"
  [ "$l" = "$p" ] || stop "the deployer's nonce: latest $l, pending $p (a send is waiting; let it land first)"
  echo "$l"
}

# forge sizes each gas limit from its own EVM (mainnet's prices). Sepolia's node charges far more for a creation (measured 11-30: a 10000-byte
# contract 15634968 gas against mainnet's 2071693, 7.55 times; 1542 gas a byte), so a limit forge sized would run out of gas (tx-handoff,
# BINDING 2026-10-06). The NODE is asked at send time, and the multiplier is its ratio to mainnet's figure plus 30%, at least 200%.
GAS_MULT=200
gas_mult() {  # <rpc>
  local est
  est="$(cast estimate --from "$DEPLOYER" --rpc-url "$1" --create 0x6127106000f3 2>/dev/null)" || stop "the node would not estimate a creation"
  GAS_MULT="$(python3 -c "import math,sys;print(max(200, math.ceil(int(sys.argv[1]) / 2071693 * 130 / 50) * 50))" "$est")"
  echo "ok   the node prices a 10000-byte creation at $est gas (mainnet 2071693): forge's gas limits times $GAS_MULT%"
}

run() {  # <rpc> <sig> <out> <forge args...>
  local rpc="$1" sig="$2" out="$3"; shift 3
  locked forge script "$SCRIPT" --sig "$sig" --rpc-url "$rpc" --sender "$DEPLOYER" --broadcast --slow \
    --gas-estimate-multiplier "$GAS_MULT" -vv "$@" > "$out" 2>&1 || { scrub; redact < "$out" | tail -30; return 1; }
  scrub
  redact < "$out" | grep -E '^\s+[A-Z_]+[A-Za-z0-9_ /]* (0x[0-9a-fA-F]+|[0-9]+)' | sed 's/^ */     /' || true
}

# the kit's log lines into the record
record_kit() {  # <forge output> <record>
  python3 - "$1" "$2" "$ID" "$USDG" <<'EOF'
import json, re, sys
out, rec, cid, usdg = sys.argv[1:5]
d = {"chainId": int(cid), "usdg": usdg}
for line in open(out):
    m = re.match(r"\s+([A-Z][A-Z_0-9]+) (0x[0-9a-fA-F]{40})\s*$", line)
    if m: d[m.group(1).lower()] = m.group(2)
need = ["safe", "hook", "door", "gate", "pot", "stocklend", "lenderpot", "starter", "badges", "human"]
miss = [k for k in need if k not in d]
if miss: sys.exit(f"STOP: the kit's output names no {', '.join(miss)}")
json.dump(d, open(rec, "w"), indent=2); open(rec, "a").write("\n")
print(f"ok   wrote {rec}")
EOF
}
rec() { python3 -c "import json,sys;print(json.load(open(sys.argv[1])).get(sys.argv[2],''))" "$RECORD" "$1"; }

read_back() {  # <rpc>
  local rpc="$1" hook gate safe
  hook="$(rec hook)"; gate="$(rec gate)"; safe="$(rec safe)"
  [ "$(echo "$hook" | lower)" = 0x0e35514b94e46fbd75db57606173f72b3e0628c8 ] || stop "the record's hook is not the one address"
  [ "$(cast call "$hook" 'sources()(address)' --rpc-url "$rpc" | lower)" = "$(echo "$gate" | lower)" ] || stop "the hook's sources() is not the gate"
  [ "$(cast call "$gate" 'owner()(address)' --rpc-url "$rpc" | lower)" = "$(echo "$safe" | lower)" ] || stop "the gate's owner is not the Safe"
  echo "ok   hook $hook reads gate $gate, owned by Safe $safe (wait $(cast call "$gate" 'wait()(uint256)' --rpc-url "$rpc" | awk '{print $1}') s)"
  [ "$(cast call "$(rec stocklend)" 'feeTo()(address)' --rpc-url "$rpc" | lower)" = "$(rec lenderpot | lower)" ] || stop "StockLend's feeTo is not the LenderPot"
  echo "ok   StockLend $(rec stocklend) pays a tenth of its interest to LenderPot $(rec lenderpot); StockStarter $(rec starter)"
  local now; now="$(cast block --rpc-url "$rpc" --field timestamp)"
  local pair
  for pair in $TOKENS; do
    local c="${pair%%:*}" token="${pair#*:}"
    local at hops
    at="$(cast call "$gate" 'routeOf(address,address)(uint64,(address,address,uint24,int24,address)[])' "$token" "$USDG" --rpc-url "$rpc" 2>/dev/null | head -1 | awk '{print $1}')"
    hops="$(cast call "$gate" 'routeOf(address,address)(uint64,(address,address,uint24,int24,address)[])' "$token" "$USDG" --rpc-url "$rpc" 2>/dev/null | tail -1)"
    if [ -n "$at" ] && [ "$at" != 0 ]; then
      if [ "$at" -le "$now" ]; then echo "ok   $c to USDG: route counts ($hops)"; else echo "ok   $c to USDG: route counts in $((at - now)) s"; fi
    else
      echo "--   $c to USDG: no route yet"
    fi
  done
}

verify_all() {
  local bc="broadcast/TestnetKit.s.sol/$ID/${BC_STAGE:-kit}-latest.json"
  [ -f "$bc" ] || stop "no broadcast record at $bc"
  python3 script/utils/explorer_verify.py sourcify "$bc" "$ID" "${VERIFY_MINUTES:-30}" \
    || stop "Sourcify does not read every contract back verified yet; the kit is live. Resume: bash script/testnet.sh $NET verify"
  python3 script/utils/explorer_verify.py verify "$bc" "$ID" "${VERIFY_MINUTES:-30}" \
    || stop "the explorer does not read every contract back verified yet; the kit is live. Resume: bash script/testnet.sh $NET verify"
  echo "ok   every contract of the kit verified on Sourcify and the explorer"
}

fork_up() {
  local port=8571
  anvil --fork-url "$READ_RPC" --port "$port" --auto-impersonate --silent --compute-units-per-second 300 & apid=$!
  trap 'kill $apid 2>/dev/null || true; rm -rf broadcast/local-tn .forge/cache/local-tn' EXIT
  FORK="http://127.0.0.1:$port"
  for _ in $(seq 1 60); do cast chain-id --rpc-url "$FORK" >/dev/null 2>&1 && break; sleep 0.5; done
  case "$(cast rpc web3_clientVersion --rpc-url "$FORK")" in *anvil*) ;; *) stop "the local node is not anvil";; esac
  [ "$(cast chain-id --rpc-url "$FORK")" = "$ID" ] || stop "the fork is not chain $ID"
}
warp() { cast rpc evm_increaseTime "$1" --rpc-url "$FORK" >/dev/null; cast rpc evm_mine --rpc-url "$FORK" >/dev/null; }

rehearse() {
  [ ! -f "$RECORD" ] || stop "$RECORD exists: the kit is live on $NET (read it with: bash script/testnet.sh $NET read)"
  [ -z "$(git status --porcelain -- src script/TestnetKit.s.sol script/utils)" ] || stop "uncommitted changes in what gets deployed"
  mirrors
  local nonce block
  nonce="$(nonce_both "$READ_RPC")"
  fork_up
  block="$(cast block-number --rpc-url "$FORK")"
  export FOUNDRY_BROADCAST=broadcast/local-tn FOUNDRY_CACHE_PATH=.forge/cache/local-tn
  echo "stage 1: the kit, on a fork of $NET at block $block, deployer nonce $nonce"
  run "$FORK" 'kit()' .forge/testnet-rehearse-kit.out --unlocked || stop "the kit failed on the fork"
  RECORD=".forge/testnet-$ID-fork.json"; record_kit .forge/testnet-rehearse-kit.out "$RECORD"
  export HOOK; HOOK="$(rec hook)"; export POT; POT="$(rec pot)"
  warp $((WAIT + 1))
  if [ "$ID" = 46630 ]; then run "$FORK" 'push()' .forge/testnet-rehearse-push.out --unlocked || stop "the mirrors' push failed on the fork"; fi
  echo "stage 2: the pools, $WAIT s later (the deployer's faucet coins dealt on the fork only)"
  deal_seeds
  run "$FORK" 'pools()' .forge/testnet-rehearse-pools.out --unlocked || stop "the pools failed on the fork"
  echo "stage 3: the routes"
  run "$FORK" 'routes()' .forge/testnet-rehearse-routes.out --unlocked || stop "the routes failed on the fork"
  warp $((WAIT + 1))
  read_back "$FORK"
  python3 - "$REHEARSED" "$nonce" "$(git rev-parse --short HEAD)" "$block" "$HOOK" <<'EOF'
import json, sys
f, nonce, commit, block, hook = sys.argv[1:6]
json.dump({"nonce": int(nonce), "commit": commit, "forkBlock": int(block), "hook": hook}, open(f, "w"), indent=2)
EOF
  rm -f "$RECORD"
  echo "ok   rehearsed: wrote $REHEARSED; live kit refuses if the nonce or the commit moved"
}

# on the FORK only: the deployer is given the faucet coins its live run will need (live, it must hold its own). anvil_dealERC20 first;
# where a token keeps its balances elsewhere (Paxos's USDG on Sepolia: a plain mapping at slot 1 behind its proxy, found 11-30), the
# mapping's slot is found by writing and reading back, never assumed.
deal_seeds() {
  cast rpc anvil_setBalance "$DEPLOYER" 0x56BC75E2D63100000 --rpc-url "$FORK" >/dev/null
  local t pair want=0x3635C9ADC5DEA00000 s k
  for pair in "USDG:$USDG" $TOKENS; do
    t="${pair#*:}"
    [ "$t" = 0x0000000000000000000000000000000000000000 ] && continue
    cast rpc anvil_dealERC20 "$DEPLOYER" "$t" "$want" --rpc-url "$FORK" >/dev/null 2>&1 || true
    [ "$(cast call "$t" 'balanceOf(address)(uint256)' "$DEPLOYER" --rpc-url "$FORK" | awk '{print $1}')" != 0 ] && continue
    for s in $(seq 0 60); do
      k="$(cast index address "$DEPLOYER" "$s")"
      cast rpc anvil_setStorageAt "$t" "$k" "$(cast to-uint256 "$want")" --rpc-url "$FORK" >/dev/null
      [ "$(cast call "$t" 'balanceOf(address)(uint256)' "$DEPLOYER" --rpc-url "$FORK" | awk '{print $1}')" != 0 ] && break
      cast rpc anvil_setStorageAt "$t" "$k" 0x0000000000000000000000000000000000000000000000000000000000000000 --rpc-url "$FORK" >/dev/null
    done
    [ "$(cast call "$t" 'balanceOf(address)(uint256)' "$DEPLOYER" --rpc-url "$FORK" | awk '{print $1}')" != 0 ] || stop "the fork could not give the deployer ${pair%%:*}"
  done
}

live_stage() {
  [ "$(cast chain-id --rpc-url "$RPC")" = "$ID" ] || stop "the send endpoint is not chain $ID"
  [ -t 0 ] || stop "live needs a terminal"
  local nonce out=".forge/testnet-live-$STAGE.out"
  nonce="$(nonce_both "$RPC")"
  case "$STAGE" in
    kit)
      [ ! -f "$RECORD" ] || stop "$RECORD exists: the kit is already live on $NET"
      [ -z "$(git status --porcelain -- src script/TestnetKit.s.sol script/utils)" ] || stop "uncommitted changes in what gets deployed"
      [ -f "$REHEARSED" ] || stop "no rehearsal: run  bash script/testnet.sh $NET rehearse  first"
      [ "$nonce" = "$(python3 -c "import json;print(json.load(open('$REHEARSED'))['nonce'])")" ] || stop "the deployer's nonce moved since the rehearsal: rehearse again"
      git diff --quiet "$(python3 -c "import json;print(json.load(open('$REHEARSED'))['commit'])")" HEAD -- src script/TestnetKit.s.sol script/utils \
        || stop "what gets deployed changed since the rehearsal: rehearse again"
      mirrors ;;
    pools|routes)
      [ -f "$RECORD" ] || stop "no $RECORD: send the kit first"
      export HOOK; HOOK="$(rec hook)"; export POT; POT="$(rec pot)" ;;
    remirror)
      [ "$ID" = 46630 ] || stop "remirror is for robinhood-testnet only"
      [ -f "$RECORD" ] || stop "no $RECORD: send the kit first"
      [ -z "$(git status --porcelain -- src script/TestnetKit.s.sol script/utils)" ] || stop "uncommitted changes in what gets deployed"
      [ -f "$REMIRRORED" ] || stop "no rehearsal: run  bash script/testnet.sh $NET rehearse remirror  first"
      [ "$nonce" = "$(python3 -c "import json;print(json.load(open('$REMIRRORED'))['nonce'])")" ] || stop "the deployer's nonce moved since the rehearsal: rehearse again"
      git diff --quiet "$(python3 -c "import json;print(json.load(open('$REMIRRORED'))['commit'])")" HEAD -- src script/TestnetKit.s.sol script/utils \
        || stop "what gets deployed changed since the rehearsal: rehearse again"
      export HOOK; HOOK="$(rec hook)"; mirrors ;;
    relend)
      [ -f "$RECORD" ] || stop "no $RECORD: send the kit first"
      [ -z "$(git status --porcelain -- src script/TestnetKit.s.sol script/utils)" ] || stop "uncommitted changes in what gets deployed"
      [ -f "$RELENT" ] || stop "no rehearsal: run  bash script/testnet.sh $NET rehearse relend  first"
      [ "$nonce" = "$(python3 -c "import json;print(json.load(open('$RELENT'))['nonce'])")" ] || stop "the deployer's nonce moved since the rehearsal: rehearse again"
      git diff --quiet "$(python3 -c "import json;print(json.load(open('$RELENT'))['commit'])")" HEAD -- src script/TestnetKit.s.sol script/utils \
        || stop "what gets deployed changed since the rehearsal: rehearse again"
      relend_env ;;
    push)
      [ "$ID" = 46630 ] || stop "push is for robinhood-testnet only"
      [ -f "$RECORD" ] || stop "no $RECORD: send the kit first"
      export HOOK; HOOK="$(rec hook)"; mirrors ;;
    *) usage ;;
  esac
  gas_mult "$RPC"
  echo "plan $STAGE on $NET ($ID) from $DEPLOYER at nonce $nonce, keystore account $ACCOUNT ($(cast balance --ether "$DEPLOYER" --rpc-url "$RPC") ETH)"
  printf 'Type SEND to send %s on %s: ' "$STAGE" "$NET"; read -r word; [ "$word" = SEND ] || stop "not sent"
  run "$RPC" "$STAGE()" "$out" --account "$ACCOUNT" --chain "$ID" || stop "$STAGE stopped: paste this output, do not run it again"
  if [ "$STAGE" = remirror ]; then
    python3 - "$out" "$RECORD" <<'PY'
import json, re, sys
out, rec = sys.argv[1:3]
d = json.load(open(rec))
got = {}
for line in open(out):
    m = re.match(r"\s+MIRROR_FEED_([A-Z]+) (0x[0-9a-fA-F]{40})\s*$", line)
    if m: got[m.group(1)] = m.group(2)
    m = re.match(r"\s+REPLACEMENT_APPLIES_AT ([0-9]+)\s*$", line)
    if m: d["mirrors_apply_at"] = int(m.group(1))
if sorted(got) != ["ETH", "TSLA", "USDG"]: sys.exit(f"STOP: the run named feeds for {sorted(got)}")
for k, v in got.items(): d[f"queued_feed_{k.lower()}"] = v
json.dump(d, open(rec, "w"), indent=2); open(rec, "a").write("\n")
print(f"ok   {rec}: the queued feeds, applying from {d['mirrors_apply_at']}")
PY
    BC_STAGE=remirror verify_all
    echo "DONE remirror on $NET. The keeper applies the new feeds by itself from $(date -u -r "$(rec mirrors_apply_at)" '+%Y-%m-%d %H:%M') UTC; until then: live push"
  elif [ "$STAGE" = relend ]; then
    relend_record "$out" "$RECORD" "$RELENT"
    relend_check "$READ_RPC" "$(rec stocklend)" "$(rec lenderpot)" "$(rec replaced_stocklend)" "$(rec replaced_lenderpot)"
    BC_STAGE=relend verify_all
    echo "DONE relend on $NET: StockLend $(rec stocklend), LenderPot $(rec lenderpot). Next: python3 script/lend-record.py --app"
  elif [ "$STAGE" = kit ]; then
    record_kit "$out" "$RECORD"
    read_back "$READ_RPC"
    verify_all
    echo "DONE the kit on $NET. Next, from $(date -u -r $(( $(date +%s) + WAIT )) +%H:%M) UTC: bash script/testnet.sh $NET live pools"
  else
    read_back "$READ_RPC"
    echo "DONE $STAGE on $NET"
  fi
}

# 46630: the keeper's mirrors on a fork at the head: made and queued by the Safe (the deployer at its live nonce), the gate's replacement
# wait passed, applied by anyone (as the keeper will), then one keeper push of a newer round taken; every coin read back on its new feed.
REMIRRORED=".forge/testnet-$ID-remirror-rehearsed.json"
rehearse_remirror() {
  [ "$ID" = 46630 ] || stop "remirror is for robinhood-testnet only"
  [ -f "$RECORD" ] || stop "no $RECORD: send the kit first"
  [ -z "$(git status --porcelain -- src script/TestnetKit.s.sol script/utils)" ] || stop "uncommitted changes in what gets deployed"
  export HOOK; HOOK="$(rec hook)"; mirrors
  local nonce block gate keeper=0x99e86cEE28dbDB448BbE82a5aCFD2a7BE54B497d
  nonce="$(nonce_both "$READ_RPC")"
  fork_up
  block="$(cast block-number --rpc-url "$FORK")"; gate="$(rec gate)"
  export FOUNDRY_BROADCAST=broadcast/local-tn FOUNDRY_CACHE_PATH=.forge/cache/local-tn
  echo "remirror on a fork of $NET at block $block, deployer nonce $nonce"
  run "$FORK" 'remirror()' .forge/testnet-rehearse-remirror.out --unlocked || stop "remirror failed on the fork"
  warp "$(cast call "$gate" 'replaceWait()(uint256)' --rpc-url "$FORK" | awk '{print $1}')"
  warp 1
  local pair c token feed want
  cast rpc anvil_setBalance "$keeper" 0xDE0B6B3A7640000 --rpc-url "$FORK" >/dev/null  # the fork's keeper; live, the owner sends it testnet ETH
  for pair in "USDG:$USDG" $TOKENS; do
    c="${pair%%:*}"; token="${pair#*:}"
    want="$(redact < .forge/testnet-rehearse-remirror.out | sed -n "s/^ *MIRROR_FEED_$c \(0x[0-9a-fA-F]*\).*/\1/p")"
    [ -n "$want" ] || stop "the run names no new feed for $c"
    cast send "$gate" 'applyCoin(address)' "$token" --from "$keeper" --unlocked --rpc-url "$FORK" >/dev/null || stop "applyCoin($c) failed"
    feed="$(cast call "$gate" 'coins(address)(address,uint8,uint8,bool,uint40,uint32)' "$token" --rpc-url "$FORK" | head -1)"
    [ "$(echo "$feed" | lower)" = "$(echo "$want" | lower)" ] || stop "$c's feed after applyCoin is $feed, not $want"
    [ "$(cast call "$feed" 'keeper()(address)' --rpc-url "$FORK" | lower)" = "$(echo "$keeper" | lower)" ] || stop "$c's new feed has another keeper"
    local now; now="$(cast block --rpc-url "$FORK" --field timestamp)"
    cast send "$feed" 'push(int256,uint256)' 1 "$now" --from "$keeper" --unlocked --rpc-url "$FORK" >/dev/null || stop "the keeper's push to $c failed"
    if cast send "$feed" 'push(int256,uint256)' 1 "$now" --from "$keeper" --unlocked --rpc-url "$FORK" >/dev/null 2>&1; then stop "$c's feed took the same round twice"; fi
    if cast send "$feed" 'push(int256,uint256)' 1 "$((now + 1))" --from "$DEPLOYER" --unlocked --rpc-url "$FORK" >/dev/null 2>&1; then stop "$c's feed took a push from the deployer"; fi
    echo "ok   $c: feed $feed applied, keeper's push taken, a repeat and a stranger refused"
  done
  python3 - "$REMIRRORED" "$nonce" "$(git rev-parse --short HEAD)" "$block" <<'PY'
import json, sys
f, nonce, commit, block = sys.argv[1:5]
json.dump({"nonce": int(nonce), "commit": commit, "forkBlock": int(block)}, open(f, "w"), indent=2)
PY
  echo "ok   rehearsed: wrote $REMIRRORED; live remirror refuses if the nonce or the commit moved"
}

# A new StockLend and LenderPot on a live kit: the kit's hook, gate, Safe and human check from the record, checked on chain by relend()
RELENT=".forge/testnet-$ID-relend-rehearsed.json"
relend_env() {
  export HOOK SAFE HUMAN; HOOK="$(rec hook)"; SAFE="$(rec safe)"; HUMAN="$(rec human)"
}
# each number of the new pair read against the pair it replaces: the same terms, the same owners, the same human check, a new pot
relend_check() {  # <rpc> <new lend> <new pot> <old lend> <old pot>
  local rpc="$1" nl="$2" np="$3" ol="$4" op="$5" f a b
  [ -n "$nl" ] && [ -n "$np" ] && [ -n "$ol" ] && [ -n "$op" ] || stop "relend_check: an address is missing"
  [ "$(echo "$nl" | lower)" != "$(echo "$ol" | lower)" ] || stop "the new StockLend is the old one"
  for f in 'hook()(address)' 'gate()(address)' 'usdg()(address)' 'openBps()(uint256)' 'liqBps()(uint256)' 'bonusBps()(uint256)' \
           'baseRateBps()(uint256)' 'slopeBps()(uint256)' 'maxAge()(uint256)' 'feeBps()(uint256)'; do
    a="$(cast call "$nl" "$f" --rpc-url "$rpc" 2>/dev/null)" || stop "the new StockLend $nl does not answer ${f%%(*}"
    b="$(cast call "$ol" "$f" --rpc-url "$rpc" 2>/dev/null)" || stop "the replaced StockLend $ol does not answer ${f%%(*}"
    a="$(echo "$a" | awk '{print $1}' | lower)"; b="$(echo "$b" | awk '{print $1}' | lower)"
    [ -n "$a" ] && [ "$a" = "$b" ] || stop "StockLend ${f%%(*}: new $a, replaced $b"
  done
  [ "$(cast call "$nl" 'feeTo()(address)' --rpc-url "$rpc" | lower)" = "$(echo "$np" | lower)" ] || stop "the new StockLend's feeTo is not the new LenderPot"
  [ "$(cast call "$np" 'vault()(address)' --rpc-url "$rpc" | lower)" = "$(echo "$nl" | lower)" ] || stop "the new LenderPot's vault is not the new StockLend"
  for f in 'human()(address)' 'owners()(address[],uint16[])' 'POT_BPS()(uint16)' 'STREAM()(uint256)'; do
    a="$(cast call "$np" "$f" --rpc-url "$rpc" 2>/dev/null)" || stop "the new LenderPot $np does not answer ${f%%(*}"
    b="$(cast call "$op" "$f" --rpc-url "$rpc" 2>/dev/null)" || stop "the replaced LenderPot $op does not answer ${f%%(*}"
    a="$(echo "$a" | lower)"; b="$(echo "$b" | lower)"
    [ -n "$a" ] && [ "$a" = "$b" ] || stop "LenderPot ${f%%(*}: new $a, replaced $b"
  done
  [ "$(cast call "$nl" 'totalSupply()(uint256)' --rpc-url "$rpc" | awk '{print $1}')" = 0 ] || stop "the new StockLend is not empty"
  echo "ok   new StockLend $nl and LenderPot $np: every term, owner and check the same as the pair they replace ($ol, $op)"
}
# the run's two addresses into the record, the replaced pair kept beside them by name, each checked against the rehearsal's prediction
relend_record() {  # <forge output> <record> <rehearsal>
  python3 - "$1" "$2" "$3" <<'PY'
import json, re, sys
out, rec, reh = sys.argv[1:4]
d = json.load(open(rec)); r = json.load(open(reh))
got = {}
for line in open(out):
    m = re.match(r"\s+(STOCKLEND|LENDERPOT) (0x[0-9a-fA-F]{40})\s*$", line)
    if m: got[m.group(1).lower()] = m.group(2)
if sorted(got) != ["lenderpot", "stocklend"]: sys.exit(f"STOP: the run named {sorted(got)}")
for k in ("stocklend", "lenderpot"):
    if got[k].lower() != r[k].lower(): sys.exit(f"STOP: {k} is {got[k]}, the rehearsal said {r[k]}")
    d[f"replaced_{k}"] = d[k]; d[k] = got[k]
json.dump(d, open(rec, "w"), indent=2); open(rec, "a").write("\n")
print(f"ok   {rec}: StockLend {got['stocklend']}, LenderPot {got['lenderpot']}, as rehearsed")
PY
}
rehearse_relend() {
  [ -f "$RECORD" ] || stop "no $RECORD: send the kit first"
  [ -z "$(git status --porcelain -- src script/TestnetKit.s.sol script/utils)" ] || stop "uncommitted changes in what gets deployed"
  relend_env
  local nonce block
  nonce="$(nonce_both "$READ_RPC")"
  fork_up
  block="$(cast block-number --rpc-url "$FORK")"
  export FOUNDRY_BROADCAST=broadcast/local-tn FOUNDRY_CACHE_PATH=.forge/cache/local-tn
  echo "relend on a fork of $NET at block $block, deployer nonce $nonce"
  run "$FORK" 'relend()' .forge/testnet-rehearse-relend.out --unlocked || stop "relend failed on the fork"
  local nl np
  nl="$(redact < .forge/testnet-rehearse-relend.out | sed -n 's/^ *STOCKLEND \(0x[0-9a-fA-F]*\).*/\1/p')"
  np="$(redact < .forge/testnet-rehearse-relend.out | sed -n 's/^ *LENDERPOT \(0x[0-9a-fA-F]*\).*/\1/p')"
  [ "$(echo "$nl" | lower)" = "$(cast compute-address "$DEPLOYER" --nonce "$nonce" | awk '{print $NF}' | lower)" ] || stop "StockLend is not at the deployer's nonce $nonce"
  [ "$(echo "$np" | lower)" = "$(cast compute-address "$DEPLOYER" --nonce "$((nonce + 1))" | awk '{print $NF}' | lower)" ] || stop "LenderPot is not at nonce $((nonce + 1))"
  [ "$(nonce_both "$FORK")" = "$((nonce + 2))" ] || stop "relend sent other than two creations"
  relend_check "$FORK" "$nl" "$np" "$(rec stocklend)" "$(rec lenderpot)"
  python3 - "$RELENT" "$nonce" "$(git rev-parse --short HEAD)" "$block" "$nl" "$np" <<'PY'
import json, sys
f, nonce, commit, block, nl, np = sys.argv[1:7]
json.dump({"nonce": int(nonce), "commit": commit, "forkBlock": int(block), "stocklend": nl, "lenderpot": np}, open(f, "w"), indent=2)
PY
  echo "ok   rehearsed: wrote $RELENT; live relend refuses if the nonce or the commit moved"
}

case "$MODE" in
  rehearse) case "$STAGE" in remirror) rehearse_remirror ;; relend) rehearse_relend ;; *) rehearse ;; esac ;;
  live) live_stage ;;
  read) [ -f "$RECORD" ] || stop "no $RECORD yet"; read_back "$READ_RPC" ;;
  verify) [ -f "$RECORD" ] || stop "no $RECORD yet"; verify_all ;;
  *) usage ;;
esac
