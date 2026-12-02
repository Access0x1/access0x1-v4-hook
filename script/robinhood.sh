#!/usr/bin/env bash
# Mandate on Robinhood Chain (4663), the main network: the hook, its door, its price gate (owned by a Safe), the stats helper,
# then the NVDA/USDG, TSLA/USDG and ETH/USDG pools. script/RobinhoodChain.s.sol holds what is sent; this file decides when.
#
#   bash script/robinhood.sh check        sends nothing: committed tree, chain, nonce 0, balance, the analysis gate, stage 1 on a
#                                         local fork of the live chain (every address checked), the live node's gas for stage 1
#   bash script/robinhood.sh check pools  sends nothing: stage 1 (or the live kit, once sent), the gate's wait passed, stage 2 with
#                                         the real split file, and a swap each way through each new pool, all on a local fork
#   (live kit and live pools run check / check pools themselves, and commit the new pin, when it is missing or stale)
#                                         check prints the hook's address and STOPS unless it is the one address of
#                                         script/utils/OneAddress.sol (HOOK), the same on Ethereum, Base, Unichain and here
#   bash script/robinhood.sh live kit     SENDS stage 1 (the number its pin records): six linked libraries, the Safe (kept where an
#                                         earlier kit made it), then through CreateX's CREATE3 (one address per contract type on every
#                                         network, nothing upgradeable) the hook at its one address, the door, the gate, the stats helper, then through the Safe the five
#                                         coins (NVDA, TSLA, USDG, native ETH, WETH) with their Chainlink feeds and the four routes, then the pot (src/helpers/HumanRebate.sol,
#                                         owned by the Safe: verified humans are paid back a tenth of the lowest fee from it), and
#                                         the tip jar (src/helpers/TipJar.sol: DONATE only, no VRF on this chain), and last the
#                                         three helpers around the stock pools (StockLens, StockShelf, AgentFloat: no owner, no setting).
#                                         The send carries no verification: right after it the wrapper checks every receipt and
#                                         writes the record, THEN submits every contract to Sourcify and to Blockscout (the explorer
#                                         the Uniswap hooklist reads on 4663; HOOKLIST.md), retrying through rate limits and
#                                         challenge pages for up to 30 minutes; what is left is carried on by `sourcify` / `explorer`
#   bash script/robinhood.sh finish kit   sends nothing: for a stage 1 that landed while its run stopped before the record was written
#   (wait WAIT, one hour (RobinhoodChain.WAIT, fixed in the gate for ever): a coin the gate lists counts that long after it is
#    added; send stage 2 while the stock feeds print (each printed within the last 12 hours; they print outside market hours too))
#   bash script/robinhood.sh live pools   SENDS stage 2 (its pin records how many): each pool opened with the pot last on both of its lists
#                                         (script/utils/PotLists.sol), its two coins approved and its first deposit, in that order
#                                         (script/utils/KitPool.sol: never an open and empty pool); then through the Safe the pot's
#                                         terms for each pool (a tenth of the lowest fee, 5 dollars of each coin a caller a day).
#   bash script/robinhood.sh serve        sends nothing live: check pools on a local fork (port 8549) that STAYS UP for the money page's
#                                         Join with a Stock Token, with stand-in split wallets, a stand-in Tesla holder and the page's
#                                         stocks block in .forge/stocks.fork.json; Ctrl-C stops it
#   bash script/robinhood.sh read         sends nothing: reads the deployment back from the chain
#   bash script/robinhood.sh check human  sends nothing: World ID's payback, the one stage of script/utils/human.sh (as Ethereum's, Base's
#                                         and Unichain's): on a fork, this tree's kit (live, or stage 1 run on the fork), the 4 sends
#                                         (the badges and HumanCheck through CreateX at their one addresses, the Safe's grant of
#                                         ISSUER_ROLE to the KMS issuer, the Safe's setHuman on the pot) BEFORE any pool when the pools
#                                         are not live (naming the check needs none), then the pools (live, or opened on the fork), a
#                                         stand-in provider in the USDG/NVDA pool, and the payback (script/RobinhoodHuman.s.sol)
#   bash script/robinhood.sh live human   SENDS those 4, right after live kit or after live pools the same day (a rehearsal made stale
#                                         by the nonce is run again first, sending nothing); writes "human" into the record; verifies
#                                         both on Sourcify and Blockscout with the retries of stage 1 (never stops the stage)
#   bash script/robinhood.sh check stocks sends nothing: every stock Chainlink prices that has a hookless USDG pool and is not listed yet
#                                         (deployments/4663.stocks.json, which `python3 script/stocks.py --check` must still match),
#                                         listed by the Safe in ONE transaction (script/RobinhoodStocks.s.sol: addCoin then addRoute for
#                                         each, one MultiSendCallOnly batch): the live node's gas for it, then the same bytes sent on a
#                                         local fork and every coin and route read back
#   bash script/robinhood.sh live stocks  SENDS that one transaction (to the Safe, from the deployer, nonce pinned to the chain's,
#                                         gas limit the live node's estimate plus a quarter), then reads every coin and route back.
#                                         Each counts after the gate's wait (one hour); then anyone may open a Mandate pool of it
#   bash script/robinhood.sh check starter  sends nothing: StockStarter (src/helpers/StockStarter.sol: a stock's Mandate pool started
#                                         with the stock alone) created through CreateX at its one address on a local fork, every
#                                         immutable read back, and the live node's gas for the same call
#   bash script/robinhood.sh live starter   SENDS that one creation from the deployer, then verifies it on Sourcify and Blockscout
#                                         in the same run and writes "starter" into deployments/4663.mandate.json
#   bash script/robinhood.sh verify human | read human
#                                         send no transaction: verify the badges and the check again (safe to repeat) | read them back
#   bash script/robinhood.sh sourcify     sends no transaction: submits to Sourcify every contract of stage 1 not verified there yet,
#                                         retrying for up to VERIFY_MINUTES (default 30); safe to run any number of times
#   bash script/robinhood.sh explorer     sends no transaction: verifies on Blockscout any contract of stage 1 not verified there,
#                                         retrying the same way
#
# The split (the wallets and their basis points) is read from a PRIVATE file, never from this repository:
#   SPLIT_FILE (default ~/.config/estate/mandate-split-4663.json), shaped like script/mandate-split.example.json.
# Every pool is opened AND given its first deposit in one run (fix round S8): SEED_NVDA_USDG, SEED_TSLA_USDG and SEED_ETH_USDG, the
# USDG side of each pool's first deposit in raw units (6 decimals), are required live; the other side (a stock, or native ETH paid
# as value) is its worth at the gate's Chainlink price read at run time. The ETH/USDG pool (0.05%, spacing 10) is there so a buy
# with ETH (access0x1.com/buy) goes through Mandate on both legs. Refused before anything is sent: a deposit under the hook's dust floors (1,000 raw units of a coin held), a base
# fee under 50 pips, a spacing under 10 with a base fee of 500 pips or more, a key already open. check pools rehearses 100 USDG a pool.
# The deployer is the keystore account ACCOUNT (default "default", 0xA121...8D73). live pools refuses unless the deployer's nonce,
# latest AND pending, is the one it was rehearsed at; live kit only needs latest and pending to agree (with CREATE3 no address follows
# from the nonce, 2026-11-29), the pin's hook to be the one address and no code to be there yet. Each live stage needs a terminal,
# the typed word SEND, then the keystore password.
# If a live stage stops part way, do not run it again: paste the output.
set -euo pipefail
self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
cd "$(dirname "$self")/.."

