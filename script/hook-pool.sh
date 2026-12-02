#!/usr/bin/env bash
# The first pool of the build named Hook (src/Hook.sol, 0x26d7...68c0) on Ethereum: ETH / USDC at a FIXED 0.05% fee, spacing 10,
# with every switch the live pool has (receipts, standing exits, the swap-fee share and its lists, a pot of its own with the
# human check and terms), opened at Chainlink's price with its first deposit in the same run (script/HookPool.s.sol).
#
#   SEED1=<raw USDC> bash script/hook-pool.sh ethereum rehearse   a fork of Ethereum from the deployer's real balances: the six
#                                                                 sends, then (fork only) a swap each way and half an exit
#   SEED1=<the same> RPC_URL=https://rpc.flashbots.net/fast bash script/hook-pool.sh ethereum live
#                                                                 SENDS the six transactions from the keystore account, records
#                                                                 the pool, verifies the pot on Etherscan and Sourcify
#   bash script/hook-pool.sh ethereum record                      after a live run that landed but stopped before its record: sends nothing
#   bash script/hook-pool.sh ethereum read                        reads the recorded pool back from the chain; sends nothing
#
# SEED1 is the most the first deposit may take of USDC, in raw units (6 decimals); its worth of ETH follows at Chainlink's price.
# MANAGER_FEE_BPS (default 1000 = 10%; the hook's limit is 2000) is the manager's share of gain. The split comes from the private
# file SPLIT_FILE (default ~/.config/estate/mandate-split-1.json), the same file the live pool was opened from.
set -euo pipefail
self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
cd "$(dirname "$self")/.."
mkdir -p .forge
stop() { echo "STOP: $*" >&2; exit 1; }
LOCK=/tmp/claude-502/heavy.lock
locked() { mkdir -p "$(dirname "$LOCK")"; lockf -k "$LOCK" "$@"; }
ALCHEMY=~/Desktop/claude/fleet/scripts/alchemy-rpc.sh
ACCOUNT="${ACCOUNT:-default}"
DEPLOYER=0xA121e1eF31BbF0826aa67dc01e7977e80Af58D73
SCRIPT=script/HookPool.s.sol:HookPool; SIG_POOL='hookPool()'; SIG_PROVE='hookProve()'; RUNFILE=HookPool.s.sol; RUNNAME=hookPool
USDG=0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168
SENDS=6

NET="${1:-}"; MODE="${2:-}"
case "$NET" in
  ethereum) ID=1;    PUBLIC_RPC=https://ethereum-rpc.publicnode.com;;
  base)     ID=8453; PUBLIC_RPC=https://mainnet.base.org;;
  unichain) ID=130;  PUBLIC_RPC=https://mainnet.unichain.org;;
  robinhood) ID=4663; PUBLIC_RPC=https://rpc.mainnet.chain.robinhood.com;;
  *) awk 'NR>1 && /^set -euo pipefail/{exit} NR>1' "$self"; exit 2;;
esac
RECORD=deployments/$ID.mandate.json; REHEARSED=.forge/hook-pool-rehearsed-$ID.json
[ "$ID" != 4663 ] || { SCRIPT=script/HookPoolUsdg.s.sol:HookPoolUsdg; SIG_POOL='usdgPool()'; SIG_PROVE='usdgProve()'; RUNFILE=HookPoolUsdg.s.sol; RUNNAME=usdgPool; }
jrec() { python3 -c "import json,sys;d=json.load(open('$RECORD'));[d:=d[k] for k in sys.argv[1].split('.')];print(d)" "$1"; }
export HOOK; HOOK="$(jrec access0x1Hook.address)"
export HUMAN_CHECK; HUMAN_CHECK="$(jrec human.humanCheck)"
export MANAGER_FEE_BPS="${MANAGER_FEE_BPS:-1000}"
READ_RPC="${READ_RPC_URL:-$( { bash "$ALCHEMY" "$ID" 2>/dev/null || true; } | grep . || echo "$PUBLIC_RPC")}"
[ "$MODE" = live ] || [ "$MODE" = read ] || [ "$MODE" = record ] && READ_RPC="${READ_RPC_URL:-$PUBLIC_RPC}"
RPC="${RPC_URL:-$PUBLIC_RPC}"
redact() { sed "s#${READ_RPC}#<node>#g"; }
[ "$(cast chain-id --rpc-url "$READ_RPC")" = "$ID" ] || stop "the read node is not chain $ID"

