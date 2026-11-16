#!/usr/bin/env bash
# prove-pages.sh: the proof for this template. One command, from this folder; PASS, FAIL or SKIP on every line; the exit code is
# non-zero if any line FAILS. A proof that cannot fail is not a proof, so the last check (T10) breaks one byte on purpose.
#
#   npm ci          once, to install the pinned dependencies
#   npm run prove   this script
#
# Needs: Node 22 and npm; for the K lines also Foundry's anvil (https://getfoundry.sh) and a network connection (the fork
# reads Base Sepolia). It uses ports 3131 and 3132 for the app and 8545 for the fork (an existing fork of Base Sepolia on 8545
# is reused). Nothing here sends a real transaction: every payment is made on the local fork with anvil's public dev accounts.
#
#   T2   the tree hash is the same twice, and equals the pinned one when a release is pinned
#   T3   the lockfile installs (npm ci --dry-run); typecheck and every unit test pass
#   T4   next build succeeds and changes no file of the release
#   T5   the pages answer and say what they must: / /merchant (Overview) /merchant/money/payouts /merchant/money/sales /features/identity /api /verify and the
#        static /claim; the kit record matches the chain
#   K1   CODE door on the fork: the typed helpers register, pay, read and claim; the WALLET door's guarded writes give the same books
#   K1b  the developer script: npm run merchant -- --local registers a merchant, pays $1 and claims it
#   K2   API door on the fork: the paid route answers 402; an x402 client pays 0.01 USDC and gets the answer
#   K3   the Uniswap price check on the fork: the recorded PoolManager and V4Quoter are asked for the price of one dollar in ETH and every pool that answers is judged against Chainlink's price
#   V1   the permissioned-pool venue read from Sepolia (only when KIT_UNISWAP_RPC is set; skipped otherwise, with the reason)
#   T8   the calls table and the source gates (nothing else can send a transaction)
#   T9   no tracker, and no host beyond the declared list
#   T10  the CONTROL: one byte changed in a pinned copy; verify must FAIL and name the file
#   D1   the design rules read from the stylesheet (four looks, light and dark) and the pure laws (poses, forgiving boxes, tool order)
#   D2   the rendered pages keep the laws (one h1, at most one primary, at most 7 pages, the current page marked, the wallet in the header,
#        groups of at most 5, a warm first byte under 400 ms); the checker is first run on a page built to be wrong

set -u
cd "$(dirname "$0")/.." || exit 1
START=$(date +%s)
PASS=0; FAIL=0; SKIP=0
line() { printf '%-5s %-4s %s\n' "$1" "$2" "$3"; }
ok()   { line PASS "$1" "$2"; PASS=$((PASS + 1)); }
bad()  { line FAIL "$1" "$2"; FAIL=$((FAIL + 1)); }
skip() { line SKIP "$1" "$2"; SKIP=$((SKIP + 1)); }
# the end of a step's log, on one line: a failing step shows why it failed there, because the next step writes over the same file
tail_of() { tail -n 8 "$1" 2>/dev/null | tr -s ' \n' ' ' | cut -c1-600; }