RPC="${RPC_URL:-https://rpc.mainnet.chain.robinhood.com}"
READ_RPC="${READ_RPC_URL:-$RPC}"  # the reads after a send (World ID's stage); the same node unless set
ACCOUNT="${ACCOUNT:-default}"
DEPLOYER=0xA121e1eF31BbF0826aa67dc01e7977e80Af58D73
NONCE_KIT=0        # the deployer has sent nothing on 4663 (check reads it live); the pin, once written, records what the fork measured
NONCE_KIT_END=""    # the nonce after each stage is measured on the fork and kept in the pin (load_pin), never typed here
NONCE_POOLS=""
NONCE_END=""
SPLIT_FILE="${SPLIT_FILE:-$HOME/.config/estate/mandate-split-4663.json}"
SCRIPT=script/RobinhoodChain.s.sol:RobinhoodChain
STATE=deployments/4663.mandate.json
KIT_RECORD=broadcast/RobinhoodChain.s.sol/4663/kit-latest.json
POOLS_RECORD=broadcast/RobinhoodChain.s.sol/4663/pools-latest.json  # holds the split's addresses: never committed
LOCAL_DIR=broadcast/local/RobinhoodChain.s.sol/4663
MANAGER=0x8366a39CC670B4001A1121B8F6A443A643e40951
USDG=0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168
NVDA=0xd0601CE157Db5bdC3162BbaC2a2C8aF5320D9EEC
TSLA=0x322F0929c4625eD5bAd873c95208D54E1c003b2d
WETH=0x0Bd7D308f8E1639FAb988df18A8011f41EAcAD73
FEEDS="0x379EC4f7C378F34a1B47E4F3cbeBCbAC3E8E9F15 0x4A1166a659A55625345e9515b32adECea5547C38 0x61B7e5650328764B076A108EFF5fa7282a1B9aD2 0x78F3556b67E17Df817D51Ef5a990cDaF09E8d3A9"
# WHAT LANDS WHERE is never typed here: `check` runs stage 1 on a fork of the live head and writes what the fork produced (every
# address, the nonce after the stage, the gas) into deployments/4663.rehearsal.json, the pin; `check pools` adds stage 2's nonces and
# gas. The live stages, `read` and `serve` take every expected address from that pin, and refuse without it or with it uncommitted. A
# code change needs one command (`check`, then `check pools`) and every number follows; the course repo's hookathon/scripts/pins-doc.py renders the documents from
# the pins and fails when one drifts. Where the addresses come from (none from a nonce): the six libraries go to their CREATE2
# addresses (salt 0), the Safe is the proxy factory's CREATE2 of the script's salt, and every kit contract is a CREATE3 through CreateX
# at its type's one address (script/utils/OneAddress.sol): the hook (its 0x28C8 bits mined once), the door, the gate, the stats
# helper, the pot, the tip jar, StockLens, StockShelf and AgentFloat (their addresses come from the stage's manifest).
PIN=deployments/4663.rehearsal.json
# the hook's one address on every network (script/utils/OneAddress.sol HOOK, mined once): read from the source, never typed here
ONE_HOOK="$(grep -oE 'address internal constant HOOK = 0x[0-9a-fA-F]{40}' script/utils/OneAddress.sol | grep -oE '0x[0-9a-fA-F]{40}')"
pin_get() { python3 -c "import json,sys;v=json.load(open('$PIN')).get(sys.argv[1]);print('' if v is None else v)" "$1"; }
EXPECT_SAFE=""; EXPECT_HOOK=""; EXPECT_DOOR=""; EXPECT_GATE=""; EXPECT_STATS=""; EXPECT_POT=""; EXPECT_TIPJAR=""
EXPECT_LENS=""; EXPECT_SHELF=""; EXPECT_FLOAT=""
load_pin() {
  [ -f "$PIN" ] || return 1
  EXPECT_SAFE="$(pin_get safe)"; EXPECT_HOOK="$(pin_get hook)"; EXPECT_DOOR="$(pin_get door)"; EXPECT_GATE="$(pin_get gate)"
  EXPECT_STATS="$(pin_get stats)"; EXPECT_POT="$(pin_get pot)"; EXPECT_TIPJAR="$(pin_get tipJar)"
  EXPECT_LENS="$(pin_get lens)"; EXPECT_SHELF="$(pin_get shelf)"; EXPECT_FLOAT="$(pin_get float)"
  NONCE_KIT="$(pin_get nonceKit)"; NONCE_KIT_END="$(pin_get nonceKitEnd)"; NONCE_POOLS="$(pin_get noncePools)"
  [ -n "$NONCE_POOLS" ] || NONCE_POOLS="$NONCE_KIT_END"
  NONCE_END="$(pin_get nonceEndPools)"
}
# why the pin no longer describes what a live stage would send, or nothing when it still does: no pin (or no stage-2 pin), a change
# in what gets deployed since that stage's rehearsal, or a deployer nonce that moved (every address follows from it)
pin_stale() {  # kit | pools
  local commit want n
  [ -f "$PIN" ] || { echo "no $PIN yet"; return; }
  if [ "$1" = kit ]; then commit="$(pin_get rehearsedAtCommit)"; want="$(pin_get nonceKit)"
  else commit="$(pin_get poolsRehearsedAtCommit)"; want="$(pin_get noncePools)"; [ -n "$want" ] || want="$(pin_get nonceKitEnd)"; fi
  [ -n "$commit" ] || { echo "stage 2 has no pin yet"; return; }
  [ "$(pin_get hook | tr '[:upper:]' '[:lower:]')" = "$(echo "$ONE_HOOK" | tr '[:upper:]' '[:lower:]')" ] || { echo "the pin's hook $(pin_get hook) is not the one address $ONE_HOOK"; return; }
  [ "$(pin_get uncommitted)" != True ] || { echo "the pin was rehearsed on an uncommitted tree"; return; }
  git cat-file -e "$commit^{commit}" 2>/dev/null || { echo "the pin's commit ${commit:0:7} is not in this repository"; return; }
  git diff --quiet "$commit" HEAD -- src script/RobinhoodChain.s.sol script/utils script/robinhood.sh foundry.toml foundry.lock lib remappings.txt \
    || { echo "what gets deployed changed since the rehearsal at ${commit:0:7}"; return; }
  [ "$1" = kit ] && return   # stage 1: no address follows from the nonce (CREATE3); kit_landed holds the send to its own nonces
  n="$(cast nonce "$DEPLOYER" --block pending --rpc-url "$RPC")"
  [ "$n" = "$want" ] || echo "the deployer's nonce is $n, the rehearsal ran at $want"
}
# a stale pin is rehearsed again here, on a fork of the live head (it sends nothing), and committed; the live stage goes on only from a
# fresh one, so every address it prints before SEND is the address it lands on
fresh_pin() {  # kit | pools
  local why
  why="$(pin_stale "$1")"
  [ -n "$why" ] || return 0
  echo "note the pin is stale ($why): rehearsing stage $([ "$1" = kit ] && echo 1 || echo 2) again now, on a fork of Robinhood Chain (sends nothing)"
  bash "$self" check "$1" || stop "the fresh rehearsal failed (above): nothing was sent"
  git add -- "$PIN" && git commit -q -m "robinhood pin, rehearsed again by live $1: $why" -- "$PIN" || stop "could not commit the new $PIN"
  load_pin
  why="$(pin_stale "$1")"; [ -z "$why" ] || stop "still stale after the fresh rehearsal: $why"
  echo "ok   the new pin is committed ($(git rev-parse --short HEAD)): on to the live stage"
}
need_pin() { load_pin || stop "no $PIN: run bash script/robinhood.sh check (and check pools), then commit it"; }
load_pin || true
# the rehearsal's first deposits: 100 USDG on the USDG side of each pool
REHEARSAL_SEED_USDG=100000000

stop() { echo "STOP: $*" >&2; exit 1; }
lower() { tr '[:upper:]' '[:lower:]'; }
same() { [ "$(echo "$1" | lower)" = "$(echo "$2" | lower)" ]; }
# 0 when every src file of commit $1 is unchanged in this tree. Files added to src since are other contracts (the lending
# helpers, the UniswapX filler), which that kit never deployed: they do not make the live kit a different build
kit_src_unchanged() { git cat-file -e "$1^{commit}" 2>/dev/null && git diff --quiet --diff-filter=MDRTUXB "$1" -- src; }
add() { python3 -c "import sys;print(sum(int(x) for x in sys.argv[1:]))" "$@"; }  # token amounts pass bash's 64 bits

# forge builds the files on disk, not the commit: a send from a half-edited tree deploys code no commit holds
clean() {
  local dirty
  dirty="$(git status --porcelain -- src script/RobinhoodChain.s.sol script/utils script/robinhood.sh foundry.toml foundry.lock lib remappings.txt "$@")"
  [ -z "$dirty" ] || stop "uncommitted changes in what gets deployed:
$dirty"
  echo "ok   src, the deploy script, its helpers and foundry.toml are committed ($(git rev-parse --short HEAD))"
}

guard() {  # <nonce the stage was rehearsed at | any>
  local want="$1"
  [ "$(cast chain-id --rpc-url "$RPC")" = 4663 ] || stop "the RPC is not Robinhood Chain"
  local latest pending
  latest="$(cast nonce "$DEPLOYER" --rpc-url "$RPC")"
  pending="$(cast nonce "$DEPLOYER" --block pending --rpc-url "$RPC")"
  [ "$latest" = "$pending" ] || stop "deployer nonce is latest $latest / pending $pending: wait for the pending send"
  [ "$want" = any ] || [ "$latest" = "$want" ] || stop "deployer nonce is $latest, this stage was rehearsed at $want"
  echo "ok   chain 4663, deployer $DEPLOYER nonce $latest (latest and pending)"
}

# the deployer's ETH against the most the stage may cost (refused below it, so a send never stops half way for gas)
ceiling() {
  local wei price gas need
  [ -f "$PIN" ] || { echo "note no pin yet: the ceiling is worked out from it after check"; return 0; }
  gas="$(python3 -c "import json;p=json.load(open('$PIN'));print(int(p['kitGas'])+int(p.get('poolGas') or 0))")"
  wei="$(cast balance "$DEPLOYER" --rpc-url "$RPC")"
  price="$(cast gas-price --rpc-url "$RPC")"
  need="$(python3 -c "print($gas * $price * 2)")"
  echo "ok   deployer holds $(cast from-wei "$wei") ETH on 4663; both stages may cost up to $(cast from-wei "$need") ETH ($gas gas, the pin's, at twice $(cast from-wei "$price" gwei) gwei)"
  [ "$(python3 -c "print(int($wei >= $need))")" = 1 ] || {
    [ "${1:-}" = live ] && stop "the deployer holds under $(cast from-wei "$need") ETH on 4663: bridge ETH to $DEPLOYER on Robinhood Chain first"
    echo "NOTE the deployer holds under that on 4663: the live stage refuses until ETH is bridged to it (the fork gives itself gas)"
  }
}

confirm() {
  [ -t 0 ] || stop "a live stage needs a terminal"
  printf 'Type SEND to send %s from %s on Robinhood Chain (4663, the MAIN network): ' "$1" "$DEPLOYER"
  read -r word
  [ "$word" = SEND ] || stop "not sent"
}

# the split from the private file, checked, as the three variables the script reads (or five stand-ins for a rehearsal)
split_env() {
  python3 - "$SPLIT_FILE" "$EXPECT_HOOK" "${1:-live}" <<'PY2'
import json, os, re, sys
path, hook, mode = sys.argv[1:4]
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
    elif a.lower() == hook.lower(): bad.append(f"wallet {i} is the hook")
    elif a.lower() in seen: bad.append(f"wallet {i} repeats {a}")
    seen.add(a.lower())
    if not isinstance(b, int) or b <= 0: bad.append(f"wallet {i}: bps {b!r}")
if sum(x.get("bps", 0) for x in w if isinstance(x.get("bps"), int)) != 10000: bad.append("the bps do not sum to 10,000")
if not isinstance(share, int) or not 1 <= share <= 3000: bad.append(f"shareBps {share!r} (1 to 3,000)")
if bad: sys.exit("STOP: split file " + path + ": " + "; ".join(bad))
print("export SPLIT_TO=" + ",".join(x["to"] for x in w))
print("export SPLIT_BPS=" + ",".join(str(x["bps"]) for x in w) + f" SHARE_BPS={share}")
for i, x in enumerate(w, 1):
    print(f"echo 'ok   split {i}: {x['to']} {x['bps']} bps ({x.get('role', '')})' >&2")
print(f"echo 'ok   swap-fee share: {share} bps of the swap fees to the same wallets' >&2")
PY2
}

# the first deposits' USDG sides: required live, the rehearsal's 100 USDG a pool on a check
seeds() {
  local v
  if [ "${1:-}" = live ]; then
    [ -n "${SEED_NVDA_USDG:-}" ] && [ -n "${SEED_TSLA_USDG:-}" ] && [ -n "${SEED_ETH_USDG:-}" ] || stop "SEED_NVDA_USDG, SEED_TSLA_USDG and SEED_ETH_USDG: the USDG side of each pool's first deposit (raw, 6 decimals); no pool opens empty"
  fi
  SEED_NVDA_USDG="${SEED_NVDA_USDG:-$REHEARSAL_SEED_USDG}"; SEED_TSLA_USDG="${SEED_TSLA_USDG:-$REHEARSAL_SEED_USDG}"
  SEED_ETH_USDG="${SEED_ETH_USDG:-$REHEARSAL_SEED_USDG}"
  for v in "$SEED_NVDA_USDG" "$SEED_TSLA_USDG" "$SEED_ETH_USDG"; do
    [[ "$v" =~ ^[0-9]+$ ]] && [ "$v" != 0 ] || stop "a first deposit's USDG side is a raw amount above 0, not '$v'"
  done
  export SEED_NVDA_USDG SEED_TSLA_USDG SEED_ETH_USDG
  echo "ok   first deposits: SEED_NVDA_USDG=$SEED_NVDA_USDG SEED_TSLA_USDG=$SEED_TSLA_USDG SEED_ETH_USDG=$SEED_ETH_USDG raw USDG; the other sides at the gate's price now"
}

