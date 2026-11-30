#!/usr/bin/env bash
# PrivateSwap beside the live Mandate hook (plan 08 part S): on ETHEREUM (chain 1, first for confidential swaps, owner 2026-11-30) or on
# Unichain Sepolia (1301, the default when no network is named, so the older command lines keep working).
#
#   bash script/private-swap.sh [ethereum] check     sends nothing: the deploy script on a fork of the live chain at its head, beside the
#                                                    hook and the ETH/USDC pool the record names; a bound wallet seals and a block later
#                                                    runs a real swap through that pool; the guardian blocks the person
#                                                    (test/fork/PrivateSwap.fork.t.sol); the node's gas for the creation; the
#                                                    verification payload recompiled to the build, with a one-byte control
#   bash script/private-swap.sh ethereum rehearse    sends nothing: check, then the deploy itself on a local anvil fork of Ethereum at its
#                                                    head with the REAL constructor arguments (the record's issuer and Safe), from the
#                                                    deployer at its live nonce; the read-back; writes .forge/private-swap-rehearsed-1.json
#                                                    (nonce, address, gas, commit), which live requires
#   RPC_URL=https://rpc.flashbots.net/fast bash script/private-swap.sh ethereum live
#                                                    SENDS one transaction (the PrivateSwap contract) from the keystore account ACCOUNT
#                                                    through Flashbots Protect, never Ethereum's public mempool; refuses unless the
#                                                    rehearsal matches this commit and the nonce; verifies it on Etherscan AND Sourcify in
#                                                    the same run (one not read back verified fails the run, `verify` resumes it); reads
#                                                    hook(), issuer() and guardian() back from the public node; writes "privateSwap" into
#                                                    deployments/1.mandate.json and the sealed swap runner's production config
#   bash script/private-swap.sh ethereum verify      sends no transaction: verifies the recorded PrivateSwap on Etherscan and Sourcify again
#   bash script/private-swap.sh [ethereum] read      sends nothing: reads the recorded PrivateSwap back from the chain
#   bash script/private-swap.sh live                 Unichain Sepolia: SENDS the deploy (needs ISSUER and GUARDIAN, the owner's), verifies
#                                                    it on Uniscan, records it in deployments/1301.mandate.json and app/deployment.json
#
# On Ethereum nothing is asked of the owner but the keystore password: ISSUER is the record's human.issuer (the KMS badge issuer that
# signs PrivateBinding) and GUARDIAN the record's Safe (the only account that may block an ID; it must hold code). Ethereum's reads and
# forks go to Alchemy (~/Desktop/claude/fleet/scripts/alchemy-rpc.sh 1; the keyed URL is never printed), its send to Flashbots Protect,
# its post-send reads to the public node (Flashbots Protect refuses eth_call).
# The deployer is the keystore account ACCOUNT (default "default", 0xA121...8D73). It carries an EIP-7702 delegation on Ethereum: that
# changes nothing for a creation (the address still follows the nonce), checked by the rehearsal.
# One heavy job at a time on this Mac: each forge run here waits for the shared lock /tmp/claude-502/heavy.lock.
# If live stops part way, do not run it again: paste the output.
set -euo pipefail
self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
cd "$(dirname "$self")/.."
mkdir -p .forge

NET=unichain-sepolia
case "${1:-}" in ethereum|unichain-sepolia) NET="$1"; shift;; esac
MODE="${1:-}"