PIDS=""; TMPS=""
cleanup() { for p in $PIDS; do kill "$p" 2>/dev/null; done; for d in $TMPS; do rm -rf "$d"; done; }
trap cleanup EXIT
tmp() { local d; d=$(mktemp "${TMPDIR:-/tmp}/immutable-prove.XXXXXX"); TMPS="$TMPS $d"; echo "$d"; }
field() { node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const o=JSON.parse(s);const v=o[process.argv[1]];console.log(v==null?"":Array.isArray(v)?v.join(","):v)})' "$1"; }
hash() { node scripts/verify.mjs --json | field treeHash; }
up() { curl -s --retry 40 --retry-connrefused --retry-delay 1 -o /dev/null -w '%{http_code}' "$1"; }
fork_id() { curl -s -m 3 -X POST -H 'content-type: application/json' --data '{"jsonrpc":"2.0","id":1,"method":"eth_chainId","params":[]}' http://127.0.0.1:8545 2>/dev/null; }

# ---- T2: the tree hash
H1=$(hash); H2=$(hash); STATE=$(node scripts/verify.mjs --json | field state)
if [ -n "$H1" ] && [ "$H1" = "$H2" ] && [ "$STATE" != "differs" ] && [ "$STATE" != "error" ]; then ok T2 "tree hash $H1 ($STATE)"; else bad T2 "the tree hash is unstable, or this copy differs from its pinned release ($STATE)"; fi

# ---- T3: the lockfile, types and unit tests
LOG=$(tmp)
if npm ci --dry-run >"$LOG" 2>&1; then ok T3 "the lockfile installs (npm ci --dry-run)"; else bad T3 "npm ci --dry-run failed: $(tail_of "$LOG")"; fi
if npm run check >"$LOG" 2>&1; then ok T3 "typecheck and every unit test pass ($(grep -E '^ +Tests' "$LOG" | tr -s ' ' | sed 's/^ //'))"; else bad T3 "npm run check failed: $(tail_of "$LOG")"; fi

# ---- T4: the build changes no file of the release
B=$(hash)
if npm run build >"$LOG" 2>&1; then
  A=$(hash)
  if [ "$A" = "$B" ]; then ok T4 "next build succeeds and changes no file of the release"; else bad T4 "the build changed the release's files"; fi
else bad T4 "next build failed: $(tail_of "$LOG")"; fi

# ---- T5: the pages
PORT=3131
./node_modules/.bin/next start -p $PORT >"$(tmp)" 2>&1 &
PIDS="$PIDS $!"
if [ "$(up http://127.0.0.1:$PORT/)" = "200" ]; then
  page() { # path, what the page must contain, label
    local body; body=$(curl -s "http://127.0.0.1:$PORT$1")
    if echo "$body" | grep -q "$2"; then ok T5 "$3"; else bad T5 "$3 (does not contain: $2)"; fi
  }
  page / "No merchant is set yet" "/ (Pay) answers and says what is missing"
  page /merchant "Sample data" "/merchant (Overview) answers and says its numbers are a sample"
  page /merchant/money/payouts "Sign in (optional)" "/merchant/money/payouts answers"
  page /merchant/money/sales "Sample data" "/merchant/money/sales answers and says where its payments come from"
  page /features/identity "Sample data" "/features/identity answers (every feature has a page: D2 holds them all to the laws)"
  page /features/swap "A price, not a payment" "/features/swap answers and says it is a price and not a payment"
  page /features/venue "Every state of a venue" "/features/venue answers and shows every state of a venue"
  page /api "Pay per call (x402)" "/api answers"
  page /verify "Tree hash of the files on disk" "/verify answers and shows the tree hash"
  page /claim "0x1e83409a" "/claim answers with the exact call (no server needed for it)"
  if OUT=$(node scripts/check-design.mjs "http://127.0.0.1:$PORT" 2>&1); then ok D2 "$OUT"; else bad D2 "$OUT"; fi
  # every page's status line carries the three answers as attributes: data-record, data-tree, data-review
  REC=$(curl -s http://127.0.0.1:$PORT/verify | grep -o 'data-record="[a-z]*"' | head -1 | cut -d'"' -f2)
  case "$REC" in
    matches) ok T5 "the kit record matches the chain (the live read of Base Sepolia, all checks OK)" ;;
    mismatch) bad T5 "the kit record DIFFERS from the chain: open /verify" ;;
    *) skip T5 "the kit record could not be checked (no network?)" ;;
  esac
else bad T5 "the app did not start on port $PORT"; fi

# ---- K: the three doors on a local fork
if ! command -v anvil >/dev/null 2>&1; then
  skip K1 "anvil is not installed (https://getfoundry.sh): the fork checks are skipped"
