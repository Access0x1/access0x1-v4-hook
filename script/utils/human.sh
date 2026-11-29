# shellcheck shell=bash
# World ID's payback, ONE stage for every main network (owner, 2026-11-29: "we cant just leave world id out of it"): sourced by
# script/mainnet.sh (Ethereum, Base, Unichain) and script/robinhood.sh (Robinhood Chain). Stage 1's pot sits at 1,000 of 10,000 on
# both payout lists of each pool and names no human check, so it pays nobody back. The deployer, the Safe's one owner (threshold 1),
# sends 4 transactions in one forge run (script/HumanStage.sol, through the chain's script: MainnetHuman or RobinhoodHuman): the badge
# contract (CredentialSbt, admin = the Safe alone) through CreateX at its one address, the Safe's grant of ISSUER_ROLE to the KMS
# issuer, HumanCheck through CreateX at its one address, the Safe's setHuman on the pot. setHuman is once for ever. Naming the check
# needs no pool: the stage may go out right after stage 1, or after the pool stage the same day. A stop part way is never run again:
# paste it.
#
# The wrapper sets, before calling human_check / human_live / human_read / human_verify:
#   ID CHAIN STATE DEPLOYER ACCOUNT RPC READ_RPC ONE_HOOK HUMAN_SCRIPT (path:Contract) HUMAN_FILES (what the stage's rehearsal depends
#   on, besides src) HUMAN_SELF (the command that runs this chain's wrapper) HUMAN_EXPLORER (Etherscan or Blockscout)
# and defines stop, same, confirm, fork_up (sets local_rpc) and three hooks:
#   human_live_kit   0 when this tree's kit is live at the one address (sets POT SAFE HOOK from STATE), 1 otherwise
#   human_fork_kit   on the fork: the live kit, or stage 1 run on the fork; sets POT SAFE HOOK (the fork's)
#   human_fork_pool  on the fork: the pool(s) open (opened on the fork when not live), a stand-in provider joined beside the first
#                    deposit, the stand-in stranger (and, for a token coin0, the badge holder) given what the rehearsal swaps
# and may define human_send_route (Ethereum: the sends go through Flashbots Protect).

ACCESS0X1_REPO="${ACCESS0X1_REPO:-$HOME/Desktop/access0x1/Access0x1}"
ISSUER_KMS_KEY_ID=75041140-3f9c-42e3-adba-e297515147a0  # alias/mandate-human-issuer, us-east-1 (toolkit knowledge/aws/kms-keys.md)
ZERO=0x0000000000000000000000000000000000000000
# a public node is load-balanced and can lag the send by a block or more: every read the stage decides on is tried this often
DRAW_TRIES="${DRAW_TRIES:-20}"
DRAW_DELAY="${DRAW_DELAY:-3}"
HUMAN_PKG="${HUMAN_PKG:-$HOME/Desktop/claude/fleet/packages/@access0x1/human}"
DRAW_PROBE_SUBJECT=0x50000000000000000000000000000000000000bb  # a stand-in wallet the real key's voucher is for, on the fork only
# the badge holder of HumanStage._rehearseHuman (a fork-only key: it signs nothing anywhere else), for a token coin0's funding
HUMAN_HOLDER="$(cast wallet address --private-key "$(cast keccak 'fork only: a person World ID verified')")"
# the fork's stand-in provider and stranger: an address no key of ours controls (keccak of a label), impersonated on the fork only
STRANGER="0x$(cast keccak 'mandate.any-provider' | cut -c27-66)"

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