split_env() {  # the private split file as the three variables the script reads; the wallets are never printed
  python3 - "${SPLIT_FILE:-$HOME/.config/estate/mandate-split-$ID.json}" <<'PY'
import json, os, re, sys
path = sys.argv[1]
if not os.path.exists(path): sys.exit(f"STOP: no split file at {path} (see script/mandate-split.example.json)")
d = json.load(open(path)); w = d.get("wallets") or []; share = d.get("shareBps")
ok = 1 <= len(w) <= 7 and all(re.fullmatch(r"0x[0-9a-fA-F]{40}", str(x.get("to", ""))) and isinstance(x.get("bps"), int) for x in w)
if not ok or sum(x["bps"] for x in w) != 10000 or not isinstance(share, int) or not 1 <= share <= 3000:
    sys.exit("STOP: split file " + path + ": 1 to 7 wallets, bps summing to 10,000, shareBps 1 to 3,000")
print("export SPLIT_TO=" + ",".join(x["to"] for x in w))
print("export SPLIT_BPS=" + ",".join(str(x["bps"]) for x in w) + f" SHARE_BPS={share}")
print(f"echo 'ok   split: {len(w)} wallets from the private file, {share} bps of the swap fees to the same wallets and the pot' >&2")
PY
}
need_seed() { case "${SEED1:-}" in ''|*[!0-9]*|0) stop "set SEED1, the most the first deposit may take of USDC in raw units (6 decimals)";; esac; export SEED1; }
clean() { [ -z "$(git status --porcelain -- src script/HookPool.s.sol script/hook-pool.sh script/MainnetKit.s.sol script/utils)" ] || stop "uncommitted changes in what gets sent"; }
nonce_both() { local l p; l="$(cast nonce "$DEPLOYER" --rpc-url "$1" --block latest)"; p="$(cast nonce "$DEPLOYER" --rpc-url "$1" --block pending)"
  [ "$l" = "$p" ] || stop "the deployer's nonce: latest $l, pending $p (a send is waiting)"; echo "$l"; }
val() { grep -E "^ *$2 " "$1" | tail -1 | awk '{print $2}'; }   # <output file> <NAME>
pool_id() { awk '/POOL_ID/{getline; print $1}' "$1" | tail -1; }

