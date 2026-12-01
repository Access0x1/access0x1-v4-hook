#!/usr/bin/env bash
# MUTATION SCORE OF THE HELPERS: every mutant gambit makes of StockLend, LenderPot, RateFeed, MandateFill and StockStarter is
# run against the tests that guard it, and each must turn a test red. script/sabotage.sh holds the hand-picked mutations of the
# hook; this one holds the machine-made mutations of the helpers beside it: the three lending helpers (testnets, then Robinhood
# Chain, E4), MandateFill (UniswapX orders filled from Mandate pools, one per network) and StockStarter (a stock's pool opened
# and first deposited from one coin).
#
#   bash script/mutate-lending.sh                 make the mutants (or reuse them while the source is the same) and run all
#   bash script/mutate-lending.sh StockLend       only one file's mutants
#   ONLY=12,40 bash script/mutate-lending.sh StockLend   only these mutant numbers (to look at one again)
#
# Runs in a throwaway git worktree of HEAD (.forge/mutate-wt) with this checkout's tests, so the checkout itself is never changed: a send from this
# checkout (script/testnet.sh, script/stock-lend.sh) refuses an uncommitted change in what it deploys, and none appears.
# The worktree keeps only src/, the guarding tests and their helpers, so a mutant rebuilds a few files, not the scripts.
#
# A mutant that no test can tell from the source (it computes the same thing) is listed in script/mutate-lending.equivalent
# with the reason, by a key made from its diff (stable when lines move). Every other survivor fails the run, and so does a
# score under 99 per cent of the mutants that are not listed. Needs gambit (cargo install --git
# https://github.com/Certora/gambit) and solc 0.8.38 as forge installs it. One heavy job at a time: run it under
# `lockf -k /tmp/claude-502/heavy.lock`.
set -euo pipefail

self_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$self_dir/.." && pwd)"
cd "$repo"

files=(StockLend LenderPot RateFeed MandateFill StockStarter)
[ -n "${1:-}" ] && files=("$1")
tests_for() {
  case "$1" in
    StockLend) echo 'test/StockLend.t.sol' ;;
    LenderPot) echo 'test/{LenderPot,StockLend}.t.sol' ;; # StockLend.t.sol runs a pot over real lend shares
    RateFeed) echo 'test/RateFeed.t.sol' ;;
    MandateFill) echo 'test/MandateFill.t.sol' ;;
    StockStarter) echo 'test/StockStarter.t.sol' ;;
    *) echo "STOP: no tests named for $1" >&2; exit 1 ;;
  esac
}

command -v gambit >/dev/null || { echo "STOP: gambit is not installed" >&2; exit 1; }
solc_bin="$HOME/Library/Application Support/svm/0.8.38/solc-0.8.38"
[ -x "$solc_bin" ] || solc_bin="$HOME/.svm/0.8.38/solc-0.8.38"
[ -x "$solc_bin" ] || { echo "STOP: solc 0.8.38 not found (forge build installs it)" >&2; exit 1; }
work="$repo/.forge/mutate"
mkdir -p "$work"
ln -sf "$solc_bin" "$work/solc" # gambit cannot take a path with a space
equiv="$self_dir/mutate-lending.equivalent"

# the mutants of one file, made again only when the file changed
make_mutants() {
  local name="$1" src="src/helpers/$1.sol" out="$work/$1"
  local sum
  sum="$(shasum -a 256 "$src" | cut -c1-64)"
  if [ -f "$out/source.sha256" ] && [ "$(cat "$out/source.sha256")" = "$sum" ] && [ -f "$out/gambit_results.json" ]; then
    return
  fi
  rm -rf "$out"
  # shellcheck disable=SC2046
  gambit mutate --filename "$src" --solc "$work/solc" --solc_remappings $(tr '\n' ' ' < remappings.txt) -o "$out" >"$work/$1.gambit.log" 2>&1 \
    || { echo "STOP: gambit failed on $src; see $work/$1.gambit.log" >&2; exit 1; }
  echo "$sum" > "$out/source.sha256"
}

# the key of a mutant: its diff's changed lines, hashed (the line numbers are left out)
key_of() {
  python3 - "$1" <<'EOF'
import hashlib, json, sys
diff = sys.argv[1]
body = "\n".join(l.strip() for l in diff.splitlines() if l[:1] in "+-" and not l.startswith(("+++", "---")))
print(hashlib.sha256(body.encode()).hexdigest()[:16])
EOF
}