# the three first deposits at the gate's Chainlink price now (sends nothing): NVDA_MAX0 (USDG) NVDA_MAX1 (NVDA), TSLA_MAX0 (TSLA)
# TSLA_MAX1 (USDG), ETH_MAX0 (ETH, wei) ETH_MAX1 (USDG), the most each JOIN may take
seed_plan() {  # rpc hook
  HOOK="$2" forge script "$SCRIPT" --sig 'seed()' --rpc-url "$1" --sender "$DEPLOYER" -vv > .forge/rh-seed.out 2>&1 \
    || { cat .forge/rh-seed.out; stop "the first deposits are refused before anything is sent (above)"; }
  grep -E "_(SHARES|MAX0|MAX1|HOLD0|HOLD1|LOWER|UPPER) " .forge/rh-seed.out | sed 's/^ */plan /'
  local n
  for n in NVDA_MAX0 NVDA_MAX1 TSLA_MAX0 TSLA_MAX1 ETH_MAX0 ETH_MAX1; do
    printf -v "$n" '%s' "$(grep -E " $n " .forge/rh-seed.out | awk '{print $2}')"
    [ -n "${!n}" ] || stop "no $n in the plan"
  done
  rm -f .forge/rh-seed.out
}

# the deployer's tokens against the first deposits (refused below them on the live chain)
holdings() {
  local rpc="$1" want token have name
  for pair in "USDG $USDG $(add "$NVDA_MAX0" "$TSLA_MAX1" "$ETH_MAX1")" "NVDA $NVDA $NVDA_MAX1" "TSLA $TSLA $TSLA_MAX0" "ETH native $ETH_MAX0"; do
    set -- $pair; name=$1; token=$2; want=$3
    if [ "$token" = native ]; then have="$(cast balance "$DEPLOYER" --rpc-url "$rpc")"   # paid as value; gas comes on top
    else have="$(cast call "$token" 'balanceOf(address)(uint256)' "$DEPLOYER" --rpc-url "$rpc" | cut -d' ' -f1)"; fi
    [ "$(python3 -c "print(int($have >= $want))")" = 1 ] || stop "the deployer holds $have $name units, the first deposits need $want"
    echo "ok   deployer holds $have $name units, the first deposits take at most $want"
  done
}

# Stage 1 landed whole: every transaction of its record has a receipt with status 1 on the chain, as many as the rehearsal sent, and
# the deployer's nonce is where the record's own nonces end. Reads only. Run right after every live send, and by finish kit.
kit_landed() {
  python3 - "$KIT_RECORD" "$PIN" "$RPC" "$DEPLOYER" <<'PY2'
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

# WAIT in words, from the gate's own wait() as the rehearsal read it (deployments/4663.rehearsal.json "wait", seconds)
wait_words() {
  python3 -c "import json,sys;w=int(json.load(open(sys.argv[1])).get('wait',0));print(f'{w // 3600} hour' + ('s' if w // 3600 != 1 else '') if w and w % 3600 == 0 else f'{w} s')" "$PIN"
}

# what the verification step reads: the live record when it names its contracts (every kit since the one address), else the send's record
verify_source() {
  if [ -f "$STATE" ] && python3 -c "import json,sys;sys.exit(0 if 'contracts' in json.load(open(sys.argv[1])) else 1)" "$STATE"; then echo "$STATE"
  else echo "$KIT_RECORD"; fi
}

# every contract of stage 1 on Sourcify, then on Blockscout, each retried through rate limits and challenge pages for up to
# VERIFY_MINUTES (default 30); never a STOP: what is left is named with the command that carries on
verify_kit() {
  local src="$1" left=""
  python3 script/utils/explorer_verify.py sourcify "$src" 4663 "${VERIFY_MINUTES:-30}" || left="$left sourcify"
  python3 script/utils/explorer_verify.py verify "$src" 4663 "${VERIFY_MINUTES:-30}" || left="$left explorer"
  if [ -z "$left" ]; then
    echo "ok   every contract of stage 1 is verified on Sourcify and on Blockscout"
  else
    for m in $left; do echo "NOTE not every contract is verified yet ($m): carry on any time with  bash script/robinhood.sh $m"; done
  fi
}

# stage 1's public record into deployments/4663.mandate.json, with every contract's name, address and constructor arguments from the
# stage's own manifest (each held to its CreateX call: script/utils/explorer_verify.py manifest), for the verification step
write_kit() {
  python3 script/utils/explorer_verify.py manifest "$KIT_RECORD" 4663 > .forge/rh-manifest.json || stop "the stage's manifest does not match its record (above)"
  python3 - "$KIT_RECORD" "$STATE" .forge/rh-manifest.json "$(pin_get wait)" "$EXPECT_HOOK" "$EXPECT_SAFE" "$EXPECT_DOOR" "$EXPECT_GATE" \
    "$EXPECT_STATS" "$EXPECT_POT" "$EXPECT_TIPJAR" "$EXPECT_LENS" "$EXPECT_SHELF" "$EXPECT_FLOAT" <<'PY2'
import json, sys
rec_path, state_path, man_path, wait, *expect = sys.argv[1:]
rec, man = json.load(open(rec_path)), json.load(open(man_path))
r = rec["returns"]
def created(name):
    found = [c["address"] for c in man["contracts"] if c["name"] == name]
    if len(found) != 1:
        sys.exit(f"STOP: stage 1's manifest names {len(found)} {name}, not 1; nothing written")
    return found[0]
got = [r["hook"]["value"], r["safe"]["value"], r["door"]["value"], r["gate"]["value"], r["stats"]["value"], r["pot"]["value"],
       r["tipJar"]["value"], created("StockLens"), created("StockShelf"), created("AgentFloat")]
for name, g, e in zip(("hook", "safe", "door", "gate", "stats", "pot", "tipJar", "lens", "shelf", "float"), got, expect):
    if g.lower() != e.lower():
        sys.exit(f"STOP: stage 1's record names the {name} {g}, the rehearsal predicted {e}; nothing written")
state = {"chainId": 4663, "deployer": rec["transactions"][0]["transaction"]["from"], "commit": rec.get("commit"),
         "hook": got[0], "safe": got[1], "door": got[2], "gate": got[3], "stats": got[4], "pot": got[5], "tipJar": got[6],
         "lens": got[7], "shelf": got[8], "float": got[9], "wait": int(wait) if wait else None,
         "libraries": rec.get("libraries", []), "contracts": man["contracts"],
         "kitTransactions": [{"hash": t["hash"], "contract": t.get("contractName"), "address": t.get("contractAddress"),
                              "function": t.get("function")} for t in rec["transactions"]]}
json.dump(state, open(state_path, "w"), indent=2)
print("wrote", state_path)
PY2
  rm -f .forge/rh-manifest.json
}

# the pools' ids into deployments/4663.mandate.json (never the split's addresses: those are on chain only)
write_pools() {
  python3 - "$POOLS_RECORD" "$STATE" <<'PY2'
import json, sys
rec_path, state_path = sys.argv[1:3]
rec = json.load(open(rec_path))
r = rec["returns"]
state = json.load(open(state_path))
state["pools"] = {
    "usdgNvda": {"poolId": r["nvdaId"]["value"], "currency0": "0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168",
                 "currency1": "0xd0601CE157Db5bdC3162BbaC2a2C8aF5320D9EEC", "fee": "0x800000", "tickSpacing": 60},
    "tslaUsdg": {"poolId": r["tslaId"]["value"], "currency0": "0x322F0929c4625eD5bAd873c95208D54E1c003b2d",
                 "currency1": "0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168", "fee": "0x800000", "tickSpacing": 60},
    "ethUsdg": {"poolId": r["ethId"]["value"], "currency0": "0x0000000000000000000000000000000000000000",
                "currency1": "0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168", "fee": "0x800000", "tickSpacing": 10},
    "transactions": [t["hash"] for t in rec["transactions"]]}
json.dump(state, open(state_path, "w"), indent=2)
print("wrote", state_path)
PY2
}

# a local fork of the live chain at its head; a rehearsal never writes into the live records
fork_up() {
  local port=8549
  anvil --fork-url "$RPC" --port "$port" --auto-impersonate --silent & apid=$!
  trap 'kill $apid 2>/dev/null || true; rm -rf broadcast/local/RobinhoodChain.s.sol .forge/cache/local' EXIT
  for _ in $(seq 1 60); do cast chain-id --rpc-url "http://127.0.0.1:$port" >/dev/null 2>&1 && break; sleep 0.5; done
  local_rpc="http://127.0.0.1:$port"
  case "$(cast rpc web3_clientVersion --rpc-url "$local_rpc")" in *anvil*) ;; *) stop "the local node is not anvil";; esac
  [ "$(cast chain-id --rpc-url "$local_rpc")" = 4663 ] || stop "the fork is not of 4663"
  # the pot's credits are read from the fork's first own block on (gate G-R3): every block in that range is local
  fork_block="$(( $(cast block-number --rpc-url "$local_rpc") + 1 ))"
  export FOUNDRY_BROADCAST=broadcast/local FOUNDRY_CACHE_PATH=.forge/cache/local
  # the fork gives the deployer gas (on the fork only: the live stage refuses without the deployer's own ETH)
  cast rpc anvil_setBalance "$DEPLOYER" 0xDE0B6B3A7640000 --rpc-url "$local_rpc" >/dev/null
  echo "note the fork gives the deployer 1 ETH of gas (fork only)"
}