ACCOUNT="${ACCOUNT:-default}"
DEPLOYER=0xA121e1eF31BbF0826aa67dc01e7977e80Af58D73
LOCK=/tmp/claude-502/heavy.lock
ALCHEMY=~/Desktop/claude/fleet/scripts/alchemy-rpc.sh
FLASHBOTS_RE='^https://rpc\.flashbots\.net(/fast)?/?(\?.*)?$'
case "$NET" in
  ethereum)
    ID=1; PUBLIC_RPC=https://ethereum-rpc.publicnode.com
    VERIFIER_URL="https://api.etherscan.io/v2/api?chainid=1"; EXPLORER_URL=https://etherscan.io
    RECORD=deployments/1.mandate.json; PAGES=""
    RUNNER_CONFIG=cre/sealed-swap-runner/config.production.json
    REHEARSED=.forge/private-swap-rehearsed-1.json;;
  unichain-sepolia)
    ID=1301; PUBLIC_RPC=https://sepolia.unichain.org
    VERIFIER_URL="https://api.etherscan.io/v2/api?chainid=1301"; EXPLORER_URL=https://sepolia.uniscan.xyz
    RECORD=deployments/1301.mandate.json; PAGES=app/deployment.json
    RUNNER_CONFIG=""; REHEARSED="";;
esac

stop() { echo "STOP: $*" >&2; exit 1; }
lower() { tr '[:upper:]' '[:lower:]'; }
# The machine's lock is a FILE held with lockf (-k keeps it; without -k the lock silently breaks).
locked() { mkdir -p "$(dirname "$LOCK")"; lockf -k "$LOCK" "$@"; }
# Anything a command prints passes through this: the keyed read URL never reaches the terminal or a log.
redact() { if [ -n "${READ_RPC:-}" ] && [ "$READ_RPC" != "$PUBLIC_RPC" ]; then sed "s#${READ_RPC}#<alchemy>#g"; else cat; fi; }

# Where reads and forks go (READ_RPC) and where the one send goes (RPC).
if [ "$NET" = ethereum ]; then
  if [ "$MODE" = live ] || [ "$MODE" = read ] || [ "$MODE" = verify ]; then READ_RPC="${READ_RPC_URL:-$PUBLIC_RPC}"
  else READ_RPC="${READ_RPC_URL:-$(bash "$ALCHEMY" 1)}"; fi
  [[ "$READ_RPC" =~ $FLASHBOTS_RE ]] && stop "READ_RPC_URL is Flashbots Protect: reads need a node that answers eth_call"
  RPC="${RPC_URL:-$READ_RPC}"
else
  RPC="${RPC_URL:-$PUBLIC_RPC}"; READ_RPC="$RPC"
fi

[ "$(cast chain-id --rpc-url "$READ_RPC")" = "$ID" ] || stop "the read node is not chain $ID"
[ -f "$RECORD" ] || stop "no $RECORD"

# the hook, the pool, the Safe and the badge issuer, from the record (never typed here)
eval "$(python3 - "$RECORD" "$ID" <<'EOF'
import json, sys
r, cid = json.load(open(sys.argv[1])), sys.argv[2]
p = r["pool"] if cid == "1" else r["ethUsdc"]
print(f'HOOK={r["hook"]} POOL_CURRENCY0={p["currency0"]} POOL_CURRENCY1={p["currency1"]} POOL_FEE={int(str(p["fee"]), 0)} POOL_SPACING={p["tickSpacing"]}')
if cid == "1":
    print(f'REC_SAFE={r["safe"]} REC_ISSUER={r["human"]["issuer"]}')
EOF
)"
export HOOK POOL_CURRENCY0 POOL_CURRENCY1 POOL_FEE POOL_SPACING
if [ "$NET" = ethereum ]; then
  # On Ethereum the owner types nothing: the guardian is the record's Safe, the issuer the record's World ID badge issuer.
  [ -z "${ISSUER:-}" ] || [ "$(echo "$ISSUER" | lower)" = "$(echo "$REC_ISSUER" | lower)" ] || stop "ISSUER is set and is not the record's human.issuer $REC_ISSUER"
  [ -z "${GUARDIAN:-}" ] || [ "$(echo "$GUARDIAN" | lower)" = "$(echo "$REC_SAFE" | lower)" ] || stop "GUARDIAN is set and is not the record's Safe $REC_SAFE"
  ISSUER="$REC_ISSUER"; GUARDIAN="$REC_SAFE"
