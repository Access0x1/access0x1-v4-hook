#!/usr/bin/env bash
# Breaks each key rule once, on purpose, and requires a red test for each.
# A mutation that the tests do not catch ("SURVIVED") or that does not apply makes this script exit 1.
# Usage: script/sabotage.sh [filter]     (the filter is a substring of a mutation's name)
#        ANCHORS_ONLY=1 script/sabotage.sh   checks only that every mutation still applies (no tests run)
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
  if [ -n "${ANCHORS_ONLY:-}" ]; then restore; BACKUP=""; red=$((red + 1)); return; fi
  FOUNDRY_FUZZ_RUNS=256 FOUNDRY_INVARIANT_RUNS=32 forge test --match-path "$tests" > "$LOGS/$name.log" 2>&1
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
mutate feebook-burns-on-the-level-the-fee-was-earned src/libraries/FeeBook.sol \
  "if (m.unvested == 0 || ratio >= m.clawTop) return 0;" "if (m.unvested == 0 || ratio > m.clawTop) return 0;" "test/FeeBook.t.sol"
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

# ---- JOIN ---------------------------------------------------------------------------------------
mutate join-no-shares-are-locked src/libraries/Money.sol \
  "Ledger.mint(c.actor, c.to, shareId, c.shares - PoolMath.LOCKED_SHARES);" "Ledger.mint(c.actor, c.to, shareId, c.shares);" "test/Mandate.join.t.sol"
mutate join-the-maximum-is-ignored src/libraries/Money.sol \
  "if (owed0 > c.limit0 || owed1 > c.limit1) revert IMandate.Slippage();" "" "test/Mandate.join.t.sol"
mutate join-without-a-price src/libraries/Money.sol \
  "if (!live) revert IMandate.NoPrice();
        uint256 shareId" "uint256 shareId" "test/Mandate.join.t.sol"
mutate join-capacity-is-ignored src/libraries/Money.sol \
  "if (s.totalSupply[shareId] > set.capacity) revert IMandate.OverCapacity();" "" "test/Mandate.join.t.sol"
mutate join-a-free-share src/libraries/Money.sol \
  "if (owed0 == 0 && owed1 == 0) revert IMandate.NothingPaid();" "" "test/Mandate.join.t.sol"
mutate join-after-the-deadline src/libraries/Money.sol \
  "if (block.timestamp > deadline) revert IMandate.Expired();
        if (to == address(0))" "if (to == address(0))" "test/Mandate.join.t.sol"
mutate join-liquidity-rounds-down src/libraries/Money.sol \
  "uint256 moreLiquidity = PoolMath.costOf(" "uint256 moreLiquidity = PoolMath.payoutOf(" "test/Mandate.*.t.sol"
mutate join-idle-is-not-charged src/libraries/Money.sol \
  "owed0 += idle0;" "" "test/Mandate.*.t.sol"
mutate ledger-event-names-the-pool-manager src/libraries/Money.sol \
  "Ledger.mint(c.actor, c.to, shareId, c.shares - PoolMath.LOCKED_SHARES);" "Ledger.mint(msg.sender, c.to, shareId, c.shares - PoolMath.LOCKED_SHARES);" "test/Mandate.join.t.sol"
mutate callback-open-to-anyone src/Mandate.sol \
  "function unlockCallback(bytes calldata data) external onlyPoolManager returns" "function unlockCallback(bytes calldata data) external returns" "test/Mandate.join.t.sol"

# ---- SETTLE UP ----------------------------------------------------------------------------------
mutate settle-without-a-price src/libraries/Curation.sol \
  "if (!live) revert IMandate.NoPrice();
        Range.collect(manager, key, id, s.book[id]);" "Range.collect(manager, key, id, s.book[id]);" "test/Mandate.settle.t.sol"
mutate settle-fee-straight-to-the-curator src/libraries/Curation.sol \
  "Ledger.mint(escrow, escrow, shareId, minted);" "Ledger.mint(escrow, set.curator, shareId, minted);" "test/Mandate.settle.t.sol"
mutate settle-clawback-burns-nothing src/libraries/Curation.sol \
  "Ledger.burn(escrow, escrow, shareId, burned);" "" "test/Mandate.settle.t.sol"
mutate settle-marks-not-saved src/libraries/Curation.sol \
  "book.marks = marks;" "" "test/Mandate.settle.t.sol"
mutate settle-fees-not-collected src/libraries/Curation.sol \
  "Range.collect(manager, key, id, s.book[id]);" "" "test/Mandate.settle.t.sol"
mutate ratio-read-at-the-pools-own-price src/libraries/Range.sol \
  "(uint256 in0, uint256 in1) = amountsAt(sqrtRefX96, book.lower, book.upper, liquidity(manager, id, book));" \
  "(uint160 spot,,,) = StateLibrary.getSlot0(manager, id);
        (uint256 in0, uint256 in1) = amountsAt(spot, book.lower, book.upper, liquidity(manager, id, book));" "test/Mandate.settle.t.sol"
mutate join-does-not-settle-first src/libraries/Money.sol \
  "uint256 before = Curation.settle(manager, id, sqrtRefX96);" "uint256 before = Range.ratio(manager, id, book, sqrtRefX96);" "test/Mandate.settle.t.sol"