kit_on_fork() {
  forge script "$SCRIPT" --sig 'kit()' --rpc-url "$local_rpc" --sender "$DEPLOYER" --unlocked --broadcast --slow -vv \
    > .forge/rh-kit.out 2>&1 || { cat .forge/rh-kit.out; stop "stage 1 failed on the fork"; }
  grep -E "^ *(SAFE|HOOK|DOOR|GATE|STATS|POT|TIPJAR|LENS|SHELF|FLOAT|CREATE3) " .forge/rh-kit.out
  got() { grep -E "^ *$1 +0x" .forge/rh-kit.out | head -1 | grep -oE '0x[0-9a-fA-F]{40}'; }
  fork_safe="$(got SAFE)"; fork_hook="$(got HOOK)"; fork_door="$(got DOOR)"; fork_gate="$(got GATE)"
  fork_stats="$(got STATS)"; fork_pot="$(got POT)"; fork_tipjar="$(got TIPJAR)"
  fork_lens="$(got LENS)"; fork_shelf="$(got SHELF)"; fork_float="$(got FLOAT)"
  for v in fork_safe fork_hook fork_door fork_gate fork_stats fork_pot fork_tipjar fork_lens fork_shelf fork_float; do [ -n "${!v}" ] || stop "the fork's stage 1 printed no ${v#fork_}"; done
  echo "HOOK ADDRESS on Robinhood Chain (4663): $fork_hook"
  same "$fork_hook" "$ONE_HOOK" || stop "the hook landed at $fork_hook on the fork, not at its one address $ONE_HOOK (script/utils/OneAddress.sol)"
  echo "ok   the hook is at its one address $ONE_HOOK, the same on Ethereum, Base, Unichain and Robinhood Chain"
  fork_wait="$(cast call "$fork_gate" 'wait()(uint256)' --rpc-url "$local_rpc" | cut -d' ' -f1)"
  echo "ok   the gate's wait is $fork_wait s (RobinhoodChain.WAIT, fixed for ever once sent): the pool stage can go out that long after stage 1"
  if [ -n "$EXPECT_HOOK" ]; then
    for pair in "safe $EXPECT_SAFE $fork_safe" "hook $EXPECT_HOOK $fork_hook" "door $EXPECT_DOOR $fork_door" "gate $EXPECT_GATE $fork_gate" \
      "stats $EXPECT_STATS $fork_stats" "pot $EXPECT_POT $fork_pot" "tipJar $EXPECT_TIPJAR $fork_tipjar" \
      "lens ${EXPECT_LENS:-none} $fork_lens" "shelf ${EXPECT_SHELF:-none} $fork_shelf" "float ${EXPECT_FLOAT:-none} $fork_float"; do
      set -- $pair
      same "$2" "$3" || echo "MOVED $1: the pin says $2, this rehearsal gives $3 (check writes the new pin; commit it)"
    done
  fi
  EXPECT_SAFE="$fork_safe"; EXPECT_HOOK="$fork_hook"; EXPECT_DOOR="$fork_door"; EXPECT_GATE="$fork_gate"
  EXPECT_STATS="$fork_stats"; EXPECT_POT="$fork_pot"; EXPECT_TIPJAR="$fork_tipjar"
  EXPECT_LENS="$fork_lens"; EXPECT_SHELF="$fork_shelf"; EXPECT_FLOAT="$fork_float"
  rm -f .forge/rh-kit.out
  fork_kit_end="$(cast nonce "$DEPLOYER" --rpc-url "$local_rpc")"
  local sent; sent="$(python3 -c "import json;print(len(json.load(open('$LOCAL_DIR/kit-latest.json'))['transactions']))")"
  [ "$fork_kit_end" = "$((NONCE_KIT + sent))" ] || stop "the fork's nonce after stage 1 is $fork_kit_end, not $NONCE_KIT + the $sent transactions forge sent"
  NONCE_KIT_END="$fork_kit_end"; NONCE_POOLS="$fork_kit_end"
  echo "ok   stage 1 on the fork: $sent transactions, every address read from the fork"
}

# the pin: what this rehearsal produced, from the fork itself (never typed)
write_pin() {
  python3 - "$PIN" "$(git rev-parse HEAD)" "$(cast block-number --rpc-url "$RPC")" "$DEPLOYER" "$NONCE_KIT" "$fork_kit_end" \
    "$EXPECT_SAFE" "$EXPECT_HOOK" "$EXPECT_DOOR" "$EXPECT_GATE" "$EXPECT_STATS" "$EXPECT_POT" "$EXPECT_TIPJAR" "$1" \
    .forge/rh-code.json "$EXPECT_LENS" "$EXPECT_SHELF" "$EXPECT_FLOAT" "$fork_wait" "$ONE_HOOK" "${REHEARSE_UNCOMMITTED:-}" <<'PY2'
import json, sys
path, commit, block, deployer, n0, n1, safe, hook, door, gate, stats, pot, jar, gas, code, lens, shelf, flt, wait, one, dirty = sys.argv[1:]
json.dump({"chainId": 4663, "chain": "robinhood", "rehearsedAtCommit": commit, **({"uncommitted": True} if dirty == "1" else {}),
           "rehearsedAtBlock": int(block), "deployer": deployer,
           "nonceKit": int(n0), "nonceKitEnd": int(n1), "oneAddressHook": one, "wait": int(wait), "safe": safe, "hook": hook, "door": door, "gate": gate, "stats": stats,
           "pot": pot, "tipJar": jar, "lens": lens, "shelf": shelf, "float": flt, "kitGas": int(gas), "code": json.load(open(code))},
          open(path, "w"), indent=2)
open(path, "a").write("\n")
print("wrote", path)
PY2
}

# stage 2's nonces and gas into the pin (check pools): every pool opened with its first deposit
pin_pools() {
  python3 - "$PIN" "$1" "$2" "$(git rev-parse HEAD)" "$NONCE_POOLS" <<'PY2'
import json, sys
path, end, gas, commit, start = sys.argv[1:]
p = json.load(open(path))
for old in ("nonceEndEmpty", "nonceEndSeeded", "poolGasSeeded"):
    p.pop(old, None)
p.update({"noncePools": int(start), "nonceEndPools": int(end), "poolGas": int(gas), "poolsRehearsedAtCommit": commit})
json.dump(p, open(path, "w"), indent=2)
open(path, "a").write("\n")
print("pinned stage 2 in", path)
PY2
}

# The gas each stage-1 transaction may use, against the limit actually sent. The limit is read from the node by the transaction's hash:
# forge's record shows the wrong limit for the Safe's calls (about 39,000 recorded where 149,000 and more was sent, measured on the
# fork 2026-11-21). The need is the LIVE node's estimate for a transaction that needs nothing earlier ones leave (the libraries, the
# Safe), and the fork's own gas used for the rest. Stops if need x 1.2 > the limit sent.
node_gas() {
  python3 - "$LOCAL_DIR/$1-latest.json" "$RPC" "$local_rpc" "$DEPLOYER" <<'PY2'
import json, subprocess, sys
path, rpc, fork, sender = sys.argv[1:5]
def rpc_call(url, method, params):
    p = subprocess.run(["cast", "rpc", method, *params, "--rpc-url", url], capture_output=True, text=True)
    return json.loads(p.stdout) if p.returncode == 0 else None
bad = 0
txs = json.load(open(path))["transactions"]
# the first call to CreateX (the hook, through CREATE3): the libraries and the Safe, where this run makes them, come before it
first_create3 = next(i for i, t in enumerate(txs) if (t["transaction"].get("to") or "").lower() == "0xba5ed099633d3b313e4d5f7bdc1305d3c28ba5ed")
for i, t in enumerate(txs):
    tx = rpc_call(fork, "eth_getTransactionByHash", [t["hash"]])
    rc = rpc_call(fork, "eth_getTransactionReceipt", [t["hash"]])
    if not tx or not rc or rc.get("status") != "0x1":
        print(f"STOP the fork has no good receipt for transaction {i}"); bad = 1; continue
    limit, used = int(tx["gas"], 16), int(rc["gasUsed"], 16)
    what = t.get("function") or t.get("contractName") or t["transactionType"]
    need, src = used, "fork used"
    if i < first_create3:  # the libraries and the Safe: nothing they need is made earlier in the stage, so the live node can price them
        where = ["--create", t["transaction"]["input"]] if t["transaction"].get("to") is None else [t["transaction"]["to"], t["transaction"]["input"]]
        p = subprocess.run(["cast", "estimate", "--from", sender, "--rpc-url", rpc, *where], capture_output=True, text=True)
        if p.returncode != 0:
            print(f"STOP the live node refused {what} (nonce {i}): {p.stderr.strip()[:160]}"); bad = 1; continue
        need, src = max(int(p.stdout.strip()), used), "live node"
    fits = need * 12 // 10 <= limit
    bad |= not fits
    print(f"{'ok  ' if fits else 'STOP'} nonce {i:>2} {what[:34]:34} needs {need:>9,} ({src}), limit sent {limit:>9,}")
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
PY2
}

# the gate's WAIT (its own wait(), RobinhoodChain.WAIT) and a minute later on the fork, and every feed with a fresh answer: when the
# stock market is shut the real feeds stop printing, so the rehearsal puts script/utils/FreshFeed.sol's code at each feed's address
# whose last print is past the 12-hour limit, holding that feed's own last answer (FORK ONLY, said aloud)
fresh_feeds() {
  local code feed answer dec round now wait
  wait="$(cast call "$EXPECT_GATE" 'wait()(uint256)' --rpc-url "$local_rpc" | cut -d' ' -f1)"
  cast rpc evm_increaseTime "$((wait + 60))" --rpc-url "$local_rpc" >/dev/null
  cast rpc evm_mine --rpc-url "$local_rpc" >/dev/null
  echo "note the fork's clock moves $((wait + 60)) s ahead: the gate's wait ($wait s) and a minute (fork only)"
  code="$(forge inspect script/utils/FreshFeed.sol:FreshFeed deployedBytecode)"
  now="$(cast block latest --field timestamp --rpc-url "$local_rpc")"
  for feed in $FEEDS; do
    read -r round answer _ updated _ <<< "$(cast call "$feed" 'latestRoundData()(uint80,int256,uint256,uint256,uint80)' --rpc-url "$local_rpc" | awk '{print $1}' | tr '\n' ' ')"
    if [ $((now - updated)) -le 43200 ]; then echo "ok   feed $feed printed $((now - updated)) s ago on the fork: kept"; continue; fi
    dec="$(cast call "$feed" 'decimals()(uint8)' --rpc-url "$local_rpc")"
    cast rpc anvil_setCode "$feed" "$code" --rpc-url "$local_rpc" >/dev/null
    cast rpc anvil_setStorageAt "$feed" 0x0 "$(cast to-uint256 "$answer")" --rpc-url "$local_rpc" >/dev/null
    cast rpc anvil_setStorageAt "$feed" 0x1 "$(cast to-uint256 "$dec")" --rpc-url "$local_rpc" >/dev/null
    cast rpc anvil_setStorageAt "$feed" 0x2 "$(cast to-uint256 "$round")" --rpc-url "$local_rpc" >/dev/null
    echo "NOTE feed $feed last printed $((now - updated)) s before the fork's clock (past the 12-hour limit): the FORK ONLY answers its last real answer $answer now"
  done
}