fi

what_ships() { git status --porcelain -- src script/PrivateSwapDeploy.s.sol test/fork/PrivateSwap.fork.t.sol; }

check() {
  [ -z "$(what_ships)" ] || stop "uncommitted changes in what gets deployed"
  if [ "$NET" = ethereum ]; then
    [ -n "$(cast code "$GUARDIAN" --rpc-url "$READ_RPC" | sed 's/^0x$//')" ] || stop "GUARDIAN $GUARDIAN holds no code on Ethereum (it must be the Safe)"
    PRIVATE_SWAP_FORK_RPC="$READ_RPC" locked forge test --match-path test/fork/PrivateSwap.fork.t.sol -vv 2>&1 | redact > .forge/private-swap-check.out \
      || { tail -30 .forge/private-swap-check.out; stop "the fork rehearsal failed"; }
  else
    UNICHAIN_SEPOLIA_RPC="$RPC" locked forge test --match-path test/fork/PrivateSwap.fork.t.sol -vv > .forge/private-swap-check.out 2>&1 \
      || { tail -30 .forge/private-swap-check.out; stop "the fork rehearsal failed"; }
  fi
  grep -q '\[PASS\]' .forge/private-swap-check.out || stop "the fork rehearsal did not run (is the fork node reachable?)"
  echo "ok   fork of $ID at its head: deployed beside hook $HOOK, sealed and ran a swap through the record's pool, blocked the person"
  grep -E "live pool" .forge/private-swap-check.out | sed 's/^ */     /'
  node_gas
  verify_payload
}

# The constructor arguments the deploy will use; on Unichain Sepolia's check, stand-ins where the owner's are not set (the gas and the
# payload do not depend on their values beyond being non-zero).
ctor_args() {
  local issuer="${ISSUER:-0x0000000000000000000000000000000000000001}"
  local guardian="${GUARDIAN:-$(python3 -c "import json;print(json.load(open('$RECORD'))['pot']['safe'])")}"
  cast abi-encode 'constructor(address,address,address,address)' "$HOOK" "$issuer" "$guardian" "${ELIGIBILITY:-0x0000000000000000000000000000000000000000}"
}