# the worktree: HEAD, with the libraries linked and nothing a mutant does not need
wt="$repo/.forge/mutate-wt"
if [ -d "$wt" ]; then git worktree remove --force "$wt" >/dev/null 2>&1 || rm -rf "$wt"; fi
git worktree prune
git worktree add --detach "$wt" HEAD >/dev/null 2>&1
cleanup() { git -C "$repo" worktree remove --force "$wt" >/dev/null 2>&1 || true; }
trap cleanup EXIT INT TERM
rm -rf "$wt/lib" && ln -s "$repo/lib" "$wt/lib"
rm -rf "$wt/script"
# the tests as they are in this checkout (so a new test is judged before it is committed); the source must be HEAD's
for name in "${files[@]}"; do
  git diff --quiet HEAD -- "src/helpers/$name.sol" || { echo "STOP: src/helpers/$name.sol differs from HEAD" >&2; exit 1; }
done
cp test/StockLend.t.sol test/LenderPot.t.sol test/RateFeed.t.sol test/MandateFill.t.sol test/StockStarter.t.sol "$wt/test/"
cp -R test/utils test/mocks "$wt/test/"
find "$wt/test" -name '*.sol' ! -path '*/utils/*' ! -path '*/mocks/*' \
  ! -name StockLend.t.sol ! -name LenderPot.t.sol ! -name RateFeed.t.sol ! -name MandateFill.t.sol ! -name StockStarter.t.sol -delete
cd "$wt"
# the mutants are judged by the tests, not by the optimizer: no optimizer builds faster, and the code size limit is off
# for the same reason (the hook unoptimized is past EIP-170; forge coverage runs the same way)
export FOUNDRY_OPTIMIZER=false FOUNDRY_FUZZ_RUNS=256 FOUNDRY_INVARIANT_RUNS=32 FORGE_SNAPSHOT_EMIT=false
forge build >"$work/build.log" 2>&1 || { echo "STOP: the worktree does not build; see $work/build.log" >&2; exit 1; }
forge test --match-path 'test/{StockLend,LenderPot,RateFeed,MandateFill,StockStarter}.t.sol' --code-size-limit 1000000 >"$work/clean.log" 2>&1 \
  || { echo "STOP: the tests fail on the unmutated source; see $work/clean.log" >&2; exit 1; }

all=0; killed=0; listed=0; survived=0; stillborn=0
for name in "${files[@]}"; do
  (cd "$repo" && make_mutants "$name")
  results="$work/$name/gambit_results.json"
  tests="$(tests_for "$name")"
  n="$(python3 -c "import json,sys; print(len(json.load(open(sys.argv[1]))))" "$results")"
  for i in $(seq 1 "$n"); do
    if [ -n "${ONLY:-}" ] && ! printf ',%s,' "$ONLY" | grep -q ",$i,"; then continue; fi
    diff="$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))[int(sys.argv[2])-1]['diff'])" "$results" "$i")"
    key="$(key_of "$diff")"
    all=$((all + 1))
    cp "$work/$name/mutants/$i/src/helpers/$name.sol" "src/helpers/$name.sol"
    log="$work/$name/run-$i.log"
    set +e
    # the glob goes to forge as one word (forge matches it), never through the shell
    forge test --match-path "$tests" --code-size-limit 1000000 >"$log" 2>&1
    code=$?
    set -e
    git checkout -q -- "src/helpers/$name.sol"
    if [ "$code" -ne 0 ] && grep -q '\[FAIL' "$log"; then
      killed=$((killed + 1))
    elif [ "$code" -ne 0 ] && grep -q 'Compiler run failed\|Error (' "$log"; then
      stillborn=$((stillborn + 1)); all=$((all - 1))
      echo "STILLBORN  $name #$i (does not compile; not counted) $log"
    elif [ "$code" -ne 0 ]; then
      echo "STOP: $name #$i failed without a failing test or a compile error; see $log" >&2; exit 1
    elif grep -q "^$name $key " "$equiv" 2>/dev/null; then
      listed=$((listed + 1))
      echo "EQUIVALENT $name #$i $key: $(grep "^$name $key " "$equiv" | cut -d' ' -f3-)"
    else
      survived=$((survived + 1))
      echo "SURVIVED   $name #$i $key"
      printf '%s\n' "$diff" | grep -E '^[+-][^+-]' | sed 's/^/             /'
    fi
  done
done

judged=$((all - listed))
echo "mutants of ${files[*]}: $all made and compiled, $killed killed, $listed listed as equivalent, $survived survived ($stillborn did not compile)"
python3 - "$killed" "$judged" "$survived" <<'EOF'
import sys
k, j, s = map(int, sys.argv[1:])
score = 100 * k / j if j else 0
print(f"mutation score: {k} of {j} killed = {score:.2f}%")
if s or score < 99:
    sys.exit(1)
EOF