# G-D1's "a KMS voucher mints one badge": the server's own code (issueBadge with the real KMS key, World's answer stood in by a fork-only
# nullifier, fleet scripts/human-probe/probe-voucher.ts) signs a voucher for this chain's badges (EIP-712 chainId ID); a fork wallet
# sends the claim it returns and then counts as human for <counter> (the jar for the draw, the pot for the human stage); the same
# voucher again is refused
draw_kms_probe_on_fork() {  # <badges> [counter, default the tip jar] [its name]
  local now out data nullifier counter="${2:-${TIPJAR:-}}" what="${3:-the jar}"
  [ -d "$HUMAN_PKG/node_modules/@aws-sdk/client-kms" ] || stop "the human package at $HUMAN_PKG has no node_modules (npm ci there)"
  [ -f "$HUMAN_PKG/../../../scripts/human-probe/probe-voucher.ts" ] || stop "no fleet scripts/human-probe beside $HUMAN_PKG"
  now="$(cast block latest --field timestamp --rpc-url "$local_rpc")"
  nullifier="$(cast keccak "fork only: the KMS probe's nullifier")"
  out="$(cd "$HUMAN_PKG/../../.." && AWS_REGION=us-east-1 ISSUER_KMS_KEY_ID="$ISSUER_KMS_KEY_ID" ISSUER_ADDRESS="$ISSUER" \
    node --experimental-strip-types --no-warnings --import ./scripts/human-probe/ts-ext.mjs scripts/human-probe/probe-voucher.ts \
    "$1" "$ID" "$DRAW_PROBE_SUBJECT" "$nullifier" "$now" "$(cast keccak access0x1.human)")" \
    || stop "the server's code did not sign a voucher for chain $ID with the KMS key"
  data="$(echo "$out" | python3 -c 'import json,sys;print(json.load(sys.stdin)["data"])')"
  [ "$(cast call "$counter" 'isHuman(address)(bool)' "$DRAW_PROBE_SUBJECT" --rpc-url "$local_rpc")" = false ] || stop "the probe wallet counts before claiming"
  cast rpc anvil_setBalance "$DRAW_PROBE_SUBJECT" 0x2386F26FC10000 --rpc-url "$local_rpc" >/dev/null   # 0.01 ETH, on the fork only
  cast send "$1" "$data" --from "$DRAW_PROBE_SUBJECT" --unlocked --rpc-url "$local_rpc" >/dev/null || stop "the fork refused the real key's voucher"
  [ "$(cast call "$counter" 'isHuman(address)(bool)' "$DRAW_PROBE_SUBJECT" --rpc-url "$local_rpc")" = true ] || stop "a badge from the real key's voucher does not count for $what"
  if cast send "$1" "$data" --from "$DRAW_PROBE_SUBJECT" --unlocked --rpc-url "$local_rpc" >/dev/null 2>&1; then stop "the real key's voucher minted twice"; fi
  echo "ok   the server's code signed with the KMS key ($ISSUER) for chain $ID; a fork wallet claimed it and counts as human for $what; the same voucher again was refused"
}

# ------------------------------------------------------------------------------------------------------------------------------
human_paths() {
  local file="${HUMAN_SCRIPT%%:*}"
  HUMAN_DIR="broadcast/$(basename "$file")/$ID"
  HUMAN_LOCAL="broadcast/local/$(basename "$file")/$ID"
  HUMAN_REHEARSED=".forge/human-rehearsed-$ID.json"  # what check human saw: nonce, both commits, issuer, addresses, gas, ceiling
  HUMAN_STATE_COPY=".forge/human-state-copy-$ID.json"  # check human's write_human writes into this copy, never into the record
  # where the badges and the check land on every network (script/utils/OneAddress.sol's salt rule, read from that file)
  read -r HUMAN_BADGES_AT HUMAN_CHECK_AT <<< "$(python3 -c "
import sys; sys.path.insert(0, 'script/utils'); import explorer_verify as e
print(e.one_address('CredentialSbt'), e.one_address('HumanCheck'))")"
  [[ "$HUMAN_BADGES_AT" =~ ^0x[0-9a-f]{40}$ ]] && [[ "$HUMAN_CHECK_AT" =~ ^0x[0-9a-f]{40}$ ]] || stop "the badges' and the check's one addresses could not be computed"
}

hjget() { python3 -c "import json,sys;v=json.load(open(sys.argv[1])).get(sys.argv[2]);print('' if v is None else v)" "$1" "$2"; }
human_rehearsed() { hjget "$HUMAN_REHEARSED" "$1"; }
has_human() { [ -f "$STATE" ] && python3 -c "import json,sys;sys.exit(0 if 'human' in json.load(open(sys.argv[1])) else 1)" "$STATE"; }

human_nonce() {
  local latest pending
  latest="$(rread "the deployer's nonce" nonce "$DEPLOYER" --rpc-url "$RPC")" || exit 1
  pending="$(rread "the deployer's pending nonce" nonce "$DEPLOYER" --block pending --rpc-url "$RPC")" || exit 1
  [ "$latest" = "$pending" ] || stop "deployer nonce is latest $latest / pending $pending: wait for the pending send"
  echo "$latest"
}