# What the NODE says the creation costs (tx-handoff BINDING 2026-10-06: forge's own simulation does not stand in for it).
node_gas() {
  local code args
  code="$(forge inspect src/helpers/PrivateSwap.sol:PrivateSwap bytecode)"
  args="$(ctor_args)"
  NODE_GAS="$(cast estimate --from "$DEPLOYER" --rpc-url "$READ_RPC" --create "${code}${args#0x}" 2>&1 | redact)" || stop "the node refused to estimate the creation"
  [[ "$NODE_GAS" =~ ^[0-9]+$ ]] || stop "the node's estimate is not a number: $NODE_GAS"
  echo "ok   the node's estimate for the creation: $NODE_GAS gas"
}

# The verification payload built and recompiled here, before anything is sent (tx-handoff BINDING 2026-11-09): the runtime code the
# explorer would compile from it must equal the build's, and a one-byte change to the payload's source must not.
verify_payload() {
  forge verify-contract 0x000000000000000000000000000000000000dEaD src/helpers/PrivateSwap.sol:PrivateSwap --chain "$ID" \
    --constructor-args "$(ctor_args)" --show-standard-json-input > .forge/private-swap-payload.json 2>/dev/null \
    || stop "could not build the verification payload"
  local solc="$HOME/Library/Application Support/svm/0.8.38/solc-0.8.38"
  [ -x "$solc" ] || solc="$HOME/.svm/0.8.38/solc-0.8.38"
  [ -x "$solc" ] || stop "no solc 0.8.38 (the pinned compiler) to recompile the payload with"
  python3 - .forge/private-swap-payload.json "$solc" <<'EOF'
import json, subprocess, sys, copy
payload, solc = json.load(open(sys.argv[1])), sys.argv[2]
built = json.load(open(".forge/out/PrivateSwap.sol/PrivateSwap.json"))["deployedBytecode"]["object"].removeprefix("0x")
def runtime(inp):
    inp = copy.deepcopy(inp)
    inp["settings"]["outputSelection"] = {"src/helpers/PrivateSwap.sol": {"PrivateSwap": ["evm.deployedBytecode.object"]}}
    out = json.loads(subprocess.run([solc, "--standard-json"], input=json.dumps(inp), capture_output=True, text=True).stdout)
    return out["contracts"]["src/helpers/PrivateSwap.sol"]["PrivateSwap"]["evm"]["deployedBytecode"]["object"]
if runtime(payload) != built:
    sys.exit("STOP: the verification payload does not compile to the build's runtime code")
bad = copy.deepcopy(payload)
src = bad["sources"]["src/helpers/PrivateSwap.sol"]["content"]
bad["sources"]["src/helpers/PrivateSwap.sol"]["content"] = src.replace("SEAL_LIFE = 1 days", "SEAL_LIFE = 2 days", 1)
if runtime(bad) == built:
    sys.exit("STOP: the one-byte control compiled to the same code: the comparison proves nothing")
print(f"ok   the verification payload compiles to the build's runtime code ({len(built) // 2:,} bytes); a one-byte change does not")
EOF
}

record() {
  python3 - "$1" "$RECORD" "$PAGES" "$RUNNER_CONFIG" <<'EOF'
import json, sys
desk, rec_path, pages_path, runner_path = sys.argv[1:5]
targets = [(rec_path, None)]
if pages_path: targets.append((pages_path, "mandate"))
for path, key in targets:
    text = open(path).read()
    d = json.loads(text)
    t = d[key] if key else d
    t["privateSwap"] = desk
    # each file keeps its own ending
    open(path, "w").write(json.dumps(d, indent=2) + ("\n" if text.endswith("\n") else ""))
    print(f"ok   privateSwap {desk} written to {path}")
if runner_path:
    text = open(runner_path).read()
    d = json.loads(text)
    d["privateSwap"] = desk
    open(runner_path, "w").write(json.dumps(d, indent=2) + "\n")
    print(f"ok   privateSwap {desk} written to {runner_path} (the sealed swap runner's production config)")
EOF
}

read_back() {  # <address> <rpc>
  local desk="$1" rpc="$2"
  [ "$(cast call "$desk" 'hook()(address)' --rpc-url "$rpc" | lower)" = "$(echo "$HOOK" | lower)" ] || stop "$desk: hook() is not $HOOK"
  if [ "$NET" = ethereum ]; then
    [ "$(cast call "$desk" 'issuer()(address)' --rpc-url "$rpc" | lower)" = "$(echo "$ISSUER" | lower)" ] || stop "$desk: issuer() is not $ISSUER"
    [ "$(cast call "$desk" 'guardian()(address)' --rpc-url "$rpc" | lower)" = "$(echo "$GUARDIAN" | lower)" ] || stop "$desk: guardian() is not $GUARDIAN"
  fi
  echo "ok   $desk: hook $HOOK, issuer $(cast call "$desk" 'issuer()(address)' --rpc-url "$rpc"), guardian $(cast call "$desk" 'guardian()(address)' --rpc-url "$rpc")"
}

# --- Ethereum only -------------------------------------------------------------------------------------------------------------
nonce_both() {  # <rpc>: prints the nonce; stops when latest and pending differ (a send waits in the pool)
  local l p
  l="$(cast nonce "$DEPLOYER" --rpc-url "$1" --block latest)"; p="$(cast nonce "$DEPLOYER" --rpc-url "$1" --block pending)"
  [ "$l" = "$p" ] || stop "the deployer's nonce: latest $l, pending $p (a send is waiting; let it land first)"
  echo "$l"
}

# the 2x spend ceiling: the gas forge will send at most, at twice today's base fee plus the tip, against the balance
ceiling_ok() {  # <gas limit> <rpc>
  local base bal
  base="$(cast base-fee --rpc-url "$2")"; bal="$(cast balance "$DEPLOYER" --rpc-url "$2")"
  CEILING="$(python3 -c "import sys;print(int(sys.argv[1]) * (2 * int(sys.argv[2]) + 2 * 10**9 // 10))" "$1" "$base")"
  echo "ok   spend ceiling $(cast from-wei "$CEILING") ETH ($1 gas at 2 x base fee $(cast from-wei "$base" gwei) gwei + 0.2 gwei); the deployer holds $(cast from-wei "$bal") ETH"
  [ "$(python3 -c "import sys;print(int(int(sys.argv[1]) >= int(sys.argv[2])))" "$bal" "$CEILING")" = 1 ] \
    || stop "the deployer holds $(cast from-wei "$bal") ETH; the ceiling is $(cast from-wei "$CEILING") ETH (short by $(python3 -c "import sys;print(int(sys.argv[2])-int(sys.argv[1]))" "$bal" "$CEILING") wei)"
}

rehearse() {
  check
  local port=8561 local_rpc nonce desk gas_used block commit
  nonce="$(nonce_both "$READ_RPC")"
  anvil --fork-url "$READ_RPC" --port "$port" --auto-impersonate --silent --compute-units-per-second 300 & apid=$!
  trap 'kill $apid 2>/dev/null || true; rm -rf broadcast/local/PrivateSwapDeploy.s.sol .forge/cache/local-ps' EXIT
  local_rpc="http://127.0.0.1:$port"
  for _ in $(seq 1 60); do cast chain-id --rpc-url "$local_rpc" >/dev/null 2>&1 && break; sleep 0.5; done
  case "$(cast rpc web3_clientVersion --rpc-url "$local_rpc")" in *anvil*) ;; *) stop "the local node is not anvil";; esac
  [ "$(cast chain-id --rpc-url "$local_rpc")" = 1 ] || stop "the fork is not chain 1"
  [ "$(cast code "$DEPLOYER" --rpc-url "$local_rpc" | cut -c1-8)" = 0xef0100 ] && echo "note the deployer carries its EIP-7702 delegation on the fork, as on Ethereum"
  block="$(cast block-number --rpc-url "$local_rpc")"
  ceiling_ok "$((NODE_GAS * 2))" "$local_rpc"
  # the deploy itself, from the deployer at its live nonce and its own balance (the fork gives it nothing), the real arguments
  FOUNDRY_BROADCAST=broadcast/local FOUNDRY_CACHE_PATH=.forge/cache/local-ps HOOK="$HOOK" ISSUER="$ISSUER" GUARDIAN="$GUARDIAN" \
    locked forge script script/PrivateSwapDeploy.s.sol --rpc-url "$local_rpc" --sender "$DEPLOYER" --unlocked --broadcast --slow \
    --gas-estimate-multiplier 200 -vv > .forge/private-swap-rehearse.out 2>&1 || { tail -30 .forge/private-swap-rehearse.out; stop "the deploy failed on the fork"; }
  desk="$(grep -Eo 'privateSwap 0x[0-9a-fA-F]{40}' .forge/private-swap-rehearse.out | awk '{print $2}' | tail -1)"
  [ -n "$desk" ] || stop "no address in the fork deploy's output"
  [ "$(echo "$desk" | lower)" = "$(cast compute-address "$DEPLOYER" --nonce "$nonce" | awk '{print $NF}' | lower)" ] || stop "the fork put PrivateSwap at $desk, not at the deployer's nonce $nonce address"
  gas_used="$(python3 -c "import json,glob;r=json.load(open(sorted(glob.glob('broadcast/local/PrivateSwapDeploy.s.sol/1/run-latest.json'))[0]));print(int(r['receipts'][0]['gasUsed'],16))")"
  read_back "$desk" "$local_rpc"
  [ "$(cast nonce "$DEPLOYER" --rpc-url "$local_rpc")" = "$((nonce + 1))" ] || stop "the deployer's nonce on the fork did not move by exactly one"
  commit="$(git rev-parse --short HEAD)"
  python3 - "$REHEARSED" "$nonce" "$desk" "$gas_used" "$NODE_GAS" "$commit" "$block" "$CEILING" <<'EOF'
import json, sys
f, nonce, desk, used, node, commit, block, ceiling = sys.argv[1:9]
json.dump({"chainId": 1, "nonce": int(nonce), "privateSwap": desk, "gasUsed": int(used), "nodeGas": int(node), "commit": commit,
           "forkBlock": int(block), "ceilingWei": str(ceiling)}, open(f, "w"), indent=2)
EOF
  echo "ok   rehearsed on a fork of Ethereum at block $block: PrivateSwap at $desk (the deployer's nonce $nonce), gas used $gas_used"
  echo "ok   wrote $REHEARSED; live sends this exact creation and refuses if the nonce or the commit moved"
}

# verification on Etherscan AND Sourcify, each read back; the success line prints only when both say verified
verify_both() {  # <address>
  local desk="$1" f s
  f="${ENV_FILE:-$HOME/.config/estate/etherscan.env}"; [ -f "$f" ] || stop "no Etherscan key file at $f"
  set -a; . "$f"; set +a; [ -n "${ETHERSCAN_API_KEY:-}" ] || stop "ETHERSCAN_API_KEY is empty in $f"
  forge verify-contract "$desk" src/helpers/PrivateSwap.sol:PrivateSwap --verifier etherscan --verifier-url "$VERIFIER_URL" --chain "$ID" \
    --constructor-args "$(ctor_args)" --watch --retries 15 --delay 8 > .forge/private-swap-verify.out 2>&1 \
    || grep -qi 'already verified' .forge/private-swap-verify.out \
    || { sed -E "s/${ETHERSCAN_API_KEY}/<key>/g" .forge/private-swap-verify.out | tail -4; stop "Etherscan did not verify it; the contract is live at $desk. Resume: bash script/private-swap.sh ethereum verify"; }
  echo "ok   Etherscan: $EXPLORER_URL/address/$desk#code"
  forge verify-contract "$desk" src/helpers/PrivateSwap.sol:PrivateSwap --verifier sourcify --chain "$ID" \
    --constructor-args "$(ctor_args)" > .forge/private-swap-sourcify.out 2>&1 || grep -qi 'already verified' .forge/private-swap-sourcify.out || true
  for _ in $(seq 1 20); do
    s="$(curl -fsS "https://sourcify.dev/server/v2/contract/$ID/$desk" 2>/dev/null | python3 -c "import json,sys;print(json.load(sys.stdin).get('runtimeMatch') or '')" 2>/dev/null || true)"
    case "$s" in match|exact_match) break;; esac; sleep 6
  done
  case "$s" in match|exact_match) echo "ok   Sourcify: $s for $desk";;
    *) tail -4 .forge/private-swap-sourcify.out; stop "Sourcify does not read it back verified; the contract is live at $desk. Resume: bash script/private-swap.sh ethereum verify";; esac
}

