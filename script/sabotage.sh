#!/usr/bin/env bash
# Breaks each key rule once, on purpose, and requires a red test for each.
# A mutation that the tests do not catch ("SURVIVED") or that does not apply makes this script exit 1.
# Usage: script/sabotage.sh [filter]     (the filter is a substring of a mutation's name)
set -u
cd "$(dirname "$0")/.."
FILTER="${1:-}"
LOGS=.forge/sabotage
mkdir -p "$LOGS"
red=0
bad=0
BACKUP=""
TARGET=""
restore() { if [ -n "$BACKUP" ] && [ -f "$BACKUP" ]; then mv "$BACKUP" "$TARGET"; fi; }
trap restore EXIT INT TERM

# mutate <name> <file> <text that is there exactly once> <text that replaces it> <test path>
mutate() {
  local name="$1" file="$2" old="$3" new="$4" tests="$5"
  case "$name" in *"$FILTER"*) ;; *) return ;; esac
  TARGET="$file"
  BACKUP="$file.sabotage-orig"
  cp "$file" "$BACKUP"
  if ! python3 - "$file" "$old" "$new" <<'PY'
import sys
path, old, new = sys.argv[1], sys.argv[2], sys.argv[3]
text = open(path).read()
if text.count(old) != 1:
    sys.exit(1)
open(path, "w").write(text.replace(old, new))
PY
  then
    restore; BACKUP=""
    echo "NOT APPLIED  $name (the text is not in $file exactly once)"
    bad=$((bad + 1))
    return
  fi
  FOUNDRY_FUZZ_RUNS=256 FOUNDRY_INVARIANT_RUNS=8 forge test --match-path "$tests" > "$LOGS/$name.log" 2>&1
  local code=$?
  restore; BACKUP=""
  # red means a TEST failed; a mutation that only breaks the compile proves nothing
  if [ "$code" -ne 0 ] && grep -q "\[FAIL" "$LOGS/$name.log"; then
    echo "RED          $name"
    red=$((red + 1))
  else
    echo "SURVIVED     $name (see $LOGS/$name.log)"
    bad=$((bad + 1))
  fi
}

# ---- Block 0: the address is the permissions -------------------------------------------------
mutate mask-drops-return-delta src/Mandate.sol \
  "beforeSwapReturnDelta: true" "beforeSwapReturnDelta: false" "test/Mandate.address.t.sol"
mutate mask-adds-before-remove src/Mandate.sol \
  "beforeRemoveLiquidity: false" "beforeRemoveLiquidity: true" "test/Mandate.address.t.sol"

# ---- PoolMath: rounding is against whoever acts -----------------------------------------------
mutate poolmath-join-rounds-down src/libraries/PoolMath.sol \
  "return FullMath.mulDivRoundingUp(amount, shares, supply);" "return FullMath.mulDiv(amount, shares, supply);" "test/PoolMath.t.sol"
mutate poolmath-exit-rounds-up src/libraries/PoolMath.sol \
  "return FullMath.mulDiv(amount, shares, supply);" "return FullMath.mulDivRoundingUp(amount, shares, supply);" "test/PoolMath.t.sol"
mutate poolmath-empty-basket-is-zero src/libraries/PoolMath.sol \
  "if (valueHold == 0) return ONE;" "if (valueHold == 0) return 0;" "test/PoolMath.t.sol"

# ---- FeeBook: SETTLE UP -----------------------------------------------------------------------
mutate feebook-every-fee-moves-the-window src/libraries/FeeBook.sol \
  "if (m.unvested == 0) m.clawBase = m.hwm;" "m.clawBase = m.hwm;" "test/FeeBook.t.sol"
mutate feebook-clawback-rounds-down src/libraries/FeeBook.sol \
  "burned = FullMath.mulDivRoundingUp(m.unvested, m.clawTop - ratio, m.clawTop - m.clawBase);" \
  "burned = FullMath.mulDiv(m.unvested, m.clawTop - ratio, m.clawTop - m.clawBase);" "test/FeeBook.t.sol"
mutate feebook-a-dip-is-charged-twice src/libraries/FeeBook.sol \
  "m.clawTop = ratio; // this fall" "// this fall" "test/FeeBook.t.sol"
mutate feebook-fee-above-the-cap src/libraries/FeeBook.sol \
  "ratio - m.hwm, ratio);" "ratio - m.hwm, m.hwm);" "test/FeeBook.t.sol"
mutate feebook-fee-below-the-mark src/libraries/FeeBook.sol \
  "if (ratio <= m.hwm) return 0;" "if (ratio <= m.clawBase) return 0;" "test/FeeBook.t.sol"