# the deployer's seed tokens on the fork, from the PoolManager's own balance (FORK ONLY: the live stage needs the owner's tokens)
fund_on_fork() {
  local pair name token want
  cast rpc anvil_setBalance "$MANAGER" 0xDE0B6B3A7640000 --rpc-url "$local_rpc" >/dev/null
  for pair in "USDG $USDG $(add "$NVDA_MAX0" "$TSLA_MAX1" "$ETH_MAX1" 50000000)" "NVDA $NVDA $(add "$NVDA_MAX1" 10000000000000000)" "TSLA $TSLA $(add "$TSLA_MAX0" 10000000000000000)"; do
    set -- $pair; name=$1; token=$2; want=$3
    cast send "$token" 'transfer(address,uint256)' "$DEPLOYER" "$want" --from "$MANAGER" --unlocked --rpc-url "$local_rpc" >/dev/null \
      || stop "the fork could not move $want $name units from the PoolManager"
  done
  echo "note the fork moves the first deposits, and a little for the swaps, from the PoolManager to the deployer (fork only)"
}

pools_on_fork() {
  HOOK="$1" POT="$EXPECT_POT" forge script "$SCRIPT" --sig 'pools()' --rpc-url "$local_rpc" --sender "$DEPLOYER" --unlocked \
    --broadcast --slow -vv > .forge/rh-pools.out 2>&1 || { cat .forge/rh-pools.out; stop "stage 2 failed on the fork"; }
  grep -A1 -E "NVDA_POOL|TSLA_POOL|ETH_POOL" .forge/rh-pools.out
  grep -E "_(SHARES|MAX0|MAX1|HOLD0|HOLD1|LOWER|UPPER) " .forge/rh-pools.out
  grep -E "POT_CAP" .forge/rh-pools.out
  local sent2; sent2="$(python3 -c "import json;print(len(json.load(open('$LOCAL_DIR/pools-latest.json'))['transactions']))")"
  NONCE_END=$((NONCE_POOLS + sent2))
  [ "$(cast nonce "$DEPLOYER" --rpc-url "$local_rpc")" = "$NONCE_END" ] || stop "the fork's nonce after stage 2 is not $NONCE_POOLS + the $sent2 transactions forge sent"
  used_gas pools | tee .forge/rh-pools-gas.out
  pools_gas="$(tail -1 .forge/rh-pools-gas.out | grep -oE '[0-9][0-9,]*' | tail -1 | tr -d ,)"; rm -f .forge/rh-pools-gas.out
  HOOK="$1" forge script "$SCRIPT" --sig 'swaps()' --rpc-url "$local_rpc" --sender "$DEPLOYER" --unlocked --broadcast --slow -vv \
    > .forge/rh-swaps.out 2>&1 || { cat .forge/rh-swaps.out; stop "a swap through a new pool failed on the fork"; }
  grep -q "SWAPS 6" .forge/rh-swaps.out || stop "the swaps did not all run"
  # gate G-R3 (plan 08 part R2): on each pool SETTLE UP credits the share list from the swaps' fees; the pot's COLLECT must move
  # exactly what the hook logged for it, and the node must show nothing more owed to it
  # TO_BLOCK from the node: on this Arbitrum chain the EVM's block.number is Ethereum's block (invalid range, 2026-11-21)
  FROM_BLOCK="$fork_block" TO_BLOCK="$(cast block-number --rpc-url "$local_rpc")" HOOK="$1" POT="$EXPECT_POT" forge script "$SCRIPT" --sig 'collectShare()' --rpc-url "$local_rpc" \
    --sender "$DEPLOYER" --unlocked --broadcast --slow -vv > .forge/rh-collect.out 2>&1 \
    || { cat .forge/rh-collect.out; stop "gate G-R3 failed on the fork: the output above says which check"; }
  grep -E "_POT_CREDIT_LOGS|_POT_COLLECTED" .forge/rh-collect.out
  local name pid owed
  for name in NVDA TSLA ETH; do
    pid="$(grep -A1 "${name}_POOL_ID" .forge/rh-collect.out | tail -1 | tr -d ' ')"
    owed="$(cast call "$1" 'owedOf(bytes32,address)(uint256,uint256)' "$pid" "$EXPECT_POT" --rpc-url "$local_rpc" | awk '{print $1}' | tr '\n' ' ')"
    [ "$owed" = "0 0 " ] || stop "after COLLECT the fork's hook still owes the pot $owed in the $name pool"
  done
  rm -f .forge/rh-pools.out .forge/rh-swaps.out .forge/rh-collect.out
  echo "ok   stage 2 on the fork: the three pools open with every switch on and their first deposits, a swap each way through each one, and the pot collected exactly its credited share of each (gate G-R3)"
}

state_get() { python3 -c "import json;print(json.load(open('$STATE'))['$1'])"; }

read_back() {
  local rpc="$1" hook gate safe
  hook="$EXPECT_HOOK"; gate="$EXPECT_GATE"; safe="$EXPECT_SAFE"
  [ "$(cast codesize "$hook" --rpc-url "$rpc")" -gt 0 ] || stop "no code at the hook"
  [ "$(python3 -c "print(hex(int('$hook',16) & 0x3fff))")" = 0x28c8 ] || stop "the hook's address bits are not 0x28C8"
  same "$(cast call "$hook" 'poolManager()(address)' --rpc-url "$rpc")" "$MANAGER" || stop "the hook's PoolManager"
  same "$(cast call "$hook" 'sources()(address)' --rpc-url "$rpc")" "$gate" || stop "the hook's price source is not the gate"
  same "$(cast call "$gate" 'hook()(address)' --rpc-url "$rpc")" "$hook" || stop "the gate's hook"
  same "$(cast call "$gate" 'door()(address)' --rpc-url "$rpc")" "$EXPECT_DOOR" || stop "the gate's door"
  same "$(cast call "$EXPECT_DOOR" 'hook()(address)' --rpc-url "$rpc")" "$hook" || stop "the door's hook"
  same "$(cast call "$gate" 'owner()(address)' --rpc-url "$rpc")" "$safe" || stop "the gate's owner is not the Safe"
  same "$(cast call "$EXPECT_STATS" 'hook()(address)' --rpc-url "$rpc")" "$hook" || stop "the stats helper's hook"
  echo "ok   the hook (bits 0x28C8, Robinhood Chain's PoolManager) names the gate; the gate, the door and the stats helper name the hook"
  local pot="$EXPECT_POT"
  [ "$(cast codesize "$pot" --rpc-url "$rpc")" -gt 0 ] || stop "no code at the pot"
  same "$(cast call "$pot" 'hook()(address)' --rpc-url "$rpc")" "$hook" || stop "the pot's hook"
  same "$(cast call "$pot" 'safe()(address)' --rpc-url "$rpc")" "$safe" || stop "the pot's owner is not the Safe"
  same "$(cast call "$pot" 'poolManager()(address)' --rpc-url "$rpc")" "$MANAGER" || stop "the pot's PoolManager"
  echo "ok   the pot $pot names the hook, the Safe and the PoolManager; its human check: $(cast call "$pot" 'human()(address)' --rpc-url "$rpc") (0x0 until the Safe sets it once)"
  local jar="$EXPECT_TIPJAR"
  [ "$(cast codesize "$jar" --rpc-url "$rpc")" -gt 0 ] || stop "no code at the tip jar"
  same "$(cast call "$jar" 'hook()(address)' --rpc-url "$rpc")" "$hook" || stop "the tip jar's hook"
  same "$(cast call "$jar" 'safe()(address)' --rpc-url "$rpc")" "$safe" || stop "the tip jar's Safe"
  same "$(cast call "$jar" 'poolManager()(address)' --rpc-url "$rpc")" "$MANAGER" || stop "the tip jar's PoolManager"
  same "$(cast call "$jar" 'coordinator()(address)' --rpc-url "$rpc")" 0x0000000000000000000000000000000000000000 || stop "the tip jar has a VRF coordinator on a chain with no VRF"
  [ "$(cast call "$jar" 'coins()(address[])' --rpc-url "$rpc")" = "[]" ] || stop "the tip jar has prize coins on a chain with no draw"
  echo "ok   the tip jar $jar donates through the hook (no draw on this chain: no coordinator, no prize coins)"
  [ -n "$EXPECT_LENS" ] || stop "the pin names no StockLens, StockShelf or AgentFloat: run check"
  for a in "$EXPECT_LENS" "$EXPECT_SHELF" "$EXPECT_FLOAT"; do [ "$(cast codesize "$a" --rpc-url "$rpc")" -gt 0 ] || stop "no code at $a"; done
  same "$(cast call "$EXPECT_LENS" 'gate()(address)' --rpc-url "$rpc")" "$gate" || stop "the lens's gate"
  same "$(cast call "$EXPECT_LENS" 'hook()(address)' --rpc-url "$rpc")" "$hook" || stop "the lens's hook"
  same "$(cast call "$EXPECT_SHELF" 'hook()(address)' --rpc-url "$rpc")" "$hook" || stop "the shelf's hook"
  same "$(cast call "$EXPECT_FLOAT" 'gate()(address)' --rpc-url "$rpc")" "$gate" || stop "the float's gate"
  same "$(cast call "$EXPECT_FLOAT" 'hook()(address)' --rpc-url "$rpc")" "$hook" || stop "the float's hook"
  same "$(cast call "$EXPECT_FLOAT" 'door()(address)' --rpc-url "$rpc")" "$EXPECT_DOOR" || stop "the float's door"
  echo "ok   StockLens $EXPECT_LENS and AgentFloat $EXPECT_FLOAT name the gate and the hook; StockShelf $EXPECT_SHELF names the hook"
  echo "ok   the gate's owner is the Safe $safe: owners $(cast call "$safe" 'getOwners()(address[])' --rpc-url "$rpc"), threshold $(cast call "$safe" 'getThreshold()(uint256)' --rpc-url "$rpc")"
  for coin in "NVDA $NVDA" "TSLA $TSLA" "USDG $USDG" "ETH 0x0000000000000000000000000000000000000000" "WETH $WETH"; do
    set -- $coin
    echo "ok   gate coin $1: $(cast call "$gate" 'coins(address)(address,uint8,uint8,bool,uint40,uint32)' "$2" --rpc-url "$rpc" | tr '\n' ' ')"
  done
  if [ -f "$STATE" ] && python3 -c "import json,sys;sys.exit(0 if 'pools' in json.load(open('$STATE')) else 1)"; then
    for p in usdgNvda tslaUsdg; do
      pid="$(python3 -c "import json;print(json.load(open('$STATE'))['pools']['$p']['poolId'])")"
      curator="$(cast call "$hook" 'settingsOf(bytes32)((address,uint16,uint32,uint32,address,int24,int24,int24,uint128,uint24,uint24,uint24,uint24,uint8,uint8,address,uint40,uint40,address,uint8,uint16,address,address,uint8,bytes32,address))' "$pid" --rpc-url "$rpc" | cut -c2-43)"
      same "$curator" "$DEPLOYER" || stop "the $p pool's curator is $curator"
      echo "ok   pool $p: the pot's terms (rate bps, cap0, cap1) $(cast call "$pot" 'termsOf(bytes32)(uint16,uint112,uint112)' "$pid" --rpc-url "$rpc" | tr '\n' ' ')"
      echo "ok   pool $p $pid open, curator $curator; deployer shares $(cast call "$hook" 'balanceOf(address,uint256)(uint256)' "$DEPLOYER" "$(cast to-dec "$pid")" --rpc-url "$rpc")"
    done
  fi
}