live_ethereum() {
  [[ "$RPC" =~ $FLASHBOTS_RE ]] || stop "RPC_URL is not Flashbots Protect: Ethereum's sends go private. Run it with  RPC_URL=https://rpc.flashbots.net/fast"
  [ "$(cast chain-id --rpc-url "$RPC")" = 1 ] || stop "the send endpoint is not chain 1"
  [ -z "$(python3 -c "import json;print(json.load(open('$RECORD')).get('privateSwap') or '')")" ] || stop "$RECORD already names a privateSwap"
  [ -z "$(what_ships)" ] || stop "uncommitted changes in what gets deployed"
  [ -f "$REHEARSED" ] || stop "no rehearsal: run  bash script/private-swap.sh ethereum rehearse  first"
  local nonce r_nonce r_commit r_desk r_node sim desk
  r_nonce="$(python3 -c "import json;print(json.load(open('$REHEARSED'))['nonce'])")"
  r_commit="$(python3 -c "import json;print(json.load(open('$REHEARSED'))['commit'])")"
  r_desk="$(python3 -c "import json;print(json.load(open('$REHEARSED'))['privateSwap'])")"
  r_node="$(python3 -c "import json;print(json.load(open('$REHEARSED'))['nodeGas'])")"
  nonce="$(nonce_both "$READ_RPC")"
  [ "$(nonce_both "$RPC")" = "$nonce" ] || stop "Flashbots Protect and the public node disagree on the deployer's nonce"
  [ "$nonce" = "$r_nonce" ] || stop "the deployer's nonce is $nonce; the rehearsal was at $r_nonce. Rehearse again: bash script/private-swap.sh ethereum rehearse"
  git diff --quiet "$r_commit" HEAD -- src script/PrivateSwapDeploy.s.sol || stop "what gets deployed changed since the rehearsal at $r_commit: rehearse again"
  [ -z "$(cast code "$r_desk" --rpc-url "$READ_RPC" | sed 's/^0x$//')" ] || stop "code is already at $r_desk"
  NODE_GAS="$r_node"
  ceiling_ok "$((NODE_GAS * 2))" "$READ_RPC"
  echo "plan one creation from $DEPLOYER at nonce $nonce on Ethereum through Flashbots Protect: PrivateSwap at $r_desk"
  echo "     hook $HOOK, issuer $ISSUER (World ID badge issuer), guardian $GUARDIAN (the Safe), eligibility none"
  [ -t 0 ] || stop "live needs a terminal"
  printf 'Type SEND to deploy PrivateSwap from %s on Ethereum: ' "$DEPLOYER"; read -r word; [ "$word" = SEND ] || stop "not sent"
  HOOK="$HOOK" ISSUER="$ISSUER" GUARDIAN="$GUARDIAN" locked forge script script/PrivateSwapDeploy.s.sol --rpc-url "$RPC" --account "$ACCOUNT" \
    --sender "$DEPLOYER" --broadcast --slow --chain 1 --gas-estimate-multiplier 200 -vv > .forge/private-swap-live.out 2>&1 \
    || { tail -20 .forge/private-swap-live.out; stop "the deploy stopped: paste this output, do not run it again"; }
  desk="$(grep -Eo 'privateSwap 0x[0-9a-fA-F]{40}' .forge/private-swap-live.out | awk '{print $2}' | tail -1)"
  [ -n "$desk" ] || stop "no address in the deploy output: paste .forge/private-swap-live.out"
  [ "$(echo "$desk" | lower)" = "$(echo "$r_desk" | lower)" ] || echo "NOTE the address $desk differs from the rehearsal's $r_desk: paste this output"
  # the node that answered the send may not be the one that answers the read (tx-handoff 2026-10-30): wait for the code
  for _ in $(seq 1 60); do [ -n "$(cast code "$desk" --rpc-url "$READ_RPC" 2>/dev/null | sed 's/^0x$//')" ] && break; sleep 3; done
  read_back "$desk" "$READ_RPC"
  record "$desk"
  verify_both "$desk"
  echo "DONE PrivateSwap on Ethereum at $desk, verified on Etherscan and Sourcify. Commit $RECORD and $RUNNER_CONFIG."
}

