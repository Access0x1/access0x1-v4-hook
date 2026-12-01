#!/usr/bin/env bash
# MandateFill on each network where Mandate and UniswapX both run: UniswapX orders ($500 and up) filled from Mandate pools. One
# address on every network (CreateX CREATE3, the "MandateFill" salt), with that network's reactors and WETH. The kit is
# script/MandateFillKit.s.sol. Ethereum first, then Base, Unichain, Robinhood Chain; deployed once per network, never again.
#
#   bash script/mandate-fill.sh <net> check       sends nothing: the filler's unit tests; on a fork of <net> a real UniswapX order
#                                                 signed as a wallet signs it and filled through the network's live reactor out of
#                                                 the live Mandate pool (Ethereum: V2 Dutch, Base: V3 Dutch); every reactor and
#                                                 WETH read on chain; where the filler lands; the node's gas for the creation
#   bash script/mandate-fill.sh <net> rehearse    sends nothing: on a local anvil fork of <net> at its head, from the deployer at
#                                                 its live nonce, the one creation, read back; writes
#                                                 .forge/mandate-fill-rehearsed-<id>.json (nonce, filler, commit), which live needs
#   RPC_URL=https://rpc.flashbots.net/fast bash script/mandate-fill.sh ethereum live
#   bash script/mandate-fill.sh <net> live        SENDS one transaction (CreateX's CREATE3 of the filler) from the keystore account
#                                                 ACCOUNT; refuses unless the rehearsal matches this commit and the nonce; verifies
#                                                 the filler on the network's explorer AND on Sourcify in the same run; writes
#                                                 "mandateFill" into deployments/<id>.mandate.json
#   bash script/mandate-fill.sh <net> verify      sends no transaction: verifies the recorded filler again
#   bash script/mandate-fill.sh <net> record      sends nothing: for a creation that LANDED while live stopped before writing
#                                                 the record (code is at the address and reads back): writes it, then verifies
#   bash script/mandate-fill.sh <net> read        sends nothing: reads the recorded filler back
#
# GAS_MULT (percent, default 200) is the gas limit forge sends: its own simulated gas times this. Before a node takes a send it holds
# limit x max fee against the sender's balance, and forge's max fee is twice the base fee, so when Ethereum's base fee is high the
# hold can pass the deployer's balance though the real cost is a quarter of it. Then rehearse and send with a smaller percent
# (GAS_MULT=130 is forge's own default): rehearse refuses a limit under the node's own estimate plus a fifth, live refuses a percent
# other than the rehearsed one, and live refuses a balance under the hold plus 27% (two full blocks of base-fee rise).
#
# Reads and forks go to Alchemy where it serves the network (~/Desktop/claude/fleet/scripts/alchemy-rpc.sh <id>; the keyed URL is
# never printed). Ethereum sends go to Flashbots Protect, never the public mempool. One heavy job at a time on this Mac: every forge
# run waits for /tmp/claude-502/heavy.lock. If live stops part way, do not run it again: paste the output.
set -euo pipefail
self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
cd "$(dirname "$self")/.."
mkdir -p .forge

stop() { echo "STOP: $*" >&2; exit 1; }
usage() { awk 'NR>1 && /^set -euo pipefail/{exit} NR>1' "$self"; }
lower() { tr '[:upper:]' '[:lower:]'; }
LOCK=/tmp/claude-502/heavy.lock
locked() { mkdir -p "$(dirname "$LOCK")"; lockf -k "$LOCK" "$@"; }
ALCHEMY=~/Desktop/claude/fleet/scripts/alchemy-rpc.sh
FLASHBOTS_RE='^https://rpc\.flashbots\.net(/fast)?/?(\?.*)?$'
ACCOUNT="${ACCOUNT:-default}"
GAS_MULT="${GAS_MULT:-200}"
DEPLOYER=0xA121e1eF31BbF0826aa67dc01e7977e80Af58D73
SCRIPT=script/MandateFillKit.s.sol:MandateFillKit
CREATEX=0xba5Ed099633D3B313e4D5F7bdc1305d3c28ba5Ed