# the issuer from KMS and the badge's creation code from its own repository
human_issuer_env() {
  ISSUER="$(kms_issuer)"
  [[ "$ISSUER" =~ ^0x[0-9a-fA-F]{40}$ ]] || stop "the issuer from KMS is not an address: $ISSUER"
  ! same "$ISSUER" "$DEPLOYER" || stop "the issuer is the deployer"
  CRED_CODE="$(cred_code)"
  export ISSUER CRED_CODE
  echo "ok   issuer $ISSUER (from KMS); CredentialSbt built in its own repository ($(git -C "$ACCESS0X1_REPO" rev-parse --short HEAD))"
}

# the deployer signs the Safe's two calls in the same run: it must be the Safe's one owner, threshold 1
human_safe_one_owner() {  # <rpc>
  local owners threshold
  ! same "$ISSUER" "$SAFE" || stop "the issuer is the Safe"
  owners="$(rread "the Safe's owners" call "$SAFE" 'getOwners()(address[])' --rpc-url "$1")" || stop "the Safe's owners could not be read"
  threshold="$(rread "the Safe's threshold" call "$SAFE" 'getThreshold()(uint256)' --rpc-url "$1")" || stop "the Safe's threshold could not be read"
  same "$owners" "[$DEPLOYER]" && [ "$(echo "$threshold" | awk '{print $1}')" = 1 ] \
    || stop "the Safe's owners are $owners, threshold $threshold: not the deployer alone at 1 (the stage signs the Safe's calls itself)"
  echo "ok   the Safe $SAFE: the deployer its one owner, threshold 1"
}

# refuses any earlier World ID stage on this network: the record's "human", a live send's record, a pot that names a check, code at the
# badges' or the check's one address
human_none_earlier() {  # <read rpc> [pot on chain: 1 to read it]
  local found="" h a c
  if has_human; then found="$found
  - $STATE holds \"human\""; fi
  [ ! -e "$HUMAN_DIR/human-latest.json" ] || found="$found
  - a live send's record: $HUMAN_DIR/human-latest.json"
  if [ "${2:-}" = 1 ]; then
    h="$(rread "the pot's human()" call "$POT" 'human()(address)' --rpc-url "$1")" || stop "the pot's human() could not be read"
    same "$h" "$ZERO" || found="$found
  - the pot already names the check $h"
  fi
  for a in "$HUMAN_BADGES_AT" "$HUMAN_CHECK_AT"; do
    c="$(rread "the code at $a" codesize "$a" --rpc-url "$1")" || stop "the code at $a could not be read"
    [ "$c" = 0 ] || found="$found
  - code at $a, the one address of the badges or the check"
  done
  [ -z "$found" ] || stop "World ID's stage ran before on $CHAIN:$found
Paste this output; a hand finish follows"
  echo "ok   no earlier World ID stage on $CHAIN: no \"human\" in the record, no send's record, $([ "${2:-}" = 1 ] && echo 'the pot names no check, ')no code at $HUMAN_BADGES_AT (badges) or $HUMAN_CHECK_AT (check)"
}