# ------------------------------------------------------------------------------------------------------------------------------
# World ID's payback on Robinhood Chain: script/utils/human.sh (one stage for every main network), with this chain's kit and pools on
# the fork through the three hooks below
ID=4663
CHAIN="Robinhood Chain"
HUMAN_SCRIPT=script/RobinhoodHuman.s.sol:RobinhoodHuman
HUMAN_FILES="script/RobinhoodHuman.s.sol script/RobinhoodChain.s.sol script/robinhood.sh"
HUMAN_SELF="bash script/robinhood.sh"
HUMAN_EXPLORER=Blockscout
. script/utils/human.sh

# 0 when STATE is this tree's kit at the one address (built from this src): POT SAFE HOOK from it
human_live_kit() {
  local kc
  [ -f "$STATE" ] || return 1
  same "$(state_get hook)" "$ONE_HOOK" || return 1
  kc="$(hjget "$STATE" commit)"
  [ -z "$kc" ] || { kit_src_unchanged "$kc"; } || return 1
  SAFE="$(state_get safe)"; HOOK="$(state_get hook)"; POT="$(state_get pot)"
  [[ "$POT" =~ ^0x[0-9a-fA-F]{40}$ ]] && ! same "$POT" "$ZERO" || stop "no pot in $STATE"
}

# on the fork: the live kit, or stage 1 run on the fork
human_fork_kit() {
  if [ "$HUMAN_LIVE_KIT" = 1 ]; then
    echo "ok   the live kit is on chain: the fork starts from it"
    EXPECT_HOOK="$HOOK"; EXPECT_POT="$POT"; EXPECT_SAFE="$SAFE"; EXPECT_GATE="$(state_get gate)"
    HUMAN_POOL_LIVE=0
    if python3 -c "import json,sys;sys.exit(0 if 'pools' in json.load(open(sys.argv[1])) else 1)" "$STATE"; then HUMAN_POOL_LIVE=1; fi
  else
    EXPECT_HOOK=""   # the pin's addresses are not compared here: stage 1 lands at the one addresses or stops
    NONCE_KIT="$(cast nonce "$DEPLOYER" --rpc-url "$local_rpc")"
    kit_on_fork
    SAFE="$EXPECT_SAFE"; HOOK="$EXPECT_HOOK"; POT="$EXPECT_POT"; HUMAN_POOL_LIVE=0
  fi
}

# on the fork: the pools (live, or opened here with their first deposits), every feed answering (the stock market may be shut), a
# stand-in provider in the USDG/NVDA pool beside its first deposit, and USDG for the stranger's and the badge holder's swaps (coin0 of
# that pool is USDG, a token), all from the PoolManager's own balance (FORK ONLY)
human_fork_pool() {
  fresh_feeds
  if [ "$HUMAN_POOL_LIVE" = 1 ]; then
    echo "ok   the live pools are open: the payback runs on the USDG/NVDA pool"
  else
    echo "note the pools are not open on Robinhood Chain: the fork opens them now (World ID's 4 sends above went out before them: naming the check needs no pool)"
    envs="$(split_env check)" || exit 1; eval "$envs"
    seeds check
    seed_plan "$local_rpc" "$HOOK"
    fund_on_fork
    holdings "$local_rpc"
    NONCE_POOLS="$(cast nonce "$DEPLOYER" --rpc-url "$local_rpc")"
    pools_on_fork "$HOOK"
  fi
  cast rpc anvil_setBalance "$MANAGER" 0xDE0B6B3A7640000 --rpc-url "$local_rpc" >/dev/null
  cast rpc anvil_setBalance "$STRANGER" 0x8AC7230489E80000 --rpc-url "$local_rpc" >/dev/null
  local pair
  for pair in "$USDG $STRANGER 300000000" "$NVDA $STRANGER 1000000000000000000" "$USDG $HUMAN_HOLDER 20000000"; do
    set -- $pair
    cast send "$1" 'transfer(address,uint256)' "$2" "$3" --from "$MANAGER" --unlocked --rpc-url "$local_rpc" >/dev/null \
      || stop "the fork could not move $3 units of $1 to $2 from the PoolManager"
  done
  echo "note the fork gives the stand-in provider 300 USDG and 1 NVDA, and the badge holder 20 USDG, from the PoolManager (fork only)"
  FORK=true JOIN0=100000000 JOIN1=1000000000000000000 HOOK="$HOOK" forge script "$HUMAN_SCRIPT" --sig 'joinAny()' --rpc-url "$local_rpc" \
    --sender "$STRANGER" --unlocked --broadcast --slow -vv > .forge/human-join.out 2>&1 \
    || { cat .forge/human-join.out; stop "the stand-in provider could not join the USDG/NVDA pool on the fork"; }
  grep -A1 JOINED .forge/human-join.out || true
  rm -f .forge/human-join.out
}