net_of() {  # <name>: ID, PUBLIC_RPC, EXPLORER_URL, FORK_VAR, FORK_TEST for a network name
  FORK_VAR=""; FORK_TEST=""
  case "$1" in
    ethereum)  ID=1;    PUBLIC_RPC=https://ethereum-rpc.publicnode.com; EXPLORER_URL=https://etherscan.io
               FORK_VAR=ETHEREUM_RPC; FORK_TEST=test/fork/MandateFill.fork.t.sol;;
    base)      ID=8453; PUBLIC_RPC=https://mainnet.base.org; EXPLORER_URL=https://basescan.org
               FORK_VAR=BASE_RPC; FORK_TEST=test/fork/MandateFillV3.fork.t.sol;;
    unichain)  ID=130;  PUBLIC_RPC=https://mainnet.unichain.org; EXPLORER_URL=https://uniscan.xyz;;
    robinhood) ID=4663; PUBLIC_RPC=https://rpc.mainnet.chain.robinhood.com; EXPLORER_URL=https://explorer.mainnet.chain.robinhood.com;;
    *) return 1;;
  esac
}

NET="${1:-}"; MODE="${2:-}"
net_of "$NET" || { usage; exit 2; }
{ [[ "$GAS_MULT" =~ ^[0-9]+$ ]] && [ "$GAS_MULT" -ge 120 ] && [ "$GAS_MULT" -le 300 ]; } || stop "GAS_MULT is a percent from 120 to 300, not '$GAS_MULT'"
RECORD=deployments/$ID.mandate.json
REHEARSED=.forge/mandate-fill-rehearsed-$ID.json
[ -f "$RECORD" ] || stop "no $RECORD"

alchemy_or_public() { local u; u="$(bash "$ALCHEMY" "$ID" 2>/dev/null || true)"; [ -n "$u" ] && echo "$u" || echo "$PUBLIC_RPC"; }
if [ "$MODE" = live ] || [ "$MODE" = read ] || [ "$MODE" = verify ]; then READ_RPC="${READ_RPC_URL:-$PUBLIC_RPC}"
else READ_RPC="${READ_RPC_URL:-$(alchemy_or_public)}"; fi
[[ "$READ_RPC" =~ $FLASHBOTS_RE ]] && stop "READ_RPC_URL is Flashbots Protect: reads need a node that answers eth_call"
RPC="${RPC_URL:-$PUBLIC_RPC}"
redact() { if [ "$READ_RPC" != "$PUBLIC_RPC" ]; then sed "s#${READ_RPC}#<alchemy>#g"; else cat; fi; }
[ "$(cast chain-id --rpc-url "$READ_RPC")" = "$ID" ] || stop "the read node is not chain $ID"

REC_FILL="$(python3 -c "import json;print((json.load(open('$RECORD')).get('mandateFill') or {}).get('address',''))")"
what_ships() { git status --porcelain -- src script/MandateFillKit.s.sol script/utils; }

nonce_both() {  # <rpc>
  local l p
  l="$(cast nonce "$DEPLOYER" --rpc-url "$1" --block latest)"; p="$(cast nonce "$DEPLOYER" --rpc-url "$1" --block pending)"
  [ "$l" = "$p" ] || stop "the deployer's nonce: latest $l, pending $p (a send is waiting; let it land first)"
  echo "$l"
}

net_check() {  # <rpc>: reactors, WETH and where the filler lands
  locked forge script "$SCRIPT" --sig 'checkNet()' --rpc-url "$1" > .forge/mandate-fill-net.out 2>&1 \
    || { redact < .forge/mandate-fill-net.out | tail -8; stop "the network check failed"; }
  FILL="$(awk '$1=="MANDATE_FILL"{print $2}' .forge/mandate-fill-net.out)"
  grep -E "REACTOR|WETH|MANDATE_FILL" .forge/mandate-fill-net.out | sed 's/^ */     /'
  [ -n "$FILL" ] || stop "no filler address printed"
}

