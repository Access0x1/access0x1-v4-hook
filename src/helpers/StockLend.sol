// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Mandate} from "../Mandate.sol";
import {Store} from "../libraries/Store.sol";
import {Range} from "../libraries/Range.sol";
import {StockGate} from "./StockGate.sol";

/// @title StockLend
/// @notice Bring a stock, keep it, and earn Uniswap fees on it. A holder brings Stock Tokens; this contract lends USDG
///         against them from its lenders' pot and puts the stock and the borrowed USDG together into the stock's
///         Mandate pool (a Uniswap v4 pool). The pool's shares are held here for the holder. The borrowed USDG is a
///         debt and the USDG half of the position, so the two cancel: the holder stays long the stock and earns the
///         pool's swap fees, without selling. Exiting exits the shares, repays the debt and pays the rest to the holder.
///
///         Why each part is here, for Uniswap:
///         - It brings stock that would sit idle in wallets into Uniswap v4 as liquidity, both sides at once, so the
///           stock/USDG pair gets deeper and Uniswap's router sends more swaps to it.
///         - Lenders' USDG becomes the dollar side of those pools instead of sitting outside Uniswap. A lender may bring
///           any coin the gate lists (ETH, a stock, syrupUSDG): it is swapped into USDG through the gate's pinned
///           Uniswap routes (a Mandate pool on the way fills first), so money held elsewhere is brought into Uniswap.
///         - A tenth of the interest is minted as lend shares to `feeTo` (a LenderPot): nine tenths of it to the owners,
///           one tenth streamed to the verified humans (World ID) who stake their lend shares there.
///         - Positions are valued at Chainlink's price, with the amounts worked out AT Chainlink's price too, never at
///           the pool's: pushing the pool's price either way leaves what a position is worth, what it may borrow and
///           when it may be closed where they were, so nobody gains by moving a Uniswap pool.
///         - Shares are plain Mandate shares: an exit through the hook needs no price and is never blocked.
///
/// @dev No owner, no pause, no setting that changes after deployment. Lenders hold lend shares of the pot; the pot's
///      assets are its cash plus what is lent (with interest). Interest accrues per second at a rate that rises with
///      how much of the pot is lent. A position whose debt passes LIQ_BPS of its value can be closed by anyone who repays
///      the whole debt: they take shares worth the debt plus BONUS_BPS, and the holder gets every other share. A position
///      under water (worth less than its debt plus the bonus) is closed for what its shares are worth less the bonus: the
///      closer takes every share and the pot writes the rest of the debt off at once, a loss its lenders share.
contract StockLend is ERC20 {
    using SafeERC20 for IERC20;
    using StateLibrary for IPoolManager;

    uint256 public constant BPS = 10_000;
    uint256 public constant WAD = 1e18;
    uint256 public constant YEAR = 365 days;
    /// @notice Virtual lend shares and assets: the first lender cannot be priced out by a gift to the pot.
    uint256 public constant VIRTUAL = 1e6;
    uint256 private constant Q96 = 1 << 96;

    Mandate public immutable hook;
    IPoolManager public immutable manager;
    StockGate public immutable gate;
    Currency public immutable usdg;
    /// @notice A new position may borrow at most this share of its value, in basis points.
    uint256 public immutable openBps;
    /// @notice Past this share of its value, a position may be closed by anyone, in basis points.
    uint256 public immutable liqBps;
    /// @notice What a closer takes beyond the debt, in basis points of the debt.
    uint256 public immutable bonusBps;
    /// @notice Yearly interest with nothing lent, and the rise to it when all of the pot is lent, in basis points.
    uint256 public immutable baseRateBps;
    uint256 public immutable slopeBps;
    /// @notice The oldest a Chainlink price may be, in seconds, to open or close a position.
    uint256 public immutable maxAge;
    /// @notice The share of the interest minted as lend shares to `feeTo`, in basis points.
    uint256 public immutable feeBps;
    /// @notice Where the interest's fee goes as lend shares: a LenderPot (owners, and verified humans who stake).
    address public immutable feeTo;

    struct Position {
        address holder;
        uint256 shares; // Mandate shares held here for the holder
        uint256 scaledDebt; // the debt divided by the interest index when it was taken
        PoolKey key;
    }

    // ---- the pot ----
    uint256 public cash; // USDG held for lenders and not lent
    uint256 public totalScaledDebt;
    uint256 public index = WAD; // what one scaled unit of debt is worth now
    uint256 public lastAccrual;

    // ---- the positions ----
    uint256 public nextId = 1;
    mapping(uint256 => Position) internal _positions;

    bool private transient _busy;

    event Lent(address indexed lender, uint256 amount, uint256 shares);
    event Withdrawn(address indexed lender, uint256 amount, uint256 shares);
    event LentWith(address indexed lender, Currency tokenIn, uint256 amountIn, uint256 usdgIn);
    event Fee(uint256 interest, uint256 shares);
    event Brought(uint256 indexed id, address indexed holder, PoolId indexed pool, uint256 stockIn, uint256 borrowed, uint256 shares);
    event Repaid(uint256 indexed id, address indexed payer, uint256 amount);
    event Left(uint256 indexed id, address indexed holder, uint256 stockOut, uint256 usdgOut, uint256 repaid);
    event Closed(uint256 indexed id, address indexed closer, uint256 repaid, uint256 sharesTaken, uint256 sharesBack);
    event WrittenOff(uint256 indexed id, uint256 debt);

    error Busy();
    error BadSettings();
    error NothingIn();
    error NotHolder();
    error NoPosition();
    error NotUsdgPool();
    error NoPrice();
    error TooMuchDebt();
    error NotLiquidatable();
    error TooFewShares();
    error ShortCash();
    error Expired();

    modifier once() {
        if (_busy) revert Busy();
        _busy = true;
        _;
        _busy = false;
    }

    constructor(
        StockGate gate_,
        Currency usdg_,
        uint256 openBps_,
        uint256 liqBps_,
        uint256 bonusBps_,
        uint256 baseRateBps_,
        uint256 slopeBps_,
        uint256 maxAge_,
        uint256 feeBps_,
        address feeTo_
    ) ERC20("Mandate stock lending", "mLEND") {
        // a closer must always be able to repay from the shares: liq + bonus stays under the whole value
        if (openBps_ == 0 || openBps_ >= liqBps_ || liqBps_ * (BPS + bonusBps_) >= BPS * BPS) revert BadSettings();
        if (baseRateBps_ + slopeBps_ > BPS || maxAge_ == 0 || usdg_.isAddressZero()) revert BadSettings();
        if (feeBps_ > BPS / 2 || (feeBps_ != 0 && feeTo_ == address(0))) revert BadSettings();
        gate = gate_;
        hook = gate_.hook();
        manager = gate_.manager();
        usdg = usdg_;
        openBps = openBps_;
        liqBps = liqBps_;
        bonusBps = bonusBps_;
        baseRateBps = baseRateBps_;
        slopeBps = slopeBps_;
        maxAge = maxAge_;
        feeBps = feeBps_;
        feeTo = feeTo_;
        lastAccrual = block.timestamp;
    }

    // =========================================================================================================
    // The lenders' pot
    // =========================================================================================================

    /// @notice Put `amount` USDG in the pot for `to`, who gets lend shares worth it.
    function lend(uint256 amount, address to) external once returns (uint256 shares) {
        IERC20(Currency.unwrap(usdg)).safeTransferFrom(msg.sender, address(this), amount);
        shares = _lend(amount, to);
    }

    /// @notice Lend with any coin the gate lists (native ETH: address 0, sent as value): it is swapped into USDG through
    ///         the gate's pinned Uniswap route, under Chainlink's price less the gate's band and at least `minUsdg`, and
    ///         what arrives is lent for `to`.
    function lendWith(Currency tokenIn, uint256 amountIn, uint256 minUsdg, address to, uint256 deadline)
        external
        payable
        once
        returns (uint256 shares)
    {
        if (amountIn == 0) revert NothingIn();
        uint256 got;
        if (tokenIn == usdg) {
            if (msg.value != 0) revert NothingIn();
            IERC20(Currency.unwrap(usdg)).safeTransferFrom(msg.sender, address(this), amountIn);
            got = amountIn;
        } else if (tokenIn.isAddressZero()) {
            if (msg.value != amountIn) revert NothingIn();
            got = gate.swap{value: amountIn}(tokenIn, usdg, amountIn, minUsdg, address(this), deadline);
        } else {
            if (msg.value != 0) revert NothingIn();
            IERC20 t = IERC20(Currency.unwrap(tokenIn));
            t.safeTransferFrom(msg.sender, address(this), amountIn);
            t.forceApprove(address(gate), amountIn);
            got = gate.swap(tokenIn, usdg, amountIn, minUsdg, address(this), deadline);
        }
        if (got < minUsdg) revert TooFewShares();
        shares = _lend(got, to);
        emit LentWith(to, tokenIn, amountIn, got);
    }

    function _lend(uint256 amount, address to) private returns (uint256 shares) {
        if (amount == 0) revert NothingIn();
        _accrue();
        shares = FullMath.mulDiv(amount, totalSupply() + VIRTUAL, totalAssets() + 1);
        if (shares == 0) revert NothingIn();
        cash += amount;
        _mint(to, shares);
        emit Lent(to, amount, shares);
    }

    /// @notice Burn `shares` of the caller's lend shares for their USDG, paid to `to`. Only cash not lent can be paid.
    function withdraw(uint256 shares, address to) external once returns (uint256 amount) {
        _accrue();
        amount = FullMath.mulDiv(shares, totalAssets() + 1, totalSupply() + VIRTUAL);
        if (amount == 0) revert NothingIn();
        if (amount > cash) revert ShortCash();
        _burn(msg.sender, shares);
        cash -= amount;
        IERC20(Currency.unwrap(usdg)).safeTransfer(to, amount);
        emit Withdrawn(msg.sender, amount, shares);
    }

    /// @notice Everything the pot is owed or holds: cash plus every debt with interest to now.
    function totalAssets() public view returns (uint256) {
        return cash + FullMath.mulDivRoundingUp(totalScaledDebt, _indexNow(), WAD);
    }

    /// @notice The yearly rate now, in basis points: the base plus the slope times the share of the pot that is lent.
    function rateBps() public view returns (uint256) {
        uint256 lent = FullMath.mulDivRoundingUp(totalScaledDebt, index, WAD);
        uint256 all = cash + lent;
        if (all == 0) return baseRateBps;
        return baseRateBps + FullMath.mulDiv(slopeBps, lent, all);
    }

    // =========================================================================================================
    // The holders' positions
    // =========================================================================================================

    /// @notice BRING: bring up to `stockIn` of the stock of `key`'s pool (a stock/USDG Mandate pool), borrow at most
    ///         `maxBorrow` USDG from the pot, and put both into the pool. What the pool does not take comes back.
    /// @return id the position's number
    function bring(PoolKey calldata key, uint256 stockIn, uint256 maxBorrow, uint256 minShares, uint256 deadline)
        external
        once
        returns (uint256 id)
    {
        if (block.timestamp > deadline) revert Expired();
        if (stockIn == 0) revert NothingIn();
        bool stockIs0 = _stockSide(key);
        _accrue();
        if (maxBorrow > cash) maxBorrow = cash;

        // shares the stock and the borrowing can pay for at the pool's price now, a tenth of a percent under
        uint256 shares = _sharesFor(key, stockIs0, stockIn, maxBorrow);
        if (shares == 0 || shares < minShares) revert TooFewShares();

        IERC20 stockToken = IERC20(Currency.unwrap(stockIs0 ? key.currency0 : key.currency1));
        stockToken.safeTransferFrom(msg.sender, address(this), stockIn);
        (uint256 stockPaid, uint256 borrowed) = _join(key, stockIs0, stockToken, shares, stockIn, maxBorrow, deadline);

        cash -= borrowed;
        uint256 scaled = FullMath.mulDivRoundingUp(borrowed, WAD, index);
        totalScaledDebt += scaled;
        id = nextId++;
        _positions[id] = Position(msg.sender, shares, scaled, key);

        // a new position may borrow at most openBps of its value at Chainlink's price
        if (borrowed * BPS > valueOf(id) * openBps) revert TooMuchDebt();
        if (stockIn > stockPaid) stockToken.safeTransfer(msg.sender, stockIn - stockPaid);
        emit Brought(id, msg.sender, key.toId(), stockPaid, borrowed, shares);
    }

    /// @notice Pay down `id`'s debt with `amount` USDG (anyone may; at most the debt is taken).
    function repay(uint256 id, uint256 amount) external once returns (uint256 paid) {
        Position storage p = _positions[id];
        if (p.holder == address(0)) revert NoPosition();
        _accrue();
        uint256 debt = debtOf(id);
        paid = amount > debt ? debt : amount;
        if (paid == 0) revert NothingIn();
        IERC20(Currency.unwrap(usdg)).safeTransferFrom(msg.sender, address(this), paid);
        _reduce(p, paid, debt);
        emit Repaid(id, msg.sender, paid);
    }

    /// @notice EXIT: exit the position's shares through the hook, repay the debt from the USDG that comes out (and
    ///         from the holder for any shortfall), and pay the stock and the rest of the USDG to the holder. Needs no
    ///         price, so a holder can always leave while the pool can exit.
    function exit(uint256 id, uint256 min0, uint256 min1, uint256 deadline)
        external
        once
        returns (uint256 stockOut, uint256 usdgOut)
    {
        Position memory p = _positions[id];
        if (p.holder == address(0)) revert NoPosition();
        if (p.holder != msg.sender) revert NotHolder();
        _accrue();
        uint256 debt = debtOf(id);
        bool stockIs0 = p.key.currency1 == usdg;
        (uint256 out0, uint256 out1) = hook.exit(p.key, p.shares, min0, min1, address(this), deadline);
        (stockOut, usdgOut) = stockIs0 ? (out0, out1) : (out1, out0);

        totalScaledDebt -= p.scaledDebt;
        delete _positions[id];
        IERC20 dollar = IERC20(Currency.unwrap(usdg));
        if (usdgOut >= debt) {
            usdgOut -= debt;
        } else {
            dollar.safeTransferFrom(msg.sender, address(this), debt - usdgOut);
            usdgOut = 0;
        }
        cash += debt;
        IERC20(Currency.unwrap(stockIs0 ? p.key.currency0 : p.key.currency1)).safeTransfer(msg.sender, stockOut);
        if (usdgOut != 0) dollar.safeTransfer(msg.sender, usdgOut);
        emit Left(id, msg.sender, stockOut, usdgOut, debt);
    }

    /// @notice CLOSE: when `id`'s debt is past liqBps of its value, anyone may repay the whole debt and take shares
    ///         worth the debt plus bonusBps at Chainlink's price. Every other share goes back to the holder. The shares
    ///         are plain Mandate shares: the closer exits them through the hook whenever they like. Under water, the
    ///         closer pays the shares' value less bonusBps, takes them all, and the rest of the debt is written off.
    /// @param maxPay the most USDG the closer will pay
    function liquidate(uint256 id, uint256 maxPay) external once returns (uint256 taken) {
        Position memory p = _positions[id];
        if (p.holder == address(0)) revert NoPosition();
        _accrue();
        uint256 debt = debtOf(id);
        uint256 value = valueOf(id);
        if (debt * BPS <= value * liqBps) revert NotLiquidatable();
        // under water (the shares are worth less than the debt plus the bonus): the closer pays what the shares are
        // worth less the bonus and takes them all, and the pot writes the rest of the debt off now, so lend shares
        // never carry a debt nobody will repay
        uint256 paid = FullMath.mulDiv(value, BPS, BPS + bonusBps);
        if (paid > debt) paid = debt;
        if (paid > maxPay) revert TooMuchDebt();

        IERC20(Currency.unwrap(usdg)).safeTransferFrom(msg.sender, address(this), paid);
        totalScaledDebt -= p.scaledDebt;
        cash += paid;
        delete _positions[id];

        taken = p.shares;
        if (paid == debt) {
            // value > 0 here (paid == debt > 0), and taken <= p.shares: paid == debt means debt <= value * BPS / (BPS + bonus)
            taken = FullMath.mulDiv(p.shares, debt * (BPS + bonusBps), value * BPS);
        } else {
            emit WrittenOff(id, debt - paid);
        }
        uint256 shareId = uint256(PoolId.unwrap(p.key.toId()));
        hook.transfer(msg.sender, shareId, taken);
        if (p.shares > taken) hook.transfer(p.holder, shareId, p.shares - taken);
        emit Closed(id, msg.sender, paid, taken, p.shares - taken);
    }

    // =========================================================================================================
    // Reads
    // =========================================================================================================

    function positionOf(uint256 id) external view returns (Position memory) {
        return _positions[id];
    }

    /// @notice What position `id` owes now, interest included (rounded up).
    function debtOf(uint256 id) public view returns (uint256) {
        return FullMath.mulDivRoundingUp(_positions[id].scaledDebt, _indexNow(), WAD);
    }

    /// @notice Position `id`'s value in USDG units: its slice of the hook's range and idle coins, the amounts worked out
    ///         at Chainlink's price (not the pool's), and the stock valued at Chainlink's price. Reverts `NoPrice` when
    ///         the gate has no live price for the pair.
    function valueOf(uint256 id) public view returns (uint256) {
        Position storage p = _positions[id];
        if (p.holder == address(0)) revert NoPosition();
        PoolKey memory key = p.key;
        (uint160 sqrtP, uint256 oldest) = gate.price(key.currency0, key.currency1);
        if (sqrtP == 0 || block.timestamp - oldest > maxAge) revert NoPrice();
        (uint256 a0, uint256 a1) = _slice(key, p.shares, sqrtP);
        // price = token1 per token0 = sqrtP^2 / 2^192
        if (key.currency1 == usdg) return a1 + FullMath.mulDiv(FullMath.mulDiv(a0, sqrtP, Q96), sqrtP, Q96);
        return a0 + FullMath.mulDiv(FullMath.mulDiv(a1, Q96, sqrtP), Q96, sqrtP);
    }

    // =========================================================================================================
    // Inside
    // =========================================================================================================

    function _stockSide(PoolKey calldata key) private view returns (bool stockIs0) {
        if (address(key.hooks) != address(hook)) revert NotUsdgPool();
        if (key.currency1 == usdg) stockIs0 = true;
        else if (!(key.currency0 == usdg)) revert NotUsdgPool();
        if ((stockIs0 ? key.currency0 : key.currency1).isAddressZero()) revert NotUsdgPool();
    }

    /// @dev The shares `stockIn` and `usdgIn` pay for at the pool's price now (what the hook's join charges), less a
    ///      tenth of a percent so the join's own rounding up stays inside both limits.
    function _sharesFor(PoolKey calldata key, bool stockIs0, uint256 stockIn, uint256 usdgIn)
        private
        view
        returns (uint256)
    {
        PoolId pid = key.toId();
        uint256 supply = hook.totalSupply(uint256(PoolId.unwrap(pid)));
        if (supply == 0) revert NotUsdgPool(); // a pool is started by StockStarter, not here
        Store.Book memory book = hook.bookOf(pid);
        (uint160 sqrtP,,,) = manager.getSlot0(pid);
        uint128 range = manager.getPositionLiquidity(
            pid, keccak256(abi.encodePacked(address(hook), book.lower, book.upper, bytes32(0)))
        );
        (uint256 all0, uint256 all1) = Range.amountsAt(sqrtP, book.lower, book.upper, range);
        all0 += book.idle0;
        all1 += book.idle1;
        (uint256 allStock, uint256 allUsdg) = stockIs0 ? (all0, all1) : (all1, all0);
        uint256 shares = type(uint256).max;
        if (allStock != 0) shares = FullMath.mulDiv(stockIn, supply, allStock);
        if (allUsdg != 0) {
            uint256 byUsdg = FullMath.mulDiv(usdgIn, supply, allUsdg);
            if (byUsdg < shares) shares = byUsdg;
        }
        if (shares == type(uint256).max) return 0;
        return shares * 999 / 1000;
    }

    /// @dev Join `key`'s pool for `shares`, paying from this contract at most `stockIn` stock and `maxBorrow` USDG.
    function _join(
        PoolKey calldata key,
        bool stockIs0,
        IERC20 stockToken,
        uint256 shares,
        uint256 stockIn,
        uint256 maxBorrow,
        uint256 deadline
    ) private returns (uint256 stockPaid, uint256 borrowed) {
        IERC20 dollar = IERC20(Currency.unwrap(usdg));
        stockToken.forceApprove(address(hook), stockIn);
        dollar.forceApprove(address(hook), maxBorrow);
        (uint256 paid0, uint256 paid1) = stockIs0
            ? hook.join(key, shares, stockIn, maxBorrow, address(this), deadline)
            : hook.join(key, shares, maxBorrow, stockIn, address(this), deadline);
        stockToken.forceApprove(address(hook), 0);
        dollar.forceApprove(address(hook), 0);
        (stockPaid, borrowed) = stockIs0 ? (paid0, paid1) : (paid1, paid0);
    }

    /// @dev The slice of the hook's range and idle coins that `shares` of `key`'s pool hold, at `sqrtP`.
    function _slice(PoolKey memory key, uint256 shares, uint160 sqrtP) private view returns (uint256 a0, uint256 a1) {
        PoolId pid = key.toId();
        uint256 supply = hook.totalSupply(uint256(PoolId.unwrap(pid)));
        Store.Book memory book = hook.bookOf(pid);
        uint128 range = manager.getPositionLiquidity(
            pid, keccak256(abi.encodePacked(address(hook), book.lower, book.upper, bytes32(0)))
        );
        uint128 part = SafeCast.toUint128(FullMath.mulDiv(range, shares, supply));
        (a0, a1) = Range.amountsAt(sqrtP, book.lower, book.upper, part);
        a0 += FullMath.mulDiv(book.idle0, shares, supply);
        a1 += FullMath.mulDiv(book.idle1, shares, supply);
    }

    function _reduce(Position storage p, uint256 paid, uint256 debt) private {
        // under the scaled debt when paid < debt: debt = ceil(scaledDebt * index / WAD) with index accrued to now
        uint256 scaledOff = paid == debt ? p.scaledDebt : FullMath.mulDiv(paid, WAD, index);
        p.scaledDebt -= scaledOff;
        totalScaledDebt -= scaledOff;
        cash += paid;
    }

    function _indexNow() private view returns (uint256) {
        uint256 dt = block.timestamp - lastAccrual;
        if (dt == 0 || totalScaledDebt == 0) return index;
        return index + FullMath.mulDiv(index, rateBps() * dt, BPS * YEAR);
    }

    function _accrue() private {
        uint256 before = index;
        uint256 next = _indexNow();
        lastAccrual = block.timestamp;
        if (next == before) return;
        index = next;
        if (feeBps == 0) return;
        // the interest this step, and the fee's part of it minted as lend shares worth exactly that part
        uint256 interest = FullMath.mulDiv(totalScaledDebt, next - before, WAD);
        uint256 fee = FullMath.mulDiv(interest, feeBps, BPS);
        if (fee == 0) return;
        // the assets hold this interest, and the fee is at most half of it (feeBps <= BPS / 2): assets > fee
        uint256 assets = totalAssets();
        uint256 shares = FullMath.mulDiv(fee, totalSupply() + VIRTUAL, assets - fee + 1);
        _mint(feeTo, shares);
        emit Fee(interest, shares);
    }
}