# EVERY STOCK AT ONCE (check stocks / live stocks): the Safe's one transaction from script/RobinhoodStocks.s.sol
STOCKS=script/RobinhoodStocks.s.sol:RobinhoodStocks
stocks_payload() {  # rpc -> sets stock_safe, stock_rows, stock_data (the checks of every row run inside, on that node)
  local out
  out="$(GATE="$(state_get gate)" forge script "$STOCKS" --sig 'payload(address)' "$DEPLOYER" --rpc-url "$1" 2>&1)" \
    || { echo "$out" | tail -20; stop "a row of deployments/4663.stocks.json does not pass its checks on chain"; }
  stock_safe="$(echo "$out" | grep -oE 'SAFE 0x[0-9a-fA-F]{40}' | grep -oE '0x[0-9a-fA-F]{40}')"
  stock_rows="$(echo "$out" | grep -oE 'ROWS [0-9]+' | grep -oE '[0-9]+')"
  stock_data="$(echo "$out" | grep -oE '0x6a761202[0-9a-f]+')"
  [ -n "$stock_safe" ] && [ -n "$stock_rows" ] && [ -n "$stock_data" ] || stop "the payload was not printed"
  same "$stock_safe" "$(cast call "$(state_get gate)" 'owner()(address)' --rpc-url "$1")" || stop "the Safe is not the gate's owner"
}
stocks_read() {  # rpc
  GATE="$(state_get gate)" forge script "$STOCKS" --sig 'readback()' --rpc-url "$1" 2>&1 | grep -E '^ +(ok|READ)' \
    || stop "the coins and routes do not read back"
}
stocks_check() {
  python3 script/stocks.py --check || stop "deployments/4663.stocks.json is stale: run python3 script/stocks.py and commit it"
  [ -f "$STATE" ] || stop "no $STATE: the kit is not recorded"
  forge build >/dev/null
  stocks_payload "$RPC"
  echo "ok   $stock_rows stocks pass their checks on the live chain; the Safe $stock_safe is the gate's owner"
  stock_gas="$(cast estimate "$stock_safe" "$stock_data" --from "$DEPLOYER" --rpc-url "$RPC")" \
    || stop "the live node refuses the Safe's transaction"
  echo "ok   the live node's estimate for the one transaction: $stock_gas gas"
  fork_up
  local before after
  before="$(cast call "$stock_safe" 'nonce()(uint256)' --rpc-url "$local_rpc")"
  cast send "$stock_safe" "$stock_data" --from "$DEPLOYER" --unlocked --gas-limit "$(( stock_gas * 5 / 4 ))" \
    --rpc-url "$local_rpc" --json > .forge/stocks-fork.json || stop "the Safe's transaction failed on the fork"
  [ "$(python3 -c "import json;print(int(json.load(open('.forge/stocks-fork.json'))['status'],16))")" = 1 ] || stop "status 0 on the fork"
  after="$(cast call "$stock_safe" 'nonce()(uint256)' --rpc-url "$local_rpc")"
  [ "$after" = "$((before + 1))" ] || stop "the Safe's nonce moved from $before to $after, not by one"
  echo "ok   on the fork: status 1, $(python3 -c "import json;print(int(json.load(open('.forge/stocks-fork.json'))['gasUsed'],16))") gas used, the Safe's nonce $before -> $after"
  stocks_read "$local_rpc" | tail -3
  rm -rf .forge/stocks-fork.json broadcast/local/RobinhoodStocks.s.sol
  echo "check stocks done: one Safe transaction lists $stock_rows stocks on a fork of the live chain"
}
stocks_live() {
  clean script/RobinhoodStocks.s.sol script/stocks.py deployments/4663.stocks.json
  python3 script/stocks.py --check || stop "deployments/4663.stocks.json is stale: run python3 script/stocks.py, check stocks, commit"
  [ -f "$STATE" ] || stop "no $STATE: the kit is not recorded"
  forge build >/dev/null
  guard any
  local nonce price wei need before after hash
  nonce="$(cast nonce "$DEPLOYER" --rpc-url "$RPC")"
  stocks_payload "$RPC"
  stock_gas="$(cast estimate "$stock_safe" "$stock_data" --from "$DEPLOYER" --rpc-url "$RPC")" \
    || stop "the live node refuses the Safe's transaction"
  price="$(cast gas-price --rpc-url "$RPC")"; wei="$(cast balance "$DEPLOYER" --rpc-url "$RPC")"
  need="$(python3 -c "print($stock_gas * 5 // 4 * $price * 2)")"
  [ "$(python3 -c "print(int($wei >= $need))")" = 1 ] || stop "the deployer holds $(cast from-wei "$wei") ETH, under $(cast from-wei "$need")"
  echo "ok   $stock_rows stocks, the live node's estimate $stock_gas gas (limit $(( stock_gas * 5 / 4 ))), at most $(cast from-wei "$need") ETH, nonce $nonce"
  before="$(cast call "$stock_safe" 'nonce()(uint256)' --rpc-url "$RPC")"
  confirm "ONE transaction of the Safe $stock_safe listing $stock_rows stocks on StockGate $(state_get gate) (nonce $nonce)"
  cast send "$stock_safe" "$stock_data" --account "$ACCOUNT" --from "$DEPLOYER" --nonce "$nonce" --chain 4663 \
    --gas-limit "$(( stock_gas * 5 / 4 ))" --rpc-url "$RPC" --json > .forge/stocks-live.json || stop "the send failed: paste this output"
  hash="$(python3 -c "import json;print(json.load(open('.forge/stocks-live.json'))['transactionHash'])")"
  echo "sent $hash"
  # the receipt's JSON status field, never `cast receipt … status`: its words differ by cast version ("1 (success)", "1", "true"),
  # and on 2026-11-30 the word "true" stopped a send that had landed (0x3161…a731, status 1) before its readback
  [ "$(cast receipt "$hash" --rpc-url "$RPC" --json | python3 -c "import json,sys;print(int(json.load(sys.stdin)['status'],16))")" = 1 ] \
    || stop "the receipt of $hash is not status 1"
  after="$(cast call "$stock_safe" 'nonce()(uint256)' --rpc-url "$RPC")"
  [ "$after" = "$((before + 1))" ] || stop "the Safe's nonce is $after, not $((before + 1))"
  stocks_read "$RPC" | tail -3
  rm -f .forge/stocks-live.json
  echo "live stocks done: $stock_rows stocks listed in $hash; each counts after the gate's wait"
}

# STOCKSTARTER (check starter / live starter): one CREATE3 through CreateX (script/RobinhoodStarter.s.sol)
STARTER=script/RobinhoodStarter.s.sol:RobinhoodStarter
STARTER_RECORD=broadcast/RobinhoodStarter.s.sol/4663/deploy-latest.json
starter_at() {  # rpc -> the one address, refused when code is there already
  forge script "$STARTER" --sig 'expect()' --rpc-url "$1" 2>&1 | grep -oE 'STARTER 0x[0-9a-fA-F]{40}' | grep -oE '0x[0-9a-fA-F]{40}' \
    || stop "StockStarter's one address is not free (or the record is not the one-address kit)"
}
starter_check() {
  local envs at input gas
  EXPECT_HOOK="$ONE_HOOK"; envs="$(split_env check)" || exit 1; eval "$envs"
  [ -f "$STATE" ] || stop "no $STATE: the kit is not recorded"
  forge build >/dev/null
  at="$(starter_at "$RPC")"
  echo "ok   StockStarter's one address $at holds no code on Robinhood Chain"
  fork_up
  forge script "$STARTER" --sig 'deploy()' --rpc-url "$local_rpc" --sender "$DEPLOYER" --unlocked --broadcast -vv \
    > .forge/starter-fork.out 2>&1 || { tail -30 .forge/starter-fork.out; stop "StockStarter's creation failed on the fork"; }
  grep -q "CREATE3 StockStarter $at" .forge/starter-fork.out || { grep CREATE3 .forge/starter-fork.out; stop "it did not land at $at on the fork"; }
  echo "ok   on the fork: StockStarter at $at, its hook, gate, USDG, share and lists read back"
  input="$(python3 -c "import json;print(json.load(open('broadcast/local/RobinhoodStarter.s.sol/4663/deploy-latest.json'))['transactions'][0]['transaction']['input'])")"
  gas="$(cast estimate 0xba5Ed099633D3B313e4D5F7bdc1305d3c28ba5Ed "$input" --from "$DEPLOYER" --rpc-url "$RPC")" || stop "the live node refuses the creation"
  echo "ok   the live node's estimate for the creation: $gas gas (with the split file's wallets when it exists, else stand-ins)"
  rm -rf .forge/starter-fork.out broadcast/local/RobinhoodStarter.s.sol
  echo "check starter done"
}
starter_live() {
  local envs at
  clean script/RobinhoodStarter.s.sol
  EXPECT_HOOK="$ONE_HOOK"; envs="$(split_env live)" || exit 1; eval "$envs"
  [ -f "$STATE" ] || stop "no $STATE: the kit is not recorded"
  forge build >/dev/null
  guard any
  at="$(starter_at "$RPC")"
  echo "ok   StockStarter's one address $at holds no code on Robinhood Chain"
  confirm "ONE creation: StockStarter through CreateX at $at"
  forge script "$STARTER" --sig 'deploy()' --rpc-url "$RPC" --account "$ACCOUNT" --sender "$DEPLOYER" --broadcast --slow --chain 4663 -vv \
    || echo "NOTE forge ended with an error: checking the chain"
  [ "$(cast codesize "$at" --rpc-url "$RPC")" != 0 ] || stop "no code at $at: paste this output"
  python3 - "$STATE" "$at" <<'PY2'
import json, sys
p, at = sys.argv[1:3]
d = json.load(open(p)); d["starter"] = at
json.dump(d, open(p, "w"), indent=2); open(p, "a").write("\n")
PY2
  echo "ok   StockStarter at $at; written into $STATE"
  python3 script/utils/explorer_verify.py sourcify "$STARTER_RECORD" 4663 "${VERIFY_MINUTES:-30}" \
    || echo "NOTE Sourcify not done yet: carry on with  python3 script/utils/explorer_verify.py sourcify $STARTER_RECORD 4663 30"
  python3 script/utils/explorer_verify.py verify "$STARTER_RECORD" 4663 "${VERIFY_MINUTES:-30}" \
    || echo "NOTE Blockscout not done yet: carry on with  python3 script/utils/explorer_verify.py verify $STARTER_RECORD 4663 30"
  echo "live starter done: commit $STATE and $STARTER_RECORD"
}

case "${1:-}" in
  check)
    # REHEARSE_UNCOMMITTED=1 (a check only, never a live stage): rehearse the tree on disk; the pin is marked uncommitted, and every
    # live stage takes such a pin as stale and rehearses again from the committed tree first
    if [ "${REHEARSE_UNCOMMITTED:-}" = 1 ]; then
      echo "note REHEARSE_UNCOMMITTED=1: rehearsing the tree on disk; the pin it writes is marked uncommitted (stale for every live stage)"
    else
      clean
    fi
    forge build >/dev/null
    case "${2:-kit}" in
      kit)
        NONCE_KIT="$(cast nonce "$DEPLOYER" --block pending --rpc-url "$RPC")"   # the chain's own nonce, not an older pin's
        guard "$NONCE_KIT"
        bash script/analyze.sh > .forge/rh-analyze.out 2>&1 || { tail -40 .forge/rh-analyze.out; stop "the analysis gate is not clean"; }
        rm -f .forge/rh-analyze.out
        echo "ok   the analysis gate is clean"
        fork_up
        kit_on_fork
        node_gas kit
        kit_gas="$(used_gas kit | tail -1 | grep -oE '[0-9][0-9,]*' | tail -1 | tr -d ,)"
        echo "ok   stage 1 used $kit_gas gas on the fork"
        read_back "$local_rpc"
        # every contract CREATE3 made (forge's record shows them as calls to CreateX), by the stage's own manifest
        extras="$(python3 script/utils/explorer_verify.py manifest "$LOCAL_DIR/kit-latest.json" 4663 | python3 -c "import json,sys;print(' '.join(c['name'] + '=' + c['address'] for c in json.load(sys.stdin)['contracts']))")" \
          || stop "the fork's stage named no contracts in its manifest"
        # shellcheck disable=SC2086  # one Name=address word each
        python3 script/utils/code_match.py "$LOCAL_DIR/kit-latest.json" "$local_rpc" $extras > .forge/rh-code.json \
          || stop "the fork's code is not this commit's build"
        write_pin "$kit_gas"
        ceiling check
        python3 script/utils/explorer_verify.py json "$LOCAL_DIR/kit-latest.json" 4663 > .forge/rh-explorer.out 2>&1 \
          || { cat .forge/rh-explorer.out; stop "the Blockscout files for stage 1 could not be built from the fork's record"; }
        echo "ok   Blockscout's files for every stage-1 contract build from the fork's record (constructor arguments = the bytes sent)"
        rm -rf .forge/rh-explorer.out .forge/verify-json/4663
        echo "check done: stage 1 passes on a fork; the hook at its one address $fork_hook; the live stage sends $((fork_kit_end - NONCE_KIT)) transactions. Commit $PIN"
        ;;
      pools)
        envs="$(split_env check)" || exit 1; eval "$envs"
        seeds check
        fork_up
        need_pin
        if [ -f "$STATE" ] && ! same "$(state_get hook)" "$ONE_HOOK"; then
          echo "note the live kit in $STATE (hook $(state_get hook)) is not the kit at the one address $ONE_HOOK: stage 1 runs on the fork first"
          kit_on_fork
        elif [ -f "$STATE" ]; then
          same "$(state_get hook)" "$EXPECT_HOOK" || stop "$STATE does not name the rehearsed hook"
          NONCE_POOLS="$(cast nonce "$DEPLOYER" --block pending --rpc-url "$RPC")"   # stage 2 starts from the chain's own nonce
          echo "ok   the live kit is on chain: the fork starts from it, stage 2 from nonce $NONCE_POOLS"
        else
          echo "note stage 1 is not on chain yet: the fork runs it first"
          kit_on_fork
        fi
        fresh_feeds
        seed_plan "$local_rpc" "$EXPECT_HOOK"
        fund_on_fork
        holdings "$local_rpc"
        pools_on_fork "$EXPECT_HOOK"
        pin_pools "$NONCE_END" "$pools_gas"
        echo "check pools done: stage 2 and a swap each way through each pool pass on a fork; the live stage sends $((NONCE_END - NONCE_POOLS)) transactions from nonce $NONCE_POOLS"
        ;;
      human)
        human_check
        ;;
      stocks)
        stocks_check
        ;;
      starter)
        starter_check
        ;;
      *) stop "check | check pools | check human | check stocks | check starter";;
    esac
    ;;
  live)
    case "${2:-}" in
      kit)
        clean "$PIN"
        [ ! -f "$STATE" ] || stop "$STATE exists: stage 1 was sent already"
        fresh_pin kit; need_pin; guard any
        same "$EXPECT_HOOK" "$ONE_HOOK" || stop "the pin's hook $EXPECT_HOOK is not the one address $ONE_HOOK"
        [ "$(cast codesize "$ONE_HOOK" --rpc-url "$RPC")" = 0 ] || stop "code is at the hook's one address $ONE_HOOK on Robinhood Chain already: stage 1 was sent here (a second run is refused)"
        echo "ok   no code at the hook's one address $ONE_HOOK on Robinhood Chain yet"
        ceiling live
        confirm "stage 1 (libraries, the Safe, through CreateX the hook at its one address $ONE_HOOK, the door, the gate, the stats helper, the gate's coins and routes, the pot, the tip jar, StockLens, StockShelf, AgentFloat)"
        # the send carries no verification: forge ends non-zero only when a send failed, and every receipt is checked next either way
        forge script "$SCRIPT" --sig 'kit()' --rpc-url "$RPC" --account "$ACCOUNT" --sender "$DEPLOYER" --broadcast --slow \
          --chain 4663 -vv \
          || echo "NOTE forge ended with an error: checking the chain"
        kit_landed
        write_kit
        bash "$self" read
        verify_kit "$STATE"
        echo "stage 1 sent. After $(wait_words) (the gate's wait) while the stock feeds print (each printed within the last 12 hours; they print outside market hours too): bash script/robinhood.sh check pools, then live pools"
        ;;
      pools)
        clean "$PIN"; fresh_pin pools; need_pin; guard "$NONCE_POOLS"
        envs="$(split_env live)" || exit 1; eval "$envs"   # a refusal must stop here, not pass as an empty eval
        seeds live
        [ -f "$STATE" ] || stop "no $STATE: stage 1 has not been recorded"
        same "$(state_get hook)" "$EXPECT_HOOK" || stop "$STATE names the hook $(state_get hook), not the rehearsed $EXPECT_HOOK"
        seed_plan "$RPC" "$EXPECT_HOOK"
        holdings "$RPC"
        confirm "stage 2 (the USDG/NVDA, TSLA/USDG and ETH/USDG pools with every switch on and the pot on both lists, each with its approvals and first deposit of at most NVDA pool $NVDA_MAX0 USDG + $NVDA_MAX1 NVDA, TSLA pool $TSLA_MAX0 TSLA + $TSLA_MAX1 USDG, ETH pool $ETH_MAX0 wei + $ETH_MAX1 USDG raw, then the pot's terms)"
        HOOK="$EXPECT_HOOK" POT="$EXPECT_POT" forge script "$SCRIPT" --sig 'pools()' --rpc-url "$RPC" --account "$ACCOUNT" --sender "$DEPLOYER" \
          --broadcast --slow --chain 4663 -vv
        write_pools
        bash "$self" read
        ;;
      human)
        human_live
        ;;
      stocks)
        stocks_live
        ;;
      starter)
        starter_live
        ;;
      *) stop "live kit | live pools | live human | live stocks | live starter";;
    esac
    ;;
  read)
    [ -f "$STATE" ] || stop "no $STATE yet"
    if [ "${2:-}" = human ]; then human_paths; read_human; exit 0; fi
    same "$(state_get hook)" "$EXPECT_HOOK" || stop "$STATE names the hook $(state_get hook), not the rehearsed $EXPECT_HOOK"
    read_back "$RPC"
    ;;
  finish)
    # SENDS NOTHING. For a stage 1 that landed whole while its run stopped before the record was written: checks every receipt,
    # writes deployments/4663.mandate.json from the send's own record, reads the kit back, and submits what is not yet verified.
    [ "${2:-}" = kit ] || stop "usage: bash script/robinhood.sh finish kit"
    [ -f "$KIT_RECORD" ] || stop "no $KIT_RECORD: stage 1 has not been sent"
    [ ! -f "$STATE" ] || stop "$STATE exists: stage 1 is recorded already"
    need_pin
    kit_landed
    write_kit
    bash "$self" read
    verify_kit "$STATE"
    echo "stage 1 recorded. After $(wait_words) (the gate's wait) while the stock feeds print (each printed within the last 12 hours; they print outside market hours too): bash script/robinhood.sh check pools, then live pools"
    ;;
  sourcify)
    # sends no transaction; safe to run any number of times: what is verified already is skipped
    src="$(verify_source)"; [ -f "$src" ] || stop "no $STATE and no $KIT_RECORD: stage 1 has not been sent"
    forge build >/dev/null
    python3 script/utils/explorer_verify.py sourcify "$src" 4663 "${VERIFY_MINUTES:-30}" \
      || echo "NOTE not every contract is on Sourcify yet: run bash script/robinhood.sh sourcify again later"
    ;;
  explorer)
    src="$(verify_source)"; [ -f "$src" ] || stop "no $STATE and no $KIT_RECORD: stage 1 has not been sent"
    forge build >/dev/null
    python3 script/utils/explorer_verify.py verify "$src" 4663 "${VERIFY_MINUTES:-30}" \
      || echo "NOTE not every contract is on Blockscout yet: run bash script/robinhood.sh explorer again later (the hooklist reads Blockscout only)"
    ;;
  serve)
    # SENDS NOTHING LIVE. The whole kit on a local fork that STAYS UP, for the pages: stage 1, the gate's wait, stage 2 with its first
    # deposits, the swaps and the pot's COLLECT (exactly as check pools), then a stand-in Stock Token holder with
    # TSLA from the PoolManager, and the page's stocks block in .forge/stocks.fork.json. Stand-in split wallets only: the private
    # split file is never read here. Build the money page against it with
    #   MANDATE_STOCKS_FILE=.forge/stocks.fork.json MANDATE_STOCKS_RPC_URL=http://127.0.0.1:8549 (app/extend/components/stock-join-panel.tsx)
    # and stop it with Ctrl-C. Every account on it is impersonated by anvil: nothing is signed.
    SPLIT_FILE=/nonexistent/stand-in-split; envs="$(split_env check)" || exit 1; eval "$envs"
    seeds check
    fork_up
    if [ -f "$STATE" ]; then   # the live kit is on chain (as check pools): the fork starts from it
      same "$(state_get hook)" "$EXPECT_HOOK" || stop "$STATE does not name the rehearsed hook"
      NONCE_POOLS="$(cast nonce "$DEPLOYER" --block pending --rpc-url "$RPC")"
      echo "ok   the live kit is on chain: the fork starts from it, stage 2 from nonce $NONCE_POOLS"
    else
      kit_on_fork
    fi
    fresh_feeds
    seed_plan "$local_rpc" "$EXPECT_HOOK"
    fund_on_fork
    pools_on_fork "$EXPECT_HOOK"
    HOLDER="0x$(cast keccak 'mandate.stock-joiner' | cut -c27-66)"
    cast rpc anvil_setBalance "$HOLDER" 0x16345785D8A0000 --rpc-url "$local_rpc" >/dev/null
    cast send "$TSLA" 'transfer(address,uint256)' "$HOLDER" 50000000000000000 --from "$MANAGER" --unlocked --rpc-url "$local_rpc" >/dev/null \
      || stop "the fork could not move 0.05 TSLA from the PoolManager to the stand-in holder"
    echo "note the fork gives a stand-in Stock Token holder ($HOLDER, no key) 0.1 ETH of gas and 0.05 TSLA from the PoolManager (fork only)"
    # anvil's own dev account 1 (anvil signs for it: a permit needs a signature, which an impersonated account cannot make)
    SIGNER=0x70997970C51812dc3A010C7d01b50e0d17dc79C8
    cast send "$TSLA" 'transfer(address,uint256)' "$SIGNER" 50000000000000000 --from "$MANAGER" --unlocked --rpc-url "$local_rpc" >/dev/null \
      || stop "the fork could not move 0.05 TSLA from the PoolManager to anvil's dev account 1"
    echo "note the fork gives anvil's dev account 1 ($SIGNER) 0.05 TSLA, to sign a permit on the fork (fork only)"
    key_id() { cast keccak "$(cast abi-encode 'f(address,address,uint24,int24,address)' "$1" "$2" 8388608 "${3:-60}" "$EXPECT_HOOK")"; }
    python3 - "$EXPECT_HOOK" "$EXPECT_GATE" "$USDG" "$NVDA" "$TSLA" "$(key_id "$USDG" "$NVDA")" "$(key_id "$TSLA" "$USDG")" "$(key_id 0x0000000000000000000000000000000000000000 "$USDG" 10)" > .forge/stocks.fork.json <<'PY2'
