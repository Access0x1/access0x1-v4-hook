// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Mandate} from "../Mandate.sol";
import {IMandate} from "../interfaces/IMandate.sol";
import {Store} from "../libraries/Store.sol";
import {Compass} from "../libraries/Compass.sol";
import {Range} from "../libraries/Range.sol";
import {PoolMath} from "../libraries/PoolMath.sol";
import {StockGate} from "./StockGate.sol";

/// @title StockStarter
/// @notice The first deposit of a stock's Mandate pool from ONE coin: the stock itself, USDG, or any other coin the gate
///         lists with routes to both. In one transaction this contract swaps what the opening range needs THROUGH THE GATE
///         (its pinned routes, each refused under Chainlink's price less the gate's band), opens the stock/USDG pool at
///         Chainlink's price and makes its first deposit for the holder. What is not needed comes back. A pool is never
///         left open and empty: open and deposit are one call.
/// @dev No owner, no setting, nothing held between calls. Every pool it opens has the same shape, fixed here: the kit's
///      stock pools (script/RobinhoodChain.s.sol poolSettings, SPACING 60, WIDTH 1200, a changing fee), with this
///      contract as the curator and a curator's fee of 0: the curator role gives it nothing, and since it signs nothing
///      (no ERC-1271) a pool's width stays the opening one while the pool keeps moving with Chainlink by the hook's own
///      rule. The swap-fee share's lists are fixed at deployment. Anyone may open such a key first with themselves as
///      curator; then `start` reverts `AlreadyOpen` and costs the holder only gas.
contract StockStarter {
    using SafeERC20 for IERC20;

    int24 public constant SPACING = 60; // the kit's stock pools (and the live hookless stock/USDG pools)
    int24 public constant WIDTH = 1200; // about 6% each side of Chainlink's price
    uint256 private constant Q96 = 1 << 96;

    Mandate public immutable hook;
    StockGate public immutable gate;
    Currency public immutable usdg;
    uint16 public immutable shareBps;
    address[] private _shareTo;
    uint16[] private _shareBps;
    bool private transient _busy; // one start at a time: no call back into `start` while one runs

    /// @notice One stock pool started: `holder` holds `shares` of it.
    event Started(PoolId indexed id, address indexed holder, Currency stock, Currency tokenIn, uint256 amountIn, uint256 shares);

    error ShortArrival();
    error NoPrice();
    error NothingIn();
    error SameCoin();
    error TooSmall();
    error TooFewShares();
    error Busy();
    error NativeIn();

    constructor(Mandate hook_, StockGate gate_, Currency usdg_, uint16 shareBps_, address[] memory to, uint16[] memory bps) {
        hook = hook_;
        gate = gate_;
        usdg = usdg_;
        shareBps = shareBps_;
        _shareTo = to;
        _shareBps = bps;
    }

    /// @notice The swap-fee share's lists every pool this contract opens carries (fixed for ever).
    function lists() external view returns (address[] memory to, uint16[] memory bps) {
        return (_shareTo, _shareBps);
    }

    /// @notice The key of `stock`'s pool against USDG that `start` opens.
    function keyOf(Currency stock) public view returns (PoolKey memory key) {
        if (stock == usdg) revert SameCoin();
        (Currency c0, Currency c1) = stock < usdg ? (stock, usdg) : (usdg, stock);
        key = PoolKey(c0, c1, LPFeeLibrary.DYNAMIC_FEE_FLAG, SPACING, IHooks(address(hook)));
    }

    /// @notice The settings every pool this contract opens carries (the kit's stock pools; curator this, its fee 0).
    function settings() public view returns (Store.Settings memory s) {
        s.curator = address(this);
        s.feeCapBps = 0;
        s.vestPeriod = 1 days;
        s.maxAge = 90_000; // USDG prints once a day; a stock's own limit is the gate's
        s.source = address(gate);
        s.widthMin = 600;
        s.widthMax = 6000;
        s.offsetMax = 120;
        s.capacity = 1e30;
        s.feeBase = 3000;
        s.feeCap = 10_000;
        s.gapSlope = 10;
        s.moveSlope = 20;
        s.flow = 1;
        s.receipts = 1;
        s.standing = 1;
        s.shareBps = shareBps;
    }

    /// @notice Start `stock`'s pool with `amountIn` of `tokenIn` (the stock, USDG, or another ERC-20 the gate lists with a
    ///         route to each): each side's part is swapped through the gate, the pool is opened at Chainlink's price, and
    ///         its first deposit is made for `to`. The rest comes back to the caller in kind.
    /// @return id the pool
    /// @return shares the shares `to` holds (the first deposit's, less the 1,000 the hook locks for ever)
    function start(Currency stock, Currency tokenIn, uint256 amountIn, uint256 minShares, address to, uint256 deadline)
        external
        returns (PoolId id, uint256 shares)
    {
        if (_busy) revert Busy();
        _busy = true;
        if (block.timestamp > deadline) revert IMandate.Expired();
        if (amountIn == 0) revert NothingIn();
        if (tokenIn.isAddressZero()) revert NativeIn();
        Run memory r;
        r.key = keyOf(stock);
        r.stockIs0 = r.key.currency0 == stock;
        (r.sqrtRef,) = gate.price(r.key.currency0, r.key.currency1);
        if (r.sqrtRef == 0) revert NoPrice();
        (r.lower, r.upper) = Compass.centre(TickMath.getTickAtSqrtPrice(r.sqrtRef), WIDTH, SPACING);
        IERC20 t0 = IERC20(Currency.unwrap(r.key.currency0));
        IERC20 t1 = IERC20(Currency.unwrap(r.key.currency1));
        r.before0 = t0.balanceOf(address(this));
        r.before1 = t1.balanceOf(address(this));

        _fill(r, stock, tokenIn, amountIn, deadline);

        // 2 open at Chainlink's price, then 3 the first deposit, sized by the coin that runs out first
        id = hook.openWith(r.key, settings(), WIDTH, Store.Lists(new address[](0), new uint16[](0), _shareTo, _shareBps));
        shares = _deposit(r, t0, t1, to, deadline);
        if (shares < minShares) revert TooFewShares();
        emit Started(id, to, stock, tokenIn, amountIn, shares);
        _busy = false;
    }

    /// @dev Pull `amountIn` of `tokenIn` and turn it into the two sides the range needs, each through the gate.
    function _fill(Run memory r, Currency stock, Currency tokenIn, uint256 amountIn, uint256 deadline) private {
        IERC20 inT = IERC20(Currency.unwrap(tokenIn));
        uint256 beforeIn = inT.balanceOf(address(this));
        inT.safeTransferFrom(msg.sender, address(this), amountIn);
        if (inT.balanceOf(address(this)) - beforeIn != amountIn) revert ShortArrival();
        // each side's share of the range's worth, swapped through the gate's pinned routes at Chainlink's price
        uint256 toUsdg = _part(r.sqrtRef, r.lower, r.upper, r.stockIs0, amountIn);
        uint256 heldStock = _swap(tokenIn, stock, amountIn - toUsdg, deadline);
        uint256 heldUsdg = _swap(tokenIn, usdg, toUsdg, deadline);
        (r.held0, r.held1) = r.stockIs0 ? (heldStock, heldUsdg) : (heldUsdg, heldStock);
        // a third coin is spent whole: nothing of it stays here
        if (!(tokenIn == stock) && !(tokenIn == usdg) && inT.balanceOf(address(this)) != beforeIn) revert ShortArrival();
    }

    /// @dev `amount` of `tokenIn` as `tokenOut`: kept as it is when they are the same coin, else swapped through the gate.
    function _swap(Currency tokenIn, Currency tokenOut, uint256 amount, uint256 deadline) private returns (uint256) {
        if (tokenIn == tokenOut || amount == 0) return amount;
        IERC20 t = IERC20(Currency.unwrap(tokenIn));
        t.forceApprove(address(gate), amount);
        uint256 got = gate.swap(tokenIn, tokenOut, amount, 0, address(this), deadline);
        t.forceApprove(address(gate), 0);
        return got;
    }

    /// @dev One start's numbers, kept in memory (the stack holds too few).
    struct Run {
        PoolKey key;
        bool stockIs0;
        uint160 sqrtRef;
        int24 lower;
        int24 upper;
        uint256 before0;
        uint256 before1;
        uint256 held0;
        uint256 held1;
    }

    /// @dev The first deposit for `to`, then everything left back to the caller; nothing of this call stays here (a coin
    ///      someone sent here before is counted out, so it can neither pay for nor stop a call).
    function _deposit(Run memory r, IERC20 t0, IERC20 t1, address to, uint256 deadline) private returns (uint256 shares) {
        uint256 total = _shares(r.sqrtRef, r.lower, r.upper, r.held0, r.held1);
        t0.forceApprove(address(hook), r.held0);
        t1.forceApprove(address(hook), r.held1);
        (uint256 paid0, uint256 paid1) = hook.join(r.key, total, r.held0, r.held1, to, deadline);
        t0.forceApprove(address(hook), 0);
        t1.forceApprove(address(hook), 0);
        if (r.held0 > paid0) t0.safeTransfer(msg.sender, r.held0 - paid0);
        if (r.held1 > paid1) t1.safeTransfer(msg.sender, r.held1 - paid1);
        if (t0.balanceOf(address(this)) != r.before0 || t1.balanceOf(address(this)) != r.before1) revert ShortArrival();
        shares = total - PoolMath.LOCKED_SHARES;
    }

    /// @dev The stock to swap: amountIn x (the USDG side's worth) / (both sides' worth), for the range centred on
    ///      Chainlink's price, priced at that price. The swap's fee and the gate's band leave the USDG side a little
    ///      short, so the deposit is sized by USDG and a little stock comes back.
    function _part(uint160 sqrtRef, int24 lower, int24 upper, bool stockIs0, uint256 amountIn)
        private
        pure
        returns (uint256)
    {
        (uint256 t0, uint256 t1) = Range.amountsAt(sqrtRef, lower, upper, 1e24);
        // each side's worth in coin1 (token1 per token0 = sqrtRef^2 / 2^192)
        uint256 v0 = FullMath.mulDiv(FullMath.mulDiv(t0, sqrtRef, Q96), sqrtRef, Q96);
        uint256 vU = stockIs0 ? t1 : v0;
        return FullMath.mulDiv(amountIn, vU, v0 + t1);
    }

    /// @dev The first deposit's shares as the hook makes them (one per unit of liquidity in the range centred on
    ///      Chainlink's price), 99% of what the coins pay for so the hook's rounding up fits under them; refused when the
    ///      pool would hold under the hook's dust floor of a coin.
    function _shares(uint160 sqrtRef, int24 lower, int24 upper, uint256 held0, uint256 held1)
        private
        pure
        returns (uint256 total)
    {
        uint160 a = TickMath.getSqrtPriceAtTick(lower);
        uint160 b = TickMath.getSqrtPriceAtTick(upper);
        uint128 liq = LiquidityAmounts.getLiquidityForAmounts(sqrtRef, a, b, held0, held1);
        total = uint256(liq) * 99 / 100;
        if (total <= PoolMath.LOCKED_SHARES * 100) revert TooSmall();
        (uint256 h0, uint256 h1) = Range.amountsAt(sqrtRef, lower, upper, uint128(total));
        if (h0 < PoolMath.MIN_HOLD || h1 < PoolMath.MIN_HOLD) revert TooSmall();
    }
}
