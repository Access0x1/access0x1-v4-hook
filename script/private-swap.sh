#!/usr/bin/env bash
# PrivateSwap beside the live Mandate hook on Unichain Sepolia (chain 1301), plan 08 part S. Test network only.
#
#   bash script/private-swap.sh check   sends nothing: the deploy script on a fork of the live chain at its head, beside the hook and
#                                       the ETH/USDC pool the record names; a bound wallet seals and a block later runs a real swap
#                                       through that pool; the guardian blocks the person (test/fork/PrivateSwap.fork.t.sol)
#   bash script/private-swap.sh live    SENDS one transaction (the PrivateSwap contract) from the keystore account ACCOUNT, after
#                                       check passes again; verifies it on Uniscan in the same run; reads hook(), issuer() and
#                                       guardian() back; then writes "privateSwap" into deployments/1301.mandate.json and app/deployment.json
#   bash script/private-swap.sh read    sends nothing: reads the recorded PrivateSwap back from the chain
#
# live needs, from the owner (none of them is a secret, none is written here):
#   ISSUER    the badge issuer's address (its key signs PrivateBinding; @access0x1/human issuePrivateBinding)
#   GUARDIAN  the owner's Safe on 1301 (the only account that may block an ID; it must hold code)
# The deployer is the keystore account ACCOUNT (default "default", 0xA121...8D73). Sending moves its 1301 nonce, so the 1301 pot stage
# (script/unichain-sepolia.sh live pot) rehearses again by itself afterwards; send the pot stage first if it is waiting.
# One heavy job at a time on this Mac: each forge run here waits for the shared lock /tmp/claude-502/heavy.lock.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
mkdir -p .forge

RPC="${RPC_URL:-https://sepolia.unichain.org}"
ACCOUNT="${ACCOUNT:-default}"
DEPLOYER=0xA121e1eF31BbF0826aa67dc01e7977e80Af58D73
VERIFIER_URL="https://api.etherscan.io/v2/api?chainid=1301"
RECORD=deployments/1301.mandate.json
PAGES=app/deployment.json
LOCK=/tmp/claude-502/heavy.lock

stop() { echo "STOP: $*" >&2; exit 1; }
# The machine's lock is a FILE held with lockf (-k keeps it; without -k the lock silently breaks). The old mkdir lock waited forever:
# mkdir on that path never succeeds while the file exists.
locked() { mkdir -p "$(dirname "$LOCK")"; lockf -k "$LOCK" "$@"; }

[ "$(cast chain-id --rpc-url "$RPC")" = 1301 ] || stop "$RPC is not Unichain Sepolia (1301)"
[ -f "$RECORD" ] || stop "no $RECORD"

# the hook and the pool, from the record (the pool moves when the 1301 pot stage replaces it)
eval "$(python3 - "$RECORD" <<'EOF'
import json, sys
r = json.load(open(sys.argv[1]))
p = r["ethUsdc"]
print(f'HOOK={r["hook"]} POOL_CURRENCY0={p["currency0"]} POOL_CURRENCY1={p["currency1"]} POOL_FEE={int(str(p["fee"]), 0)} POOL_SPACING={p["tickSpacing"]}')
EOF
)"
export HOOK POOL_CURRENCY0 POOL_CURRENCY1 POOL_FEE POOL_SPACING

check() {
  [ -z "$(git status --porcelain -- src script/PrivateSwapDeploy.s.sol test/fork/PrivateSwap.fork.t.sol)" ] || stop "uncommitted changes in what gets deployed"
  UNICHAIN_SEPOLIA_RPC="$RPC" locked forge test --match-path test/fork/PrivateSwap.fork.t.sol -vv > .forge/private-swap-check.out 2>&1 \
    || { tail -30 .forge/private-swap-check.out; stop "the fork rehearsal failed"; }
  grep -q '\[PASS\]' .forge/private-swap-check.out || stop "the fork rehearsal did not run (is UNICHAIN_SEPOLIA_RPC reachable?)"
  echo "ok   fork of 1301 at its head: deployed beside hook $HOOK, sealed and ran a swap through the record's pool, blocked the person"
  grep -E "live pool" .forge/private-swap-check.out | sed 's/^ */     /'
  node_gas
  verify_payload
}

# The constructor arguments the deploy will use; in check, stand-ins where the owner's are not set (the gas and the payload do not
# depend on their values beyond being non-zero).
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
  NODE_GAS="$(cast estimate --from "$DEPLOYER" --rpc-url "$RPC" --create "${code}${args#0x}")" || stop "the node refused to estimate the creation"
  echo "ok   the node's estimate for the creation: $NODE_GAS gas"
}

# The verification payload built and recompiled here, before anything is sent (tx-handoff BINDING 2026-11-09): the runtime code the
# explorer would compile from it must equal the build's, and a one-byte change to the payload's source must not.
verify_payload() {
  forge verify-contract 0x000000000000000000000000000000000000dEaD src/helpers/PrivateSwap.sol:PrivateSwap --chain 1301 \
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
  python3 - "$1" "$RECORD" "$PAGES" <<'EOF'
import json, sys
desk, rec_path, pages_path = sys.argv[1:4]
for path, key in ((rec_path, None), (pages_path, "mandate")):
    text = open(path).read()
    d = json.loads(text)
    t = d[key] if key else d
    t["privateSwap"] = desk
    # each file keeps its own ending (the 1301 record has no final newline, the pages' record has one)
    open(path, "w").write(json.dumps(d, indent=2) + ("\n" if text.endswith("\n") else ""))
print(f"ok   privateSwap {desk} written to {rec_path} and {pages_path}")
EOF
}

read_back() {
  local desk="$1"
  [ "$(cast call "$desk" 'hook()(address)' --rpc-url "$RPC" | tr A-F a-f)" = "$(echo "$HOOK" | tr A-F a-f)" ] || stop "$desk: hook() is not $HOOK"
  echo "ok   $desk: hook $HOOK, issuer $(cast call "$desk" 'issuer()(address)' --rpc-url "$RPC"), guardian $(cast call "$desk" 'guardian()(address)' --rpc-url "$RPC")"
}

case "${1:-}" in
  check) check ;;
  live)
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
    # the node that answered the send may not be the one that answers the read (tx-handoff 2026-10-30): wait for the code
    for _ in $(seq 1 30); do [ -n "$(cast code "$desk" --rpc-url "$RPC" 2>/dev/null | sed 's/^0x$//')" ] && break; sleep 2; done
    read_back "$desk"
    forge verify-contract "$desk" src/helpers/PrivateSwap.sol:PrivateSwap --verifier etherscan --verifier-url "$VERIFIER_URL" --chain 1301 \
      --guess-constructor-args --rpc-url "$RPC" --watch --retries 10 --delay 6 > .forge/private-swap-verify.out 2>&1 \
      || { sed -E "s/${ETHERSCAN_API_KEY}/<key>/g" .forge/private-swap-verify.out | tail -4; stop "verification failed; the contract is live at $desk"; }
    echo "ok   verified: https://sepolia.uniscan.xyz/address/$desk#code"
    record "$desk"
    ;;
  read)
    desk="$(python3 -c "import json;print(json.load(open('$RECORD')).get('privateSwap') or '')")"
    [ -n "$desk" ] || stop "the record names no privateSwap yet"
    read_back "$desk" ;;
  *) sed -n '2,20p' "$0"; exit 1 ;;
esac