case "$MODE" in
  check) check ;;
  rehearse) [ "$NET" = ethereum ] || stop "rehearse is Ethereum's (Unichain Sepolia's check is its rehearsal)"; rehearse ;;
  live)
    if [ "$NET" = ethereum ]; then live_ethereum; exit 0; fi
    : "${ISSUER:?set ISSUER to the badge issuer address}" "${GUARDIAN:?set GUARDIAN to the owner Safe on 1301}"
    [ -n "$(cast code "$GUARDIAN" --rpc-url "$RPC" | sed 's/^0x$//')" ] || stop "GUARDIAN $GUARDIAN holds no code on 1301 (it must be the Safe)"
    check
    f="${ENV_FILE:-$HOME/.config/estate/etherscan.env}"; [ -f "$f" ] || stop "no Etherscan key file at $f"
    set -a; . "$f"; set +a; [ -n "${ETHERSCAN_API_KEY:-}" ] || stop "ETHERSCAN_API_KEY is empty in $f"
    sim="$(locked forge script script/PrivateSwapDeploy.s.sol --rpc-url "$RPC" --sender "$DEPLOYER" --chain 1301 2>&1 | grep -Eo 'Estimated total gas used for script: [0-9]+' | grep -Eo '[0-9]+$')" \
      || stop "the deploy did not simulate"
    [ $((NODE_GAS * 12 / 10)) -le $((sim * 2)) ] || stop "the node wants $NODE_GAS gas; forge would send at most $((sim * 2)) (raise --gas-estimate-multiplier)"
    echo "ok   forge's limit $((sim * 2)) (simulated $sim, multiplier 200) covers the node's $NODE_GAS plus a fifth"
    [ -t 0 ] || stop "live needs a terminal"
    printf 'Type SEND to deploy PrivateSwap from %s on Unichain Sepolia: ' "$DEPLOYER"; read -r word; [ "$word" = SEND ] || stop "not sent"
    locked forge script script/PrivateSwapDeploy.s.sol --rpc-url "$RPC" --account "$ACCOUNT" --sender "$DEPLOYER" --broadcast --chain 1301 --gas-estimate-multiplier 200 -vv \
      > .forge/private-swap-live.out 2>&1 || { tail -20 .forge/private-swap-live.out; stop "the deploy failed: paste this output, do not run it again"; }
    desk="$(grep -Eo 'privateSwap 0x[0-9a-fA-F]{40}' .forge/private-swap-live.out | awk '{print $2}' | tail -1)"
    [ -n "$desk" ] || stop "no address in the deploy output: paste .forge/private-swap-live.out"
    for _ in $(seq 1 30); do [ -n "$(cast code "$desk" --rpc-url "$RPC" 2>/dev/null | sed 's/^0x$//')" ] && break; sleep 2; done
    read_back "$desk" "$RPC"
    forge verify-contract "$desk" src/helpers/PrivateSwap.sol:PrivateSwap --verifier etherscan --verifier-url "$VERIFIER_URL" --chain 1301 \
      --guess-constructor-args --rpc-url "$RPC" --watch --retries 10 --delay 6 > .forge/private-swap-verify.out 2>&1 \
      || { sed -E "s/${ETHERSCAN_API_KEY}/<key>/g" .forge/private-swap-verify.out | tail -4; stop "verification failed; the contract is live at $desk"; }
    echo "ok   verified: $EXPLORER_URL/address/$desk#code"
    record "$desk"
    ;;
  verify)
    [ "$NET" = ethereum ] || stop "verify is Ethereum's"
    desk="$(python3 -c "import json;print(json.load(open('$RECORD')).get('privateSwap') or '')")"
    [ -n "$desk" ] || stop "the record names no privateSwap yet"
    verify_both "$desk" ;;
  read)
    desk="$(python3 -c "import json;print(json.load(open('$RECORD')).get('privateSwap') or '')")"
    [ -n "$desk" ] || stop "the record names no privateSwap yet"
    read_back "$desk" "$READ_RPC" ;;
  *) sed -n '2,32p' "$self"; exit 1 ;;
esac