mutate feebook-vest-pays-at-once src/libraries/FeeBook.sol \
  "released = FullMath.mulDiv(m.unvested, time - m.vestLast, m.vestEnd - m.vestLast);" "released = m.unvested;" "test/FeeBook.t.sol"
mutate feebook-vest-before-clawback src/libraries/FeeBook.sol \
  "burned = clawback(m, ratio);
        released = vest(m, time);" \
  "released = vest(m, time);
        burned = clawback(m, ratio);" "test/FeeBook.t.sol"

# ---- Compass: the range stays inside the bounds ------------------------------------------------
mutate compass-squeeze-forgets-the-offset src/libraries/Compass.sol \
  "if (mid > highest) mid = highest;" "// gone" "test/Compass.t.sol"
mutate compass-squeeze-forgets-the-widest src/libraries/Compass.sol \
  "if (width > b.widthMax) width = b.widthMax;" "// gone" "test/Compass.t.sol"
mutate compass-inside-ignores-the-offset src/libraries/Compass.sol \
  "return offset <= b.offsetMax;" "return true;" "test/Compass.t.sol"
mutate compass-rounds-towards-zero src/libraries/Compass.sol \
  "if (tick % spacing < 0) q -= 1;" "// gone" "test/Compass.t.sol"
mutate compass-offset-may-reach-the-edge src/libraries/Compass.sol \
  "2 * b.offsetMax >= b.widthMin" "2 * b.offsetMax > b.widthMin" "test/Compass.t.sol"

# ---- Price: Chainlink is the only price, and a bad source is "no price" ------------------------
mutate price-a-stale-price-counts src/libraries/Price.sol \
  " || block.timestamp - updatedAt > maxAge" "" "test/Price.t.sol"
mutate price-a-malformed-answer-counts src/libraries/Price.sol \
  " || size != 64" "" "test/Price.t.sol"
mutate price-a-zero-price-counts src/libraries/Price.sol \
  "answer < TickMath.MIN_SQRT_PRICE || " "" "test/Price.t.sol"
mutate price-no-gas-cap src/libraries/Price.sol \
  "staticcall(gasCap, source" "staticcall(gas(), source" "test/Price.t.sol"

# ---- Ledger: a stranger cannot spend another's shares ------------------------------------------
mutate ledger-anyone-may-spend src/libraries/Ledger.sol \
  "if (allowed < amount) revert IMandate.InsufficientAllowance();" "" "test/Ledger.t.sol"
mutate ledger-allowance-never-spent src/libraries/Ledger.sol \
  "if (allowed != type(uint256).max) s.allowance[from][caller][id] = allowed - amount;" "" "test/Ledger.t.sol"
mutate ledger-burn-leaves-the-supply src/libraries/Ledger.sol \
  "s.totalSupply[id] -= amount;" "" "test/Ledger.t.sol"
# ---- OPEN ---------------------------------------------------------------------------------------
mutate open-anyone-may-open src/libraries/Opening.sol \
  "if (msg.sender != settings.curator) revert IMandate.NotCurator();" "" "test/Mandate.open.t.sol"
mutate open-any-source-will-do src/libraries/Opening.sol \
  "if (!sources.isApproved(settings.source)) revert IMandate.SourceNotApproved();" "" "test/Mandate.open.t.sol"
mutate open-without-a-price src/libraries/Opening.sol \
  "if (!live) revert IMandate.NoPrice();" "" "test/Mandate.open.t.sol"
mutate open-a-second-opener-takes-over src/libraries/Opening.sol \
  "if (s.settings[id].curator != address(0)) revert IMandate.AlreadyOpen();" "" "test/Mandate.open.t.sol"
mutate open-fee-cap-unchecked src/libraries/Opening.sol \
  "if (settings.feeCapBps > FeeBook.MAX_FEE_BPS) revert IMandate.FeeCapTooHigh();" "" "test/Mandate.open.t.sol"
mutate open-max-age-unchecked src/libraries/Opening.sol \
  "settings.maxAge == 0 || " "" "test/Mandate.open.t.sol"
mutate open-first-range-anywhere src/libraries/Opening.sol \
  "if (!Compass.inside(_bounds(settings), lower, upper, tick, key.tickSpacing)) revert IMandate.OutOfBounds();" "" "test/Mandate.open.t.sol"
mutate open-direct-initialize-accepted src/Mandate.sol \
  "revert NotThroughOpen();" "return IHooks.beforeInitialize.selector;" "test/Mandate.open.t.sol"

echo "sabotage: $red red, $bad not caught or not applied"
[ "$bad" -eq 0 ]