returns_of() {  # <sig> [args…]: the first return value of a view in the kit, as forge prints it in --json
  locked forge script "$SCRIPT" --sig "$@" --rpc-url "$READ_RPC" --json 2>/dev/null | python3 -c "import json,sys
for l in sys.stdin:
    try: d=json.loads(l)
    except Exception: continue
    for v in (d.get('returns') or {}).values(): print(v['value'])"
}

# the node's own figure for the one creation (tx-handoff BINDING 2026-10-06: forge's simulation does not stand in for it)
node_gas() {  # <rpc>
  local code args salt data
  code="$(forge inspect src/helpers/MandateFill.sol:MandateFill bytecode)"
  args="$(returns_of 'fillArgs()')"; salt="$(returns_of 'saltOf(string)' MandateFill)"
  [ -n "$args" ] && [ -n "$salt" ] || stop "could not build the creation's arguments"
  data="$(cast calldata 'deployCreate3(bytes32,bytes)' "$salt" "${code}${args#0x}")"
  NODE_GAS="$(cast estimate --from "$DEPLOYER" "$CREATEX" "$data" --rpc-url "$1" 2>&1 | redact)" || stop "the node refused to estimate the creation"
  [[ "$NODE_GAS" =~ ^[0-9]+$ ]] || stop "the node's estimate is not a number: $NODE_GAS"
  echo "ok   the node's estimate for the filler's creation through CreateX: $NODE_GAS gas"
}

# What the node holds against the balance before it takes the send: gas limit x max fee, as forge 1.8.3 sets them. The limit is
# the one the rehearsal measured (forge's own simulated gas x GAS_MULT%), or the node's estimate x GAS_MULT% if that is larger. The
# max fee is 2 x base fee + tip, the tip being the median of the last 10 blocks' 20th-percentile tips (blocks at least a tenth full),
# at least 1 wei; the base fee is the larger of the latest block's and the next block's. Refuses a balance under that plus 27%: two
# full blocks of base-fee rise between this read and forge's own, while SEND and the password are typed.
hold_check() {  # <rpc>, after node_gas
  local hist bal r_limit
  hist="$(cast rpc eth_feeHistory 0xa latest '[20]' --rpc-url "$1" 2>&1)" || stop "could not read the fee history: $hist"
  bal="$(cast balance "$DEPLOYER" --rpc-url "$1" 2>&1)" || stop "could not read the deployer's balance: $bal"
  r_limit="$(python3 -c "import json;print(json.load(open('$REHEARSED')).get('gasLimit', 0))" 2>/dev/null || echo 0)"
  python3 - "$NODE_GAS" "$GAS_MULT" "$bal" "$NET" "$r_limit" "$hist" <<'EOF' || exit 1
import json, sys
gas, mult, bal = int(sys.argv[1]), int(sys.argv[2]), int(sys.argv[3]); net = sys.argv[4]; rehearsed = int(sys.argv[5])
try:
    h = json.loads(sys.argv[6])
    bases = [int(x, 16) for x in h["baseFeePerGas"]]
    tips = sorted(int(r[0], 16) for r, used in zip(h.get("reward") or [], h.get("gasUsedRatio") or []) if used >= 0.1 and int(r[0], 16) > 0)
except (ValueError, KeyError, TypeError, IndexError) as e:
    sys.exit(f"STOP: the node's fee history could not be read on {net}: {e}")
base = max(bases[-2:]); tip = max(tips[len(tips) // 2] if tips else 1, 1)
limit = max(rehearsed, gas * mult // 100); fee = 2 * base + tip; hold = limit * fee; need = hold * 127 // 100
eth = lambda w: f"{w / 10**18:.18f}"
print(f"     gas limit {limit} ({'the rehearsed limit' if limit == rehearsed else f'{mult}% of the node estimate {gas}'}), max fee {fee} wei (base fee {base}, tip {tip}): the node holds up to {eth(hold)} ETH; expected cost about {eth(gas * (base + tip))} ETH; the deployer holds {eth(bal)} ETH")
if bal < need:
    ceiling = (bal * 100 // 127 // limit - tip) // 2
    sys.exit(f"STOP: the deployer's balance is under the hold plus 27% ({eth(need)} ETH) on {net}. It passes while the base fee is under {ceiling / 1e9:.3f} gwei (now {base / 1e9:.3f}): wait for a lower base fee, or add ETH")
print("ok   the balance covers the hold with 27% to spare")
EOF
}

check() {
  [ -z "$(what_ships)" ] || stop "uncommitted changes in what gets deployed"
  locked forge test --match-path test/MandateFill.t.sol > .forge/mandate-fill-tests.out 2>&1 || { tail -20 .forge/mandate-fill-tests.out; stop "the filler's tests failed"; }
  echo "ok   test/MandateFill.t.sol: $(grep -Eo '[0-9]+ passed' .forge/mandate-fill-tests.out | head -1)"
  if [ -n "$FORK_TEST" ]; then
    env "$FORK_VAR=$READ_RPC" bash -c "lockf -k $LOCK forge test --match-path $FORK_TEST -vv" 2>&1 | redact > .forge/mandate-fill-fork.out \
      || { tail -20 .forge/mandate-fill-fork.out; stop "the fork test failed"; }
    grep -q '\[PASS\]' .forge/mandate-fill-fork.out || stop "the fork test did not run"
    echo "ok   on a fork of $NET: $(grep -c '\[PASS\]' .forge/mandate-fill-fork.out) signed UniswapX orders filled or refused through the live reactor and the live Mandate pool ($FORK_TEST)"
  else
    echo "note $NET runs the V3 Dutch reactor that Base's fork test proves (the same contract code); no fork test fills an order on $NET itself"
  fi
  net_check "$READ_RPC"
  [ -z "$(cast code "$FILL" --rpc-url "$READ_RPC" | sed 's/^0x$//')" ] || stop "code is already at $FILL on $NET"
  node_gas "$READ_RPC"
}

rehearse() {
  check
  local port=8563 local_rpc nonce block commit out
  nonce="$(nonce_both "$READ_RPC")"
  anvil --fork-url "$READ_RPC" --port "$port" --auto-impersonate --silent --compute-units-per-second 300 & apid=$!
  trap 'kill $apid 2>/dev/null || true; rm -rf broadcast/local/MandateFillKit.s.sol .forge/cache/local-mf' EXIT
  local_rpc="http://127.0.0.1:$port"
  for _ in $(seq 1 60); do cast chain-id --rpc-url "$local_rpc" >/dev/null 2>&1 && break; sleep 0.5; done
  case "$(cast rpc web3_clientVersion --rpc-url "$local_rpc")" in *anvil*) ;; *) stop "the local node is not anvil";; esac
  [ "$(cast chain-id --rpc-url "$local_rpc")" = "$ID" ] || stop "the fork is not chain $ID"
  block="$(cast block-number --rpc-url "$local_rpc")"
  export FOUNDRY_BROADCAST=broadcast/local FOUNDRY_CACHE_PATH=.forge/cache/local-mf
  out=.forge/mandate-fill-rehearse.out
  locked forge script "$SCRIPT" --sig 'fill()' --rpc-url "$local_rpc" --sender "$DEPLOYER" --unlocked --broadcast --slow \
    --gas-estimate-multiplier "$GAS_MULT" -vv > "$out" 2>&1 || { tail -30 "$out"; stop "the creation failed on the fork"; }
  local limit
  [ "$(grep -c 'Estimated total gas used for script' "$out")" = 1 ] || stop "forge did not print the gas it would send exactly once"
  limit="$(awk -F': ' '/Estimated total gas used for script/{print $2; exit}' "$out" | tr -d '[:space:]')"
  [[ "$limit" =~ ^[0-9]+$ ]] || stop "forge's gas line is not a number: $limit"
  [ $((limit * 5)) -ge $((NODE_GAS * 6)) ] || stop "at GAS_MULT=$GAS_MULT forge would send a limit of $limit gas, under the node's estimate ($NODE_GAS) plus a fifth: use a larger GAS_MULT"
  echo "ok   at GAS_MULT=$GAS_MULT forge sends a limit of $limit gas; the node's estimate ($NODE_GAS) plus a fifth is $((NODE_GAS * 6 / 5))"
  [ "$(awk '$1=="FILL"{print $2}' "$out" | lower)" = "$(echo "$FILL" | lower)" ] || stop "the filler landed elsewhere on the fork"
  [ "$(cast nonce "$DEPLOYER" --rpc-url "$local_rpc")" = "$((nonce + 1))" ] || stop "the creation did not take exactly one nonce"
  locked forge script "$SCRIPT" --sig 'checkFill(address)' "$FILL" --rpc-url "$local_rpc" >/dev/null 2>&1 || stop "the filler does not read back on the fork"
  echo "ok   on a fork of $NET at block $block: MandateFill at $FILL (nonce $nonce), hook, manager, reactors and WETH read back"
  commit="$(git rev-parse --short HEAD)"
  python3 - "$REHEARSED" "$nonce" "$FILL" "$commit" "$block" "$NODE_GAS" "$GAS_MULT" "$limit" <<'EOF'
import json, sys
f, nonce, fill, commit, block, node, mult, limit = sys.argv[1:9]
json.dump({"nonce": int(nonce), "mandateFill": fill, "commit": commit, "forkBlock": int(block), "nodeGas": int(node),
           "gasMult": int(mult), "gasLimit": int(limit)}, open(f, "w"), indent=2)
EOF
  rm -rf cache/MandateFillKit.s.sol/"$ID" 2>/dev/null || true
  echo "ok   wrote $REHEARSED; live sends this exact creation and refuses if the nonce, the commit or GAS_MULT moved"
}

record_fill() {  # <address> <broadcast record>
  python3 - "$RECORD" "$1" "$2" <<'EOF'
import json, sys
rec_path, fill, bcast = sys.argv[1:4]
text = open(rec_path).read()
d = json.loads(text)
d["mandateFill"] = {"address": fill, "record": bcast}
open(rec_path, "w").write(json.dumps(d, indent=2) + ("\n" if text.endswith("\n") else ""))
print(f"ok   mandateFill {fill} written to {rec_path}")
EOF
}

verify_fill() {  # <broadcast record>
  local left=""
  python3 script/utils/explorer_verify.py sourcify "$1" "$ID" "${VERIFY_MINUTES:-30}" || left="$left sourcify"
  python3 script/utils/explorer_verify.py verify "$1" "$ID" "${VERIFY_MINUTES:-30}" || left="$left explorer"
  [ -z "$left" ] || stop "not verified yet on:$left. The filler is LIVE and its record is written: commit $RECORD and $1. Nothing is to be sent again. Resume the verification: bash script/mandate-fill.sh $NET verify"
  echo "ok   the filler is verified on Sourcify and on $EXPLORER_URL"
}

BCAST=broadcast/MandateFillKit.s.sol/$ID/fill-latest.json
# The last send's transaction hash and the seconds since it was written, from forge's own record (empty when there is none).
sent_hash() { python3 -c "
import json, os, time, sys
p = '$BCAST'
if not os.path.exists(p): sys.exit(0)
d = json.load(open(p)); t = (d.get('transactions') or [{}])[0].get('hash')
if t: print(t, int(time.time() - int(d.get('timestamp') or 0) / 1000))
"; }
has_receipt() { cast receipt "$1" status --rpc-url "$READ_RPC" >/dev/null 2>&1; }
# What a stop after SEND tells the owner: which transaction, that it may still land, and what to run when it has.
after_send() {  # <what went wrong>
  local h; h="$(sent_hash | cut -d' ' -f1)"
  echo "STOP: $1" >&2
  if [ -n "$h" ]; then
    echo "      The send is transaction $h. It may still land: do NOT run live again." >&2
    echo "      Look: cast receipt $h --rpc-url $PUBLIC_RPC" >&2
    [ "$ID" = 1 ] && echo "      On Ethereum also: https://protect.flashbots.net/tx/$h (Protect keeps a transaction for 25 blocks, about 5 minutes)" >&2
    echo "      If it landed: bash script/mandate-fill.sh $NET record   (sends nothing: reads the filler back, writes the record, verifies)" >&2
  else
    echo "      No transaction was recorded as sent. Paste this output." >&2
  fi
  exit 1
}

record() {
  [ -z "$REC_FILL" ] || stop "$RECORD already names a mandateFill ($REC_FILL): nothing to record. To verify it again: bash script/mandate-fill.sh $NET verify"
  local h st
  h="$(sent_hash | cut -d' ' -f1)"; [ -n "$h" ] || stop "no send is recorded in $BCAST"
  st="$(cast receipt "$h" status --rpc-url "$READ_RPC" 2>/dev/null | awk '{print $1}')" || true
  [ "$st" = 1 ] || stop "transaction $h has no successful receipt on $NET (status '${st:-none}'): nothing landed"
  net_check "$READ_RPC"
  [ -n "$(cast code "$FILL" --rpc-url "$READ_RPC" | sed 's/^0x$//')" ] || stop "no code at $FILL on $NET"
  locked forge script "$SCRIPT" --sig 'checkFill(address)' "$FILL" --rpc-url "$READ_RPC" >/dev/null 2>&1 || stop "the filler does not read back from the public node"
  echo "ok   MandateFill at $FILL on $NET (transaction $h), every immutable read back from the public node"
  record_fill "$FILL" "$BCAST"
  verify_fill "$BCAST"
  echo "DONE MandateFill on $NET at $FILL. Commit $RECORD and $BCAST."
}

live() {
  if [ "$ID" = 1 ]; then [[ "$RPC" =~ $FLASHBOTS_RE ]] || stop "RPC_URL is not Flashbots Protect: run it with  RPC_URL=https://rpc.flashbots.net/fast"; fi
  [ "$(cast chain-id --rpc-url "$RPC")" = "$ID" ] || stop "the send endpoint is not chain $ID"
  [ -z "$REC_FILL" ] || stop "$RECORD already names a mandateFill ($REC_FILL)"
  [ -z "$(what_ships)" ] || stop "uncommitted changes in what gets deployed"
  [ -f "$REHEARSED" ] || stop "no rehearsal: run  bash script/mandate-fill.sh $NET rehearse  first"
  local nonce r_nonce r_commit r_fill r_mult out
  r_nonce="$(python3 -c "import json;print(json.load(open('$REHEARSED'))['nonce'])")"
  r_commit="$(python3 -c "import json;print(json.load(open('$REHEARSED'))['commit'])")"
  r_fill="$(python3 -c "import json;print(json.load(open('$REHEARSED'))['mandateFill'])")"
  # a rehearsal written before GAS_MULT existed ran at 200
  r_mult="$(python3 -c "import json;print(json.load(open('$REHEARSED')).get('gasMult', 200))")"
  [ "$GAS_MULT" = "$r_mult" ] || stop "GAS_MULT is $GAS_MULT; the rehearsal ran at $r_mult: send with GAS_MULT=$r_mult, or rehearse again"
  nonce="$(nonce_both "$READ_RPC")"
  [ "$nonce" = "$r_nonce" ] || stop "the deployer's nonce is $nonce; the rehearsal was at $r_nonce: rehearse again"
  git diff --quiet "$r_commit" HEAD -- src script/MandateFillKit.s.sol script/utils || stop "what gets deployed changed since the rehearsal at $r_commit: rehearse again"
  net_check "$READ_RPC"
  [ "$(echo "$FILL" | lower)" = "$(echo "$r_fill" | lower)" ] || stop "the filler's address moved since the rehearsal"
  [ -z "$(cast code "$FILL" --rpc-url "$READ_RPC" | sed 's/^0x$//')" ] || stop "code is already at $FILL"
  node_gas "$READ_RPC"
  hold_check "$READ_RPC"
  # an earlier send of this same creation: on Ethereum it went to Flashbots Protect, which no public node can see while it waits
  local earlier; earlier="$(sent_hash)"
  if [ -n "$earlier" ] && ! has_receipt "${earlier%% *}"; then
    [ "${earlier##* }" -gt 900 ] || stop "an earlier send (${earlier%% *}, ${earlier##* } s ago) has no receipt yet and may still land: wait 15 minutes from that send, then run live again (it re-checks the nonce and the address)"
    echo "note an earlier send (${earlier%% *}) never landed: it is ${earlier##* } s old and the deployer's nonce is still $nonce"
  fi
  echo "plan one transaction from $DEPLOYER at nonce $nonce on $NET ($ID): CreateX CREATE3 of MandateFill at $FILL"
  [ -t 0 ] || stop "live needs a terminal"
  printf 'Type SEND to deploy MandateFill from %s on %s: ' "$DEPLOYER" "$NET"; read -r word; [ "$word" = SEND ] || stop "not sent"
  out=.forge/mandate-fill-live.out
  locked forge script "$SCRIPT" --sig 'fill()' --rpc-url "$RPC" --account "$ACCOUNT" --sender "$DEPLOYER" --broadcast --slow \
    --chain "$ID" --gas-estimate-multiplier "$GAS_MULT" -vv > "$out" 2>&1 || { tail -20 "$out"; after_send "forge stopped during the send: paste this output"; }
  [ "$(awk '$1=="FILL"{print $2}' "$out" | lower)" = "$(echo "$FILL" | lower)" ] || after_send "no filler line in forge's output ($out)"
  for _ in $(seq 1 60); do [ -n "$(cast code "$FILL" --rpc-url "$READ_RPC" 2>/dev/null | sed 's/^0x$//')" ] && break; sleep 3; done
  [ -n "$(cast code "$FILL" --rpc-url "$READ_RPC" 2>/dev/null | sed 's/^0x$//')" ] || after_send "no code at $FILL after 3 minutes"
  locked forge script "$SCRIPT" --sig 'checkFill(address)' "$FILL" --rpc-url "$READ_RPC" >/dev/null 2>&1 || after_send "the filler did not read back from the public node"
  echo "ok   MandateFill at $FILL on $NET, every immutable read back from the public node"
  record_fill "$FILL" "$BCAST"
  verify_fill "$BCAST"
  echo "DONE MandateFill on $NET at $FILL. Commit $RECORD and $BCAST."
}

read_back() {
  [ -n "$REC_FILL" ] || stop "$RECORD names no mandateFill yet"
  locked forge script "$SCRIPT" --sig 'checkFill(address)' "$REC_FILL" --rpc-url "$READ_RPC" >/dev/null 2>&1 || stop "the filler does not read back"
  echo "ok   MandateFill $REC_FILL on $NET: hook, manager, reactors and WETH read back"
}

case "$MODE" in
  check) check ;;
  rehearse) rehearse ;;
  live) live ;;
  record) record ;;
  verify) [ -n "$REC_FILL" ] || stop "no mandateFill in $RECORD"; verify_fill "$(python3 -c "import json;print(json.load(open('$RECORD'))['mandateFill']['record'])")" ;;
  read) read_back ;;
  *) usage; exit 2 ;;
esac