# ---- the exit: paid in kind, rounded down, never blocked ---------------------------------------
mutate exit-waits-for-a-price src/libraries/Money.sol \
  "uint256 before = 0;
        if (live) {" "uint256 before = 0;
        if (!live) revert IMandate.NoPrice();
        if (live) {" "test/Mandate.exit.t.sol"
mutate exit-blocked-when-settle-up-fails src/libraries/Money.sol \
  "emit IMandate.SettleSkipped(id);" "revert IMandate.NoPrice();" "test/Mandate.exit.t.sol"
mutate exit-minimum-ignored src/libraries/Money.sol \
  "if (out0 < c.limit0 || out1 < c.limit1) revert IMandate.Slippage();" "" "test/Mandate.exit.t.sol"
mutate exit-burns-no-shares src/libraries/Money.sol \
  "Ledger.burn(c.actor, c.actor, shareId, c.shares);" "" "test/Mandate.exit.t.sol"
mutate exit-liquidity-rounds-up src/libraries/Money.sol \
  "uint256 lessLiquidity = PoolMath.payoutOf(" "uint256 lessLiquidity = PoolMath.costOf(" "test/Mandate.exit.t.sol"
mutate exit-idle-rounds-up src/libraries/Money.sol \
  "uint256 idle0 = PoolMath.payoutOf(book.idle0, c.shares, supply);" "uint256 idle0 = PoolMath.costOf(book.idle0, c.shares, supply);" "test/Mandate.exit.t.sol"
mutate exit-hold-basket-not-scaled src/libraries/Money.sol \
  "book.hold0 = uint128(FullMath.mulDiv(book.hold0, supply - c.shares, supply)); // at most the stored value
        book.hold1 = uint128(FullMath.mulDiv(book.hold1, supply - c.shares, supply));" "" "test/Mandate.exit.t.sol"
mutate exit-fees-not-collected-first src/libraries/Money.sol \
  "// fees are collected even when Chainlink's price is stale
        Range.collect(manager, c.key, id, book);" "" "test/Mandate.exit.t.sol"

# ---- TRANSFER at the hook ------------------------------------------------------------------------
mutate transfer-a-stranger-spends-as-the-owner src/Mandate.sol \
  "Ledger.transferFrom(msg.sender, from, to, id, amount);" "Ledger.transferFrom(from, from, to, id, amount);" "test/Mandate.transfer.t.sol"

# ---- STEER A: the rule --------------------------------------------------------------------------
mutate rule-moves-while-the-pools-price-is-off src/libraries/Curation.sol \
  "if (gap > limit) revert IMandate.PoolPriceOff();" "" "test/Mandate.steer.t.sol"
mutate rule-moves-more-than-once-a-block src/libraries/Swapping.sol \
  "if (previous == block.number) return 0; // only the first swap of a block asks" "" "test/Mandate.steer.t.sol"
# plan 16 D2 (S5): "still inside" is now "next to the price": a range ending at the price's grid tick is not due
mutate rule-moves-a-range-that-is-still-inside src/libraries/Curation.sol \
  "if (book.upper >= grid && book.lower" "if (book.upper > grid && book.lower" "test/Mandate.review5.t.sol"
mutate rule-failure-refuses-the-swap src/libraries/Swapping.sol \
  "emit IMandate.RecentreSkipped(id, bytes4(why));" "revert IMandate.NoPrice();" "test/Mandate.steer.t.sol"
mutate move-forgets-idle-money src/libraries/Curation.sol \
  "book.idle0 = SafeCast.toUint128(total0 - in0);" "book.idle0 = 0;" "test/Mandate.review.place.t.sol"
mutate move-books-more-idle-than-there-is src/libraries/Curation.sol \
  "book.idle1 = SafeCast.toUint128(total1 - in1);" "book.idle1 = SafeCast.toUint128(total1);" "test/Mandate.*.t.sol"
# 2026-11-27 (fix round, plan 16 D2, slice S5; FIXES.md): the range is placed by what the pool holds, the rule is due only
# when the price has left the range by a grid step, a floating pool is set to Chainlink's price by the hook's own swap
# that moves no coin, and the curator signs a width
RP=test/Mandate.review.place.t.sol
# both guards gone: the rule is due on every block's first swap, as the old re-centre was (dropping only the first is an
# equivalent change: a price inside the range is always next to it)
mutate rule-due-while-the-price-is-in-range src/libraries/Curation.sol \
  $'        if (tick >= book.lower && tick < book.upper) return (false, 0); // inside the range: never due\n        {\n            uint128 mine = Range.liquidity(manager, id, book);\n            if (book.idle0 == 0 && book.idle1 == 0 && mine == 0) return (false, 0); // nothing to place\n            // one coin (D11a: the other is worth under a grid step): its place is fixed by the two prices, so it is due\n            // only when the range is not there. A stale price leaves it to the test below (which then needs the price).\n            bool live;\n            (live, sqrtRefX96) = Price.read(set.source, key.currency0, key.currency1, set.maxAge);\n            if (live) {\n                (bool one, bool away) = _sideDue(manager, key, id, book, sqrtRefX96);\n                if (one) return (away, sqrtRefX96);\n            }\n        }\n        bool floats = StateLibrary.getLiquidity(manager, id) == 0;\n        if (floats) {\n            sqrtRefX96 = _live(key, set);\n            tick = TickMath.getTickAtSqrtPrice(sqrtRefX96);\n        }\n        int24 grid = Compass.floor(tick, key.tickSpacing);\n        if (book.upper >= grid && book.lower <= grid + key.tickSpacing) return (false, 0); // next to the price: not due\n' $'        {\n            uint128 mine = Range.liquidity(manager, id, book);\n            if (book.idle0 == 0 && book.idle1 == 0 && mine == 0) return (false, 0); // nothing to place\n            // one coin (D11a: the other is worth under a grid step): its place is fixed by the two prices, so it is due\n            // only when the range is not there. A stale price leaves it to the test below (which then needs the price).\n            bool live;\n            (live, sqrtRefX96) = Price.read(set.source, key.currency0, key.currency1, set.maxAge);\n            if (live) {\n                (bool one, bool away) = _sideDue(manager, key, id, book, sqrtRefX96);\n                if (one) return (away, sqrtRefX96);\n            }\n        }\n        bool floats = StateLibrary.getLiquidity(manager, id) == 0;\n        if (floats) {\n            sqrtRefX96 = _live(key, set);\n            tick = TickMath.getTickAtSqrtPrice(sqrtRefX96);\n        }\n        int24 grid = Compass.floor(tick, key.tickSpacing);\n' "$RP"
mutate rule-next-to-the-price-above-is-due src/libraries/Curation.sol \
  "book.lower <= grid + key.tickSpacing) return (false, 0);" "book.lower < grid + key.tickSpacing) return (false, 0);" "test/Mandate.review5.t.sol"
mutate rule-looks-at-the-pools-price-while-it-floats src/libraries/Curation.sol \
  $'            tick = TickMath.getTickAtSqrtPrice(sqrtRefX96);\n        }\n        int24 grid' $'        }\n        int24 grid' "test/Mandate.review5.t.sol"
mutate rule-reset-past-the-swaps-own-limit src/libraries/Curation.sol \
  "if (zeroForOne ? limit >= sqrtRefX96 : limit <= sqrtRefX96) revert IMandate.PoolPriceOff();" "" "$RP"
mutate move-floating-pool-not-reset src/libraries/Curation.sol \
  "if (spot == sqrtRefX96 || StateLibrary.getLiquidity(manager, id) != 0) return;" "return;" "$RP"
mutate move-reset-that-moved-coin-kept src/libraries/Curation.sol \
  "if (BalanceDelta.unwrap(moved) != 0) revert IMandate.PoolPriceOff();" "" "$RP"
mutate place-ignores-token0 src/libraries/Curation.sol \
  "Compass.place(tick, spot, width, spacing, total0, total1)" "Compass.place(tick, spot, width, spacing, 0, total1)" "$RP"
mutate place-ignores-token1 src/libraries/Curation.sol \
  "Compass.place(tick, spot, width, spacing, total0, total1)" "Compass.place(tick, spot, width, spacing, total0, 0)" "$RP"
mutate place-search-the-wrong-way src/libraries/Compass.sol \
  "if (_token0Covers(int24(first + int256(mid) * spacing), width, sqrtSpot, total0, total1)) lo = mid;" "if (!_token0Covers(int24(first + int256(mid) * spacing), width, sqrtSpot, total0, total1)) lo = mid;" "test/Compass.place.t.sol"
mutate place-keeps-the-neighbour-with-more-idle src/libraries/Compass.sol \
  "return idleAbove < idleBelow ||" "return idleAbove > idleBelow ||" "test/Compass.place.t.sol"
mutate place-low-price-loses-its-digits src/libraries/Compass.sol \
  "uint256 x = FullMath.mulDiv(total0, from, FixedPoint96.Q96);
            if (FullMath.mulDiv(x, b, MAX_LIQUIDITY) < b - from) l0 = FullMath.mulDiv(x, b, b - from);" "uint256 x = FullMath.mulDiv(from, b, FixedPoint96.Q96);
            if (FullMath.mulDiv(total0, x, MAX_LIQUIDITY) < b - from) l0 = FullMath.mulDiv(total0, x, b - from);" "test/Compass.place.t.sol"
mutate steer-width-off-the-grid src/libraries/Compass.sol \
  "width <= b.widthMax && width % spacing == 0;" "width <= b.widthMax;" "$RP"
mutate steer-digest-without-the-width src/libraries/Intents.sol \
  "abi.encode(WIDTH_TYPEHASH, PoolId.unwrap(id), width, sender, nonce, deadline)" "abi.encode(WIDTH_TYPEHASH, PoolId.unwrap(id), sender, nonce, deadline)" "$RP"
# 2026-11-27 (fix round, plan 16 D1, slice S6; FIXES.md): every move needs the pool's tick within moveGap ticks of
# Chainlink's (the base fee in pips / 50); a join keeps offsetMax
RG=test/Mandate.review.gap.t.sol
mutate gap-dropped-for-the-rule src/libraries/Curation.sol \
  "_near(manager, id, sqrtRefX96, _moveGap(key.fee, Store.store().settings[id])); // the rule's move: the pool's price near Chainlink's" "" "$RG"
mutate gap-dropped-for-a-signed-move src/libraries/Curation.sol \
  "_near(manager, id, sqrtRefX96, _moveGap(key.fee, set)); // a signed move: the pool's price near Chainlink's" "" "$RG"
mutate gap-uses-offsetMax src/libraries/Curation.sol \
  "return int24((LPFeeLibrary.isDynamicFee(fee) ? set.feeBase : fee) / 50);" "return set.offsetMax;" "$RG"
mutate gap-of-a-curve-pool-read-from-the-key src/libraries/Curation.sol \
  "return int24((LPFeeLibrary.isDynamicFee(fee) ? set.feeBase : fee) / 50);" "return int24(fee / 50);" "$RG"
mutate gap-one-tick-wider src/libraries/Curation.sol \
  "return int24((LPFeeLibrary.isDynamicFee(fee) ? set.feeBase : fee) / 50);" "return int24((LPFeeLibrary.isDynamicFee(fee) ? set.feeBase : fee) / 50) + 1;" "$RG"

# ---- the invariants (random sequences) must catch broken accounting too ------------------------
mutate invariant-exit-waits-for-a-price src/libraries/Money.sol \
  "uint256 before = 0;
        if (live) {" "uint256 before = 0;
        if (!live) revert IMandate.NoPrice();
        if (live) {" "test/Mandate.invariant.t.sol"
mutate invariant-idle-book-overstated src/libraries/Money.sol \
  "book.idle0 = SafeCast.toUint128(book.idle0 + idle0);" "book.idle0 = SafeCast.toUint128(book.idle0 + idle0 + 1);" "test/Mandate.invariant.t.sol"
mutate invariant-fee-shares-outside-the-bucket src/libraries/Curation.sol \
  "Ledger.transfer(escrow, curator, shareId, rest);" "" "test/Mandate.invariant.t.sol"
mutate invariant-burn-leaves-the-supply src/libraries/Ledger.sol \
  "s.totalSupply[id] -= amount;" "" "test/Mandate.invariant.t.sol"

# ---- the parts added after the core: fee curve, signed range, SWITCH, orders, waits, price, door, guard ----
mutate fee-cap-ignored src/libraries/FeeCurve.sol \
  "return fee > cap ? cap : uint24(fee);" "return uint24(fee);" "test/Mandate.fee.t.sol"
mutate fee-move-paid-by-the-first-swap-only src/libraries/Swapping.sol \
  "        move += book.moveTicks;" \
  "        if (since != 0) move += book.moveTicks;" "test/Mandate.fee.t.sol"
# 2026-11-27 (fix round, plan 16 D7; FIXES.md): the move term forgets a quiet stretch
mutate fee-move-charged-after-a-quiet-stretch src/libraries/Swapping.sol \
  "uint256 move = since <= MOVE_BLOCKS ? _distance(refTick, book.lastRefTick) : 0;" \
  "uint256 move = _distance(refTick, book.lastRefTick);" "test/Mandate.review.fee.t.sol"
mutate fee-move-never-charged-to-a-first-swap src/libraries/Swapping.sol \
  "uint256 move = since <= MOVE_BLOCKS ? _distance(refTick, book.lastRefTick) : 0;" \
  "uint256 move = since == 0 ? _distance(refTick, book.lastRefTick) : 0;" "test/Mandate.review.fee.t.sol"
mutate fee-move-window-a-block-wider src/libraries/Swapping.sol \
  "uint256 private constant MOVE_BLOCKS = 5;" "uint256 private constant MOVE_BLOCKS = 6;" "test/Mandate.review.fee.t.sol"
mutate fee-move-window-a-block-narrower src/libraries/Swapping.sol \
  "uint256 private constant MOVE_BLOCKS = 5;" "uint256 private constant MOVE_BLOCKS = 4;" "test/Mandate.review.fee.t.sol"
mutate fee-a-block-number-that-went-back-stops-the-swap src/libraries/Swapping.sol \
  "since = (previous == 0 || previous > block.number) ? type(uint256).max : block.number - previous;" \
  "since = previous == 0 ? type(uint256).max : block.number - previous;" "test/Mandate.review.fee.t.sol"
mutate steer-any-signature-will-do src/libraries/Curation.sol \
  "if (!SignatureChecker.isValidSignatureNow(set.curator, digest, c.signature)) revert IMandate.BadSignature();" "" "test/Mandate.signed.t.sol"
mutate steer-a-signature-used-twice src/libraries/Curation.sol \
  "book.nonce += 1; // a signed width is used once" "// a signed width is used once" "test/Mandate.signed.t.sol"
mutate steer-signed-range-outside-the-bounds src/libraries/Curation.sol \
  "if (!Compass.widthAllowed(bounds, c.width, c.key.tickSpacing)) revert IMandate.OutOfBounds();" "" "test/Mandate.signed.t.sol"
mutate switch-the-join-may-cost-more-than-the-exit src/libraries/Money.sol \
  "if (owed0 > out0 || owed1 > out1) revert IMandate.Slippage();" "" "test/Mandate.signed.t.sol"
mutate order-anyone-may-take src/libraries/Orders.sol \
  "if (size == 0 || !bucket.filled) revert IMandate.NoOrder();" "if (!bucket.filled) revert IMandate.NoOrder();" "test/Mandate.orders.t.sol"
mutate order-placed-on-the-near-side src/libraries/Orders.sol \
  "|| !farSide || c.amount == 0" "|| c.amount == 0" "test/Mandate.orders.t.sol"
mutate wait-no-fee-for-the-providers src/libraries/Waits.sol \
  "uint256 half = FullMath.mulDivRoundingUp(gross, terms.fee, 2_000_000);" "uint256 half = 0;" "test/Mandate.waits.t.sol"
mutate wait-anyone-takes-back src/libraries/Waits.sol \
  "if (w.owner != c.owner || PoolId.unwrap(w.pool) != PoolId.unwrap(id)) revert IMandate.NoOrder();" "" "test/Mandate.waits.t.sol"
mutate wait-matched-without-a-price src/libraries/Waits.sol \
  "if (sqrtRefX96 == 0) return (0, 0);" "if (sqrtRefX96 == 0) sqrtRefX96 = 2 ** 96;" "test/Mandate.waits.t.sol"
# 2026-11-21 (FIXES.md): no match around the PoolManager's protocol fee
mutate wait-matched-around-the-protocol-fee src/libraries/Waits.sol \
  "if (directionFee != 0) return (0, 0);" "" "test/Mandate.waits.t.sol"
mutate wait-reads-the-other-directions-protocol-fee src/libraries/Waits.sol \
  "uint16 directionFee = params.zeroForOne" "uint16 directionFee = !params.zeroForOne" "test/Mandate.waits.t.sol"
mutate wait-told-there-is-no-protocol-fee src/libraries/Swapping.sol \
  "Waits.matchSwap(manager, key, sender, params, fee, protocolFee, sqrtPriceX96)" "Waits.matchSwap(manager, key, sender, params, fee, 0, sqrtPriceX96)" "test/Mandate.waits.t.sol"
# 2026-11-27 (fix round, plan 16 D4 and D5; FIXES.md): a wait never fills a swap worse than the pool or past the swap's
# own limit, and a dust swap moves no one in the line
mutate wait-a-dust-swap-moves-the-line src/libraries/Waits.sol \
  "if (gross == 0) return x == room ? 0 : SWAP_DUST;" "if (gross == 0) return 0;" "test/Mandate.review.waits.t.sol"
mutate wait-fills-worse-than-the-pool src/libraries/Waits.sol \
  "if (hi >= lo) return true;" "return true;" "test/Mandate.review.waits.t.sol"
mutate wait-fills-past-the-limit-of-a-token0-seller src/libraries/Waits.sol \
  "? sqrtRefX96 < params.sqrtPriceLimitX96 || !_noWorse(sqrtRefX96, sqrtPriceX96, fee)" "? !_noWorse(sqrtRefX96, sqrtPriceX96, fee)" "test/Mandate.review.waits.t.sol"
mutate wait-fills-past-the-limit-of-a-token1-seller src/libraries/Waits.sol \
  ": sqrtRefX96 > params.sqrtPriceLimitX96 || !_noWorse(sqrtPriceX96, sqrtRefX96, fee)" ": !_noWorse(sqrtPriceX96, sqrtRefX96, fee)" "test/Mandate.review.waits.t.sol"
mutate wait-margin-wider-than-half-the-fee src/libraries/Waits.sol \
  "uint256(lo) * (2_000_000 - 2 * uint256(fee))" "uint256(lo) * (2_000_000 - 4 * uint256(fee))" "test/Mandate.review.waits.t.sol"
mutate wait-is-not-told-the-pools-price src/libraries/Swapping.sol \
  "(sqrtPriceX96, tickBefore, protocolFee,) = StateLibrary.getSlot0(manager, id);" "(, tickBefore, protocolFee,) = StateLibrary.getSlot0(manager, id);" "test/Mandate.review.waits.t.sol"
mutate relay-any-caller-reports src/price/PriceRelay.sol \
  "if (msg.sender != forwarder) revert NotForwarder();" "" "test/PriceRelay.t.sol"
mutate relay-time-may-go-back src/price/PriceRelay.sol \
  "if (timestamp <= updatedAt) revert NotNewer();" "" "test/PriceRelay.t.sol"
mutate relay-any-jump src/price/PriceRelay.sol \
  "if (jump * 10_000 > uint256(last) * maxJumpBps) revert JumpTooLarge();" "" "test/PriceRelay.t.sol"
mutate mirror-any-caller-delivers src/price/PriceMirror.sol \
  "if (msg.sender != router) revert NotRouter();" "" "test/PriceRelay.t.sol"
mutate source-a-stale-feed-looks-fresh src/price/ChainlinkSource.sol \
  "return (uint160(sqrtPriceX96), at0 < at1 ? at0 : at1);" "return (uint160(sqrtPriceX96), at0 > at1 ? at0 : at1);" "test/ChainlinkSource.t.sol"
mutate door-arrival-not-measured src/helpers/StockDoor.sol \
  "if (token.balanceOf(address(this)) - before != amount) revert ShortArrival();" "" "test/StockDoor.t.sol"
mutate guard-gone src/Mandate.sol \
  "            tstore(0, 1)
" "" "test/Mandate.guard.t.sol"

mutate split-rounds-up src/libraries/FeeSplit.sol \
  "parts[i] = FullMath.mulDiv(amount, bps[i], WHOLE);" "parts[i] = (amount * bps[i] + WHOLE - 1) / WHOLE;" "test/FeeSplit.t.sol"
mutate split-total-unchecked src/libraries/FeeSplit.sol \
  "return total <= WHOLE;" "return true;" "test/FeeSplit.t.sol"
mutate split-the-hook-may-be-named src/libraries/FeeSplit.sol \
  "|| to[i] == hook " "" "test/FeeSplit.t.sol"
mutate split-zero-share-allowed src/libraries/FeeSplit.sol \
  "|| bps[i] == 0) return false;" ") return false;" "test/FeeSplit.t.sol"
mutate split-curator-gets-no-rest src/libraries/Curation.sol \
  "Ledger.transfer(escrow, curator, shareId, rest);" "" "test/Mandate.split.t.sol"
mutate split-list-money-goes-to-the-curator src/libraries/Curation.sol \
  "Ledger.transfer(escrow, split.to[i], shareId, parts[i]);" "Ledger.transfer(escrow, curator, shareId, parts[i]);" "test/Mandate.split.t.sol"
mutate split-open-skips-the-check src/libraries/Opening.sol \
  "if (!FeeSplit.valid(lists.splitTo, lists.splitBps, address(this))) revert IMandate.BadSplit();" "" "test/Mandate.split.t.sol"
mutate split-open-forgets-the-list src/libraries/Opening.sol \
  "s.splits[id].bps = lists.splitBps;" "" "test/Mandate.split.t.sol"

# ---- M13: which swaps pay the gap term ----------------------------------------------------------
mutate flow-sides-swapped src/libraries/FeeCurve.sol \
  "bool away = (spot > ref) != zeroForOne;" "bool away = (spot > ref) == zeroForOne;" "test/{FeeCurve,Mandate.fee}.t.sol"
mutate flow-ignored-everyone-pays src/libraries/FeeCurve.sol \
  "if (flow == BOTH) return d;" "return d;" "test/{FeeCurve,Mandate.fee}.t.sol"
mutate flow-equal-ticks-charge src/libraries/FeeCurve.sol \
  "if (spot == ref) return 0;" "if (spot == ref) return 1;" "test/FeeCurve.t.sol"
mutate flow-any-value-allowed src/libraries/FeeCurve.sol \
  "return flow <= TOWARD;" "return true;" "test/{FeeCurve,Mandate.fee}.t.sol"
mutate flow-on-a-fixed-fee-pool src/libraries/Opening.sol \
  "settings.moveSlope != 0 || settings.flow != 0" "settings.moveSlope != 0" "test/Mandate.fee.t.sol"
mutate flow-swap-path-uses-both src/libraries/Swapping.sol \
  "FeeCurve.gap(set.flow, spot, refTick, zeroForOne)" "FeeCurve.gap(0, spot, refTick, zeroForOne)" "test/Mandate.fee.t.sol"

# ---- URC-3 stats (MandateStats) -----------------------------------------------------------------
mutate stats-idle-left-out src/helpers/MandateStats.sol \
  "token0 += book.idle0;" "token0 += 0;" "test/MandateStats.t.sol"
mutate stats-effective-counts-idle src/helpers/MandateStats.sol \
  "(, token0, token1) = _range(key);" "Store.Book memory b; (b, token0, token1) = _range(key); token0 += b.idle0; token1 += b.idle1;" "test/MandateStats.t.sol"
mutate stats-unopened-pool-answers src/helpers/MandateStats.sol \
  "if (mandate.settingsOf(id).curator == address(0)) revert IMandate.UnknownPool();" "" "test/MandateStats.t.sol"
mutate stats-wrong-salt src/helpers/MandateStats.sol \
  "book.upper, bytes32(0)));" "book.upper, bytes32(uint256(1))));" "test/MandateStats.t.sol"

# ---- M16 receipts -------------------------------------------------------------------------------
mutate receipt-amm-part-only src/libraries/Swapping.sol \
  $'Receipts.write(key, sender, ammPart - hookPart, hookData);' $'Receipts.write(key, sender, ammPart, hookData);' "test/Mandate.receipts.t.sol"
mutate receipt-stale-transient src/libraries/Swapping.sol \
  $'            tstore(slot, hookPart)\n' $'            if iszero(iszero(hookPart)) { tstore(slot, hookPart) }\n' "test/Mandate.receipts.t.sol"
mutate receipt-repeat-allowed src/libraries/Receipts.sol \
  $'if (st.receipts[receiptId]) return _refuse(id, sender, REPEATED);' $'if (false) return _refuse(id, sender, REPEATED);' "test/Mandate.receipts.t.sol"
mutate receipt-dirty-payee-allowed src/libraries/Receipts.sol \
  $'if (uint256(rawPayee) >> 160 != 0) return _refuse(id, sender, MALFORMED);' $'' "test/Mandate.receipts.t.sol"
mutate receipt-any-length src/libraries/Receipts.sol \
  $'if (hookData.length != 64) return _refuse(id, sender, MALFORMED);' $'if (hookData.length < 64) return _refuse(id, sender, MALFORMED);' "test/Mandate.receipts.t.sol"
mutate receipt-off-still-writes src/libraries/Receipts.sol \
  $'if (set.receipts == OFF) return;' $'' "test/Mandate.receipts.t.sol"
mutate receipt-credential-any-word src/libraries/Receipts.sol \
  $'(payee))) == address(1);' $'(payee))) != address(0);' "test/Mandate.receipts.t.sol"
mutate receipt-read-uncapped src/libraries/Receipts.sol \
  $'let ok := staticcall(gasCap,' $'let ok := staticcall(gas(),' "test/Mandate.receipts.t.sol"
mutate receipt-window-end-inclusive src/libraries/Receipts.sol \
  $'block.timestamp < set.windowEnd' $'block.timestamp <= set.windowEnd' "test/Mandate.receipts.t.sol"
mutate receipt-window-start-late src/libraries/Receipts.sol \
  $'block.timestamp >= set.windowStart' $'block.timestamp > set.windowStart' "test/Mandate.receipts.t.sol"
mutate receipt-payer-any-sender src/libraries/Receipts.sol \
  $'sender == set.router ? set.router : address(0)' $'set.router' "test/Mandate.receipts.t.sol"
mutate receipt-open-unchecked src/libraries/Opening.sol \
  $'        Receipts.check(settings);\n' $'' "test/Mandate.receipts.t.sol"
mutate receipt-open-router-without-receipts src/libraries/Receipts.sol \
  $'&& (r != OFF || s.router == address(0));' $';' "test/Mandate.receipts.t.sol"

# ---- Native ETH ---------------------------------------------------------------------------------
mutate native-stray-eth-spendable src/Mandate.sol \
  $'if (left < floor) revert IMandate.ShortPayment();' $'' "test/Mandate.native.t.sol"
mutate native-no-refund src/Mandate.sol \
  $'        if (left > floor) {\n' $'        if (false) {\n' "test/Mandate.native.t.sol"
mutate native-refund-failure-ignored src/Mandate.sol \
  $'if (!ok) revert IMandate.RefundFailed();' $'' "test/Mandate.native.t.sol"
mutate native-floor-counts-the-value src/Mandate.sol \
  $'uint256 floor = address(this).balance - msg.value;' $'uint256 floor = address(this).balance;' "test/Mandate.native.t.sol"
mutate pay-fee-on-transfer-accepted src/libraries/Pay.sol \
  $'if (paid != amount) revert IMandate.ShortPayment();' $'' "test/Mandate.native.t.sol"
mutate native-pays-twice src/libraries/Pay.sol \
  $'paid = manager.settle{value: amount}();' $'paid = manager.settle{value: amount * 2}() / 2;' "test/Mandate.native.t.sol"
mutate native-park-not-refunded src/Mandate.sol \
  $'        guarded\n        refunds\n        returns (uint256 number)' $'        guarded\n        returns (uint256 number)' "test/Mandate.native.t.sol"

# ---- Standing orders (M14) ---------------------------------------------------------------------
mutate standing-off-pools-run src/libraries/Standing.sol \
  $'if (set.standing == 0) revert IMandate.StandingOff();' $'' "test/Mandate.standing.t.sol"
mutate standing-no-deadline src/libraries/Standing.sol \
  $'if (block.timestamp > o.deadline) revert IMandate.Expired();' $'' "test/Mandate.standing.t.sol"
mutate standing-tip-uncapped src/libraries/Standing.sol \
  $'if (o.tipBps > MAX_TIP_BPS) revert IMandate.TipTooHigh();' $'' "test/Mandate.standing.t.sol"
mutate standing-epoch-ignored src/libraries/Standing.sol \
  $'if (o.epoch != s.standingEpoch[o.owner]) revert IMandate.StaleOrder();' $'' "test/Mandate.standing.t.sol"
mutate standing-replay src/libraries/Standing.sol \
  $'if (s.standingUsed[hash]) revert IMandate.StaleOrder();' $'' "test/Mandate.standing.t.sol"
mutate standing-no-signature src/libraries/Standing.sol \
  $'if (!SignatureChecker.isValidSignatureNow(o.owner, hash, signature)) revert IMandate.BadSignature();' $'' "test/Mandate.standing.t.sol"
mutate standing-stale-price-runs src/libraries/Standing.sol \
  $'if (!live) revert IMandate.NoPrice();' $'' "test/Mandate.standing.t.sol"
mutate standing-below-fires-early src/libraries/Standing.sol \
  $'o.kind == EXIT_BELOW ? ref <= o.trigger' $'o.kind == EXIT_BELOW ? ref <= o.trigger + 1' "test/Mandate.standing.t.sol"
mutate standing-above-fires-early src/libraries/Standing.sol \
  $'o.kind == EXIT_ABOVE && ref >= o.trigger' $'o.kind == EXIT_ABOVE && ref + 1 >= o.trigger' "test/Mandate.standing.t.sol"
mutate standing-any-kind-is-above src/libraries/Standing.sol \
  $'o.kind == EXIT_ABOVE && ref >= o.trigger' $'ref >= o.trigger' "test/Mandate.standing.t.sol"
mutate standing-pool-not-signed src/libraries/Standing.sol \
  $'                PoolId.unwrap(o.key.toId()),\n' $'                bytes32(0),\n' "test/Mandate.standing.t.sol"
mutate standing-hook-not-signed src/libraries/Standing.sol \
  $'block.chainid, hook));' $'block.chainid, address(0)));' "test/Mandate.standing.t.sol"
mutate standing-tip-rounds-up src/libraries/Money.sol \
  $'uint256 tip0 = out0 * r.tipBps / BPS;' $'uint256 tip0 = (out0 * r.tipBps + BPS - 1) / BPS;' "test/Mandate.standing.t.sol"
mutate standing-min-before-tip src/libraries/Money.sol \
  $'if (out0 < r.min0 || out1 < r.min1) revert IMandate.Slippage();' $'' "test/Mandate.standing.t.sol"
mutate standing-tip-to-owner src/libraries/Money.sol \
  $'manager.take(r.c.key.currency0, r.keeper, tip0);' $'manager.take(r.c.key.currency0, r.c.to, tip0);' "test/Mandate.standing.t.sol"
mutate standing-transfer-keeps-orders src/libraries/Ledger.sol \
  $'if (amount != 0 && from != to) ++s.standingEpoch[from];' $'' "test/Mandate.standing.t.sol"
mutate standing-zero-transfer-kills src/libraries/Ledger.sol \
  $'if (amount != 0 && from != to) ++s.standingEpoch[from];' $'if (from != to) ++s.standingEpoch[from];' "test/Mandate.standing.t.sol"
mutate standing-open-any-value src/libraries/Opening.sol \
  $'if (settings.standing > 1) revert IMandate.StandingOff();' $'' "test/Mandate.standing.t.sol"

# ---- Swap-fee share (M11) ----------------------------------------------------------------------
mutate share-slice-ignored src/libraries/Range.sol \
  $'        if (slice == 0) return (0, 0);\n' $'        if (slice != 999_999) return (0, 0);\n' "test/Mandate.share.t.sol"
mutate share-given-stays-in-idle src/libraries/Range.sol \
  $'            book.idle0 = (book.idle0 + (fees0 - given0)).toUint128();' $'            book.idle0 = (book.idle0 + fees0).toUint128();' "test/Mandate.share.t.sol"
mutate share-cut-rounds-up src/libraries/Range.sol \
  $'uint256 cut0 = fees0 * slice / FeeSplit.WHOLE;' $'uint256 cut0 = (fees0 * slice + FeeSplit.WHOLE - 1) / FeeSplit.WHOLE;' "test/Mandate.share.t.sol"
mutate share-part-ignores-bps src/libraries/Range.sol \
  $'uint256 part0 = cut0 * list.bps[i] / FeeSplit.WHOLE;' $'uint256 part0 = cut0;' "test/Mandate.share.t.sol"
mutate share-claim-not-zeroed src/libraries/Curation.sol \
  $'        o.amount0 = 0;\n' $'' "test/Mandate.share.t.sol"
mutate share-claim-empty-ok src/libraries/Curation.sol \
  $'if (amount0 == 0 && amount1 == 0) revert IMandate.NothingPaid();' $'' "test/Mandate.share.t.sol"
mutate share-claim-keeps-claims src/libraries/Curation.sol \
  $'        Range.unpark(manager, key.currency0, amount0);\n' $'' "test/Mandate.share.t.sol"
mutate share-slice-uncapped src/libraries/Opening.sol \
  $'if (settings.shareBps > FeeSplit.MAX_SHARE_BPS) revert IMandate.BadSplit();' $'' "test/Mandate.share.t.sol"
mutate share-list-unchecked src/libraries/Opening.sol \
  $'if (!FeeSplit.valid(lists.shareTo, lists.shareBps, address(this))) revert IMandate.BadSplit();' $'' "test/Mandate.share.t.sol"
mutate share-slice-without-list src/libraries/Opening.sol \
  $'if ((settings.shareBps == 0) != (lists.shareTo.length == 0)) revert IMandate.BadSplit();' $'' "test/Mandate.share.t.sol"
mutate share-plain-open-slice src/libraries/Opening.sol \
  $'        if (settings.shareBps != 0) revert IMandate.BadSplit();\n        return _open(' $'        return _open(' "test/Mandate.share.t.sol"

# ---- Plug-in (M9) and strategy registry (M10) -------------------------------------------------------
mutate plugin-join-untold src/libraries/Money.sol \
  $'        Plugins.tell(into, Plugins.JOINED, msg.sender, holder, bal[uint256(PoolId.unwrap(into))] - held);\n' $'' "test/Mandate.plugins.t.sol"
mutate plugin-join-tells-the-whole-holding src/libraries/Money.sol \
  $'bal[uint256(PoolId.unwrap(into))] - held);' $'bal[uint256(PoolId.unwrap(into))]);' "test/Mandate.plugins.t.sol"
mutate plugin-leave-untold src/libraries/Money.sol \
  $'        Plugins.tell(key.toId(), Plugins.LEFT, msg.sender, to, shares);\n' $'' "test/Mandate.plugins.t.sol"
mutate plugin-switch-leave-untold src/libraries/Money.sol \
  $'        if (sharesOut != 0) Plugins.tell(left, Plugins.LEFT, msg.sender, msg.sender, sharesOut);\n' $'' "test/Mandate.plugins.t.sol"
mutate plugin-order-untold src/libraries/Money.sol \
  $'        Plugins.tell(order.key.toId(), Plugins.LEFT, order.owner, order.owner, order.shares);\n' $'' "test/Mandate.plugins.t.sol"
mutate plugin-transfer-untold src/Mandate.sol \
  $'        Plugins.tell(PoolId.wrap(bytes32(id)), Plugins.MOVED, msg.sender, to, amount);\n' $'' "test/Mandate.plugins.t.sol"
mutate plugin-transferfrom-untold src/Mandate.sol \
  $'        Plugins.tell(PoolId.wrap(bytes32(id)), Plugins.MOVED, from, to, amount);\n' $'' "test/Mandate.plugins.t.sol"
mutate plugin-gas-floor-gone src/libraries/Plugins.sol \
  $'        if (gasleft() < PLUGIN_GAS + PLUGIN_GAS / 63 + OVERHEAD) revert IMandate.PluginGas();\n' $'' "test/Mandate.plugins.t.sol"
mutate plugin-gas-floor-halved src/libraries/Plugins.sol \
  $'if (gasleft() < PLUGIN_GAS + PLUGIN_GAS / 63 + OVERHEAD)' $'if (gasleft() < PLUGIN_GAS / 2)' "test/Mandate.plugins.t.sol"
mutate plugin-failure-propagates src/libraries/Plugins.sol \
  $'        if (!ok) emit IMandate.PluginSkipped(id, what);' $'        if (!ok) revert IMandate.PluginGas();' "test/Mandate.plugins.t.sol"
mutate plugin-skip-silent src/libraries/Plugins.sol \
  $'        if (!ok) emit IMandate.PluginSkipped(id, what);\n' $'' "test/Mandate.plugins.t.sol"
mutate plugin-uncapped src/libraries/Plugins.sol \
  $'ok := call(gasCap, plugin,' $'ok := call(gas(), plugin,' "test/Mandate.plugins.t.sol"
mutate plugin-no-code-accepted src/libraries/Opening.sol \
  $'        if (settings.plugin != address(0) && settings.plugin.code.length == 0) revert IMandate.BadPlugin();\n' $'' "test/Mandate.plugins.t.sol"
mutate registry-open-unchecked src/libraries/Opening.sol \
  $'!Plugins.listed(settings.registry, settings.curator)' $'false' "test/Mandate.registry.t.sol"
mutate registry-join-unchecked src/libraries/Money.sol \
  $'if (set.registry != address(0) && !Plugins.listed(set.registry, set.curator)) revert IMandate.CloseOnly();' $'if (false) revert IMandate.CloseOnly();' "test/Mandate.registry.t.sol"
mutate registry-any-nonzero-answer src/libraries/Plugins.sol \
  $'yes := eq(mload(0), 1)' $'yes := iszero(iszero(mload(0)))' "test/Mandate.registry.t.sol"
mutate registry-long-answer-ok src/libraries/Plugins.sol \
  $'if and(ok, eq(returndatasize(), 0x20))' $'if and(ok, iszero(lt(returndatasize(), 0x20)))' "test/Mandate.registry.t.sol"
mutate registry-delay-47h src/helpers/StrategyRegistry.sol \
  $'DELAY = 48 hours;' $'DELAY = 47 hours;' "test/Mandate.registry.t.sol"
mutate registry-anyone-proposes src/helpers/StrategyRegistry.sol \
  $'        if (msg.sender != owner) revert NotOwner();\n        bytes32 change = keccak256(abi.encode(curator, yes));\n        if (readyAt[change] != 0)' $'        bytes32 change = keccak256(abi.encode(curator, yes));\n        if (readyAt[change] != 0)' "test/Mandate.registry.t.sol"
mutate registry-cancel-keeps src/helpers/StrategyRegistry.sol \
  $'        delete readyAt[change];\n        emit Cancelled' $'        emit Cancelled' "test/Mandate.registry.t.sol"
mutate registry-zero-owner src/helpers/StrategyRegistry.sol \
  $'        if (owner_ == address(0)) revert BadOwner();\n' $'' "test/Mandate.registry.t.sol"

# ---- CCIP price mirror ----------------------------------------------------------------------------
mutate mirror-round-zero-ok src/price/PriceMirror.sol \
  $'roundId == 0 || answer <= 0 || updatedAt == 0 || updatedAt > block.timestamp' $'answer <= 0 || updatedAt == 0 || updatedAt > block.timestamp' "test/PriceMirror.t.sol"
mutate mirror-zero-price-ok src/price/PriceMirror.sol \
  $'roundId == 0 || answer <= 0 || updatedAt == 0' $'roundId == 0 || answer < 0 || updatedAt == 0' "test/PriceMirror.t.sol"
mutate mirror-future-ok src/price/PriceMirror.sol \
  $'|| updatedAt > block.timestamp) revert BadPrice();' $') revert BadPrice();' "test/PriceMirror.t.sol"
mutate mirror-fee-unchecked src/price/PriceMirror.sol \
  $'        if (msg.value < fee) revert FeeTooLow();\n' $'' "test/PriceMirror.t.sol"
mutate mirror-lane-unchecked src/price/PriceMirror.sol \
  $'        if (!router.isChainSupported(destinationSelector)) revert ChainNotSupported();\n' $'' "test/PriceMirror.t.sol"
mutate mirror-no-refund src/price/PriceMirror.sol \
  $'        if (msg.value > fee) {\n            (bool ok,) = msg.sender.call{value: msg.value - fee}("");\n            if (!ok) revert RefundFailed();\n        }\n' $'' "test/PriceMirror.t.sol"
mutate mirror-refund-failure-ignored src/price/PriceMirror.sol \
  $'            if (!ok) revert RefundFailed();\n' $'' "test/PriceMirror.t.sol"
mutate mirror-pays-all src/price/PriceMirror.sol \
  $'messageId = router.ccipSend{value: fee}(' $'messageId = router.ccipSend{value: msg.value}(' "test/PriceMirror.t.sol"
mutate mirror-any-sender src/price/PriceMirror.sol \
  $'|| abi.decode(message.sender, (address)) != sourceSender' $'|| false' "test/PriceMirror.t.sol"
mutate mirror-any-chain src/price/PriceMirror.sol \
  $'message.sourceChainSelector != sourceSelector ||' $'false ||' "test/PriceMirror.t.sol"
mutate mirror-stale-fails-message src/price/PriceMirror.sol \
  $'        try relay.write(price, updatedAt) {}\n        catch (bytes memory reason) {\n            emit Rejected(message.messageId, reason);\n        }' $'        relay.write(price, updatedAt);' "test/PriceMirror.t.sol"

# M8 the gate
mutate gate-join-unchecked src/libraries/Money.sol \
  $'if (!Gate.allows(id, set, c.to)) revert IMandate.NotAllowed();' $'if (false) revert IMandate.NotAllowed();' "test/Mandate.gate.t.sol"
mutate gate-asks-the-payer src/libraries/Money.sol \
  $'Gate.allows(id, set, c.to)' $'Gate.allows(id, set, c.actor)' "test/Mandate.gate.t.sol"
mutate gate-open-unchecked src/libraries/Opening.sol \
  $'        Gate.check(settings);\n' $'' "test/Mandate.gate.t.sol"
mutate gate-list-without-root src/libraries/Gate.sol \
  $'ok = s.gateRoot != bytes32(0) && s.gateVerifier == address(0);' $'ok = s.gateVerifier == address(0);' "test/Mandate.gate.t.sol"
mutate gate-verifier-without-code src/libraries/Gate.sol \
  $'s.gateVerifier.code.length != 0' $'true' "test/Mandate.gate.t.sol"
mutate gate-none-with-extras src/libraries/Gate.sol \
  $'if (s.gate == NONE) ok = s.gateRoot == bytes32(0) && s.gateVerifier == address(0);' $'if (s.gate == NONE) ok = true;' "test/Mandate.gate.t.sol"
mutate gate-proof-ignored src/libraries/Gate.sol \
  $'if (!MerkleProof.verifyCalldata(proof, s.gateRoot, leaf)) revert IMandate.BadProof();' $'' "test/Mandate.gate.t.sol"
mutate gate-single-hash-leaf src/libraries/Gate.sol \
  $'keccak256(bytes.concat(keccak256(abi.encode(account))))' $'keccak256(abi.encode(account))' "test/Mandate.gate.t.sol"
mutate gate-zero-element-allowed src/libraries/Gate.sol \
  $'if (proof[i] == bytes32(0)) revert IMandate.BadProof();' $'' "test/Mandate.gate.t.sol"
mutate gate-admit-any-kind src/libraries/Gate.sol \
  $'if (s.gate != LIST) revert IMandate.BadGate();' $'' "test/Mandate.gate.t.sol"
mutate gate-admit-unknown-pool src/libraries/Gate.sol \
  $'if (s.curator == address(0)) revert IMandate.UnknownPool();' $'' "test/Mandate.gate.t.sol"
mutate gate-admit-forgets src/libraries/Gate.sol \
  $'Store.store().admitted[id][account] = true;' $'' "test/Mandate.gate.t.sol"
mutate gate-list-lets-anyone src/libraries/Gate.sol \
  $'if (kind == LIST) return Store.store().admitted[id][holder];' $'if (kind == LIST) return true;' "test/Mandate.gate.t.sol"
mutate gate-verifier-loose-yes src/libraries/Gate.sol \
  $'yes := eq(mload(0), 1)' $'yes := iszero(iszero(mload(0)))' "test/Mandate.gate.t.sol"
mutate gate-verifier-any-length src/libraries/Gate.sol \
  $'if and(ok, eq(returndatasize(), 0x20))' $'if ok' "test/Mandate.gate.t.sol"
mutate gate-verifier-all-gas src/libraries/Gate.sol \
  $'uint256 gasCap = VERIFY_GAS;' $'uint256 gasCap = gasleft();' "test/Mandate.gate.t.sol"
mutate gate-outside-open src/libraries/Opening.sol \
  $'if (set.gate != Gate.NONE) revert IMandate.OutsideLiquidity();' $'' "test/Mandate.gate.t.sol"
mutate closeonly-outside-open src/libraries/Opening.sol \
  $'if (set.registry != address(0) && !Plugins.listed(set.registry, set.curator)) revert IMandate.OutsideLiquidity();' $'' "test/Mandate.gate.t.sol"
mutate outside-unwired src/Mandate.sol \
  $'        Opening.outside(key);\n' $'' "test/Mandate.gate.t.sol"

# the stranger: every state-changing call by an account with no role
mutate stranger-order-owner-unsigned src/libraries/Standing.sol \
  $'                o.owner,\n                o.kind,' $'                o.kind,' "test/Mandate.stranger.t.sol"
mutate stranger-epoch-of-the-receiver src/libraries/Ledger.sol \
  $'++s.standingEpoch[from];' $'++s.standingEpoch[to];' "test/Mandate.stranger.t.sol"
mutate stranger-registry-cancel src/helpers/StrategyRegistry.sol \
  $'        if (msg.sender != owner) revert NotOwner();\n        bytes32 change = keccak256(abi.encode(curator, yes));\n        if (readyAt[change] == 0) revert NotProposed();\n        delete' $'        bytes32 change = keccak256(abi.encode(curator, yes));\n        if (readyAt[change] == 0) revert NotProposed();\n        delete' "test/Mandate.stranger.t.sol"
mutate stranger-relay-write src/price/PriceRelay.sol \
  $'if (msg.sender != mirror) revert NotMirror();' $'' "test/Mandate.stranger.t.sol"
mutate stranger-add-coin src/price/ChainlinkSource.sol \
  $'if (msg.sender != owner) revert NotOwner();' $'' "test/Mandate.stranger.t.sol"
mutate stranger-takes-back src/libraries/Waits.sol \
  $'if (w.owner != c.owner || PoolId.unwrap(w.pool) != PoolId.unwrap(id)) revert IMandate.NoOrder();' $'if (PoolId.unwrap(w.pool) != PoolId.unwrap(id)) revert IMandate.NoOrder();' "test/Mandate.stranger.t.sol"
mutate stranger-opens-as-curator src/libraries/Opening.sol \
  $'if (msg.sender != settings.curator) revert IMandate.NotCurator();' $'' "test/Mandate.stranger.t.sol"
mutate stranger-unlocks src/Mandate.sol \
  $'function unlockCallback(bytes calldata data) external onlyPoolManager returns' $'function unlockCallback(bytes calldata data) external returns' "test/Mandate.stranger.t.sol"

# ---- F2: the cold audit of 2026-11-17, each fix undone once ------------------------------------
mutate audit-a1-rise-skips-the-entered-order src/libraries/Orders.sol \
  $'int24 t = _floor(tickBefore, spacing);' $'int24 t = up ? _floor(tickBefore, spacing) + spacing : _floor(tickBefore, spacing);' "test/Mandate.audit.t.sol"
mutate audit-a1-fall-skips-the-entered-order src/libraries/Orders.sol \
  $'int24 t = _floor(tickBefore, spacing);' $'int24 t = up ? _floor(tickBefore, spacing) : _floor(tickBefore, spacing) - spacing;' "test/Mandate.audit.t.sol"
mutate audit-a2-a-new-owner-takes-old-fees src/libraries/Orders.sol \
  $'_payFees(manager, c.key, bucket, c.owner); // an owner adding' $'// an owner adding' "test/Mandate.audit.t.sol"
mutate audit-a2-fees-not-shared src/libraries/Orders.sol \
  $'bucket.growth1 += FullMath.mulDiv(fees1, Q128, liquidity);' $'' "test/Mandate.audit.t.sol"
mutate audit-a3-join-at-a-pushed-price src/libraries/Money.sol \
  'else _near(manager, id, set.offsetMax, sqrtRefX96);' 'else {}' "test/Mandate.audit.t.sol"
mutate audit-a3-switch-ignores-the-mins src/libraries/Money.sol \
  $'Call(from, msg.sender, msg.sender, sharesOut, min0, min1, true)' $'Call(from, msg.sender, msg.sender, sharesOut, 0, 0, true)' "test/Mandate.audit.t.sol"
mutate audit-a5-got-unbounded src/libraries/Waits.sol \
  $'if (room > space) room = space;' $'' "test/Mandate.audit.t.sol"
mutate audit-a6-any-sender src/libraries/Curation.sol \
  $'if (sender != address(0) && sender != msg.sender) revert IMandate.NotSender();' $'' "test/Mandate.signed.t.sol"
mutate audit-a6-sender-not-signed src/libraries/Curation.sol \
  $'Intents.digest(address(this), id, c.width, c.sender, book.nonce, c.deadline)' $'Intents.digest(address(this), id, c.width, address(0), book.nonce, c.deadline)' "test/Mandate.signed.t.sol"
mutate audit-a7-tokens-leave-before-the-book src/libraries/Money.sol \
  $'        (out0, out1) = _pay(manager, c, id, book, supply);\n' $'        (out0, out1) = _pay(manager, c, id, book, supply);\n        if (!c.held && out0 != 0) manager.take(c.key.currency0, c.to, out0);\n        if (!c.held && out1 != 0) manager.take(c.key.currency1, c.to, out1);\n        c.held = true;\n' "test/Mandate.native.t.sol"

# ---- the one-sided join (StockDoor.joinOne) ----
mutate onesided-no-settle-before-pricing src/helpers/StockDoor.sol \
  $'        hook.settle(key);\n' $'' "test/StockDoor.one.t.sol"
mutate onesided-split-ignores-its-own-move src/helpers/StockDoor.sol \
  $'(uint256 t0, uint256 t1) = Range.amountsAt(next, m.lower' $'(uint256 t0, uint256 t1) = Range.amountsAt(m.sqrtP, m.lower' "test/StockDoor.one.t.sol"
mutate onesided-split-ignores-the-fee src/helpers/StockDoor.sol \
  $'uint256 afterFee = swapIn - FullMath.mulDivRoundingUp(swapIn, m.lpFee, 1e6);' $'uint256 afterFee = swapIn;' "test/StockDoor.one.t.sol"
mutate onesided-no-rounding-pad src/helpers/StockDoor.sol \
  $'return held > pad ? held - pad : 0;' $'return held;' "test/StockDoor.one.t.sol"
mutate onesided-min-shares-ignored src/helpers/StockDoor.sol \
  $'if (shares == 0 || shares < minShares) revert TooFewShares();' $'if (shares == 0) revert TooFewShares();' "test/StockDoor.one.t.sol"
mutate onesided-native-let-in src/helpers/StockDoor.sol \
  $'if (key.currency0.isAddressZero()) revert NotForNative();' $'' "test/StockDoor.one.t.sol"
mutate onesided-empty-pool-let-in src/helpers/StockDoor.sol \
  $'if (hook.totalSupply(shareId) == 0) revert Empty();' $'' "test/StockDoor.one.t.sol"
mutate onesided-shares-to-the-door src/helpers/StockDoor.sol \
  $'hook.join(key, shares, held0, held1, to, deadline);' $'hook.join(key, shares, held0, held1, address(this), deadline);' "test/StockDoor.one.t.sol"
mutate onesided-shares-to-the-caller-not-the-owner src/helpers/StockDoor.sol \
  $'hook.join(key, shares, held0, held1, to, deadline);' $'hook.join(key, shares, held0, held1, msg.sender, deadline);' "test/StockDoor.one.t.sol"
mutate door-join-shares-to-the-caller-not-the-owner src/helpers/StockDoor.sol \
  $'hook.join(key, shares, max0, max1, to, deadline);' $'hook.join(key, shares, max0, max1, msg.sender, deadline);' "test/StockDoor.t.sol"
mutate onesided-keeps-the-rest src/helpers/StockDoor.sol \
  $'        _back(token0, back0);\n        _back(token1, back1);\n    }\n\n    /// @notice The PoolManager' $'        _back(token0, 0);\n        _back(token1, back1);\n    }\n\n    /// @notice The PoolManager' "test/StockDoor.one.t.sol"
mutate onesided-approval-left-open src/helpers/StockDoor.sol \
  $'        token.forceApprove(address(hook), 0);\n        if (amount != 0) token.safeTransfer' $'        if (amount != 0) token.safeTransfer' "test/StockDoor.one.t.sol"
mutate onesided-callback-from-anyone src/helpers/StockDoor.sol \
  $'if (msg.sender != address(manager)) revert NotManager();' $'' "test/StockDoor.one.t.sol"
mutate swap-runs-inside-an-action src/Mandate.sol \
  $'            if tload(0) {\n                mstore(0, 0x0f2e5b6c) // Locked()\n                revert(0x1c, 0x04)\n            }\n        }\n        (BeforeSwapDelta delta' $'        }\n        (BeforeSwapDelta delta' "test/Mandate.guard.t.sol"

# ---- packing 11-20: the packed Wait fields must keep their meaning (the uint128 casts guard amounts no pool can reach) ----
mutate pack-wait-owner-and-side-swapped src/libraries/Waits.sol \
  "Store.Wait(c.owner, c.zeroForOne, id, uint128(c.amount), 0, c.limit, c.expiry)" "Store.Wait(c.owner, !c.zeroForOne, id, uint128(c.amount), 0, c.limit, c.expiry)" "test/Mandate.waits.t.sol"

# ---- StockGate 11-20 (Robinhood Chain): the stock price kind and ENTER ----
G=src/helpers/StockGate.sol
GP="test/StockGate.price.t.sol"
GE="test/StockGate.enter.t.sol"
mutate stockgate-paused-ignored $G $'if (paused != 0) return (false, 0);' $'' "$GP"
mutate stockgate-no-window $G $'if (apart <= window) return (false, effective);' $'' "$GP"
mutate stockgate-window-only-before-the-change $G $': block.timestamp - effective;' $': type(uint256).max;' "$GP"
mutate stockgate-a-feed-older-than-the-change-counts $G \
  $'if (effective != 0 && effective <= block.timestamp && updatedAt < effective) return (false, 0, 0);' $'' "$GP"
mutate stockgate-no-jump-guard $G $'if ((a > b ? a - b : b - a) * BPS > jumpBps * b) return (false, 0, 0);' $'' "$GP"
mutate stockgate-a-jump-of-the-limit-is-refused $G $'* BPS > jumpBps * b)' $'* BPS >= jumpBps * b)' "$GP"
mutate stockgate-no-gas-precheck $G $'if (gasleft() < TOKEN_READ_GAS * 64 / 63 + CALL_COST) return (false, 0);' $'' "$GP"
mutate stockgate-a-read-without-its-gas-cap $G $'done := staticcall(gasCap, token,' $'done := staticcall(gas(), token,' "$GP"
mutate stockgate-a-short-answer-counts $G $'answered = done && size >= WORD;' $'answered = done;' "$GP"
mutate stockgate-a-failed-read-keeps-its-word $G $'        if (!answered) word = 0;\n' $'' "$GP"
mutate stockgate-a-coin-counts-before-its-wait $G \
  $'if (!_active(ka.activeAt) || !_active(kb.activeAt)) return (false, 0, 0, 0, ka, kb);' $'' "$GP"
mutate stockgate-no-coin-is-a-stock $G $'bool stock = !coin.isAddressZero() && _answers' $'bool stock = false && _answers' "$GP"
mutate stockgate-a-coin-added-twice $G $'if (address(coins[coin].feed) != address(0)) revert AlreadyAdded();' $'' "$GP"
mutate stockgate-a-feed-from-the-future-is-added $G \
  $'updatedAt == 0 || updatedAt > block.timestamp || feedDecimals > MAX_FEED_DECIMALS' $'updatedAt == 0 || feedDecimals > MAX_FEED_DECIMALS' "$GP"
mutate stockgate-anyone-adds-a-coin $G \
  $'function addCoin(Currency coin, IChainlinkFeed feed, uint256 maxPrint) external onlyOwner {' \
  $'function addCoin(Currency coin, IChainlinkFeed feed, uint256 maxPrint) external {' "$GP"
mutate stockgate-minout-without-the-band $G $'return FullMath.mulDiv(out, BPS - bandBps, BPS);' $'return out;' "$GP"
mutate stockgate-minout-ignores-the-age $G $'|| block.timestamp - oldest > maxAge) revert NoPrice();' $') revert NoPrice();' "$GP"
mutate stockgate-anyone-adds-a-route $G \
  $'function addRoute(Currency tokenIn, PoolKey[] calldata hops) external onlyOwner returns' \
  $'function addRoute(Currency tokenIn, PoolKey[] calldata hops) external returns' "$GE"
mutate stockgate-route-through-a-foreign-hook $G \
  $'if (address(k.hooks) != address(0) && address(k.hooks) != address(hook)) revert BadRoute();' $'' "$GE"
mutate stockgate-route-through-an-empty-pool $G $'if (sqrtPriceX96 == 0) revert BadRoute();' $'' "$GE"
mutate stockgate-route-back-to-the-start $G $'if (cur == tokenIn) revert BadRoute();' $'' "$GE"
mutate stockgate-route-to-an-unpriced-coin $G \
  $'if (address(coins[tokenIn].feed) == address(0) || address(coins[cur].feed) == address(0)) revert BadRoute();' $'' "$GE"
mutate stockgate-a-route-is-replaced $G $'if (r.activeAt != 0) revert AlreadyAdded();' $'' "$GE"
mutate stockgate-a-waiting-route-counts $G $'if (!_active(_routes[id].activeAt)) revert NoRoute();' $'' "$GE"
mutate stockgate-below-the-feed-accepted $G $'if (got < floor) revert BelowFeed();' $'' "$GE"
mutate stockgate-a-part-fill-accepted $G $'if (paid != amount) revert PartFilled();' $'' "$GE"
mutate stockgate-shares-to-the-gate $G \
  $'door.joinOne(key, payIn0, got, minShares, msg.sender, deadline);' \
  $'door.joinOne(key, payIn0, got, minShares, address(this), deadline);' "$GE"
mutate stockgate-keeps-the-rest-of-currency0 $G $'_send(key.currency0, msg.sender, back0);' $'' "$GE"
mutate stockgate-keeps-the-rest-of-currency1 $G $'_send(key.currency1, msg.sender, back1);' $'' "$GE"
mutate stockgate-approves-the-door-for-ever $G \
  $'token.forceApprove(address(door), got);' $'token.forceApprove(address(door), type(uint256).max);' "$GE"
mutate stockgate-callback-from-anyone $G $'if (msg.sender != address(manager)) revert NotManager();' $'' "$GE"
mutate stockgate-entered-again-from-inside $G $'if (_entered) revert Busy();' $'' "$GE"
mutate stockgate-a-short-arrival-accepted $G \
  $'if (token.balanceOf(address(this)) - before != amount) revert ShortArrival();' $'' "$GE"
mutate stockgate-native-value-unchecked $G $'if (msg.value != amountIn) revert BadValue();' $'' "$GE"
mutate stockgate-value-with-a-token-kept $G $'if (msg.value != 0) revert BadValue();' $'' "$GE"
mutate stockgate-any-pool $G $'if (address(key.hooks) != address(hook)) revert NotMandatePool();' $'' "$GE"
mutate stockgate-native-pool-let-in $G $'if (key.currency0.isAddressZero()) revert NotForNative();' $'' "$GE"
mutate stockgate-nothing-in-let-in $G \
  $'        if (amountIn == 0) revert NothingIn();\n        Currency target' $'        Currency target' "$GE"

# ---- StockGate 11-20 (finding 5a): a feed or a route is replaced only through the wait ----
mutate stockgate-a-feed-replaced-at-once $G \
  $'Coin memory k = _checked(coin, feed, maxPrint, block.timestamp + replaceWait());' \
  $'Coin memory k = _checked(coin, feed, maxPrint, block.timestamp);' "$GP"
mutate stockgate-a-queued-feed-applied-early $G $'if (block.timestamp < k.activeAt) revert TooEarly();' $'' "$GP"
mutate stockgate-a-queued-feed-prices-unapplied $G $'queuedCoins[coin] = k;' $'coins[coin] = k;' "$GP"
mutate stockgate-the-replacement-wait-has-no-floor $G \
  $'return wait < MIN_REPLACE_WAIT ? MIN_REPLACE_WAIT : wait;' $'return wait;' "$GP"
mutate stockgate-anyone-queues-a-feed $G \
  $'function replaceCoin(Currency coin, IChainlinkFeed feed, uint256 maxPrint) external onlyOwner {' \
  $'function replaceCoin(Currency coin, IChainlinkFeed feed, uint256 maxPrint) external {' "$GP"
mutate stockgate-an-unlisted-coin-is-queued $G $'if (address(coins[coin].feed) == address(0)) revert NotAdded();' $'' "$GP"
mutate stockgate-an-applied-feed-stays-queued $G $'        delete queuedCoins[coin];\n' $'' "$GP"
mutate stockgate-a-route-replaced-at-once $G \
  $'_write(q, hops, block.timestamp + replaceWait());' $'_write(q, hops, block.timestamp);' "$GE"
mutate stockgate-a-queued-route-applied-early $G $'if (block.timestamp < q.activeAt) revert TooEarly();' $'' "$GE"
mutate stockgate-a-queued-route-is-taken-unapplied $G \
  $'Route storage q = _queuedRoutes[id];\n        _write(q' $'Route storage q = _routes[id];\n        _write(q' "$GE"
mutate stockgate-anyone-queues-a-route $G \
  $'function replaceRoute(Currency tokenIn, PoolKey[] calldata hops) external onlyOwner returns' \
  $'function replaceRoute(Currency tokenIn, PoolKey[] calldata hops) external returns' "$GE"
mutate stockgate-an-unadded-route-is-queued $G $'if (_routes[id].activeAt == 0) revert NotAdded();' $'' "$GE"
mutate stockgate-an-applied-route-keeps-the-old-pools $G \
  $'        delete r.hops;\n        uint256 n = q.hops.length;' $'        uint256 n = q.hops.length;' "$GE"
mutate stockgate-an-applied-route-stays-queued $G $'        delete _queuedRoutes[id];\n' $'' "$GE"

# ---- StockGate 11-20 (finding 5b): a closed market's last print stops pricing ----
mutate stockgate-an-old-print-is-served $G \
  $'if (maxPrint != 0 && block.timestamp - updatedAt > maxPrint) return (false, 0, 0);' $'' "$GP"
mutate stockgate-an-old-print-is-served-to-the-hook $G \
  $'if (maxPrint != 0 && block.timestamp - updatedAt > maxPrint) return (false, 0, 0);' $'' "$GE"
mutate stockgate-a-print-at-the-limit-is-refused $G \
  $'block.timestamp - updatedAt > maxPrint) return' $'block.timestamp - updatedAt >= maxPrint) return' "$GP"
mutate stockgate-a-stock-without-a-print-limit $G \
  $'if (stock ? (maxPrint == 0 || maxPrint > MAX_STOCK_PRINT)' $'if (stock ? (maxPrint > MAX_STOCK_PRINT)' "$GP"
mutate stockgate-a-print-limit-above-the-bound $G \
  $'if (stock ? (maxPrint == 0 || maxPrint > MAX_STOCK_PRINT)' $'if (stock ? (maxPrint == 0)' "$GP"
mutate stockgate-the-first-coins-limit-on-the-second $G \
  $'(ok, usdB, atB) = _feed(kb.feed, effB, kb.maxPrint);' $'(ok, usdB, atB) = _feed(kb.feed, effB, ka.maxPrint);' "$GP"
mutate stockgate-the-second-coins-limit-on-the-first $G \
  $'(ok, usdA, atA) = _feed(ka.feed, effA, ka.maxPrint);' $'(ok, usdA, atA) = _feed(ka.feed, effA, kb.maxPrint);' "$GP"

# ---- StockGate 11-20 (finding 5c): the jump guard looks two rounds back ----
mutate stockgate-only-the-round-before-is-compared $G \
  $'for (uint80 i = 1; i <= JUMP_ROUNDS && i <= roundId; ++i) {' $'for (uint80 i = 1; i <= 1 && i <= roundId; ++i) {' "$GP"
mutate stockgate-three-rounds-before-are-compared $G \
  $'uint256 public constant JUMP_ROUNDS = 2;' $'uint256 public constant JUMP_ROUNDS = 3;' "$GP"
mutate stockgate-a-zero-round-ends-the-comparison $G \
  $'                    if ((a > b ? a - b : b - a) * BPS > jumpBps * b) return (false, 0, 0);\n                }\n            } catch {}' \
  $'                    if ((a > b ? a - b : b - a) * BPS > jumpBps * b) return (false, 0, 0);\n                } else break;\n            } catch {}' "$GP"

# ---- StockGate 11-20 (build 6c): SWAP through the pinned route under the Chainlink minimum ----
mutate stockgate-swap-below-the-feed-accepted $G $'if (got < floor) revert BelowFeed();' $'' "$GE"
mutate stockgate-swap-the-callers-minimum-ignored $G $'if (amountOut < minAmountOut) revert TooLittle();' $'' "$GE"
mutate stockgate-swap-pays-the-caller $G $'_send(tokenOut, to, amountOut);' $'_send(tokenOut, msg.sender, amountOut);' "$GE"
mutate stockgate-swap-keeps-what-arrived $G $'        _send(tokenOut, to, amountOut);\n' $'' "$GE"
mutate stockgate-swap-after-the-deadline $G $'        if (block.timestamp > deadline) revert IMandate.Expired();\n' $'' "$GE"
mutate stockgate-swap-on-a-price-of-any-age $G \
  $'amountOut = _route(tokenIn, tokenOut, amountIn, SWAP_MAX_AGE);' $'amountOut = _route(tokenIn, tokenOut, amountIn, type(uint256).max);' "$GE"
mutate stockgate-swap-a-price-at-the-age-limit-is-refused $G \
  $'amountOut = _route(tokenIn, tokenOut, amountIn, SWAP_MAX_AGE);' $'amountOut = _route(tokenIn, tokenOut, amountIn, SWAP_MAX_AGE - 1);' "$GE"
mutate stockgate-swap-to-native-let-in $G $'if (tokenOut.isAddressZero()) revert NotForNative();' $'' "$GE"
mutate stockgate-swap-entered-again-from-inside $G \
  $'        payable\n        once\n        returns (uint256 amountOut)' $'        payable\n        returns (uint256 amountOut)' "$GE"
mutate stockgate-swap-nothing-in-let-in $G \
  $'        if (amountIn == 0) revert NothingIn();\n        _take(tokenIn, amountIn);\n        amountOut' \
  $'        _take(tokenIn, amountIn);\n        amountOut' "$GE"

# ---- StockLens 11-20 (build 6d): what a holder is shown ----
L=src/helpers/StockLens.sol
LT="test/StockLens.t.sol"
mutate lens-the-stock-shown-without-its-multiplier $L \
  $'p.underlying0 = FullMath.mulDiv(p.amount0, p.coin0.multiplier, ONE);\n        if (p.coin1.stock) p.underlying1 = FullMath.mulDiv(p.amount1, p.coin1.multiplier, ONE);' \
  $'p.underlying0 = p.amount0;\n        if (p.coin1.stock) p.underlying1 = p.amount1;' "$LT"
mutate lens-a-position-shown-as-the-whole-pool $L \
  $'uint128 slice = SafeCast.toUint128(FullMath.mulDiv(range, p.shares, p.supply));' $'uint128 slice = range;' "$LT"
mutate lens-a-change-that-applied-shows-as-pending $L \
  $'v.changePending = v.effectiveAt > block.timestamp;' $'v.changePending = v.effectiveAt >= block.timestamp;' "$LT"
mutate lens-the-token-pause-read-from-the-oracle-pause $L \
  $'v.tokenPaused = _read(token, IStockReads.paused.selector) != 0;' $'v.tokenPaused = _read(token, IStockReads.oraclePaused.selector) != 0;' "$LT"
mutate lens-priced-whatever-the-gate-says $L $'p.priced = gatePrice != 0;' $'p.priced = true;' "$LT"
mutate lens-a-token-read-without-its-gas-cap $L $'done := staticcall(gasCap, token,' $'done := staticcall(gas(), token,' "$LT"
mutate lens-a-short-answer-shown $L $'if (!done || size < WORD) word = 0;' $'if (!done) word = 0;' "$LT"
mutate lens-a-failed-read-shown $L $'if (!done || size < WORD) word = 0;' $'if (size < WORD) word = 0;' "$LT"
mutate lens-the-print-age-of-another-clock $L \
  $'v.printAge = block.timestamp - updatedAt;' $'v.printAge = 0;' "$LT"

# ---- the hook, 11-20: a wait's limit price and expiry; an order placed for its owner ----
W=src/libraries/Waits.sol
WT="test/Mandate.waits.t.sol"
mutate wait-the-limit-is-ignored $W \
  $'        if (limit != 0 && w.left != 0 && (w.zeroForOne ? sqrtRefX96 < limit : sqrtRefX96 > limit)) return UNMET;\n' $'' "$WT"
mutate wait-the-limit-is-read-the-wrong-way-round $W \
  $'(w.zeroForOne ? sqrtRefX96 < limit : sqrtRefX96 > limit)' $'(w.zeroForOne ? sqrtRefX96 > limit : sqrtRefX96 < limit)' "$WT"
mutate wait-a-price-at-the-limit-is-refused $W \
  $'(w.zeroForOne ? sqrtRefX96 < limit : sqrtRefX96 > limit)' $'(w.zeroForOne ? sqrtRefX96 <= limit : sqrtRefX96 >= limit)' "$WT"
mutate wait-the-expiry-is-ignored $W $'        if (expiry != 0 && block.timestamp > expiry) return OVER;\n' $'' "$WT"
mutate wait-ends-a-second-early $W \
  $'if (expiry != 0 && block.timestamp > expiry) return OVER;' $'if (expiry != 0 && block.timestamp >= expiry) return OVER;' "$WT"
mutate wait-an-unmet-limit-holds-up-the-line $W \
  $'if (line.cursor == line.head && !line.moved) {' $'if (false) {' "$WT"
mutate wait-a-moved-wait-is-lost $W $'                    s.waitQueue[queue][line.end] = number;\n' $'' "$WT"
mutate wait-a-limit-with-no-end-is-parked $W \
  $'        if (limit != 0 && (expiry == 0 || expiry > block.timestamp + MAX_LIMIT_LIFE)) revert IMandate.BadOrder();\n' $'' "$WT"
mutate wait-already-over-is-parked $W \
  $'        if (expiry != 0 && expiry < block.timestamp) revert IMandate.BadOrder();\n' $'' "$WT"
mutate wait-the-terms-are-not-kept $W \
  $'Store.Wait(c.owner, c.zeroForOne, id, uint128(c.amount), 0, c.limit, c.expiry)' \
  $'Store.Wait(c.owner, c.zeroForOne, id, uint128(c.amount), 0, 0, 0)' "$WT"
mutate wait-dust-that-gives-nothing-stays-at-the-head $W $'        if (gross == 0) return x == room ? 0 : SWAP_DUST;\n' $'' "$WT"
mutate wait-limited-waits-stand-in-the-plain-line $W \
  $'return limited ? keccak256(abi.encode(id, zeroForOne, true)) : keccak256(abi.encode(id, zeroForOne));' \
  $'return keccak256(abi.encode(id, zeroForOne));' "$WT"
mutate wait-the-limited-line-is-never-walked $W $'if (remaining != 0 && steps != 0) _walk(' $'if (false) _walk(' "$WT"
mutate wait-the-limited-line-gets-steps-of-its-own $W \
  $'if (remaining != 0 && steps != 0) _walk(_line(id, !terms.zeroForOne, true), terms, remaining, steps, sum);' \
  $'if (remaining != 0) _walk(_line(id, !terms.zeroForOne, true), terms, remaining, MAX_MATCHES, sum);' "$WT"
mutate wait-the-limited-line-is-walked-first $W \
  $'(remaining, steps) = _walk(_line(id, !terms.zeroForOne, false), terms, remaining, steps, sum);\n        if (remaining != 0 && steps != 0) _walk(_line(id, !terms.zeroForOne, true), terms, remaining, steps, sum);' \
  $'(remaining, steps) = _walk(_line(id, !terms.zeroForOne, true), terms, remaining, steps, sum);\n        if (remaining != 0 && steps != 0) _walk(_line(id, !terms.zeroForOne, false), terms, remaining, steps, sum);' "$WT"
O=src/libraries/Orders.sol
OT="test/Mandate.orders.t.sol"
mutate order-placed-for-is-the-payers $O \
  $'Call(key, owner, tick, zeroForOne, liquidity, msg.sender)' $'Call(key, msg.sender, tick, zeroForOne, liquidity, msg.sender)' "$OT"
mutate order-placed-for-is-paid-by-the-owner $O \
  $'Pay.pull(manager, c.key.currency0, c.payer, uint256(uint128(-owed.amount0())));' \
  $'Pay.pull(manager, c.key.currency0, c.owner, uint256(uint128(-owed.amount0())));' "$OT"
mutate order-placed-for-nobody $O $'        if (owner == address(0)) revert IMandate.BadOrder();\n' $'' "$OT"
mutate order-taken-for-pays-the-caller src/Mandate.sol \
  $'Orders.take(poolManager, key, tick, zeroForOne, epoch, owner);' $'Orders.take(poolManager, key, tick, zeroForOne, epoch, msg.sender);' "$OT"

# ---- StockShelf 11-20 (build 6e): a holder's ladder of one-token orders ----
SH=src/helpers/StockShelf.sol
ST="test/StockShelf.t.sol"
mutate shelf-the-orders-are-the-shelfs $SH \
  $'_liquidity(tick, key.tickSpacing, zeroForOne, amountPerRung), msg.sender);' \
  $'_liquidity(tick, key.tickSpacing, zeroForOne, amountPerRung), address(this));' "$ST"
mutate shelf-keeps-the-rest $SH $'        if (rest != 0) token.safeTransfer(msg.sender, rest);\n' $'' "$ST"
mutate shelf-leaves-the-approval-open $SH $'        token.forceApprove(address(hook), 0);\n' $'' "$ST"
mutate shelf-the-rungs-all-at-one-tick $SH \
  $'int24 tick = zeroForOne ? firstTick + step : firstTick - step;' $'int24 tick = firstTick;' "$ST"
mutate shelf-the-other-token-laddered-upward $SH \
  $'int24 tick = zeroForOne ? firstTick + step : firstTick - step;' $'int24 tick = firstTick + step;' "$ST"
mutate shelf-any-pool $SH $'        if (address(key.hooks) != address(hook)) revert NotMandatePool();\n' $'' "$ST"
mutate shelf-a-native-pool-let-in $SH $'        if (key.currency0.isAddressZero()) revert NotForNative();\n' $'' "$ST"
mutate shelf-any-number-of-rungs $SH \
  $'if (rungs == 0 || rungs > MAX_RUNGS || amountPerRung == 0) revert BadShelf();' $'if (rungs == 0 || amountPerRung == 0) revert BadShelf();' "$ST"
mutate shelf-a-short-arrival-accepted $SH \
  $'        if (token.balanceOf(address(this)) - before != total) revert ShortArrival();\n' $'' "$ST"
mutate shelf-after-the-deadline $SH $'        if (block.timestamp > deadline) revert IMandate.Expired();\n' $'' "$ST"
mutate shelf-take-all-pays-the-caller $SH \
  $'hook.takeFor(key, ticks[i], zeroForOne, epochs[i], owner);' $'hook.takeFor(key, ticks[i], zeroForOne, epochs[i], msg.sender);' "$ST"

# ---- AgentFloat 11-20: an agent's money, kept by its owner, moved only inside the owner's limits ----
AF=src/helpers/AgentFloat.sol
AT="test/AgentFloat.t.sol"
mutate float-pays-any-payee $AF \
  $'if (to == address(0) || to == f.terms.agent || (!f.terms.anyPayee && !payeeOf[id][to])) revert NotPayee();' \
  $'if (to == address(0) || to == f.terms.agent) revert NotPayee();' "$AT"
mutate float-pays-the-agent $AF \
  $'if (to == address(0) || to == f.terms.agent || (!f.terms.anyPayee && !payeeOf[id][to])) revert NotPayee();' \
  $'if (to == address(0) || (!f.terms.anyPayee && !payeeOf[id][to])) revert NotPayee();' "$AT"
mutate float-no-spend-cap $AF $'        if (spent > f.terms.spendCap) revert OverSpend();\n' $'' "$AT"
mutate float-no-trade-cap $AF $'        if (traded > f.terms.tradeCap) revert OverTrade();\n' $'' "$AT"
mutate float-periods-never-start-again $AF \
  $'if (u.window != w) u = Used({window: w, spent: 0, traded: 0});' $'if (u.window != w) u.window = w;' "$AT"
mutate float-anyone-is-the-agent $AF \
  $'if (f.owner == address(0) || msg.sender != f.terms.agent) revert NotAgent();' $'if (f.owner == address(0)) revert NotAgent();' "$AT"
mutate float-close-ignored $AF \
  $'if (f.closed || block.timestamp > f.terms.expiry) revert Over();' $'if (block.timestamp > f.terms.expiry) revert Over();' "$AT"
mutate float-expiry-ignored $AF \
  $'if (f.closed || block.timestamp > f.terms.expiry) revert Over();' $'if (f.closed) revert Over();' "$AT"
mutate float-anyone-sets $AF \
  $'if (_floats[id].owner != msg.sender || msg.sender == address(0)) revert NotOwner();' $'if (msg.sender == address(0)) revert NotOwner();' "$AT"
mutate float-the-owner-as-its-own-agent $AF \
  $'t.agent == address(0) || t.agent == msg.sender || t.cash.isAddressZero()' $'t.agent == address(0) || t.cash.isAddressZero()' "$AT"
mutate float-any-slip $AF $'|| t.period == 0 || t.slipBps > MAX_SLIP_BPS' $'|| t.period == 0' "$AT"
mutate float-buy-any-coin $AF \
  $'        if (!coinOf[id][coin]) revert NotCoin();\n        _guard(id, f);\n        Currency cash = f.terms.cash;\n        uint256 got = _pull(cash, f.owner, cashIn);' \
  $'        _guard(id, f);\n        Currency cash = f.terms.cash;\n        uint256 got = _pull(cash, f.owner, cashIn);' "$AT"
mutate float-buy-spends-the-buffer $AF \
  $'        uint256 got = _pull(cash, f.owner, cashIn);\n        _keepBuffer(f);\n' $'        uint256 got = _pull(cash, f.owner, cashIn);\n' "$AT"
mutate float-buy-under-the-owners-slip $AF \
  $'amountOut = gate.swap(cash, coin, got, floor > minOut ? floor : minOut, f.owner, deadline);' \
  $'amountOut = gate.swap(cash, coin, got, minOut, f.owner, deadline);' "$AT"
mutate float-buy-for-the-agent $AF \
  $'amountOut = gate.swap(cash, coin, got, floor > minOut ? floor : minOut, f.owner, deadline);' \
  $'amountOut = gate.swap(cash, coin, got, floor > minOut ? floor : minOut, msg.sender, deadline);' "$AT"
mutate float-sell-under-the-owners-slip $AF \
  $'cashOut = gate.swap(coin, cash, got, floor > minCash ? floor : minCash, f.owner, deadline);' \
  $'cashOut = gate.swap(coin, cash, got, minCash, f.owner, deadline);' "$AT"
mutate float-sell-for-the-agent $AF \
  $'cashOut = gate.swap(coin, cash, got, floor > minCash ? floor : minCash, f.owner, deadline);' \
  $'cashOut = gate.swap(coin, cash, got, floor > minCash ? floor : minCash, msg.sender, deadline);' "$AT"
mutate float-the-slip-never-tighter-than-the-band $AF $'        if (slipBps >= band) return gateFloor;\n' $'        return gateFloor;\n' "$AT"
mutate float-join-off-chainlink $AF \
  $'        bool cashIs0 = _cashPool(id, key, cash);\n        _near(key, f.terms.slipBps);\n        _guard(id, f);\n        uint256 got = _pull(cash, f.owner, cashIn);' \
  $'        bool cashIs0 = _cashPool(id, key, cash);\n        _guard(id, f);\n        uint256 got = _pull(cash, f.owner, cashIn);' "$AT"
mutate float-join-shares-for-the-agent $AF \
  $'door.joinOne(key, cashIs0, got, minShares, f.owner, deadline);' $'door.joinOne(key, cashIs0, got, minShares, msg.sender, deadline);' "$AT"
mutate float-join-keeps-what-comes-back $AF \
  $'        _send(key.currency0, f.owner, back0);\n        _send(key.currency1, f.owner, back1);\n' $'' "$AT"
mutate float-join-spends-the-buffer $AF \
  $'        _send(key.currency1, f.owner, back1);\n        _keepBuffer(f);\n' $'        _send(key.currency1, f.owner, back1);\n' "$AT"
mutate float-join-a-coin-not-allowed $AF \
  $'        if (!coinOf[id][cashIs0 ? key.currency1 : key.currency0]) revert NotCoin();\n' $'' "$AT"
mutate float-join-any-pool $AF $'        if (address(key.hooks) != address(hook)) revert NotCashPool();\n' $'' "$AT"
mutate float-leave-off-chainlink $AF \
  $'        _near(key, f.terms.slipBps);\n        if (shares == 0) revert NothingIn();' $'        if (shares == 0) revert NothingIn();' "$AT"
mutate float-leave-sells-under-the-owners-floor $AF \
  $'gate.swap(coin, cash, coinPart, _floor(f.terms.slipBps, coin, cash, coinPart), address(this), deadline);' \
  $'gate.swap(coin, cash, coinPart, 0, address(this), deadline);' "$AT"
mutate float-leave-no-minimum $AF $'        if (cashOut < minCash) revert TooLittle();\n' $'' "$AT"
mutate float-leave-pays-the-agent $AF $'cashToken.safeTransfer(f.owner, cashOut);' $'cashToken.safeTransfer(msg.sender, cashOut);' "$AT"
mutate float-near-one-side-only $AF \
  $'if (ratio * BPS > WAD * (BPS + slipBps) || ratio * BPS < WAD * (BPS - slipBps)) revert Away();' \
  $'if (ratio * BPS > WAD * (BPS + slipBps)) revert Away();' "$AT"
mutate float-near-other-side-only $AF \
  $'if (ratio * BPS > WAD * (BPS + slipBps) || ratio * BPS < WAD * (BPS - slipBps)) revert Away();' \
  $'if (ratio * BPS < WAD * (BPS - slipBps)) revert Away();' "$AT"
mutate float-near-any-age $AF \
  $'if (chain == 0 || block.timestamp - oldest > hook.settingsOf(key.toId()).maxAge) revert NoPrice();' \
  $'if (chain == 0) revert NoPrice();' "$AT"
mutate float-a-short-arrival-accepted $AF \
  $'        if (token.balanceOf(address(this)) - before != amount) revert ShortArrival();\n' $'' "$AT"
mutate float-a-call-inside-a-call $AF $'        if (_busy) revert Busy();\n' $'' "$AT"
mutate float-plan-target-is-the-buffer $AF $'uint256 target = buffer + buffer / 2;' $'uint256 target = buffer;' "$AT"
# the burst window (outside review 11-20): a loop is stopped within one short window
mutate float-pay-skips-the-burst $AF $'        _countBurst(id, f, amount);\n' $'' "$AT"
mutate float-no-burst-cap $AF $'        if (spent > f.terms.burstCap) revert OverBurst();\n' $'' "$AT"
mutate float-bursts-never-start-again $AF \
  $'uint256 spent = (b.window == w ? uint256(b.spent) : 0) + spend;' $'uint256 spent = uint256(b.spent) + spend;' "$AT"
mutate float-burst-window-counted-by-the-period $AF \
  $'uint40 w = uint40((block.timestamp - f.start) / f.terms.burstWindow);' \
  $'uint40 w = uint40((block.timestamp - f.start) / f.terms.period);' "$AT"
mutate float-open-takes-a-zero-burst-window $AF $' || t.burstWindow == 0 || t.burstWindow > t.period' $' || t.burstWindow > t.period' "$AT"
mutate float-open-takes-a-burst-longer-than-the-period $AF $' || t.burstWindow == 0 || t.burstWindow > t.period' $' || t.burstWindow == 0' "$AT"
mutate float-open-takes-a-burst-over-the-spend-cap $AF $'                || t.burstCap == 0 || t.burstCap > t.spendCap' $'                || t.burstCap == 0' "$AT"

# ---- AgentFloat 11-24: the per-trade cap and the loss stop, held on chain -------------------------------------------
# A trader float has a per-trade cap and a loss cap; the book (what the float put in, what it took out, and what its own
# positions are worth at Chainlink's price) stops every trade once the loss passes the cap. Anyone may trip it; only the
# owner resumes, and the book then starts again from what the positions are worth.
FB=src/helpers/FloatBook.sol
mutate float-no-trade-max $AF $'        if (trade > f.terms.tradeMax) revert OverTradeMax();\n' '' "$AT"
mutate float-open-takes-a-trade-max-over-the-cap $AF ' || t.tradeMax > t.tradeCap' '' "$AT"
mutate float-open-takes-a-trader-without-a-trade-max $AF '(t.tradeMax == 0 || t.lossCap == 0)' '(t.lossCap == 0)' "$AT"
mutate float-open-takes-a-trader-without-a-loss-cap $AF '(t.tradeMax == 0 || t.lossCap == 0)' '(t.tradeMax == 0)' "$AT"
mutate float-stop-ignored $AF $'        if (_books[id].stopped) revert Stopped();\n' '' "$AT"
mutate float-loss-ignored $AF $'        if (_loss(id, f) > f.terms.lossCap) revert LossOver();\n' '' "$AT"
mutate float-buy-unguarded $AF \
  $'        _guard(id, f);\n        Currency cash = f.terms.cash;\n        uint256 got = _pull(cash, f.owner, cashIn);' \
  $'        Currency cash = f.terms.cash;\n        uint256 got = _pull(cash, f.owner, cashIn);' "$AT"
mutate float-sell-unguarded $AF \
  $'        _guard(id, f);\n        Currency cash = f.terms.cash;\n        uint256 got = _pull(coin, f.owner, amountIn);' \
  $'        Currency cash = f.terms.cash;\n        uint256 got = _pull(coin, f.owner, amountIn);' "$AT"
mutate float-join-unguarded $AF \
  $'        _near(key, f.terms.slipBps);\n        _guard(id, f);\n        uint256 got' $'        _near(key, f.terms.slipBps);\n        uint256 got' "$AT"
mutate float-leave-unguarded $AF \
  $'        if (shares == 0) revert NothingIn();\n        _guard(id, f);\n' $'        if (shares == 0) revert NothingIn();\n' "$AT"
mutate float-trip-under-the-cap $AF $'        if (loss <= f.terms.lossCap) revert NotOver();\n' '' "$AT"
mutate float-trip-twice $AF $'        if (b.stopped) revert Stopped();\n' '' "$AT"
mutate float-anyone-resumes $AF \
  $'        _ownerOnly(id);\n        uint256 worth = _worth(id, _floats[id]);' $'        uint256 worth = _worth(id, _floats[id]);' "$AT"
mutate float-resume-keeps-the-old-book $AF \
  '_books[id] = Book({putIn: worth, tookOut: 0, stopped: false});' '_books[id].stopped = false;' "$AT"
mutate float-buy-books-nothing $AF \
  $'        _books[id].putIn += got;\n        bytes32 k = _coinKey(coin);' $'        bytes32 k = _coinKey(coin);' "$AT"
mutate float-join-books-nothing $AF \
  $'        _books[id].putIn += got;\n        _addPool(id, key, shares);' $'        _addPool(id, key, shares);' "$AT"
mutate float-join-books-what-came-back $AF \
  $'        got -= cashIs0 ? back0 : back1; // the dollars that stayed in the pool\n' '' "$AT"
mutate float-credit-not-proportional $AF \
  '_books[id].tookOut += used == amountIn ? cashOut : FullMath.mulDiv(cashOut, used, amountIn);' \
  '_books[id].tookOut += cashOut;' "$AT"
mutate float-units-not-spent $AF $'        unitsOf[id][k] = units - used;\n' '' "$AT"
mutate float-coin-not-listed $AF $'            _coinsHeld[id].push(Currency.unwrap(coin));\n' '' "$AT"
mutate float-pool-not-listed $AF $'            _poolsHeld[id].push(key);\n' '' "$AT"
mutate float-room-unchecked $AF \
  $'        if (_coinsHeld[id].length + _poolsHeld[id].length >= MAX_HELD) revert TooMany();\n' '' "$AT"
mutate float-coin-never-dropped $AF \
  'if (_credit(id, _coinKey(coin), got, cashOut)) _dropCoin(id, coin);' '_credit(id, _coinKey(coin), got, cashOut);' "$AT"
mutate float-pool-never-dropped $AF \
  'if (_credit(id, PoolId.unwrap(key.toId()), shares, cashOut)) _dropPool(id, key.toId());' \
  '_credit(id, PoolId.unwrap(key.toId()), shares, cashOut);' "$AT"
mutate book-counts-the-owners-own-coins $FB \
  'uint256 n = _min(units[bytes32(uint256(uint160(coin)))], IERC20(coin).balanceOf(w.owner));' \
  'uint256 n = IERC20(coin).balanceOf(w.owner);' "$AT"
mutate book-ignores-coins-the-owner-moved-out $FB \
  'uint256 n = _min(units[bytes32(uint256(uint160(coin)))], IERC20(coin).balanceOf(w.owner));' \
  'uint256 n = units[bytes32(uint256(uint160(coin)))];' "$AT"
mutate book-counts-the-owners-own-shares $FB \
  'uint256 n = _min(units[bytes32(pid)], w.hook.balanceOf(w.owner, pid));' 'uint256 n = w.hook.balanceOf(w.owner, pid);' "$AT"
mutate book-ignores-shares-the-owner-moved-out $FB \
  'uint256 n = _min(units[bytes32(pid)], w.hook.balanceOf(w.owner, pid));' 'uint256 n = units[bytes32(pid)];' "$AT"
mutate book-marks-a-pool-at-its-own-price $FB \
  $'        (a0, a1) = Range.amountsAt(' $'        (sqrtP,,,) = w.manager.getSlot0(pid);\n        (a0, a1) = Range.amountsAt(' "$AT"
mutate book-pool-coin-part-counts-nothing $FB \
  $'        if (coinPart == 0) return cashPart;\n' $'        return cashPart;\n' "$AT"
mutate book-pool-cash-part-counts-nothing $FB \
  'return cashPart + _fair(' 'return _fair(' "$AT"
mutate book-pool-the-whole-range $FB \
  'return SafeCast.toUint128(FullMath.mulDiv(range, shares, supply));' 'return range;' "$AT"
mutate book-pool-skips-idle0 $FB $'        a0 += FullMath.mulDiv(book.idle0, shares, supply);\n' '' "$AT"
mutate book-pool-skips-idle1 $FB $'        a1 += FullMath.mulDiv(book.idle1, shares, supply);\n' '' "$AT"
mutate book-keeps-the-gates-band $FB \
  'return band == 0 ? gateFloor : FullMath.mulDiv(gateFloor, BPS, BPS - band);' 'return gateFloor;' "$AT"
# the cold review of the limits (plan 11 G2, 2026-11-24): trip and resume run once, the owner's own part shows its loss,
# one trade cannot end over the cap, a mark counts a pending curator fee, units are what arrived, a full book prunes
mutate float-trip-inside-a-call $AF 'function trip(uint256 id) external once {' 'function trip(uint256 id) external {' "$AT"
mutate float-resume-inside-a-call $AF 'function resume(uint256 id) external once {' 'function resume(uint256 id) external {' "$AT"
mutate float-own-part-books-nothing $AF $'        if (worthOwn > back) _books[id].putIn += worthOwn - back;\n' '' "$AT"
mutate float-sale-own-part-skipped $AF \
  '_out(id, f, own, got, cashOut, worthAll, worthOwn);' '_out(id, f, 0, got, cashOut, worthAll, worthOwn);' "$AT"
mutate float-leave-own-part-skipped $AF \
  '_out(id, f, _own(id, PoolId.unwrap(key.toId()), shares), shares, cashOut, worthAll, worthOwn);' \
  '_out(id, f, 0, shares, cashOut, worthAll, worthOwn);' "$AT"
mutate float-trade-may-end-over-the-cap $AF \
  $'        if (worthIn > worthOut && _lossBefore + (worthIn - worthOut) > f.terms.lossCap) revert LossOver();\n' '' "$AT"
mutate float-trade-check-forgets-the-loss-before $AF '_lossBefore + (worthIn - worthOut)' '(worthIn - worthOut)' "$AT"
mutate float-guard-keeps-no-loss $AF $'        _lossBefore = loss;\n' '' "$AT"
mutate float-buy-unheld $AF $'        _hold(f, got, worth);\n' '' "$AT"
mutate float-join-unheld $AF $'        _hold(f, kept, worth);\n' '' "$AT"
mutate float-sale-unheld $AF \
  '_out(id, f, own, got, cashOut, worthAll, worthOwn);' '_out(id, f, own, got, cashOut, 0, worthOwn);' "$AT"
mutate float-leave-unheld $AF \
  '_left(id, f, key, shares, cashOut, worthAll, worthOwn);' '_left(id, f, key, shares, cashOut, 0, worthOwn);' "$AT"
mutate float-buy-books-the-routes-word $AF \
  'uint256 units = _min(amountOut, coin.balanceOf(f.owner) - had);' 'uint256 units = amountOut;' "$AT"
# Not a mutation: joinPool booking the lower of the door's shares and the owner's share increase. The door is the gate's own,
# fixed at deploy, and mints exactly the shares it returns to the owner, so the two never differ (2026-11-24, the check stays
# as a defence; the buy's twin is pinned by a fee-on-transfer coin).
mutate float-full-book-never-prunes $AF \
  $'        FloatBook.prune(_floats[id].owner, hook, _coinsHeld[id], _poolsHeld[id], unitsOf[id], MAX_HELD);\n' '' "$AT"
mutate book-sale-worth-rounds-down $FB \
  'if (up) return FullMath.mulDivRoundingUp(gateFloor + 1, BPS, BPS - band);' \
  'if (up) return FullMath.mulDiv(gateFloor, BPS, BPS - band);' "$AT"
mutate book-leave-worth-rounds-down $FB \
  $'up ? _amountsUp(w, sqrtP, key, shares) : _amounts(w, sqrtP, key, shares);\n        bool cashIs0 = key.currency0 == w.cash;\n        (uint256 cashPart, uint256 coinPart) = cashIs0 ? (a0, a1) : (a1, a0);\n        if (coinPart == 0) return cashPart;\n        return cashPart + _fair(w.gate, cashIs0 ? key.currency1 : key.currency0, w.cash, coinPart, up);' \
  $'_amounts(w, sqrtP, key, shares);\n        bool cashIs0 = key.currency0 == w.cash;\n        (uint256 cashPart, uint256 coinPart) = cashIs0 ? (a0, a1) : (a1, a0);\n        if (coinPart == 0) return cashPart;\n        return cashPart + _fair(w.gate, cashIs0 ? key.currency1 : key.currency0, w.cash, coinPart, false);' "$AT"
# Not a mutation: the pool amounts' own rounding up alone (`_amountsUp` for `_amounts`, the coin part still rounded up). It
# moves a leave's worth by a unit or two that a test outside the book cannot read apart from the coin part's rounding; the
# row above rounds the whole pool worth down and is red (2026-11-24).
mutate book-skips-the-pending-fee $FB \
  $'        if (ratio > hwm) supply += FullMath.mulDiv(FullMath.mulDiv(supply, capBps, BPS), ratio - hwm, ratio);\n' '' "$AT"
# A leave's worth rounded up is the most an exit could pay (2026-11-27, test/FloatBook.outOfRange.t.sol): the exit collects
# the range's fees first and pays their slice, and its SETTLE UP burns any clawback before it pays.
OR="test/FloatBook.outOfRange.t.sol"
mutate book-exit-fees-uncollected-dropped $FB \
  $'        a0 += FullMath.mulDivRoundingUp(book.idle0 + fees0, shares, supply);\n        a1 += FullMath.mulDivRoundingUp(book.idle1 + fees1, shares, supply);' \
  $'        a0 += FullMath.mulDivRoundingUp(book.idle0, shares, supply);\n        a1 += FullMath.mulDivRoundingUp(book.idle1, shares, supply);' "$OR"
mutate book-exit-fees-wrong-token $FB \
  $'        a0 += FullMath.mulDivRoundingUp(book.idle0 + fees0, shares, supply);\n        a1 += FullMath.mulDivRoundingUp(book.idle1 + fees1, shares, supply);' \
  $'        a0 += FullMath.mulDivRoundingUp(book.idle0 + fees1, shares, supply);\n        a1 += FullMath.mulDivRoundingUp(book.idle1 + fees0, shares, supply);' "$OR"
# Not a mutation: the uncollected fees rounded down, or their slice with idle rounded down (both SURVIVED, 2026-11-27). The
# PoolManager rounds the fees it pays down, so the rounded-down figure is exactly what the exit collects; and the exit pays
# its slice of idle rounded down (PoolMath.payoutOf), so the slice rounded down is the exit's own figure. Either way the worth
# is still never under the exit: the rule holds, only its margin of a unit goes. The rounding up stays as a defence.
mutate book-exit-clawback-skipped $FB $'        if (up) supply -= FeeBook.clawback(book.marks, ratio);\n' '' "$OR"
# A pool with no live ratio of its own is never marked: the fee and the clawback an exit would settle cannot be counted.
mutate book-exit-stale-pool-ratio-is-used $FB $'        if (!live) revert NoPrice();\n        if (up) supply' '        if (up) supply' "$OR"
mutate book-prune-drops-held-coins $FB $'            if (IERC20(coin).balanceOf(owner) != 0) continue;\n' '' "$AT"
mutate book-prune-drops-held-pools $FB $'            if (hook.balanceOf(owner, pid) != 0) continue;\n' '' "$AT"
mutate book-prune-keeps-coin-units $FB $'            units[bytes32(uint256(uint160(coin)))] = 0;\n' '' "$AT"
mutate book-prune-keeps-pool-units $FB $'            units[bytes32(pid)] = 0;\n' '' "$AT"
# Not a mutation: FloatBook's own freshness check in _chainlink (`block.timestamp - oldest > gate.SWAP_MAX_AGE()`). A pool's
# coin part is then marked through StockGate's minOut, which refuses the same stale price with an error of the same name and
# selector (NoPrice), so the outcome is the same; a pool with no coin part left has nothing to mark at a stale price (2026-11-24,
# the check stays as a defence).

# ---- Quote equals execution (2026-11-21): a router quotes with V4Quoter, then swaps ----------------------
# A hook that can tell the quoter from a router gives one a different deal. V4Quoter's code is 6,952 bytes and the
# test router's 7,922 (forge inspect <name> deployedBytecode), so a length test of 7,500 is such a hook.
SW=src/libraries/Swapping.sol
QT=test/Mandate.quoter.t.sol
mutate quote-skips-the-waits $SW \
  $'        try Waits.matchSwap(manager, key, sender, params, fee, protocolFee, sqrtPriceX96)' \
  $'        if (sender.code.length > 7500) try Waits.matchSwap(manager, key, sender, params, fee, protocolFee, sqrtPriceX96)' "$QT"
mutate quote-at-a-higher-fee $SW \
  $'        (fee, feeOverride, protocolFee, sqrtPriceX96) = _fee(manager, key, params);\n' \
  $'        (fee, feeOverride, protocolFee, sqrtPriceX96) = _fee(manager, key, params);\n        if (sender.code.length < 7500 && feeOverride != 0) feeOverride += 100;\n' "$QT"

# ---- Part R (2026-11-21): the human check and the pot ----------------------------------------------------------
# A rebate is the pool's lowest fee x a rate of at most a tenth, held to the day's cap and to the pot; only a verified
# human is paid; nothing about the rebate can stop a swap; the Safe sets terms and names the check once, and never
# takes a coin out.
HR=src/helpers/HumanRebate.sol
HC=src/helpers/HumanCheck.sol
HRT=test/HumanRebate.t.sol
HCT=test/HumanCheck.t.sol
mutate rebate-ceiling-the-whole-fee $HR \
  'uint256 public constant MAX_RATE_BPS = 1_000;' 'uint256 public constant MAX_RATE_BPS = 10_000;' "$HRT"
mutate rebate-skips-the-human-check $HR \
  'if (amount == 0 || !isHuman(caller)) return 0;' 'if (amount == 0) return 0;' "$HRT"
mutate rebate-skips-the-day-cap $HR \
  $'        if (amount > left) amount = left;\n' '' "$HRT"
mutate rebate-on-the-cap-not-the-base $HR \
  'if (s.feeCap != 0) return s.feeBase;' 'if (s.feeCap != 0) return s.feeCap;' "$HRT"
mutate rebate-refused-keeps-the-day $HR \
  $'        _used[caller][id] = before;\n' '' "$HRT"
mutate rebate-refused-keeps-the-pot $HR \
  $'        if (zeroForOne) p.amount0 += uint128(amount);\n        else p.amount1 += uint128(amount);\n' '' "$HRT"
mutate rebate-check-says-two $HR \
  '        return ok && word == 1;' '        return ok && word != 0;' "$HRT"
mutate rebate-check-takes-all-gas $HR \
  'ok := staticcall(gasCap, h, add(input, 0x20), mload(input), 0, 0)' 'ok := staticcall(gas(), h, add(input, 0x20), mload(input), 0, 0)' "$HRT"
mutate rebate-human-named-twice $HR \
  $'        if (address(human) != address(0)) revert HumanAlreadySet();\n' '' "$HRT"
mutate rebate-terms-by-anyone $HR \
  'uint112 cap1) external onlySafe {' 'uint112 cap1) external {' "$HRT"
mutate rebate-cashout-by-anyone $HR \
  $'        onlySafe\n        once\n' $'        once\n' "$HRT"
mutate rebate-retire-by-anyone $HR \
  'function retire(PoolKey calldata key) external onlySafe once' 'function retire(PoolKey calldata key) external once' "$HRT"
mutate rebate-collect-counts-one-more $HR \
  '        amount0 = _balance(key.currency0) - before0;' '        amount0 = _balance(key.currency0) - before0 + 1;' "$HRT"
mutate rebate-eth-from-anyone $HR \
  $'        if (msg.sender != address(poolManager)) revert NotManager();\n    }\n}' $'    }\n}' "$HRT"
mutate rebate-another-hooks-pool $HR \
  $'        if (address(key.hooks) != address(hook)) revert NotMandate();\n        if (block.timestamp > deadline) revert Expired();' \
  $'        if (block.timestamp > deadline) revert Expired();' "$HRT"
mutate human-book-at-the-second $HC \
  'return ok && until > block.timestamp;' 'return ok && until >= block.timestamp;' "$HCT"
mutate human-badge-any-answer $HC \
  '        return ok && word == 1;' '        return ok && word != 0;' "$HCT"
mutate human-source-takes-all-gas $HC \
  'ok := staticcall(gasCap, source, add(input, 0x20), mload(input), 0, 0)' 'ok := staticcall(gas(), source, add(input, 0x20), mload(input), 0, 0)' "$HCT"
mutate human-no-source-allowed $HC \
  $'        if (addressBook_ == address(0) && badges_ == address(0)) revert NoSource();\n' '' "$HCT"

# The kits' lists (G-R3): the pot last at exactly 1,000 of 10,000 on both lists, every owner at 9/10 of its file weight,
# read back after the pool opens; the pot's daily cap is 5 dollars' worth of each coin from a fresh feed.
PL=script/utils/PotLists.sol
PLT=test/PotLists.t.sol
mutate pot-weight-1001 $PL \
  '        bps[owners.length] = POT_BPS;' '        bps[owners.length] = POT_BPS + 1;' "$PLT"
mutate pot-owners-at-full-weight $PL \
  '            bps[i] = uint16(fileBps[i] * 9 / 10);' '            bps[i] = uint16(fileBps[i]);' "$PLT"
mutate pot-weights-in-any-unit $PL \
  ' && fileBps[i] % 10 == 0, "a weight' ', "a weight' "$PLT"
mutate pot-eight-owners $PL \
  'owners.length <= MAX_OWNERS, "1 to 7' 'owners.length <= MAX_OWNERS + 1, "1 to 7' "$PLT"
mutate pot-check-skips-the-weight $PL \
  $'        require(got.bps[owners.length] == 1000, "the pot is not at 1,000 of 10,000");\n' '' "$PLT"
mutate pot-check-skips-the-owners $PL \
  $'            require(uint256(got.bps[i]) * 10 == fileBps[i] * 9, "an owner is not at 9/10 of its file weight");\n' '' "$PLT"
mutate pot-check-skips-the-names $PL \
  $'            require(got.to[i] == owners[i], "an owner wallet moved");\n' '' "$PLT"
mutate pot-cap-any-age $PL \
  'answer > 0 && updatedAt + maxAge >= block.timestamp' 'answer > 0' "$PLT"
mutate pot-cap-native-six-decimals $PL \
  'coin == address(0) ? 18 :' 'coin == address(0) ? 6 :' "$PLT"

# The TipJar (R3 and R4): DONATE reaches only Mandate pools and pulls only from its caller; TIP takes the listed coins and
# counts what arrives; ENTER is once a day for verified humans; the winner is the word mod the entries; only the coordinator
# answers, and only a waiting day; an unanswered day expires after 3 days and gives its prize back; only the winner claims, once.
TJ=src/helpers/TipJar.sol
TJT=test/TipJar.t.sol
mutate tipjar-second-entry $TJ \
  $'        if (entered[day][msg.sender]) revert AlreadyIn();\n' '' "$TJT"
mutate tipjar-winner-always-first $TJ \
  '_entrant[day][words[0] % d.entries]' '_entrant[day][0]' "$TJT"
mutate tipjar-close-same-day $TJ \
  'if (day >= today()) revert DayNotOver();' 'if (day > today()) revert DayNotOver();' "$TJT"
mutate tipjar-close-twice $TJ \
  $'        ++head;\n' '' "$TJT"
mutate tipjar-anyone-answers $TJ \
  $'        if (msg.sender != address(coordinator)) revert NotCoordinator();\n' '' "$TJT"
mutate tipjar-late-answer-counts $TJ \
  'if (d.state != State.Asked || d.requestId != requestId) return;' 'if (d.requestId != requestId) return;' "$TJT"
mutate tipjar-expire-keeps-prize $TJ \
  $'                open[c] += a;\n' '' "$TJT"
mutate tipjar-expire-anytime $TJ \
  $'        if (block.timestamp < uint256(d.askedAt) + ANSWER_WAIT) revert TooSoon();\n' '' "$TJT"
mutate tipjar-no-prize-still-asks $TJ \
  $'        if (!any) {\n' $'        if (false) {\n' "$TJT"
mutate tipjar-no-human-check $TJ \
  $'        if (!isHuman(msg.sender)) revert NotHuman();\n' '' "$TJT"
mutate tipjar-human-gas-uncapped $TJ \
  'ok := staticcall(gasCap, h, add(input, 0x20), mload(input), 0, 0)' 'ok := staticcall(gas(), h, add(input, 0x20), mload(input), 0, 0)' "$TJT"
mutate tipjar-any-coin-tip $TJ \
  $'        if (!isPrizeCoin[coin]) revert NotAPrizeCoin();\n' '' "$TJT"
mutate tipjar-tip-counts-asked $TJ \
  'got = token.balanceOf(address(this)) - before;' 'got = amount;' "$TJT"
mutate tipjar-claim-anyone $TJ \
  'if (d.state != State.Won || msg.sender != d.winner) revert NotTheWinner();' 'if (d.state != State.Won) revert NotTheWinner();' "$TJT"
mutate tipjar-claim-twice $TJ \
  'if (amount == 0 || claimed[day][coin]) revert NothingToClaim();' 'if (amount == 0) revert NothingToClaim();' "$TJT"
mutate tipjar-subscription-anyone $TJ \
  'function setSubscription(uint256 subId_, bool payInNative_) external onlySafe {' 'function setSubscription(uint256 subId_, bool payInNative_) external {' "$TJT"
mutate tipjar-donate-any-hook $TJ \
  $'        if (address(key.hooks) != address(hook)) revert NotMandate();\n' '' "$TJT"
mutate tipjar-callback-outside-donate $TJ \
  $'        if (!_entered) revert Locked();\n' '' "$TJT"
mutate tipjar-value-unchecked $TJ \
  $'        if (msg.value != (key.currency0.isAddressZero() ? amount0 : 0)) revert BadValue();\n' '' "$TJT"

# ---- FloorToDollars (plan 08 R5): a floor token to dollars through a Mandate pool, in one unlock ----------
FD=src/helpers/FloorToDollars.sol
FDT=test/FloorToDollars.t.sol
mutate f2d-any-dollar-pool $FD \
  $'        if (address(dollarPool.hooks) != address(hook)) revert NotMandate();\n' '' "$FDT"
mutate f2d-token-dollar-pool $FD \
  $'        if (!dollarPool.currency0.isAddressZero()) revert NotEthPool();\n' '' "$FDT"
mutate f2d-floor-without-fleth $FD \
  $'        if (atZero == (floorPool.currency1 == wrapped)) revert NotFloorPool();\n' '' "$FDT"
mutate f2d-floor-native-side $FD \
  $'        if ((atZero ? floorPool.currency1 : floorPool.currency0).isAddressZero()) revert NotFloorPool();\n' '' "$FDT"
mutate f2d-part-fill-allowed $FD \
  $'        if (SafeCast.toUint256(-int256(paid)) != amountIn) revert PartFilled();\n' '' "$FDT"
mutate f2d-eth-assumed-one-for-one $FD \
  'uint256 eth = address(this).balance - before;' 'uint256 eth = flOut;' "$FDT"
mutate f2d-min-out-unchecked $FD \
  $'        if (amountOut < minOut) revert Slippage();\n' '' "$FDT"
mutate f2d-pull-from-recipient $FD \
  'safeTransferFrom(payer, address(poolManager), amountIn)' 'safeTransferFrom(to, address(poolManager), amountIn)' "$FDT"
mutate f2d-short-arrival-unchecked $FD \
  'if (poolManager.settle() != amountIn) revert ShortArrival();' 'poolManager.settle();' "$FDT"
mutate f2d-callback-anyone $FD \
  $'        if (msg.sender != address(poolManager)) revert NotManager();\n' '' "$FDT"
mutate f2d-callback-outside-a-sale $FD \
  $'        if (!_entered) revert Locked();\n' '' "$FDT"
mutate f2d-eth-from-anyone $FD \
  'if (msg.sender != address(flEth) || !_entered) revert NotFlEth();' 'if (!_entered) revert NotFlEth();' "$FDT"
mutate f2d-eth-outside-a-sale $FD \
  'if (msg.sender != address(flEth) || !_entered) revert NotFlEth();' 'if (msg.sender != address(flEth)) revert NotFlEth();' "$FDT"
mutate f2d-deadline-unchecked $FD \
  $'        if (block.timestamp > deadline) revert Expired();\n' '' "$FDT"
mutate f2d-no-recipient-allowed $FD \
  $'        if (to == address(0)) revert NoRecipient();\n' '' "$FDT"
mutate f2d-dust-sale-allowed $FD \
  $'        if (eth == 0) revert Nothing();\n' '' "$FDT"
mutate f2d-quote-reads-the-wrong-word $FD \
  'amountOut := mload(add(reason, 36))' 'amountOut := mload(add(reason, 68))' "$FDT"
mutate f2d-constructor-no-code-check $FD \
  'if (address(hook_).code.length == 0 || address(flEth_).code.length == 0) revert NoCode();' 'if (address(hook_).code.length == 0) revert NoCode();' "$FDT"

# ---- Edges: the lines coverage found unrun, each test broken once (2026-11-22) -------------------
ED=test/Mandate.edges.t.sol
mutate edge-mandate-reentry-unguarded src/Mandate.sol \
  $'    modifier guarded() {\n        assembly ("memory-safe") {\n            if tload(0) {' $'    modifier guarded() {\n        assembly ("memory-safe") {\n            if 0 {' "$ED"
mutate edge-waits-unknown-pool src/libraries/Waits.sol \
  'if (s.settings[id].curator == address(0)) revert IMandate.UnknownPool();' '' "$ED"
mutate edge-waits-empty-wait src/libraries/Waits.sol \
  'if (c.amount == 0) revert IMandate.BadOrder();' '' "$ED"
mutate edge-orders-unknown-pool src/libraries/Orders.sol \
  'if (s.settings[id].curator == address(0)) revert IMandate.UnknownPool();' '' "$ED"
mutate edge-standing-unknown-pool src/libraries/Standing.sol \
  'if (set.curator == address(0)) revert IMandate.UnknownPool();' '' "$ED"
mutate edge-steer-unknown-pool src/libraries/Curation.sol \
  $'        if (set.curator == address(0)) revert IMandate.UnknownPool();\n        if (block.timestamp > c.deadline)' $'        if (block.timestamp > c.deadline)' "$ED"
mutate edge-switch-late src/libraries/Money.sol \
  $'    ) external returns (uint256 back0, uint256 back1) {\n        if (block.timestamp > deadline) revert IMandate.Expired();\n' $'    ) external returns (uint256 back0, uint256 back1) {\n' "$ED"
mutate edge-switch-between-pairs src/libraries/Money.sol \
  'if (!(from.currency0 == to.currency0) || !(from.currency1 == to.currency1)) revert IMandate.NotSamePair();' '' "$ED"
mutate edge-rule-moves-a-signed-range-again src/libraries/Swapping.sol \
  'if (book.movedBlock == block.number) return since;' '' "$ED"
mutate edge-rule-tick-edge-unchecked src/libraries/Compass.sol \
  "if (first < low || first + int256(hi) * spacing + width > high) revert IMandate.OutOfBounds();" "" "$ED"
mutate edge-move-wraps src/libraries/Swapping.sol \
  'if (move > type(uint24).max) move = type(uint24).max;' '' "test/Mandate.fee.t.sol"
mutate edge-fill-not-caught src/libraries/Swapping.sol \
  $'        try Orders.fill(manager, key, tickBefore) {}\n        catch (bytes memory why) {\n            emit IMandate.FillSkipped(id, bytes4(why));\n        }' '        Orders.fill(manager, key, tickBefore);' "test/Mandate.orders.t.sol"
mutate edge-share-credits-zero src/libraries/Range.sol \
  'if (part0 == 0 && part1 == 0) continue;' '' "test/Mandate.share.t.sol"
mutate edge-receipt-wide-word src/libraries/Receipts.sol \
  'if iszero(shr(160, word)) { out := word }' '{ out := word }' "test/Mandate.receipts.t.sol"
mutate edge-receipt-long-answer src/libraries/Receipts.sol \
  'if and(ok, eq(returndatasize(), 0x20)) {' 'if and(ok, iszero(lt(returndatasize(), 0x20))) {' "test/Mandate.receipts.t.sol"
mutate edge-registry-cancel-nothing src/helpers/StrategyRegistry.sol \
  'if (readyAt[change] == 0) revert NotProposed();' '' "test/Mandate.registry.t.sol"

HE=test/HumanRebate.edges.t.sol
HRS=src/helpers/HumanRebate.sol
mutate edge-rebate-reentry $HRS 'if (_entered) revert Locked();' '' "$HE"
mutate edge-rebate-other-hook-swap $HRS \
  $'        returns (uint256 amountOut, uint256 rebate)\n    {\n        if (address(key.hooks) != address(hook)) revert NotMandate();' $'        returns (uint256 amountOut, uint256 rebate)\n    {' "$HE"
mutate edge-rebate-other-hook-collect $HRS \
  $'external once returns (uint256 amount0, uint256 amount1) {\n        if (address(key.hooks) != address(hook)) revert NotMandate();' 'external once returns (uint256 amount0, uint256 amount1) {' "$HE"
mutate edge-rebate-other-hook-cashout $HRS \
  $'        onlySafe\n        once\n        returns (uint256 amount0, uint256 amount1)\n    {\n        if (address(key.hooks) != address(hook)) revert NotMandate();' $'        onlySafe\n        once\n        returns (uint256 amount0, uint256 amount1)\n    {' "$HE"
mutate edge-rebate-other-hook-terms $HRS \
  $'uint112 cap1) external onlySafe {\n        if (address(key.hooks) != address(hook)) revert NotMandate();' 'uint112 cap1) external onlySafe {' "$HE"
mutate edge-rebate-other-hook-retire $HRS \
  $'external onlySafe once returns (uint256 amount0, uint256 amount1) {\n        if (address(key.hooks) != address(hook)) revert NotMandate();' 'external onlySafe once returns (uint256 amount0, uint256 amount1) {' "$HE"
mutate edge-rebate-refused-keeps-use $HRS '        _used[caller][id] = before;' '' "$HE"
mutate edge-rebate-part-filled $HRS 'if (paid != amountIn) revert PartFilled();' '' "$HE"
mutate edge-rebate-short-arrival $HRS 'if (poolManager.settle() != amount) revert ShortArrival();' 'poolManager.settle();' "$HE"

PE=test/PriceRelay.edges.t.sol
mutate edge-relay-no-feed src/price/PriceRelay.sol \
  'if (address(sourceFeed) == address(0)) revert NoSourceFeed();' '' "$PE"
mutate edge-relay-round-zero src/price/PriceRelay.sol 'if (roundId == 0) revert BadPrice();' '' "$PE"
mutate edge-mirror-sender-zero src/price/PriceMirror.sol \
  'if (address(router_) == address(0) || address(feed_) == address(0) || receiver_ == address(0)) {' 'if (false) {' "$PE"
mutate edge-mirror-receiver-zero src/price/PriceMirror.sol \
  'if (router_ == address(0) || sourceSender_ == address(0) || address(relay_) == address(0)) revert ZeroAddress();' '' "$PE"

CE=test/ChainlinkSource.edges.t.sol
CSS=src/price/ChainlinkSource.sol
mutate edge-source-add-round-zero $CSS 'roundId == 0 || answer <= 0 || updatedAt == 0' 'answer <= 0 || updatedAt == 0' "$CE"
mutate edge-source-add-future $CSS '|| updatedAt > block.timestamp || feedDecimals > 18' '|| feedDecimals > 18' "$CE"
mutate edge-source-add-feed-decimals $CSS '|| feedDecimals > 18' '' "$CE"
mutate edge-source-add-token-decimals $CSS $'\n                || tokenDecimals > 36' '' "$CE"
mutate edge-source-approves-anyone $CSS 'return source == address(this);' 'return true;' "$CE"
mutate edge-source-coin-never-added $CSS 'if (f0.activeAt == 0 || f1.activeAt == 0) return (0, 0);' '' "$CE"
mutate edge-source-unanswered-round $CSS 'if (round0 == 0 || round1 == 0 || usd0 <= 0 || usd1 <= 0) return (0, 0);' 'if (usd0 <= 0 || usd1 <= 0) return (0, 0);' "$CE"
mutate edge-source-pair-too-far $CSS 'if (numerator / denominator >= 2 ** 63) return (0, 0);' '' "$CE"
mutate edge-source-sequencer-not-ready $CSS 'if (down != 0 || startedAt == 0 || startedAt > block.timestamp) return false;' 'if (down != 0) return false;' "$CE"
mutate edge-source-sequencer-no-grace $CSS 'return block.timestamp - startedAt > SEQUENCER_GRACE;' 'return true;' "$CE"

TE=test/TipJar.edges.t.sol
TJS=src/helpers/TipJar.sol
mutate edge-tipjar-reentry $TJS 'if (_entered) revert Locked();' '' "$TE"
mutate edge-tipjar-pay-unchecked $TJS 'if (!ok) revert PayFailed();' '' "$TE"
mutate edge-tipjar-no-recipient $TJS 'if (to == address(0)) revert NoRecipient();' '' "$TE"
mutate edge-tipjar-hook-no-code $TJS 'if (address(hook_).code.length == 0 || safe_ == address(0)) revert NoCode();' 'if (safe_ == address(0)) revert NoCode();' "$TE"
mutate edge-tipjar-coordinator-no-code $TJS 'if (address(coordinator_).code.length == 0) revert NoCode();' '' "$TE"
mutate edge-tipjar-human-no-code $TJS 'if (address(h).code.length == 0) revert NoCode();' '' "$TE"
mutate edge-tipjar-answer-no-request $TJS 'if (plusOne == 0 || words.length == 0) return;' 'if (plusOne == 0) return;' "$TE"
# Not a mutation: `d.requestId != requestId` with the day Asked cannot happen, since close() writes _dayOf[id] and the
# day's requestId together and a day is asked once (2026-11-22, the edge run left it alive; the guard stays as a defence).
mutate edge-tipjar-human-any-word $TJS 'return ok && word == 1;' 'return ok && word != 0;' "$TE"

AE=test/AgentFloat.t.sol
AFS=src/helpers/AgentFloat.sol
mutate edge-float-native-coin $AFS 'if (coin.isAddressZero() || coin == _floats[id].terms.cash) revert NotCoin();' 'if (coin == _floats[id].terms.cash) revert NotCoin();' "$AE"
mutate edge-float-own-dollars-coin $AFS 'if (coin.isAddressZero() || coin == _floats[id].terms.cash) revert NotCoin();' 'if (coin.isAddressZero()) revert NotCoin();' "$AE"
mutate edge-float-zero-pay $AFS $'        Float storage f = _agentOnly(id);\n        if (amount == 0) revert NothingIn();' '        Float storage f = _agentOnly(id);' "$AE"
mutate edge-float-zero-pull $AFS $'private returns (uint256) {\n        if (amount == 0) revert NothingIn();' 'private returns (uint256) {' "$AE"
mutate edge-float-zero-leave $AFS $'        _near(key, f.terms.slipBps);\n        if (shares == 0) revert NothingIn();' '        _near(key, f.terms.slipBps);' "$AE"
mutate edge-float-buy-any-coin $AFS \
  $'        returns (uint256 amountOut)\n    {\n        Float storage f = _agentOnly(id);\n        if (!coinOf[id][coin]) revert NotCoin();' $'        returns (uint256 amountOut)\n    {\n        Float storage f = _agentOnly(id);' "$AE"
mutate edge-float-sell-any-coin $AFS \
  $'        returns (uint256 cashOut)\n    {\n        Float storage f = _agentOnly(id);\n        if (!coinOf[id][coin]) revert NotCoin();' $'        returns (uint256 cashOut)\n    {\n        Float storage f = _agentOnly(id);' "$AE"
mutate edge-float-native-pool $AFS 'if (key.currency0.isAddressZero()) revert NotForNative();' '' "$AE"
mutate edge-float-pool-without-dollars $AFS 'if (!cashIs0 && !(key.currency1 == cash)) revert NotCashPool();' '' "$AE"
mutate edge-float-far-off-chainlink $AFS 'if (ratio * BPS > WAD * (BPS + slipBps) || ratio * BPS < WAD * (BPS - slipBps)) revert Away();' '' "$AE"
mutate edge-float-buy-ignores-floor $AFS 'floor > minOut ? floor : minOut' 'minOut' "$AE"
# Not a mutation: with slip at or over the band the formula gives at most StockGate's floor, which the swap enforces
# anyway, so the outcome is the same (2026-11-22, the edge run left it alive; the line is a shortcut, not a guard).

GE=test/StockGate.price.t.sol
mutate edge-gate-pair-too-far src/helpers/StockGate.sol 'if (numerator / denominator >= MAX_RATIO) return (0, 0);' '' "$GE"
mutate edge-gate-starved-effective-read src/helpers/StockGate.sol \
  $'        (ok, effective) = _read(coin, IStockToken.effectiveAt.selector);\n        if (!ok) return (false, 0);' '        (ok, effective) = _read(coin, IStockToken.effectiveAt.selector);' "$GE"
mutate edge-lens-underlying-side1 src/helpers/StockLens.sol \
  'if (p.coin1.stock) p.underlying1 = FullMath.mulDiv(p.amount1, p.coin1.multiplier, ONE);' '' "test/StockLens.t.sol"
mutate edge-door-out-of-range-swaps src/helpers/StockDoor.sol \
  'if (m.total0 + m.total1 == 0 || m.active == 0) return 0;' 'if (m.total0 + m.total1 == 0) return 0;' "test/StockDoor.one.t.sol"
mutate edge-door-zero-swap src/helpers/StockDoor.sol '        if (swapIn == 0) return (held0, held1);' '' "test/StockDoor.one.t.sol"

# ---- StockGate 11-22 (owner: "yes enter with permit"): ENTER WITH PERMIT, a free signature and one transaction ----
mutate stockgate-permit-failure-trusted src/helpers/StockGate.sol \
  $'            if (IERC20(token).allowance(msg.sender, address(this)) < amountIn) revert PermitFailed();\n' '' "test/StockGate.enter.t.sol"
mutate stockgate-permit-not-tried src/helpers/StockGate.sol \
  $'        try IERC20Permit(token).permit(msg.sender, address(this), amountIn, permit.deadline, permit.v, permit.r, permit.s) {}\n        catch {' \
  $'        IERC20Permit(token).permit(msg.sender, address(this), amountIn, permit.deadline, permit.v, permit.r, permit.s);\n        if (false) {' "test/StockGate.enter.t.sol"
mutate stockgate-permit-for-another-amount src/helpers/StockGate.sol \
  'permit(msg.sender, address(this), amountIn, permit.deadline,' 'permit(msg.sender, address(this), amountIn + 1, permit.deadline,' "test/StockGate.enter.t.sol"
mutate stockgate-permit-takes-native src/helpers/StockGate.sol $'        if (tokenIn.isAddressZero()) revert NotForNative();\n        address token' $'        address token' "test/StockGate.enter.t.sol"
mutate stockgate-permit-reentry src/helpers/StockGate.sol $'        Permit calldata permit\n    ) external once returns' $'        Permit calldata permit\n    ) external returns' "test/StockGate.enter.t.sol"

FE=test/FloorToDollars.t.sol
mutate edge-f2d-reentry src/helpers/FloorToDollars.sol $'        if (_entered) revert Locked();\n' '' "$FE"
mutate edge-f2d-no-quote src/helpers/FloorToDollars.sol $'            revert NoQuote();\n' '' "$FE"
mutate edge-f2d-quote-swallows-failure src/helpers/FloorToDollars.sol \
  'if (reason.length != 68 || bytes4(reason) != Quoted.selector) {' 'if (false) {' "$FE"

# the TEST list that stands in for the human badge on Unichain Sepolia (script/utils/TestBadges.sol)
TB=script/utils/TestBadges.sol
TBT=test/TestBadges.t.sol
mutate testbadges-any-type $TB 'return credType == HUMAN && listed[account];' 'return listed[account];' "$TBT"
mutate testbadges-anyone-writes $TB 'if (msg.sender != keeper) revert NotKeeper();' '' "$TBT"
mutate testbadges-any-chain $TB 'block.chainid != 1301 && block.chainid != 11155111 && block.chainid != 46630 && block.chainid != 31337' 'false' "$TBT"
mutate testbadges-never-off $TB 'listed[account] = on;' 'listed[account] = true;' "$TBT"

# ---- PrivateSwap (08 part S): sealed swaps for World-verified humans, beside the hook ----------------
PS=test/PrivateSwap.t.sol
PF=src/helpers/PrivateSwap.sol
mutate private-seal-without-binding $PF $'        _live(msg.sender);\n        bytes32 id = sealIdOf(msg.sender, commitment);' '        bytes32 id = sealIdOf(msg.sender, commitment);' "$PS"
mutate private-blocked-still-runs $PF $'        if (blocked[b.tag]) revert TagBlocked();\n' '' "$PS"
mutate private-blocked-still-binds $PF $'        if (blocked[tag]) revert TagBlocked();\n        if (expiresAt' '        if (expiresAt' "$PS"
mutate private-expired-binding-counts $PF 'if (b.expiresAt <= block.timestamp) revert BindingExpired();' 'if (b.expiresAt < block.timestamp) revert BindingExpired();' "$PS"
mutate private-runs-in-the-seal-block $PF 'if (block.number <= s.blockNumber) revert TooSoon();' 'if (block.number < s.blockNumber) revert TooSoon();' "$PS"
mutate private-seal-runs-twice $PF $'        delete seals[id];\n\n        Currency tokenIn' $'\n        Currency tokenIn' "$PS"
mutate private-seal-outlives-its-life $PF $'        if (block.timestamp > uint256(s.time) + SEAL_LIFE) revert SealExpired();\n' '' "$PS"
mutate private-seal-not-per-wallet $PF 'return keccak256(abi.encode(wallet, commitment));' 'return keccak256(abi.encode(commitment));' "$PS"
mutate private-min-out-ignored $PF $'        if (got < order.minOut) revert TooLittle();\n' '' "$PS"
mutate private-no-refund $PF 'uint256 back = order.amountIn - paid;' 'uint256 back = 0;' "$PS"
mutate private-any-hook $PF $'        if (address(order.key.hooks) != address(hook)) revert NotMandatePool();\n' '' "$PS"
mutate private-signature-unchecked $PF 'signer != issuer) revert BadSignature();' 'signer == address(0)) revert BadSignature();' "$PS"
mutate private-old-signature-replays $PF ' || issuedAt <= issuedOf[tag]) revert OldBinding();' ') revert OldBinding();' "$PS"
mutate private-wallet-changes-person $PF $'        if (had != bytes32(0) && had != tag) revert WalletTaken();\n' '' "$PS"
mutate private-old-wallet-keeps-the-tag $PF $'        if (old != address(0) && old != msg.sender) bindingOf[old].expiresAt = 0;\n' '' "$PS"
mutate private-anyone-blocks $PF $'        if (msg.sender != guardian) revert NotGuardian();\n        if (tag == bytes32(0)) revert BadTag();' '        if (tag == bytes32(0)) revert BadTag();' "$PS"
mutate private-recipient-not-asked $PF $'        if (!_ask(abi.encodeCall(IEligibility.eligible, (to)))) revert NotEligible();\n' '' "$PS"
mutate private-broken-eligibility-is-open $PF 'return !(answered && word == 0);' 'return answered && word != 0;' "$PS"
mutate private-robinhood-without-eligibility $PF 'if (block.chainid == ROBINHOOD_CHAIN) revert EligibilityNeeded();' 'if (false) revert EligibilityNeeded();' "$PS"
mutate private-eth-from-anyone $PF 'if (msg.sender != wallet || msg.value != order.amountIn) revert WrongValue();' 'if (msg.value != order.amountIn) revert WrongValue();' "$PS"
PE=test/PrivateSwap.edges.t.sol
mutate private-fee-token-accepted $PF $'            if (token.balanceOf(address(this)) - before != order.amountIn) revert ShortArrival();\n' '' "$PE"
mutate private-refund-failure-ignored $PF $'                if (!ok) revert RefundFailed();\n' '' "$PE"
mutate private-commitment-drops-the-chain $PF 'keccak256(abi.encode(block.chainid, address(this), order, salt))' 'keccak256(abi.encode(address(this), order, salt))' "$PE"
mutate private-two-words-is-an-answer $PF 'answered := eq(returndatasize(), 0x20)' 'answered := gt(returndatasize(), 0x1f)' "$PE"
mutate private-zero-tag-blockable $PF $'        if (tag == bytes32(0)) revert BadTag();\n        blocked[tag] = true;' '        blocked[tag] = true;' "$PE"
mutate private-stranger-calls-back $PF $'        if (msg.sender != address(manager)) revert NotManager();\n        Order memory o' '        Order memory o' "$PE"
# ---- 2026-11-27: the limit-order epoch and the helpers' ETH legs (the guidelines check's test gaps) ----------------
# The epoch a placed order reports is the one it sits in, and a fill moves the tick to a new one (test/Mandate.orders.t.sol reads
# every epoch from the OrderPlaced event and pins the numbers in one test).
mutate order-event-epoch-off-by-one src/libraries/Orders.sol \
  "emit IMandate.OrderPlaced(id, c.owner, c.tick, c.zeroForOne, epoch, uint128(c.amount));" "emit IMandate.OrderPlaced(id, c.owner, c.tick, c.zeroForOne, epoch + 1, uint128(c.amount));" "test/Mandate.orders.t.sol"
mutate order-fill-keeps-the-epoch src/libraries/Orders.sol \
  "s.orderEpoch[slot] = epoch + 1;" "s.orderEpoch[slot] = epoch;" "test/Mandate.orders.t.sol"
# A filled order pays its share of the bucket rounded DOWN: rounded up, the last taker finds the bucket short (the orders fuzz).
mutate order-take-rounds-up-0 src/libraries/Orders.sol \
  "uint256 out0 = FullMath.mulDiv(bucket.amount0, size, bucket.liquidity);" "uint256 out0 = FullMath.mulDivRoundingUp(bucket.amount0, size, bucket.liquidity);" "test/Mandate.orders.fuzz.t.sol"
mutate order-take-rounds-up-1 src/libraries/Orders.sol \
  "uint256 out1 = FullMath.mulDiv(bucket.amount1, size, bucket.liquidity);" "uint256 out1 = FullMath.mulDivRoundingUp(bucket.amount1, size, bucket.liquidity);" "test/Mandate.orders.fuzz.t.sol"
# The helpers end holding nothing, ETH included: a refund one wei short stays in PrivateSwap, and extra ETH sent to StockGate would stay there.
mutate privateswap-keeps-a-wei-of-the-refund src/helpers/PrivateSwap.sol \
  "(bool ok,) = wallet.call{value: back}(\"\");" "(bool ok,) = wallet.call{value: back - 1}(\"\");" "test/PrivateSwap.edges.t.sol"
mutate stockgate-keeps-extra-eth src/helpers/StockGate.sol \
  "if (msg.value != amountIn) revert BadValue();" "if (msg.value < amountIn) revert BadValue();" "test/StockGate.enter.t.sol"
# G14 for the last six helper suites (2026-11-27): every test of each suite ends by asserting the helper holds nothing (AgentFloat,
# PrivateSwap, StockDoor, StockShelf) or holds exactly what its own books say (TipJar, HumanRebate). One unit kept, or booked short,
# must turn each suite red at that assertion.
mutate agentfloat-leave-keeps-one-coin-unit src/helpers/AgentFloat.sol \
  "gate.swap(coin, cash, coinPart, _floor(f.terms.slipBps, coin, cash, coinPart), address(this), deadline);" "gate.swap(coin, cash, coinPart - 1, _floor(f.terms.slipBps, coin, cash, coinPart - 1), address(this), deadline);" "test/AgentFloat.t.sol"
mutate tipjar-books-a-tip-one-wei-short src/helpers/TipJar.sol \
  "open[coin] += got;" "open[coin] += got > 1 ? got - 1 : got;" "test/TipJar.edges.t.sol"
mutate privateswap-refund-is-one-wei-short src/helpers/PrivateSwap.sol \
  "uint256 back = order.amountIn - paid;" "uint256 back = order.amountIn - paid - (order.amountIn > paid ? 1 : 0);" "test/PrivateSwap.edges.t.sol"
mutate humanrebate-pays-one-wei-less-than-it-books src/helpers/HumanRebate.sol \
  "if (_tryPay(coin, caller, amount)) {" "if (_tryPay(coin, caller, amount - 1)) {" "test/HumanRebate.edges.t.sol"
mutate stockdoor-keeps-one-wei-of-token0 src/helpers/StockDoor.sol \
  "_back(token0, back0);" "_back(token0, back0 > 0 ? back0 - 1 : 0);" "test/StockDoor.one.t.sol"
mutate stockshelf-keeps-one-wei-of-the-rest src/helpers/StockShelf.sol \
  "if (rest != 0) token.safeTransfer(msg.sender, rest);" "if (rest > 1) token.safeTransfer(msg.sender, rest - 1);" "test/StockShelf.t.sol"
# Fix round S7 (review finding 8, 2026-11-27): each feed is read against its OWN age limit, and a stamp after the block is no
# price, judged feed by feed. Read at all, read against the right feed, the edge exact, the limit kept and announced, never zero.
CR=test/ChainlinkSource.review.t.sol
mutate feed-limits-not-read $CSS 'return updatedAt > block.timestamp || block.timestamp - updatedAt > limit;' 'return updatedAt > block.timestamp;' "$CR"
mutate feed-limits-swapped $CSS 'if (_tooOld(at0, f0.ageLimit) || _tooOld(at1, f1.ageLimit)) return (0, 0);' 'if (_tooOld(at0, f1.ageLimit) || _tooOld(at1, f0.ageLimit)) return (0, 0);' "$CR"
mutate feed-only-the-first-is-checked $CSS 'if (_tooOld(at0, f0.ageLimit) || _tooOld(at1, f1.ageLimit)) return (0, 0);' 'if (_tooOld(at0, f0.ageLimit)) return (0, 0);' "$CR"
mutate feed-future-stamp-counts $CSS 'return updatedAt > block.timestamp || block.timestamp - updatedAt > limit;' 'return updatedAt <= block.timestamp && block.timestamp - updatedAt > limit;' "$CR"
mutate feed-at-its-limit-is-stale $CSS 'block.timestamp - updatedAt > limit;' 'block.timestamp - updatedAt >= limit;' "$CR"
mutate feed-zero-limit-taken $CSS 'if (ageLimit == 0) revert BadAgeLimit();' '' "$CR"
mutate feed-limit-not-kept $CSS 'feeds[coin] = Feed(aggregator, feedDecimals, tokenDecimals, activeAt, ageLimit);' 'feeds[coin] = Feed(aggregator, feedDecimals, tokenDecimals, activeAt, type(uint32).max);' "$CR"
mutate feed-event-drops-the-limit $CSS 'emit CoinAdded(coin, address(aggregator), ageLimit, activeAt);' 'emit CoinAdded(coin, address(aggregator), 0, activeAt);' "$CR"
# Fix round S4 (review findings 2 and 3, 2026-11-27): the first deposit opens an empty pool at Chainlink's price, its range
# centred there, and never as dust. The hook's own swap only when the pool holds no liquidity, and only if it moves no coin.
# Not a mutation: dropping `shares <= PoolMath.LOCKED_SHARES` from Opening.align. With 1,000 liquidity or less no range holds
# 1,000 of BOTH coins (token0 needs the price's root at or under one, token1 needs it over one), so MIN_HOLD refuses the same
# deposits with the same error; the line stays as the plain reading of the rule.
RF=test/Mandate.review.first.t.sol
OPS=src/libraries/Opening.sol
mutate first-no-swap-to-chainlink $OPS 'if (spot != sqrtRefX96 && StateLibrary.getLiquidity(manager, id) == 0) {' 'if (false) {' "$RF"
mutate first-swaps-a-pool-with-liquidity $OPS 'if (spot != sqrtRefX96 && StateLibrary.getLiquidity(manager, id) == 0) {' 'if (spot != sqrtRefX96) {' "$RF"
mutate first-a-swap-that-moved-coin-is-kept $OPS 'if (BalanceDelta.unwrap(moved) != 0) revert IMandate.PoolPriceOff();' '' "$RF"
mutate first-range-not-centred $OPS 'if (lower != book.lower) {' 'if (false) {' "$RF"
mutate first-says-moved-when-nothing-moved $OPS 'if (lower != book.lower) {' '{' "$RF"
mutate first-dust-of-token0-accepted $OPS 'if (hold0 < PoolMath.MIN_HOLD || hold1 < PoolMath.MIN_HOLD) revert IMandate.BadFirstDeposit();' 'if (hold1 < PoolMath.MIN_HOLD) revert IMandate.BadFirstDeposit();' "$RF"
mutate first-dust-of-token1-accepted $OPS 'if (hold0 < PoolMath.MIN_HOLD || hold1 < PoolMath.MIN_HOLD) revert IMandate.BadFirstDeposit();' 'if (hold0 < PoolMath.MIN_HOLD) revert IMandate.BadFirstDeposit();' "$RF"
mutate first-align-not-called src/libraries/Money.sol 'if (s.totalSupply[shareId] == 0) Opening.align(manager, c.key, sqrtRefX96, c.shares);' 'if (false) {}' "$RF"
mutate first-align-on-every-join src/libraries/Money.sol 'if (s.totalSupply[shareId] == 0) Opening.align(manager, c.key, sqrtRefX96, c.shares);' 'if (true) Opening.align(manager, c.key, sqrtRefX96, c.shares);' "$RF"
# Fix round S11 (plan 16 part H, the second cold review, 2026-11-27; FIXES.md): D10 the move stays owed MOVE_BLOCKS blocks
# from the block it last grew in; D11 a one-coin pool is placed on that coin's side of both prices, never reset, never
# checked against the gap; D12 the first deposit needs the move gap; D13 OPEN refuses a base fee under 50 pips; D14 align
# takes the range out before it re-points the ticks, and the first deposit's basket counts the idle
R2=test/Mandate.review2.t.sol
mutate r2-move-forgotten-after-one-block src/libraries/Swapping.sol \
  "block.number - book.moveBlock > MOVE_BLOCKS) book.moveTicks = 0;" "block.number - book.moveBlock > 0) book.moveTicks = 0;" "$R2"
mutate r2-move-span-restarts-on-every-first-swap src/libraries/Swapping.sol \
  "if (move != 0) book.moveBlock = uint40(block.number);" "book.moveBlock = uint40(block.number);" "$R2"
mutate r2-move-span-not-restarted-when-it-grows src/libraries/Swapping.sol \
  "if (move != 0) book.moveBlock = uint40(block.number);" "if (move != 0 && book.moveTicks == 0) book.moveBlock = uint40(block.number);" "$R2"
mutate r2-one-coin-pool-reset-anyway src/libraries/Curation.sol \
  $'        if (coin == 0) {\n            if (!wasIn) _reset(manager, key, id, sqrtRefX96, zeroForOne, limit);' \
  $'        if (!wasIn) _reset(manager, key, id, sqrtRefX96, zeroForOne, limit);\n        if (coin == 0) {' "$R2"
mutate r2-one-coin-pool-checked-against-the-gap-by-the-rule src/libraries/Curation.sol \
  $'            _near(manager, id, sqrtRefX96, _moveGap(key.fee, Store.store().settings[id])); // the rule\'s move: the pool\'s price near Chainlink\'s\n        }' \
  $'        }\n        _near(manager, id, sqrtRefX96, _moveGap(key.fee, Store.store().settings[id]));' "$R2"
mutate r2-one-coin-pool-checked-against-the-gap-when-signed src/libraries/Curation.sol \
  $'            _near(manager, id, sqrtRefX96, _moveGap(key.fee, set)); // a signed move: the pool\'s price near Chainlink\'s\n        }' \
  $'        }\n        _near(manager, id, sqrtRefX96, _moveGap(key.fee, set));' "$R2"
mutate r2-one-coin-range-straddles-chainlinks-price src/libraries/Compass.sol \
  "int256(_floor(spotTick < refTick ? spotTick : refTick, spacing)) - width" "int256(_floor(spotTick, spacing)) - width" "$R2"
mutate r2-one-coin-range-straddles-the-pools-price src/libraries/Compass.sol \
  "int256(_floor(spotTick > refTick ? spotTick : refTick, spacing)) + spacing;" "int256(_floor(spotTick > refTick ? spotTick : refTick, spacing));" "$R2"
mutate r2-one-coin-range-placed-by-the-pair-search src/libraries/Curation.sol \
  "if (coin == 0) return Compass.place(" "if (true) return Compass.place(" "$R2"
mutate r2-one-coin-range-not-due-when-misplaced src/libraries/Curation.sol \
  "return (true, lower != book.lower);" "return (true, false);" "$R2"
mutate r2-first-deposit-checked-against-offsetMax $OPS \
  "if (gap > int256(uint256(_baseFee(key.fee, Store.store().settings[id].feeBase) / 50))) revert IMandate.PoolPriceOff();" \
  "if (gap > Store.store().settings[id].offsetMax) revert IMandate.PoolPriceOff();" "$R2"
mutate r2-open-base-fee-of-49-accepted $OPS \
  "if (_baseFee(key.fee, settings.feeBase) < MIN_BASE_FEE) revert IMandate.BadCurve();" \
  "if (_baseFee(key.fee, settings.feeBase) < MIN_BASE_FEE - 1) revert IMandate.BadCurve();" "$R2"
mutate r2-open-fixed-fee-read-as-the-curve src/libraries/Opening.sol \
  "return LPFeeLibrary.isDynamicFee(keyFee) ? feeBase : keyFee;" "return feeBase;" "$R2"
mutate r2-align-repoints-over-live-liquidity $OPS \
  $'        _takeOut(manager, key, id, book);\n' '' "$R2"
mutate r2-first-basket-leaves-out-the-idle src/libraries/Money.sol \
  "(SafeCast.toUint128(hold0 + book.idle0), SafeCast.toUint128(hold1 + book.idle1))" "(SafeCast.toUint128(hold0), SafeCast.toUint128(hold1))" "$R2"
# Fix round D11a (plan 16 part H, 2026-11-27): "one coin" means the other coin is worth under one grid step's worth at
# the pool's price (the invariant's measure of what a move may leave idle), not exactly zero (Compass.trace)
mutate r2a-trace-measure-dropped src/libraries/Compass.sol \
  "if (!fits || small >= _gridStep(lower, width, spacing, sqrtRef, token1 ? 0 : total0, total1)) coin = 0;" "coin = 0;" "$R2"
mutate r2a-trace-measure-compared-the-wrong-way src/libraries/Compass.sol \
  "if (!fits || small >= _gridStep(" "if (!fits || small < _gridStep(" "$R2"
mutate r2a-trace-measure-of-the-larger-coin src/libraries/Compass.sol \
  "if (!token1) small = total1;" "if (token1) small = total1;" "$R2"
# Fix round S13 (plan 16 part I, the third cold read, 2026-11-27; FIXES.md): D15 the one-coin measure (which coin is
# larger, and whether the other is under a grid step's worth) is taken at Chainlink's price, never the pool's; the four
# changed lines no test held; suspicion (i): align takes a range already centred out too, so the basket counts it
R3=test/Mandate.review3.t.sol
mutate r3-trace-measured-at-the-pools-price src/libraries/Compass.sol \
  "(bool fits, int24 lower) = _side(spotTick, refTick, width, spacing, token1);" \
  "(bool fits, int24 lower) = _side(spotTick, refTick, width, spacing, token1); sqrtRef = TickMath.getSqrtPriceAtTick(spotTick); if (token1) small = PoolMath.valueOf(total0, 0, sqrtRef);" "$R3"
mutate r3-trace-larger-coin-at-the-pools-price src/libraries/Compass.sol \
  "bool token1 = total1 >= small;" "bool token1 = total1 >= PoolMath.valueOf(total0, 0, TickMath.getSqrtPriceAtTick(spotTick));" "$R3"
mutate r3-curve-a-block-number-that-goes-back-underflows src/libraries/Swapping.sol \
  "if (book.moveBlock > block.number || block.number - book.moveBlock > MOVE_BLOCKS)" "if (block.number - book.moveBlock > MOVE_BLOCKS)" "$R3"
mutate r3-due-one-coin-test-on-a-stale-price src/libraries/Curation.sol \
  $'            if (live) {\n                (bool one, bool away)' $'            if (true) {\n                (bool one, bool away)' "$R3"
mutate r3-align-says-a-centred-range-moved $OPS 'if (lower != book.lower) {' '{' "$R3"
mutate r3-side-below-the-lowest-usable-tick-fits src/libraries/Compass.sol \
  "fits = start >= low && start + width <= high;" "fits = start + width <= high;" "$R3"
mutate r3-align-leaves-a-centred-range-uncounted $OPS \
  $'        _takeOut(manager, key, id, book);\n        // the width is kept, so the range moved exactly when its lower tick did; a range already there is left unwritten and unsaid\n        if (lower != book.lower) {\n' \
  $'        // the width is kept, so the range moved exactly when its lower tick did; a range already there is left unwritten and unsaid\n        if (lower != book.lower) {\n            _takeOut(manager, key, id, book);\n' "$R3"
# Fix round S15 (plan 16 part J, the fourth cold read, 2026-11-27): every caller that hands the one-coin measure
# Chainlink's price (D15) is wired to it, each red by its name: the rule's question before a move (_sideDue, _traceNow),
# the move's own measure (_coin), and the two moves that ask it (the rule's and a signed width's). Each mutation hands
# the measure the pool's sqrt price instead (in the rule's move through a helper with one argument fewer, which the mutation adds after it: a
# named local or a nested call there is a stack too deep, which proves nothing).
R4=test/Mandate.review4.t.sol
mutate r4-tracenow-measured-at-the-pools-price src/libraries/Curation.sol \
  "return Compass.trace(tick, refTick, sqrtRefX96, book.upper - book.lower, spacing, t0, t1);" \
  "return Compass.trace(tick, refTick, spot, book.upper - book.lower, spacing, t0, t1);" "$R4"
mutate r4-sidedue-measured-at-the-pools-price src/libraries/Curation.sol \
  "uint8 coin = _traceNow(manager, id, book, refTick, sqrtRefX96, key.tickSpacing);" \
  "(uint160 spotM,,,) = StateLibrary.getSlot0(manager, id); uint8 coin = _traceNow(manager, id, book, refTick, spotM, key.tickSpacing);" "$R4"
mutate r4-coin-measured-at-the-pools-price src/libraries/Curation.sol \
  "return Compass.trace(tick, TickMath.getTickAtSqrtPrice(sqrtRefX96), sqrtRefX96, width, spacing, total0, total1);" \
  "(uint160 spotM,,,) = StateLibrary.getSlot0(manager, id); return Compass.trace(tick, TickMath.getTickAtSqrtPrice(sqrtRefX96), spotM, width, spacing, total0, total1);" "$R3"
mutate r4-rule-move-measured-at-the-pools-price src/libraries/Curation.sol \
  $'        uint8 coin = _coin(manager, id, book.upper - book.lower, key.tickSpacing, total0, total1, sqrtRefX96);\n        if (coin == 0) {\n            if (!wasIn) _reset(manager, key, id, sqrtRefX96, zeroForOne, limit);\n            _near(manager, id, sqrtRefX96, _moveGap(key.fee, Store.store().settings[id])); // the rule\'s move: the pool\'s price near Chainlink\'s\n        }\n        (int24 lower, int24 upper) =\n            _place(manager, key, id, book, book.upper - book.lower, total0, total1, sqrtRefX96, coin);\n        emit IMandate.Moved(id, lower, upper, false);\n        return true;\n    }\n' \
  $'        uint8 coin = _coinM(manager, id, book.upper - book.lower, key.tickSpacing, total0, total1);\n        if (coin == 0) {\n            if (!wasIn) _reset(manager, key, id, sqrtRefX96, zeroForOne, limit);\n            _near(manager, id, sqrtRefX96, _moveGap(key.fee, Store.store().settings[id])); // the rule\'s move: the pool\'s price near Chainlink\'s\n        }\n        (int24 lower, int24 upper) =\n            _place(manager, key, id, book, book.upper - book.lower, total0, total1, sqrtRefX96, coin);\n        emit IMandate.Moved(id, lower, upper, false);\n        return true;\n    }\n\n    function _coinM(IPoolManager manager, PoolId id, int24 width, int24 spacing, uint256 total0, uint256 total1) private view returns (uint8) {\n        (uint160 spot, int24 tick,,) = StateLibrary.getSlot0(manager, id);\n        return Compass.trace(tick, tick, spot, width, spacing, total0, total1);\n    }\n' "$R3"
mutate r4-signed-move-measured-at-the-pools-price src/libraries/Curation.sol \
  "uint8 coin = _coin(manager, id, width, key.tickSpacing, total0, total1, sqrtRefX96);" \
  "(uint160 spotM,,,) = StateLibrary.getSlot0(manager, id); uint8 coin = _coin(manager, id, width, key.tickSpacing, total0, total1, spotM);" "$R3"
# RangeDesk (owner 2026-11-30, "Arrakis chooses"): a contract curator that approves only the width it is sending, only for
# Arrakis's live executor or its one CRE workflow (owner + name); its pools pay their lists, and the curator's rest goes on.
RD=test/RangeDesk.t.sol
mutate rd-approves-any-digest src/helpers/RangeDesk.sol \
  "return p != bytes32(0) && digest == p ? MAGIC : bytes4(0xffffffff);" "return MAGIC;" "$RD"
mutate rd-anyone-chooses src/helpers/RangeDesk.sol \
  "return who == arrakis.universalExecutor();" "return true;" "$RD"
mutate rd-zero-chooses-when-arrakis-names-none src/helpers/RangeDesk.sol \
  "if (who == address(0) || address(arrakis) == address(0)) return false;" "if (address(arrakis) == address(0)) return false;" "$RD"
mutate rd-any-workflow-name src/helpers/RangeDesk.sol \
  "if (bytes10(metadata[32:42]) != workflowName || address(bytes20(metadata[42:62])) != workflowOwner) {" "if (address(bytes20(metadata[42:62])) != workflowOwner) {" "$RD"
mutate rd-any-workflow-owner src/helpers/RangeDesk.sol \
  "if (bytes10(metadata[32:42]) != workflowName || address(bytes20(metadata[42:62])) != workflowOwner) {" "if (bytes10(metadata[32:42]) != workflowName) {" "$RD"
mutate rd-any-metadata-length src/helpers/RangeDesk.sol \
  "if (metadata.length != 64) revert WrongWorkflow();" "if (metadata.length < 62) revert WrongWorkflow();" "$RD"
mutate rd-desk-on-its-own-list src/helpers/RangeDesk.sol \
  "if (_names(lists.splitTo) || _names(lists.shareTo)) revert ListsNameTheDesk();" "if (_names(lists.shareTo)) revert ListsNameTheDesk();" "$RD"
mutate rd-forward-keeps-the-shares src/helpers/RangeDesk.sol \
  "if (shares != 0) hook.transfer(payee, shareId, shares);" "" "$RD"
mutate rd-no-payee-allowed src/helpers/RangeDesk.sol \
  "if (payee_ == address(0) || payee_ == address(this)) revert NoPayee();" "" "$RD"
mutate rd-approval-outlives-its-call src/helpers/RangeDesk.sol \
  "        pending = bytes32(0);" "" "$RD"

# ---- The last branches (2026-12-01): unknown actions, empty positions, calls back mid-call -------
mutate cov-money-takes-an-unknown-action src/libraries/Money.sol \
  "if (action != JOIN && action != EXIT) revert IMandate.BadAction();" "" "test/Mandate.callback.t.sol"
mutate cov-waits-takes-an-unknown-action src/libraries/Waits.sol \
  "if (action != TAKE_BACK) revert IMandate.BadAction();" "" "test/Mandate.callback.t.sol"
mutate cov-orders-takes-an-unknown-action src/libraries/Orders.sol \
  "else revert IMandate.BadAction();" "" "test/Mandate.callback.t.sol"
mutate cov-floatbook-prices-zero-shares src/helpers/FloatBook.sol \
  "if (shares == 0) return (0, 0);" "" "test/FloatBook.zero.t.sol"
mutate cov-floatbook-prices-zero-coins src/helpers/FloatBook.sol \
  "if (amountIn == 0) return 0;" "" "test/FloatBook.zero.t.sol"
mutate cov-gate-lets-a-coin-back-in src/helpers/StockGate.sol \
  "if (_entered) revert Busy();" "" "test/StockGate.reenter.t.sol"
mutate cov-rebate-lets-a-coin-back-in src/helpers/HumanRebate.sol \
  "if (_entered) revert Locked();" "" "test/HumanRebate.reenter.t.sol"
mutate cov-rebate-takes-the-flag-for-a-fee src/helpers/HumanRebate.sol \
  "if (LPFeeLibrary.isDynamicFee(key.fee)) return 0;" "" "test/HumanRebate.lowestFee.t.sol"
mutate cov-rule-moves-a-held-pool-without-chainlink src/libraries/Curation.sol \
  "if (!floats) sqrtRefX96 = _live(key, set);" "" "test/Mandate.ruleOutsideLp.t.sol"
mutate cov-rebate-swap-unguarded src/helpers/HumanRebate.sol \
  $'        payable\n        once\n        returns (uint256 amountOut, uint256 rebate)' $'        payable\n        returns (uint256 amountOut, uint256 rebate)' "test/HumanRebate.reenter.t.sol"
mutate cov-rebate-collect-unguarded src/helpers/HumanRebate.sol \
  "function collect(PoolKey calldata key) external once returns" "function collect(PoolKey calldata key) external returns" "test/HumanRebate.reenter.t.sol"
mutate cov-rebate-cashout-unguarded src/helpers/HumanRebate.sol \
  $'        onlySafe\n        once\n        returns (uint256 amount0, uint256 amount1)' $'        onlySafe\n        returns (uint256 amount0, uint256 amount1)' "test/HumanRebate.reenter.t.sol"
mutate cov-rebate-retire-unguarded src/helpers/HumanRebate.sol \
  "external onlySafe once returns (uint256 amount0, uint256 amount1)" "external onlySafe returns (uint256 amount0, uint256 amount1)" "test/HumanRebate.reenter.t.sol"
mutate cov-gate-enter-unguarded src/helpers/StockGate.sol \
  $'        payable\n        once\n        returns (uint256 shares)' $'        payable\n        returns (uint256 shares)' "test/StockGate.reenter.t.sol"
mutate cov-gate-enter-with-permit-unguarded src/helpers/StockGate.sol \
  ") external once returns (uint256 shares) {" ") external returns (uint256 shares) {" "test/StockGate.reenter.t.sol"
mutate cov-gate-swap-unguarded src/helpers/StockGate.sol \
  $'        payable\n        once\n        returns (uint256 amountOut)' $'        payable\n        returns (uint256 amountOut)' "test/StockGate.reenter.t.sol"
# ---- Sizes: whales and little fish, thin and heavy pools (test/Mandate.sizes*.t.sol) ----------
mutate size-join-rounds-down src/libraries/PoolMath.sol \
  "return FullMath.mulDivRoundingUp(amount, shares, supply);" "return FullMath.mulDiv(amount, shares, supply);" "test/Mandate.sizes*.t.sol"
mutate size-fee-above-the-cap src/libraries/FeeCurve.sol \
  "return fee > cap ? cap : uint24(fee);" "return uint24(fee);" "test/Mandate.sizes*.t.sol"
mutate size-join-prices-before-collecting src/libraries/Money.sol \
  $'        Range.collect(manager, c.key, id, book);\n        // settle the curator\'s fee first' $'        // settle the curator\'s fee first' "test/Mandate.sizes*.t.sol"
mutate size-exit-waits-for-a-price src/libraries/Money.sol \
  $'        uint256 before = 0;\n        if (live) {' $'        uint256 before = 0;\n        if (!live) revert IMandate.NoPrice();\n        if (live) {' "test/Mandate.sizes*.t.sol"
mutate size-capacity-unchecked src/libraries/Money.sol \
  "if (s.totalSupply[shareId] > set.capacity) revert IMandate.OverCapacity();" "" "test/Mandate.sizes*.t.sol"
echo "sabotage: $red red, $bad not caught or not applied"
[ "$bad" -eq 0 ]