else
  if [ -z "$(fork_id)" ]; then
    anvil --fork-url https://sepolia.base.org --port 8545 --silent >"$(tmp)" 2>&1 &
    PIDS="$PIDS $!"
    curl -s --retry 40 --retry-connrefused --retry-delay 1 -X POST -H 'content-type: application/json' --data '{"jsonrpc":"2.0","id":1,"method":"eth_chainId","params":[]}' http://127.0.0.1:8545 >/dev/null 2>&1
  fi
  if ! fork_id | grep -q '0x14a34'; then
    bad K1 "port 8545 is not a fork of Base Sepolia (chain 84532)"
  else
    if FORK_RPC=http://127.0.0.1:8545 npx vitest run tests/fork.test.ts >"$LOG" 2>&1; then ok K1 "CODE door registers, pays, reads and claims; the WALLET door's guarded writes give the same books to the unit ($(grep -E '^ +Tests' "$LOG" | tr -s ' ' | sed 's/^ //'))"; else bad K1 "the fork test failed: $(tail_of "$LOG")"; fi

    if FORK_RPC=http://127.0.0.1:8545 npx vitest run tests/uniswap.fork.test.ts >"$LOG" 2>&1; then ok K3 "the Uniswap price check reads the recorded PoolManager and V4Quoter on the fork and judges every pool that answers against Chainlink ($(grep -E '^ +Tests' "$LOG" | tr -s ' ' | sed 's/^ //'))"; else bad K3 "the Uniswap fork test failed: $(tail_of "$LOG")"; fi

    OUT=$(node scripts/merchant.mjs --local 2>&1)
    if echo "$OUT" | grep -q "^registered merchant" && echo "$OUT" | grep -q "^paid \$1.00" && echo "$OUT" | grep -q "^merchant received"; then
      ok K1b "npm run merchant -- --local: $(echo "$OUT" | grep '^merchant received')"
    else bad K1b "the merchant script did not complete: $OUT"; fi
    PAYOUT=$(echo "$OUT" | sed -n 's/^registered merchant [0-9]* (payout \(0x[0-9a-fA-F]*\))/\1/p')

    if [ -n "$PAYOUT" ]; then
      X402_LOCAL_RPC=http://127.0.0.1:8545 X402_PAY_TO="$PAYOUT" ./node_modules/.bin/next start -p 3132 >"$(tmp)" 2>&1 &
      PIDS="$PIDS $!"
      if [ "$(up http://127.0.0.1:3132/)" = "200" ]; then
        UNPAID=$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:3132/api/x402/hello)
        PAID=$(node scripts/pay.mjs --local --url http://127.0.0.1:3132/api/x402/hello 2>&1)
        if [ "$UNPAID" = "402" ] && echo "$PAID" | grep -q '^200 {"message":"hello, paid caller"}' && echo "$PAID" | grep -q '^transaction 0x'; then
          ok K2 "the route asks for payment (402); an x402 client paid and got the answer: $(echo "$PAID" | grep '^paid')"
        else bad K2 "unpaid status $UNPAID; $PAID"; fi
      else bad K2 "the app did not start on port 3132"; fi
    else bad K2 "no merchant payout address to pay to"; fi
  fi
fi

# ---- V1: the permissioned-pool venue, read from Sepolia (needs a Sepolia read address, which is yours to give)
if [ -n "${KIT_UNISWAP_RPC:-}" ]; then
  if npx vitest run tests/venue.live.test.ts >"$LOG" 2>&1; then ok V1 "Uniswap's permissioned hook and factory on Sepolia are the recorded code and a venue is read whole ($(grep -E '^ +Tests' "$LOG" | tr -s ' ' | sed 's/^ //'))"; else bad V1 "the live venue test failed: $(tail_of "$LOG")"; fi
else
  skip V1 "KIT_UNISWAP_RPC is not set: the venue is not read from Sepolia in this run"
fi

# ---- T8, T9: the source gates
if npx vitest run tests/calls.test.ts tests/gate.test.ts >"$LOG" 2>&1; then ok T8 "the calls table and the source gates ($(grep -E '^ +Tests' "$LOG" | tr -s ' ' | sed 's/^ //'))"; else bad T8 "a gate failed: $(tail_of "$LOG")"; fi
if npx vitest run tests/gate.test.ts -t "talk to|tracker" >"$LOG" 2>&1; then ok T9 "no tracker, and no host beyond the declared list"; else bad T9 "an undeclared host or a tracker: $(tail_of "$LOG")"; fi

# ---- D1: the design rules
if npx vitest run tests/design.test.ts tests/contrast.test.ts tests/input.test.ts tests/ui-state.test.ts >"$LOG" 2>&1; then ok D1 "the design rules read from the stylesheet and the pure laws ($(grep -E '^ +Tests' "$LOG" | tr -s ' ' | sed 's/^ //'))"; else bad D1 "a design rule is broken: $(tail_of "$LOG")"; fi

# ---- T10: the control. One byte changed in a pinned copy: verify must fail, and name the file.
COPY=$(mktemp -d "${TMPDIR:-/tmp}/immutable-control.XXXXXX"); TMPS="$TMPS $COPY"
tar --exclude=./node_modules --exclude=./.next --exclude=./next-env.d.ts -cf - . | (cd "$COPY" && tar xf -)
if (cd "$COPY" && node scripts/pin.mjs >/dev/null 2>&1 && node scripts/verify.mjs >/dev/null 2>&1); then
  printf ' ' >> "$COPY/lib/calls.ts"
  CONTROL=$(cd "$COPY" && node scripts/verify.mjs); CODE=$?
  if [ "$CODE" = "2" ] && echo "$CONTROL" | grep -q "changed  lib/calls.ts"; then ok T10 "the control: one byte changed in lib/calls.ts, verify FAILED and named it"; else bad T10 "the control did not fail as it must (exit $CODE): $CONTROL"; fi
else bad T10 "the control copy could not be pinned and verified before the change"; fi

END=$(date +%s)
echo
echo "$PASS passed, $FAIL failed, $SKIP skipped, in $((END - START)) s"
echo "Not covered by this script (see README, \"What is proven and what is open\"): T1 the one-command setup that fetches by commit, T6 private reads, T7 the claim page and the wallet flows clicked through in a browser with a real wallet, the review list signed by the Safe."
[ "$FAIL" -eq 0 ]
