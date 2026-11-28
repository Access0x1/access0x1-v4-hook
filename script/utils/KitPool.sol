// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
import {Mandate} from "../../src/Mandate.sol";
import {Store} from "../../src/libraries/Store.sol";
import {Compass} from "../../src/libraries/Compass.sol";
import {Range} from "../../src/libraries/Range.sol";
import {PoolMath} from "../../src/libraries/PoolMath.sol";
import {Opening} from "../../src/libraries/Opening.sol";

/// @title KitPool
/// @notice How every kit opens a pool (fix round S8, plan 16 part D and part J): the pool is opened AND given its first deposit
///         in ONE run, so no pool of ours is left open and empty for a stranger to price (review finding 9, R2-3). Used by
///         script/MainnetKit.s.sol (the five main networks), script/RobinhoodChain.s.sol and script/UnichainSepoliaPool.s.sol.
///         - `checkKey`, before anything is sent: a base fee (a curve's feeBase, or the key's fixed fee) of at least the
///           hook's own 50 pips (Opening.MIN_BASE_FEE, fix round D13), and a tick spacing of at least 10 when that fee is
///           500 pips or more (review 4, suspicion 2: at spacing 1 one swap's fee outweighs a grid step);
///         - `plan`, before anything is sent: the first deposit exactly as the hook makes it (Opening.align, Money._first):
///           at Chainlink's sqrt price, in the range of `width` centred on Chainlink's tick, so the pool's price is within the
///           move gap (it IS Chainlink's: OPEN starts it there); the deposit is sized from ONE coin's amount, the other
///           coin's is its worth at Chainlink's price; it refuses a deposit whose hold basket is under MIN_HOLD (1,000 raw
///           units) of either coin, as the hook would;
///         - `openAndSeed`: OPEN with the lists, the approvals, JOIN, one after the other in the caller's broadcast. forge
///           script runs the whole run before it sends anything, so a first deposit that would fail stops the run with
///           nothing sent; on the chain the sends follow each other (--slow), and the join's most-amounts leave about 1%
///           of headroom for Chainlink moving between the two blocks;
///         - `checkSeeded`, the read-back: the pool is open, holds exactly the planned shares (the first 1,000 locked for
///           ever), its range holds that liquidity, and its tick is within the move gap of Chainlink's.
library KitPool {
    using PoolIdLibrary for PoolKey;

    uint24 internal constant SPACING_FEE = 500; // from this base fee up, a spacing under MIN_SPACING is refused
    int24 internal constant MIN_SPACING = 10; // Mandate's own pools use spacing 10 and wider

    struct Plan {
        int24 lower;
        int24 upper;
        uint256 shares; // a first deposit gets one share per unit of liquidity; LOCKED_SHARES of them are locked for ever
        uint256 max0; // the most JOIN may take of coin0, raw units
        uint256 max1;
        uint256 hold0; // the hold basket the first deposit starts (Money._first), raw units
        uint256 hold1;
    }

    /// The base fee the hook reads: a curve's feeBase on a changing-fee pool, else the key's fixed fee.
    function baseFee(PoolKey memory k, Store.Settings memory s) internal pure returns (uint24) {
        return LPFeeLibrary.isDynamicFee(k.fee) ? s.feeBase : k.fee;
    }

    /// Refuses, before any send, a base fee under the hook's 50 pips and a spacing under 10 with a base fee of 500 pips or more.
    function checkKey(PoolKey memory k, Store.Settings memory s) internal pure {
        uint24 fee = baseFee(k, s);
        require(fee >= Opening.MIN_BASE_FEE, "KitPool: a base fee under 50 pips (the move gap would be 0)");
        require(
            fee < SPACING_FEE || k.tickSpacing >= MIN_SPACING,
            "KitPool: a tick spacing under 10 with a base fee of 500 pips or more"
        );
    }

    /// Refuses a key already open (by anyone: a key belongs to its first opener) and names the next spacing the kit's bounds
    /// and width allow whose key is free (fix round D9). `spacings` are the candidates, in the order the kit would take them.
    function checkFree(Mandate hook, PoolKey memory k, Store.Settings memory s, int24 width, int24[] memory spacings)
        internal
        view
    {
        address holder = hook.settingsOf(k.toId()).curator;
        if (holder == address(0)) return;
        int24 next;
        for (uint256 i; i < spacings.length && next == 0; ++i) {
            int24 sp = spacings[i];
            if (sp == k.tickSpacing || s.widthMin % sp != 0 || s.widthMax % sp != 0 || width % sp != 0) continue;
            if (s.offsetMax < sp) continue;
            PoolKey memory other = PoolKey(k.currency0, k.currency1, k.fee, sp, k.hooks);
            if (hook.settingsOf(other.toId()).curator == address(0)) next = sp;
        }
        revert(
            string.concat(
                "KitPool: the kit's key is already open under the curator ",
                _hex(holder),
                next == 0 ? "; no listed spacing is free" : string.concat("; the next free spacing is ", _dec(next))
            )
        );
    }

    /// The first deposit as the hook will make it, from `given` raw units of coin1 (`given1`) or of coin0; the other coin is
    /// its worth at Chainlink's sqrt price `sqrtRef` in the range centred there. Reverts on a deposit the hook would refuse.
    function plan(uint160 sqrtRef, int24 width, int24 spacing, bool given1, uint256 given)
        internal
        pure
        returns (Plan memory p)
    {
        require(given != 0, "KitPool: no first deposit given");
        (p.lower, p.upper) = Compass.centre(TickMath.getTickAtSqrtPrice(sqrtRef), width, spacing);
        uint160 a = TickMath.getSqrtPriceAtTick(p.lower);
        uint160 b = TickMath.getSqrtPriceAtTick(p.upper);
        require(a < sqrtRef && sqrtRef < b, "KitPool: Chainlink's price is not inside the centred range");
        uint128 liq = given1
            ? LiquidityAmounts.getLiquidityForAmount1(a, sqrtRef, given)
            : LiquidityAmounts.getLiquidityForAmount0(sqrtRef, b, given);
        // the hook rounds each payment up: 99% of the liquidity the amounts pay for fits under them
        p.shares = uint256(liq) * 99 / 100;
        require(p.shares > PoolMath.LOCKED_SHARES * 100, "KitPool: the first deposit is too small for the range");
        p.max0 = given1 ? SqrtPriceMath.getAmount0Delta(sqrtRef, b, liq, true) : given;
        p.max1 = given1 ? given : SqrtPriceMath.getAmount1Delta(a, sqrtRef, liq, true);
        (p.hold0, p.hold1) = Range.amountsAt(sqrtRef, p.lower, p.upper, uint128(p.shares));
        require(
            p.hold0 >= PoolMath.MIN_HOLD && p.hold1 >= PoolMath.MIN_HOLD,
            "KitPool: the first deposit would hold under 1,000 raw units of a coin"
        );
    }

    /// OPEN with the lists, then the coins' approvals and the first deposit, in the caller's broadcast: one run.
    function openAndSeed(
        Mandate hook,
        PoolKey memory k,
        Store.Settings memory s,
        int24 width,
        Store.Lists memory l,
        Plan memory p,
        address receiver
    ) internal returns (PoolId id, uint256 paid0, uint256 paid1) {
        id = hook.openWith(k, s, width, l);
        address c0 = Currency.unwrap(k.currency0);
        if (c0 != address(0)) IERC20(c0).approve(address(hook), p.max0);
        IERC20(Currency.unwrap(k.currency1)).approve(address(hook), p.max1);
        (paid0, paid1) =
            hook.join{value: c0 == address(0) ? p.max0 : 0}(k, p.shares, p.max0, p.max1, receiver, block.timestamp + 1 hours);
    }

    /// The read-back of `openAndSeed`: never an open and empty pool.
    function checkSeeded(Mandate hook, PoolKey memory k, Store.Settings memory s, uint160 sqrtRef, Plan memory p, address receiver)
        internal
        view
    {
        PoolId id = k.toId();
        uint256 sid = uint256(PoolId.unwrap(id));
        require(hook.settingsOf(id).curator == s.curator, "KitPool: the pool is not open under the kit's curator");
        require(hook.totalSupply(sid) == p.shares, "KitPool: the pool does not hold the first deposit's shares");
        require(hook.balanceOf(receiver, sid) == p.shares - PoolMath.LOCKED_SHARES, "KitPool: the depositor's shares");
        Store.Book memory b = hook.bookOf(id);
        require(b.lower == p.lower && b.upper == p.upper, "KitPool: the range is not the planned one");
        IPoolManager manager = IPoolManager(address(hook.poolManager()));
        uint128 mine = StateLibrary.getPositionLiquidity(
            manager, id, keccak256(abi.encodePacked(address(hook), b.lower, b.upper, bytes32(0)))
        );
        require(mine >= p.shares, "KitPool: the range does not hold the first deposit");
        (, int24 tick,,) = StateLibrary.getSlot0(manager, id);
        int256 gap = int256(tick) - TickMath.getTickAtSqrtPrice(sqrtRef);
        if (gap < 0) gap = -gap;
        require(gap <= int256(uint256(baseFee(k, s) / 50)), "KitPool: the pool's price is beyond the move gap of Chainlink's");
    }

    function _dec(int24 v) private pure returns (string memory) {
        uint256 u = uint256(int256(v < 0 ? -v : v));
        bytes memory out;
        do {
            out = abi.encodePacked(bytes1(uint8(48 + u % 10)), out);
            u /= 10;
        } while (u != 0);
        return v < 0 ? string.concat("-", string(out)) : string(out);
    }

    function _hex(address a) private pure returns (string memory) {
        bytes memory out = new bytes(42);
        out[0] = "0";
        out[1] = "x";
        for (uint256 i; i < 20; ++i) {
            uint8 v = uint8(uint160(a) >> (8 * (19 - i)));
            out[2 + 2 * i] = bytes1(v / 16 < 10 ? 48 + v / 16 : 87 + v / 16);
            out[3 + 2 * i] = bytes1(v % 16 < 10 ? 48 + v % 16 : 87 + v % 16);
        }
        return string(out);
    }
}
