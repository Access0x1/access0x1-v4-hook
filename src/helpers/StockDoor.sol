// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";
import {SafeCast} from "@uniswap/v4-core/src/libraries/SafeCast.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Mandate} from "../Mandate.sol";
import {IMandate} from "../interfaces/IMandate.sol";
import {Store} from "../libraries/Store.sol";
import {Range} from "../libraries/Range.sol";

/// @title StockDoor
/// @notice One transaction in, for a holder who wants to provide liquidity in a Mandate pool of a stock token and a
///         dollar token: with both tokens (`join`), or with ONE of them (`joinOne`). A helper around the hook: no owner,
///         no state, and it holds nothing between calls. The shares always belong to the user, never to this
///         contract, and the user leaves straight through the hook's own `exit`, which pays in kind to any address
///         and needs no token approval.
/// @dev It adds no power: JOIN is the hook's own. A JOIN needs a live Chainlink price, so while a stock's market is
///      closed and its feed is stale the hook refuses it (`NoPrice`); leaving needs no price. It has no exit of its
///      own (F2 A4): moving the user's shares to itself would count as shares leaving the owner and cancel every
///      standing order the user signed. The one-sided join's swap is made HERE, through the pool like any router;
///      the hook never swaps for anyone (plan 02 section F3).
contract StockDoor is IUnlockCallback {
    using SafeERC20 for IERC20;

    Mandate public immutable hook;
    IPoolManager public immutable manager;

    /// @dev One part in a million of the shares is left unbought, so the hook's rounding up never asks for more than
    ///      the door holds; that part comes back to the caller with the rest.
    uint256 private constant MARGIN = 1e6;

    /// @notice Less arrived than was sent: a token that keeps a fee on transfer is refused.
    error ShortArrival();
    /// @notice The one-sided join would give fewer shares than the caller named.
    error TooFewShares();
    /// @notice The pool has no shares yet: its first deposit is made with both tokens, through the hook.
    error Empty();
    /// @notice A pool of native ETH: this door takes two ERC-20 tokens only.
    error NotForNative();
    /// @notice Only the PoolManager calls back.
    error NotManager();

    constructor(Mandate hook_) {
        hook = hook_;
        manager = hook_.poolManager();
    }

    /// @notice Join `key`'s pool for `shares`, paying at most `max0` and `max1` (currency0 and currency1 of the
    ///         pool; one of them is the stock token). The shares go to `to`; what is not needed comes straight back
    ///         to the caller. `to` is the caller on a direct call, and the person on a call routed by a helper.
    /// @return paid0 what the shares cost in currency0
    /// @return paid1 what the shares cost in currency1
    function join(PoolKey calldata key, uint256 shares, uint256 max0, uint256 max1, address to, uint256 deadline)
        external
        returns (uint256 paid0, uint256 paid1)
    {
        IERC20 token0 = IERC20(Currency.unwrap(key.currency0));
        IERC20 token1 = IERC20(Currency.unwrap(key.currency1));
        _pull(token0, max0);
        _pull(token1, max1);
        _allow(token0, max0);
        _allow(token1, max1);
        (paid0, paid1) = hook.join(key, shares, max0, max1, to, deadline);
        _back(token0, max0 - paid0);
        _back(token1, max1 - paid1);
    }

    /// @notice The one-sided join: pay `amountIn` of ONE token (currency0 if `payIn0`), and get shares of `key`'s pool.
    ///         The door swaps the part of it that the pool's mix needs in the other token through the pool itself,
    ///         joins with what it then holds, and sends back what the join did not use, in kind.
    /// @dev Two guards bound a price pushed against the caller: `minShares`, and the hook's own rule that refuses a
    ///      JOIN when the pool's price is further than offsetMax from Chainlink's (F2 A3).
    ///      The shares go to `to`, the rest back to the caller (a helper that routes a person's payment here forwards it).
    /// @return shares the shares `to` now holds from this join
    /// @return back0 currency0 sent back
    /// @return back1 currency1 sent back
    function joinOne(PoolKey calldata key, bool payIn0, uint256 amountIn, uint256 minShares, address to, uint256 deadline)
        external
        returns (uint256 shares, uint256 back0, uint256 back1)
    {
        if (block.timestamp > deadline) revert IMandate.Expired();
        if (key.currency0.isAddressZero()) revert NotForNative();
        PoolId id = key.toId();
        uint256 shareId = uint256(PoolId.unwrap(id));
        if (hook.totalSupply(shareId) == 0) revert Empty();

        _pull(IERC20(Currency.unwrap(payIn0 ? key.currency0 : key.currency1)), amountIn);
        // 1 swap the part the pool's mix needs in the other token (plan 02 F3, step 2)
        (uint256 held0, uint256 held1) = _swapPart(key, id, payIn0, amountIn);
        // 2 count what the swap earned and the curator's fee before pricing the shares
        hook.settle(key);
        // 3 the shares the two balances buy at the pool's price now
        shares = _sharesFor(id, shareId, held0, held1);
        if (shares == 0 || shares < minShares) revert TooFewShares();
        (back0, back1) = _joinWith(key, shares, held0, held1, to, deadline);
    }

    function _swapPart(PoolKey calldata key, PoolId id, bool payIn0, uint256 amountIn)
        private
        returns (uint256 held0, uint256 held1)
    {
        (held0, held1) = payIn0 ? (amountIn, uint256(0)) : (uint256(0), amountIn);
        uint256 swapIn = _part(id, payIn0, amountIn);
        if (swapIn == 0) return (held0, held1);
        (uint256 paid, uint256 got) = abi.decode(manager.unlock(abi.encode(key, payIn0, swapIn)), (uint256, uint256));
        (held0, held1) = payIn0 ? (held0 - paid, got) : (got, held1 - paid);
    }

    /// @dev The fewer of what each balance buys. Each balance first gives up what the hook's rounding up can add (two
    ///      wei and one unit of the range's liquidity), then one part in a million and one share more are left unbought.
    function _sharesFor(PoolId id, uint256 shareId, uint256 held0, uint256 held1) private view returns (uint256 shares) {
        Mix memory m = _mix(id);
        uint256 supply = hook.totalSupply(shareId);
        shares = type(uint256).max;
        if (m.total0 != 0) shares = FullMath.mulDiv(_less(held0, m.total0, m.range), supply, m.total0);
        if (m.total1 != 0) {
            uint256 by1 = FullMath.mulDiv(_less(held1, m.total1, m.range), supply, m.total1);
            if (by1 < shares) shares = by1;
        }
        if (shares == type(uint256).max) return 0;
        shares = shares > shares / MARGIN + 1 ? shares - shares / MARGIN - 1 : 0;
    }

    function _less(uint256 held, uint256 total, uint128 range) private pure returns (uint256) {
        uint256 pad = 2 + (range == 0 ? 0 : total / range + 1);
        return held > pad ? held - pad : 0;
    }

    function _joinWith(PoolKey calldata key, uint256 shares, uint256 held0, uint256 held1, address to, uint256 deadline)
        private
        returns (uint256 back0, uint256 back1)
    {
        IERC20 token0 = IERC20(Currency.unwrap(key.currency0));
        IERC20 token1 = IERC20(Currency.unwrap(key.currency1));
        _allow(token0, held0);
        _allow(token1, held1);
        (uint256 paid0, uint256 paid1) = hook.join(key, shares, held0, held1, to, deadline);
        back0 = held0 - paid0;
        back1 = held1 - paid1;
        _back(token0, back0);
        _back(token1, back1);
    }

    /// @notice The PoolManager's call back for the one-sided join's swap: exact input, settled and taken here.
    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        if (msg.sender != address(manager)) revert NotManager();
        (PoolKey memory key, bool zeroForOne, uint256 amountIn) = abi.decode(data, (PoolKey, bool, uint256));
        BalanceDelta delta = manager.swap(
            key,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -SafeCast.toInt256(amountIn),
                sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            ""
        );
        (Currency sold, Currency bought) = zeroForOne ? (key.currency0, key.currency1) : (key.currency1, key.currency0);
        uint256 paid = uint256(uint128(-(zeroForOne ? delta.amount0() : delta.amount1())));
        uint256 got = uint256(uint128(zeroForOne ? delta.amount1() : delta.amount0()));
        manager.sync(sold);
        IERC20(Currency.unwrap(sold)).safeTransfer(address(manager), paid);
        manager.settle();
        if (got != 0) manager.take(bought, address(this), got);
        return abi.encode(paid, got);
    }

    /// @dev The pool's mix and price, read once.
    struct Mix {
        uint160 sqrtP;
        int24 lower;
        int24 upper;
        uint128 range;
        uint128 active;
        uint24 lpFee;
        uint256 idle0;
        uint256 idle1;
        uint256 total0;
        uint256 total1;
    }

    /// @dev The part to swap so that what is left matches the pool's mix AFTER the swap (plan 02 F3, step 2). The swap
    ///      moves the price, and a narrow range's mix moves with it, so the part is found by halving: 20 steps over
    ///      [0, amountIn], each priced with the pool's active liquidity and the LP fee in slot0 (no tick crossed, and a
    ///      fee the hook sets per swap is not seen: what that misses comes back to the caller with the rest).
    function _part(PoolId id, bool payIn0, uint256 amountIn) private view returns (uint256) {
        Mix memory m = _mix(id);
        if (m.total0 + m.total1 == 0 || m.active == 0) return 0;
        uint256 low = 0;
        uint256 high = amountIn;
        for (uint256 i; i < 20; ++i) {
            uint256 mid = (low + high + 1) / 2;
            if (_short(m, payIn0, amountIn, mid)) high = mid - 1;
            else low = mid;
        }
        return low;
    }

    /// @dev True when, after swapping `swapIn`, the token paid in is short of the pool's mix (so `swapIn` is too much).
    function _short(Mix memory m, bool payIn0, uint256 amountIn, uint256 swapIn) private pure returns (bool) {
        uint256 afterFee = swapIn - FullMath.mulDivRoundingUp(swapIn, m.lpFee, 1e6);
        uint160 next = SqrtPriceMath.getNextSqrtPriceFromInput(m.sqrtP, m.active, afterFee, payIn0);
        uint256 got = payIn0
            ? SqrtPriceMath.getAmount1Delta(next, m.sqrtP, m.active, false)
            : SqrtPriceMath.getAmount0Delta(m.sqrtP, next, m.active, false);
        (uint256 t0, uint256 t1) = Range.amountsAt(next, m.lower, m.upper, m.range);
        t0 += m.idle0;
        t1 += m.idle1;
        uint256 kept = amountIn - swapIn;
        // paying token0: short when kept0 / got1 < t0 / t1, that is kept0 < got1 * t0 / t1
        if (payIn0) return t1 == 0 ? kept == 0 && t0 != 0 : kept < FullMath.mulDiv(got, t0, t1);
        return t0 == 0 ? kept == 0 && t1 != 0 : kept < FullMath.mulDiv(got, t1, t0);
    }

    /// @dev What the pool's shares hold: the range at the pool's own price, plus idle.
    function _mix(PoolId id) private view returns (Mix memory m) {
        Store.Book memory book = hook.bookOf(id);
        (m.sqrtP,,, m.lpFee) = StateLibrary.getSlot0(manager, id);
        (m.lower, m.upper, m.idle0, m.idle1) = (book.lower, book.upper, book.idle0, book.idle1);
        m.range = StateLibrary.getPositionLiquidity(
            manager, id, keccak256(abi.encodePacked(address(hook), book.lower, book.upper, bytes32(0)))
        );
        m.active = StateLibrary.getLiquidity(manager, id);
        (m.total0, m.total1) = Range.amountsAt(m.sqrtP, m.lower, m.upper, m.range);
        m.total0 += m.idle0;
        m.total1 += m.idle1;
    }

    function _pull(IERC20 token, uint256 amount) private {
        if (amount == 0) return;
        uint256 before = token.balanceOf(address(this));
        token.safeTransferFrom(msg.sender, address(this), amount);
        if (token.balanceOf(address(this)) - before != amount) revert ShortArrival();
    }

    function _allow(IERC20 token, uint256 amount) private {
        if (amount != 0) token.forceApprove(address(hook), amount);
    }

    function _back(IERC20 token, uint256 amount) private {
        token.forceApprove(address(hook), 0);
        if (amount != 0) token.safeTransfer(msg.sender, amount);
    }
}