read_back() {  # <rpc> <pot> <pool id>
  local cur bal
  cur="$(cast call "$HOOK" 'shareOf(bytes32)((address[],uint16[]))' "$3" --rpc-url "$1")"
  case "$(echo "$cur" | tr '[:upper:]' '[:lower:]')" in *"$(echo "${2#0x}" | tr '[:upper:]' '[:lower:]')"*) ;; *) stop "the pool's share list does not name the pot $2";; esac
  [ "$(cast call "$2" 'hook()(address)' --rpc-url "$1")" = "$HOOK" ] || stop "the pot's hook is not $HOOK"
  [ "$(cast call "$2" 'human()(address)' --rpc-url "$1")" = "$HUMAN_CHECK" ] || stop "the pot's human check is not $HUMAN_CHECK"
  bal="$(cast call "$HOOK" 'balanceOf(address,uint256)(uint256)' "$DEPLOYER" "$3" --rpc-url "$1" | awk '{print $1}')"
  [ "$bal" -gt 0 ] || stop "the deployer holds no shares of the pool"
  echo "ok   pool $3 on $HOOK reads back: the share list names the pot $2, the pot names this hook and the human check, the deployer holds $bal shares"
}

finish() {  # <pot> <pool id>: the read-back, the record and the pot's verification; sends nothing
  local pot="$1" id="$2" args
  read_back "$READ_RPC" "$pot" "$id"
  python3 - "$RECORD" "$pot" "$id" "$(python3 -c "import json,sys;print(json.load(open(sys.argv[1]))['commit'])" "$REHEARSED")" "$MANAGER_FEE_BPS" broadcast/$RUNFILE/$ID/$RUNNAME-latest.json <<'PY'
import json, sys
f, pot, pid, commit, fee, run = sys.argv[1:7]
d = json.load(open(f))
d["access0x1Hook"]["pool"] = {"poolId": pid, "currency0": "0x0000000000000000000000000000000000000000", "currency1": (d.get("pool") or {}).get("currency1") or "0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168",
  "fee": 500, "tickSpacing": 10, "managerFeeBps": int(fee), "pot": pot, "commit": commit, "transactions": [t["hash"] for t in json.load(open(run))["transactions"]]}
json.dump(d, open(f, "w"), indent=2); open(f, "a").write("\n")
PY
  echo "ok   LIVE: pool $id; recorded in $RECORD (commit it)"
  args="$(cast abi-encode 'f(address,address)' "$HOOK" "$(cast call "$pot" 'safe()(address)' --rpc-url "$READ_RPC")")"
  set +e; . ~/.config/estate/etherscan.env 2>/dev/null; set -e
  ETHERSCAN_API_KEY="${ETHERSCAN_API_KEY:-}" locked forge verify-contract "$pot" src/helpers/HumanRebate.sol:HumanRebate --constructor-args "$args" --chain "$ID" --watch 2>&1 | tail -4 || echo "note Etherscan did not finish: run it again"
  locked forge verify-contract "$pot" src/helpers/HumanRebate.sol:HumanRebate --constructor-args "$args" --chain "$ID" --verifier sourcify --watch 2>&1 | tail -3 || echo "note Sourcify did not finish"
}

case "$MODE" in
  rehearse)
    need_seed; clean; eval "$(split_env)"; nonce="$(nonce_both "$READ_RPC")"
    pot="$(cast compute-address "$DEPLOYER" --nonce "$nonce" | awk '{print $NF}')"
    port=8568; anvil --fork-url "$READ_RPC" --port "$port" --auto-impersonate --silent & apid=$!; trap 'kill $apid 2>/dev/null || true' EXIT
    local_rpc="http://127.0.0.1:$port"; for _ in $(seq 1 60); do cast chain-id --rpc-url "$local_rpc" >/dev/null 2>&1 && break; sleep 0.5; done
    [ "$(cast chain-id --rpc-url "$local_rpc")" = "$ID" ] || stop "the fork is not chain $ID"
    STANDIN=0
    if [ "$ID" = 4663 ] && [ "$(cast call "$USDG" 'balanceOf(address)(uint256)' "$DEPLOYER" --rpc-url "$local_rpc" | awk '{print $1}')" -lt "$SEED1" ]; then
      [ "${STANDIN_USDG:-0}" = 1 ] || stop "the deployer holds less than $SEED1 raw USDG on Robinhood Chain: put USDG in the wallet, or rehearse with STANDIN_USDG=1 (a fork-only stand-in; live then refuses)"
      pm="$(cast call "$HOOK" 'poolManager()(address)' --rpc-url "$local_rpc")"
      cast rpc anvil_setBalance "$pm" 0x8AC7230489E80000 --rpc-url "$local_rpc" >/dev/null
      cast send "$USDG" 'transfer(address,uint256)' "$DEPLOYER" "$SEED1" --from "$pm" --unlocked --rpc-url "$local_rpc" >/dev/null || stop "the stand-in USDG could not be given on the fork"
      STANDIN=1; echo "note STAND-IN: the fork gave the deployer $SEED1 raw USDG it does not hold on the chain; this rehearsal does not unlock live"
    fi
    out=.forge/hook-pool-rehearse.out
    locked forge script "$SCRIPT" --sig "$SIG_POOL" --rpc-url "$local_rpc" --sender "$DEPLOYER" --unlocked --broadcast --slow -vv > "$out" 2>&1 \
      || { tail -30 "$out" | redact; stop "the pool run failed on the fork (above), from the deployer's real balances"; }
    [ "$(cast nonce "$DEPLOYER" --rpc-url "$local_rpc")" = "$((nonce + SENDS))" ] || stop "the run did not take exactly $SENDS nonces"
    [ "$(val "$out" POT | tr '[:upper:]' '[:lower:]')" = "$(echo "$pot" | tr '[:upper:]' '[:lower:]')" ] || stop "the pot did not land at $pot"
    id="$(pool_id "$out")"; read_back "$local_rpc" "$pot" "$id"
    spent="$(python3 -c "print($(cast balance "$DEPLOYER" --rpc-url "$READ_RPC") - $(cast balance "$DEPLOYER" --rpc-url "$local_rpc"))")"
    cast rpc anvil_setBalance "$DEPLOYER" 0x8AC7230489E80000 --rpc-url "$local_rpc" >/dev/null
    pout=.forge/hook-pool-prove.out
    POT="$pot" SWAP_WEI="$(( $(val "$out" MAX0) / 20 ))" locked forge script "$SCRIPT" --sig "$SIG_PROVE" --rpc-url "$local_rpc" --sender "$DEPLOYER" --unlocked --broadcast --slow -vv > "$pout" 2>&1 \
      || { tail -30 "$pout" | redact; stop "the swap-and-exit proof failed on the fork (above)"; }
    grep -E "SWAP_OUT_USDC|SWAP_OUT_USDG|SWAP_BACK_WEI|EXIT0|EXIT1|POT_OWED0|POT_OWED1" "$pout" | sed 's/^ */     /'
    python3 -c "import json,sys;json.dump({'nonce':int(sys.argv[1]),'commit':sys.argv[2],'seed1':sys.argv[3],'managerFeeBps':sys.argv[4],'pot':sys.argv[5],'poolId':sys.argv[6],'max0':sys.argv[7],'weiSpentOnFork':sys.argv[8],'standin':sys.argv[10]},open(sys.argv[9],'w'),indent=2)" \
      "$nonce" "$(git rev-parse --short HEAD)" "$SEED1" "$MANAGER_FEE_BPS" "$pot" "$id" "$(val "$out" MAX0)" "$spent" "$REHEARSED" "$STANDIN"
    echo "ok   rehearsed on a fork of $NET from the deployer's real balances: nonce $nonce, $SENDS sends, pot $pot, pool $id,"
    echo "     first deposit at most $(val "$out" MAX0) wei and $SEED1 raw USDC, $spent wei left the deployer in all (deposit and gas at the fork's price); wrote $REHEARSED";;
  live)
    need_seed; clean; [ -f "$REHEARSED" ] || stop "rehearse first"
    eval "$(split_env)"; nonce="$(nonce_both "$READ_RPC")"
    python3 -c "import json,sys;d=json.load(open(sys.argv[1]));assert d.get('standin','0')=='0','the rehearsal used stand-in coins: rehearse again from the real balance'; assert (d['commit'],d['nonce'],d['seed1'],d['managerFeeBps'])==(sys.argv[2],int(sys.argv[3]),sys.argv[4],sys.argv[5]),'the rehearsal was for commit %s, nonce %s, SEED1 %s, manager fee %s: rehearse again'%(d['commit'],d['nonce'],d['seed1'],d['managerFeeBps'])" \
      "$REHEARSED" "$(git rev-parse --short HEAD)" "$nonce" "$SEED1" "$MANAGER_FEE_BPS" || exit 1
    pot="$(python3 -c "import json,sys;print(json.load(open(sys.argv[1]))[\"pot\"])" "$REHEARSED")"
    [ "$ID" != 1 ] || [[ "$RPC" =~ ^https://rpc\.flashbots\.net ]] || stop "Ethereum sends go through Flashbots Protect: RPC_URL=https://rpc.flashbots.net/fast"
    [ -t 0 ] || stop "live needs a terminal"
    echo "This SENDS $SENDS transactions on $NET (chain $ID) from $DEPLOYER from nonce $nonce: the pot's creation (at $pot), OPEN of the ETH / USDC pool"
    echo "at a fixed 0.05% on $HOOK (manager's fee $MANAGER_FEE_BPS bps), the USDC approval, the first deposit (at most $SEED1 raw USDC and its"
    echo "worth of ETH), and the Safe's two calls on the pot."
    read -r -p "Type SEND to send them: " word; [ "$word" = SEND ] || stop "not sent"
    out=.forge/hook-pool-live.out
    forge script "$SCRIPT" --sig "$SIG_POOL" --rpc-url "$RPC" --account "$ACCOUNT" --sender "$DEPLOYER" --broadcast --slow --chain "$ID" -vv 2>&1 | tee "$out" \
      || stop "the run stopped: paste the output, do not run it again"
    id="$(pool_id "$out")"; [ -n "$id" ] || stop "no pool id in the output: paste it, do not run it again"
    for _ in $(seq 1 90); do [ "$(cast nonce "$DEPLOYER" --rpc-url "$READ_RPC")" -ge "$((nonce + SENDS))" ] && break; sleep 2; done
    finish "$pot" "$id";;
  record)  # for a run that LANDED while live stopped before writing the record: sends nothing
    [ -f "$REHEARSED" ] || stop "no rehearsal file"
    finish "$(python3 -c "import json,sys;print(json.load(open(sys.argv[1]))['pot'])" "$REHEARSED")" "$(python3 -c "import json,sys;print(json.load(open(sys.argv[1]))['poolId'])" "$REHEARSED")";;
  read)
    read_back "$READ_RPC" "$(jrec access0x1Hook.pool.pot)" "$(jrec access0x1Hook.pool.poolId)";;
  *) awk 'NR>1 && /^set -euo pipefail/{exit} NR>1' "$self"; exit 2;;
esac