import json, sys
hook, gate, usdg, nvda, tsla, nvda_id, tsla_id, eth_id = sys.argv[1:9]
pool = lambda i, label, c0, c1, sp=60: {"id": i, "label": label, "key": {"currency0": c0, "currency1": c1, "fee": 8388608, "tickSpacing": sp}}
print(json.dumps({
    "about": "A LOCAL FORK of Robinhood Chain (script/robinhood.sh serve): the predicted addresses, deployed on the fork only.",
    "chainId": 4663, "chainName": "Robinhood Chain (local fork)", "deployed": True, "hook": hook, "gate": gate,
    "pools": [pool(nvda_id, "USDG / NVIDIA", usdg, nvda), pool(tsla_id, "Tesla / USDG", tsla, usdg), pool(eth_id, "ETH / USDG", "0x0000000000000000000000000000000000000000", usdg, 10)],
    "coins": [tsla, nvda, usdg, "0x0000000000000000000000000000000000000000", "0x0Bd7D308f8E1639FAb988df18A8011f41EAcAD73"],
}, indent=2))
PY2
    echo "ok   the page's stocks block: .forge/stocks.fork.json; the fork: $local_rpc; the holder: $HOLDER"
    echo "SERVING (Ctrl-C stops the fork)"
    wait "$apid"
    ;;
  verify)
    [ "${2:-}" = human ] || stop "verify human"
    human_paths
    human_verify
    ;;
  *) echo "usage: bash script/robinhood.sh check | check pools | check human | serve | live kit | finish kit | live pools | live human | read | read human | verify human | sourcify | explorer" >&2; exit 2;;
esac
