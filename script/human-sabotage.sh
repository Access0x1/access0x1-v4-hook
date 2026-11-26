#!/usr/bin/env bash
# THE HUMAN STAGE'S OWN CHECKS, SABOTAGED. Sends nothing to any live chain.
#
#   RPC_URL=<an Ethereum node> lockf -k /tmp/claude-502/heavy.lock bash script/human-sabotage.sh
#
# script/HumanStage.sol checks itself in the simulation forge runs before it sends: who holds the issuer role, and that the pot names
# the check. Each sabotage below breaks the stage in one place, runs human() on a fork of Ethereum (script/EthereumHuman.s.sol, the
# same env script/mainnet.sh gives it) and must STOP with that check's own words. The stage's file is put back after each one (and on
# any exit), and the run refuses to start unless it is committed, so it never leaves a broken stage behind.
set -euo pipefail
self_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$self_dir/.."
stop() { echo "STOP: $*" >&2; exit 1; }
STAGE=script/HumanStage.sol
[ -z "$(git status --porcelain -- "$STAGE" script/EthereumHuman.s.sol)" ] || stop "$STAGE or script/EthereumHuman.s.sol has uncommitted changes"
RPC="${RPC_URL:-https://ethereum-rpc.publicnode.com}"
[ "$(cast chain-id --rpc-url "$RPC")" = 1 ] || stop "RPC_URL is not Ethereum"
DEPLOYER="$(sed -n 's/^DEPLOYER=\(0x[0-9a-fA-F]\{40\}\).*/\1/p' script/mainnet.sh)"
STATE=deployments/1.mandate.json
jget() { python3 -c "import json,sys;print(json.load(open(sys.argv[1]))[sys.argv[2]])" "$1" "$2"; }
ACCESS0X1_REPO="${ACCESS0X1_REPO:-$HOME/Desktop/access0x1/Access0x1}"
POT="$(jget "$STATE" pot)"; SAFE="$(jget "$STATE" safe)"; HOOK="$(jget "$STATE" hook)"
# a fork-only stand-in issuer: the sabotage is about the stage's checks, not the key service
ISSUER="$(cast wallet address --private-key "$(cast keccak 'fork only: the sabotage issuer')")"
CRED_CODE="$(cd "$ACCESS0X1_REPO" && env -u FOUNDRY_CACHE_PATH -u FOUNDRY_BROADCAST forge inspect src/CredentialSbt.sol:CredentialSbt bytecode 2>/dev/null | grep -E '^0x[0-9a-fA-F]+$' | tail -1)"
[ "${#CRED_CODE}" -gt 1000 ] || stop "could not build CredentialSbt in $ACCESS0X1_REPO"
export POT SAFE HOOK ISSUER CRED_CODE

port=8552
anvil --fork-url "$RPC" --port "$port" --auto-impersonate --silent & apid=$!
trap 'kill $apid 2>/dev/null || true; git checkout -- "$STAGE"; rm -rf broadcast/local/EthereumHuman.s.sol .forge/cache/local .forge/human-sab.out' EXIT
local_rpc="http://127.0.0.1:$port"
for _ in $(seq 1 60); do cast chain-id --rpc-url "$local_rpc" >/dev/null 2>&1 && break; sleep 0.5; done
case "$(cast rpc web3_clientVersion --rpc-url "$local_rpc")" in *anvil*) ;; *) stop "the local node is not anvil";; esac
export FOUNDRY_BROADCAST=broadcast/local FOUNDRY_CACHE_PATH=.forge/cache/local
cast rpc anvil_setBalance "$DEPLOYER" 0x8AC7230489E80000 --rpc-url "$local_rpc" >/dev/null
snap="$(cast rpc evm_snapshot --rpc-url "$local_rpc" | tr -d '"')"

run() {  # the stage as script/mainnet.sh check human sends it, on the fork
  forge script script/EthereumHuman.s.sol:EthereumHuman --sig 'human()' --rpc-url "$local_rpc" --sender "$DEPLOYER" --unlocked \
    --broadcast --slow -vv > .forge/human-sab.out 2>&1
}
fresh() {
  [ "$(cast rpc evm_revert "$snap" --rpc-url "$local_rpc")" = true ] || stop "the fork did not go back"
  snap="$(cast rpc evm_snapshot --rpc-url "$local_rpc" | tr -d '"')"
  rm -rf broadcast/local/EthereumHuman.s.sol
}

# the control: the stage as committed passes on this fork
run || { cat .forge/human-sab.out; stop "the stage as committed fails on the fork: the sabotages would prove nothing"; }
echo "ok   control: the stage as committed sends its 4 transactions on the fork"

n=0
sabotage() {  # <label> <what it breaks> <python old> <python new> <the words it must stop with>
  fresh
  python3 - "$STAGE" "$3" "$4" <<'PY'
import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
if s.count(old) != 1: sys.exit(f"STOP: the sabotage's line is not in {p} once: {old!r}")
open(p, "w").write(s.replace(old, new))
PY
  if run; then cat .forge/human-sab.out; stop "$1 ($2) passed: the stage's check did not catch it"; fi
  grep -qF "$5" .forge/human-sab.out || { cat .forge/human-sab.out; stop "$1 ($2) failed for another reason"; }
  git checkout -- "$STAGE"
  n=$((n + 1)); echo "red  $1  $2: stopped with \"$5\""
}

sabotage HS1 "the Safe grants the issuer role to the deployer, not ISSUER" \
  "abi.encodeCall(ICredentialSbt.grantRole, (ISSUER_ROLE, issuer))" "abi.encodeCall(ICredentialSbt.grantRole, (ISSUER_ROLE, msg.sender))" \
  "the issuer role is ISSUER's alone"
sabotage HS2 "the pot's setHuman names the badges, not the check" \
  "abi.encodeCall(HumanRebate.setHuman, (IHuman(address(check))))" "abi.encodeCall(HumanRebate.setHuman, (IHuman(badges)))" \
  "the pot does not name the check"
sabotage HS3 "the check reads a credential other than access0x1.human" \
  "check = new HumanCheck(address(0), badges, HUMAN);" "check = new HumanCheck(address(0), badges, keccak256(\"another\"));" \
  "the check reads something else"
[ -z "$(git status --porcelain -- "$STAGE")" ] || stop "$STAGE was not put back"
echo "human sabotage done: $n of 3 red, $STAGE put back as committed"