# the 4 sends in one forge run; the simulation forge runs first refuses what the chain does not allow, before anything is sent
human_send() {  # <send rpc> <record dir> <out file or -> <signer args...>
  local rpc="$1" dir="$2" out="$3"; shift 3
  if [ "$out" = - ]; then
    EXPECT_BADGES="$HUMAN_BADGES_AT" EXPECT_CHECK="$HUMAN_CHECK_AT" forge script "$HUMAN_SCRIPT" --sig 'human()' --rpc-url "$rpc" \
      --sender "$DEPLOYER" "$@" --broadcast --slow -vv 2>&1 | redact \
      || stop "human() failed (above). If anything was sent, do not run it again: paste this output; a hand finish follows"
  else
    EXPECT_BADGES="$HUMAN_BADGES_AT" EXPECT_CHECK="$HUMAN_CHECK_AT" forge script "$HUMAN_SCRIPT" --sig 'human()' --rpc-url "$rpc" \
      --sender "$DEPLOYER" "$@" --broadcast --slow -vv > "$out" 2>&1 || { cat "$out"; stop "human() failed on the fork (above)"; }
  fi
  [ -f "$dir/human-latest.json" ] || stop "human() left no record in $dir: paste this output"
  human_badges="$(python3 -c "import json,sys;print(json.load(open(sys.argv[1]))['returns']['badges']['value'])" "$dir/human-latest.json")"
  human_check="$(python3 -c "import json,sys;print(json.load(open(sys.argv[1]))['returns']['check']['value'])" "$dir/human-latest.json")"
  same "$human_badges" "$HUMAN_BADGES_AT" && same "$human_check" "$HUMAN_CHECK_AT" \
    || stop "the sends put the badges at $human_badges and the check at $human_check, not at their one addresses $HUMAN_BADGES_AT and $HUMAN_CHECK_AT"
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
  [ -z "$why" ] || stop "World ID's stage is not on chain as sent: $why. If the public node lags, run  $HUMAN_SELF read human  in a minute; else paste this output: a hand finish follows"
  echo "ok   from the chain: 4 sends (nonces $2 to $(($n - 1))); the pot names the check $4, which reads the badges $3 (World ID's credential, no Address Book); the Safe is the badges' admin; the issuer $ISSUER alone holds ISSUER_ROLE"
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

# the live answers into the record under "human" (with every contract the stage created, from its own manifest, for the verification),
# each read through <read rpc> tried DRAW_TRIES times; after the last try it STOPS naming the step and every send's hash, and writes
# nothing. check human rehearses it against a copy of the record
write_human() {  # <read rpc> <record dir> <state file> <badges> <check>
  python3 script/utils/explorer_verify.py manifest "$2/human-latest.json" "$ID" > ".forge/human-manifest-$ID.json" \
    || stop "the stage's manifest does not match its record (above)"
  python3 - "$@" "$POT" "$DEPLOYER" "$ISSUER" "$DRAW_TRIES" "$DRAW_DELAY" "$HUMAN_SELF" ".forge/human-manifest-$ID.json" <<'PY2'
import json, os, subprocess, sys, time
rpc, d, state_path, badges, check, pot, deployer, issuer, tries, delay, again, man_path = sys.argv[1:13]
tries, delay = int(tries), float(delay)
hashes = []
def stop(step, why):
    sys.exit((f"STOP: write_human, {step}: {why}. Nothing was written to {state_path}. The sends: {' '.join(hashes) or 'none read'}. "
              f"Do not send again: once the node answers, {again} read human; else paste this output: a hand finish "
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
# the record's linked libraries are stage 1's, already on chain and verified with it: only the stage's own two contracts are kept
contracts = [c for c in json.load(open(man_path))["contracts"] if c["address"].lower() in (badges.lower(), check.lower())]
if sorted((c["name"], c["address"].lower()) for c in contracts) != sorted([("CredentialSbt", badges.lower()), ("HumanCheck", check.lower())]):
    stop("the stage's manifest", f"it names {[(c['name'], c['address']) for c in contracts]}, not the badges and the check")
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
state["human"] = {"badges": badges, "humanCheck": check, "issuer": issuer, "transactions": txs, "contracts": contracts}
tmp = state_path + ".tmp"
with open(tmp, "w") as f:
    json.dump(state, f, indent=2)
    f.write("\n")
os.replace(tmp, state_path)
print(f"wrote {state_path}: \"human\" (badges {badges}, humanCheck {check}, issuer {issuer}, {len(txs)} sends read back by hash)")
PY2
  local rc=$?
  rm -f ".forge/human-manifest-$ID.json"
  return $rc
}

# write_human rehearsed on the fork into a COPY of the record (or of a stand-in record when stage 1 is not live yet): first through a
# node that never answers (it must stop, name the step and the hashes, and write nothing), then through the fork; the copy is compared
# field by field, the record untouched
human_write_on_fork() {
  local h0=none
  if [ -f "$STATE" ]; then h0="$(shasum -a 256 "$STATE" | awk '{print $1}')"; fi
  if [ "${HUMAN_LIVE_KIT:-0}" = 1 ]; then cp "$STATE" "$HUMAN_STATE_COPY"
  else python3 -c "import json,sys;json.dump({'chainId': int(sys.argv[2]), 'note': 'a stand-in record: stage 1 is the fork own', 'hook': sys.argv[3], 'pot': sys.argv[4], 'safe': sys.argv[5]}, open(sys.argv[1], 'w'), indent=2)" \
    "$HUMAN_STATE_COPY" "$ID" "$HOOK" "$POT" "$SAFE"; fi
  cp "$HUMAN_STATE_COPY" "$HUMAN_STATE_COPY.before"
  if ( DRAW_TRIES=2; DRAW_DELAY=0; write_human http://127.0.0.1:9 "$HUMAN_LOCAL" "$HUMAN_STATE_COPY" "$human_badges" "$human_check" ) \
    > .forge/human-write.out 2>&1; then
    cat .forge/human-write.out; stop "write_human wrote through a node that never answers"
  fi
  grep -q "STOP: write_human, the receipt of 0x" .forge/human-write.out && grep -q "The sends: 0x" .forge/human-write.out \
    || { cat .forge/human-write.out; stop "write_human's stop does not name the step and the hashes"; }
  cmp -s "$HUMAN_STATE_COPY.before" "$HUMAN_STATE_COPY" || stop "write_human changed the copy although it stopped"
  echo "ok   write_human through a node that never answers: stopped after 2 tries naming the step and the 4 hashes, wrote nothing"
  rm -f .forge/human-write.out
  write_human "$local_rpc" "$HUMAN_LOCAL" "$HUMAN_STATE_COPY" "$human_badges" "$human_check" | sed "s#$HUMAN_STATE_COPY#the copy#"
  python3 - "$HUMAN_STATE_COPY.before" "$HUMAN_STATE_COPY" "$HUMAN_LOCAL/human-latest.json" "$human_badges" "$human_check" "$ISSUER" <<'PY2'
import json, sys
orig_path, copy_path, rec_path, badges, check, issuer = sys.argv[1:7]
orig, copy = json.load(open(orig_path)), json.load(open(copy_path))
h = copy.pop("human", None)
bad = []
if h is None: sys.exit("STOP: the copy holds no \"human\"")
if copy != orig: bad.append("write_human changed fields besides \"human\"")
want = {"badges": badges, "humanCheck": check, "issuer": issuer}
if set(h) != set(want) | {"transactions", "contracts"}: bad.append(f"fields {sorted(h)}")
for k, v in want.items():
    if str(h.get(k, "")).lower() != v.lower(): bad.append(f"{k} is {h.get(k)!r}, not {v}")
sent = [t["hash"] for t in json.load(open(rec_path))["transactions"]]
got = [t["hash"] for t in h.get("transactions", [])]
if got != sent or len(got) != 4: bad.append(f"transactions {got} are not the fork's 4 sends {sent}")
names = sorted(c["name"] for c in h.get("contracts", []))
if names != ["CredentialSbt", "HumanCheck"]: bad.append(f"contracts {names}")
if bad: sys.exit("STOP: write_human's record on the fork: " + "; ".join(bad))
print("ok   write_human on the fork, into a copy of the record: badges, humanCheck, issuer, the 4 hashes and the 2 contracts for the verification, field by field; nothing else changed")
PY2
  if [ -f "$STATE" ]; then [ "$(shasum -a 256 "$STATE" | awk '{print $1}')" = "$h0" ] || stop "check human changed $STATE"; fi
  rm -f "$HUMAN_STATE_COPY" "$HUMAN_STATE_COPY.before"
  [ -f "$STATE" ] && echo "ok   $STATE is untouched (sha256 ${h0:0:12})" || true
}

# the most the 4 sends may cost: their fork gas at twice the live gas price, plus 0.0003 ETH on a rollup for the L1 data fee
human_ceiling() {  # <gas> <check|live>
  local wei price need l1=0
  [ "$ID" = 1 ] || l1=300000000000000
  wei="$(rread "the deployer's balance" balance "$DEPLOYER" --rpc-url "$READ_RPC")" || stop "the deployer's balance could not be read"
  price="$(rread "the gas price" gas-price --rpc-url "$READ_RPC")" || stop "the gas price could not be read"
  need="$(python3 -c "print($1 * $price * 2 + $l1)")"
  human_need="$need"; human_price="$price"
  echo "ok   deployer holds $(cast from-wei "$wei") ETH on $CHAIN; the 4 sends may cost up to $(cast from-wei "$need") ETH ($1 gas at twice $(cast from-wei "$price" gwei) gwei$([ "$l1" = 0 ] || echo ", plus 0.0003 ETH for the L1 data fee"))"
  [ "$(python3 -c "print(int($wei >= $need))")" = 1 ] || {
    [ "$2" = live ] && stop "the deployer holds under $(cast from-wei "$need") ETH: send ETH to $DEPLOYER on $CHAIN first"
    echo "NOTE the deployer holds under that: live human refuses until it holds it (the fork gives itself gas)"
  }
}

write_human_rehearsed() {  # <live nonce> <gas>
  python3 - "$HUMAN_REHEARSED" "$1" "$2" "$(git rev-parse HEAD)" "$(git -C "$ACCESS0X1_REPO" rev-parse HEAD)" "$ISSUER" \
    "$(cast keccak "$CRED_CODE")" "$human_badges" "$human_check" "$human_price" "$human_need" \
    "$(rread "the head block" block-number --rpc-url "$READ_RPC")" "$POT" "$ID" "${REHEARSE_UNCOMMITTED:-}" "${HUMAN_LIVE_KIT:-0}" <<'PY2'
import json, sys
out, nonce, gas, commit, acommit, issuer, codehash, badges, check, price, need, block, pot, chain, dirty, live = sys.argv[1:17]
n = int(nonce)
json.dump({"chainId": int(chain), "rehearsedAtBlock": int(block), "commit": commit, **({"uncommitted": True} if dirty == "1" else {}),
           "access0x1Commit": acommit, "issuer": issuer, "credCodeHash": codehash, "pot": pot, "potLive": live == "1", "nonce": n,
           "transactions": 4,
           "noncePlan": {"CredentialSbt (CreateX)": n, "Safe: grantRole(ISSUER_ROLE, issuer)": n + 1, "HumanCheck (CreateX)": n + 2,
                         "Safe: pot.setHuman(check)": n + 3},
           "badges": badges, "check": check, "gas": int(gas), "gasPriceWei": price, "spendCeilingWei": need},
          open(out, "w"), indent=2)
print(f"ok   rehearsed at the deployer's live nonce {n}, commit {commit[:7]} (badge repository {acommit[:7]}): badges {badges}, check {check}, 4 sends, ceiling {need} wei")
PY2
}

# why check human's record no longer describes what live human would send, or nothing when it still does
human_stale() {
  local commit n
  [ -f "$HUMAN_REHEARSED" ] || { echo "no rehearsal on this machine yet"; return; }
  [ "$(human_rehearsed uncommitted)" != True ] || { echo "the rehearsal ran on an uncommitted tree"; return; }
  [ "$(human_rehearsed potLive)" = True ] || { echo "the rehearsal ran before this kit's pot was on chain"; return; }
  commit="$(human_rehearsed commit)"
  git cat-file -e "$commit^{commit}" 2>/dev/null || { echo "the rehearsal's commit ${commit:0:7} is not in this repository"; return; }
  # shellcheck disable=SC2086  # HUMAN_FILES: one path each
  git diff --quiet "$commit" HEAD -- src script/HumanStage.sol script/utils $HUMAN_FILES foundry.toml foundry.lock lib remappings.txt \
    || { echo "the human stage's files changed since the rehearsal at ${commit:0:7}"; return; }
  [ "$(git -C "$ACCESS0X1_REPO" rev-parse HEAD)" = "$(human_rehearsed access0x1Commit)" ] || { echo "the badge's repository moved since the rehearsal"; return; }
  [ "$(cast keccak "$CRED_CODE")" = "$(human_rehearsed credCodeHash)" ] || { echo "the badge's creation code is not the rehearsed one"; return; }
  same "$ISSUER" "$(human_rehearsed issuer)" || { echo "the issuer is $ISSUER, the rehearsal's $(human_rehearsed issuer)"; return; }
  same "$POT" "$(human_rehearsed pot)" || { echo "the pot is $POT, the rehearsal's $(human_rehearsed pot)"; return; }
  n="$(human_nonce)" || { echo "the deployer has a send pending"; return; }
  [ "$n" = "$(human_rehearsed nonce)" ] || echo "the deployer's nonce is $n, the rehearsal ran at $(human_rehearsed nonce)"
}

# the stage read back from the chain against the record: the pot's check, the check's badges, the issuer's role, the badges' admin
read_human() {
  local badges check issuer v bad=0 role
  has_human || stop "no \"human\" in $STATE: live human has not run on $CHAIN"
  read -r badges check issuer <<< "$(python3 -c "import json,sys;h=json.load(open(sys.argv[1]))['human'];print(h['badges'], h['humanCheck'], h['issuer'])" "$STATE")"
  POT="$(hjget "$STATE" pot)"; SAFE="$(hjget "$STATE" safe)"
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
  echo "read human done on $CHAIN: the pot names the check $check, which reads the badges $badges; the issuer holds its role; the Safe is the badges' admin"
}

# the badges (from their own repository) and the check, on Sourcify and on the explorer, with the same waits as stage 1's verification
# (script/utils/explorer_verify.py: 30 s, 60 s, 120 s, then every 5 minutes, up to VERIFY_MINUTES, default 30). Never stops a stage:
# it prints what is verified and the command that carries on (safe to repeat)
human_verify() {
  local src=".forge/human-verify-$ID.json" s=0 e=0
  has_human || stop "no \"human\" in $STATE: live human has not run on $CHAIN"
  python3 -c "import json,sys;json.dump({'contracts': json.load(open(sys.argv[1]))['human']['contracts']}, open(sys.argv[2], 'w'))" "$STATE" "$src" \
    || stop "the record's \"human\" names no contracts"
  python3 script/utils/explorer_verify.py sourcify "$src" "$ID" "${VERIFY_MINUTES:-30}" || s=$?
  python3 script/utils/explorer_verify.py verify "$src" "$ID" "${VERIFY_MINUTES:-30}" || e=$?
  rm -f "$src"
  if [ "$s" = 0 ] && [ "$e" = 0 ]; then
    echo "ok   World ID's badges and check are verified on Sourcify and on $HUMAN_EXPLORER"
  else
    echo "NOTE not yet verified everywhere (above): nothing needs resending; carry on with  $HUMAN_SELF verify human  (safe to repeat)"
  fi
}

# ------------------------------------------------------------------------------------------------------------------------------
# check human: SENDS NOTHING. On a local fork of the live chain: the kit (live, or stage 1 on the fork), the 4 sends exactly as live
# human sends them (before any pool when the pool is not live: naming the check needs none), proven from the fork; setHuman refused a
# second time; a voucher the server signs with the real KMS key for this chain mints a badge that counts for the pot; then the pool
# (live, or opened on the fork), a stand-in provider beside its first deposit, and the payback itself (HumanStage._rehearseHuman); the
# record live human writes, into a copy; the verification payloads; the ceiling. Writes .forge/human-rehearsed-<id>.json
human_check() {
  local n nf gas txs
  human_paths
  if [ "${REHEARSE_UNCOMMITTED:-}" = 1 ]; then
    echo "note REHEARSE_UNCOMMITTED=1: rehearsing the tree on disk; the rehearsal is marked uncommitted (stale for live human)"
  else
    # shellcheck disable=SC2086
    clean script/HumanStage.sol $HUMAN_FILES
  fi
  clean_access0x1
  [ "$(cast chain-id --rpc-url "$READ_RPC")" = "$ID" ] || stop "the RPC is not $CHAIN ($ID)"
  human_issuer_env
  HUMAN_LIVE_KIT=0
  if human_live_kit; then HUMAN_LIVE_KIT=1; echo "ok   this tree's kit is live on $CHAIN at the one address: the pot $POT"
  else echo "note this tree's kit is not on $CHAIN yet: the fork runs stage 1 first, and live human waits for live kit"; fi
  human_none_earlier "$READ_RPC" "$HUMAN_LIVE_KIT"
  n="$(human_nonce)"
  echo "ok   chain $ID ($CHAIN), deployer $DEPLOYER nonce $n (latest and pending)"
  fork_up
  trap 'kill $apid 2>/dev/null || true; rm -rf broadcast/local .forge/cache/local "$HUMAN_STATE_COPY" "$HUMAN_STATE_COPY.before"' EXIT
  human_fork_kit
  export POT SAFE HOOK
  human_safe_one_owner "$local_rpc"
  human_none_earlier "$local_rpc" 1
  nf="$(cast nonce "$DEPLOYER" --rpc-url "$local_rpc")"
  # 1. the 4 sends, broadcast on the fork exactly as live human sends them, the badges and the check at their one addresses
  human_send "$local_rpc" "$HUMAN_LOCAL" .forge/human-fork.out --unlocked
  grep -E "^ *(BADGES|CHECK|CREATE3) " .forge/human-fork.out || true
  rm -f .forge/human-fork.out
  echo "BADGES ADDRESS on $CHAIN ($ID): $human_badges"
  echo "CHECK ADDRESS on $CHAIN ($ID): $human_check"
  human_prove "$local_rpc" "$nf" "$human_badges" "$human_check"
  human_gas "$HUMAN_LOCAL" > .forge/human-gas.out || { cat .forge/human-gas.out; stop "no gas from the fork's receipts"; }
  grep -v '^HUMAN_GAS' .forge/human-gas.out
  read -r gas txs <<< "$(awk '$1=="HUMAN_GAS"{print $2, $3}' .forge/human-gas.out)"; rm -f .forge/human-gas.out
  [ "$txs" = 4 ] || stop "the fork's record holds $txs sends, not 4"
  # 2. once and for ever; a voucher the server signs with the real KMS key mints a badge that counts for the pot
  draw_once_on_fork "$POT" "$human_check" "the pot"
  draw_kms_probe_on_fork "$human_badges" "$POT" "the pot"
  # 3. the payback itself on a pool: a stranger swaps and the pot fills from both lists, a badge holder is paid back from the pot, the
  #    stranger is not, refused and replayed vouchers fail, a renounced badge stops counting
  human_fork_pool
  FORK=true BADGES="$human_badges" CHECK="$human_check" STRANGER="$STRANGER" forge script "$HUMAN_SCRIPT" --sig 'rehearseHuman()' \
    --rpc-url "$local_rpc" --sender "$DEPLOYER" --unlocked --broadcast --slow -vv > .forge/human-rehearse.out 2>&1 \
    || { cat .forge/human-rehearse.out; stop "the payback rehearsal failed on the fork"; }
  grep -E "POT_HELD|REBATE_PAID|REHEARSED:" .forge/human-rehearse.out
  grep -q "REHEARSED:" .forge/human-rehearse.out || stop "the payback rehearsal did not finish"
  rm -f .forge/human-rehearse.out
  # 4. the record live human writes, written here into a copy; the verification payloads; the ceiling
  human_write_on_fork
  python3 script/utils/explorer_verify.py json "$HUMAN_LOCAL/human-latest.json" "$ID" > .forge/human-explorer.out 2>&1 \
    || { cat .forge/human-explorer.out; stop "the $HUMAN_EXPLORER files for the badges and the check could not be built"; }
  grep -E "^json " .forge/human-explorer.out | sed -E 's#: .*##'
  echo "ok   $HUMAN_EXPLORER's files for the badges (from their own repository) and the check build from the fork's record (constructor arguments = the bytes sent)"
  rm -rf .forge/human-explorer.out ".forge/verify-json/$ID"
  human_ceiling "$gas" check
  write_human_rehearsed "$n" "$gas"
  echo "check human done: World ID's payback passes on a fork of $CHAIN; live human sends 4 transactions from the deployer's nonce then ($n now), the badges at $human_badges and the check at $human_check"
}

# live human: the 4 sends, then the chain read back, the record, the read, the verification (which never stops the stage)
human_live() {
  local n why
  human_paths
  # shellcheck disable=SC2086
  clean script/HumanStage.sol $HUMAN_FILES
  clean_access0x1
  ! declare -F human_send_route >/dev/null || human_send_route
  [ "$(cast chain-id --rpc-url "$RPC")" = "$ID" ] && [ "$(cast chain-id --rpc-url "$READ_RPC")" = "$ID" ] || stop "an RPC is not $CHAIN ($ID)"
  [ -f "$STATE" ] || stop "no $STATE: stage 1 is not recorded on $CHAIN (live kit first)"
  human_live_kit || stop "$STATE is not this tree's kit at the one address $ONE_HOOK: live kit first"
  export POT SAFE HOOK
  human_issuer_env
  human_none_earlier "$READ_RPC" 1
  human_safe_one_owner "$READ_RPC"
  why="$(human_stale)"
  if [ -n "$why" ]; then
    # after live pool the nonce moved: the stage is rehearsed again here (it sends nothing) and goes on only from a fresh rehearsal
    echo "note World ID's rehearsal is stale ($why): rehearsing it again now, on a fork of $CHAIN (sends nothing)"
    $HUMAN_SELF check human || stop "the fresh rehearsal failed (above): nothing was sent"
    why="$(human_stale)"; [ -z "$why" ] || stop "still stale after the fresh rehearsal: $why"
  fi
  n="$(human_nonce)"
  echo "ok   chain $ID ($CHAIN), deployer nonce $n, as rehearsed"
  human_ceiling "$(human_rehearsed gas)" live
  [ "$HUMAN_EXPLORER" != Etherscan ] || [ -f "${ENV_FILE:-$HOME/.config/estate/etherscan.env}" ] || stop "no Etherscan key file: verification on Etherscan runs in this command"
  confirm "World ID's payback (4 transactions: CredentialSbt with the Safe as admin at $HUMAN_BADGES_AT, the Safe's grant of ISSUER_ROLE to $ISSUER, HumanCheck at $HUMAN_CHECK_AT, the Safe's setHuman on the pot $POT, once for ever)"
  human_send "$RPC" "$HUMAN_DIR" - --account "$ACCOUNT" --chain "$ID"
  human_prove "$READ_RPC" "$n" "$human_badges" "$human_check"
  write_human "$READ_RPC" "$HUMAN_DIR" "$STATE" "$human_badges" "$human_check"
  read_human
  human_verify
  echo "World ID's 4 sends are done on $CHAIN: the pot pays back every wallet that holds the badge (access0x1.com/hook/human hands it out)"
}
