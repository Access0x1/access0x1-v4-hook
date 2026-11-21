// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Mandate} from "../Mandate.sol";
import {Store} from "../libraries/Store.sol";
import {IHuman} from "../interfaces/IHuman.sol";

/// @title HumanRebate
/// @notice The pot. A verified human who swaps through it on a Mandate pool gets part of the swap's fee back, paid
///         from what the pot holds for that pool, in the coin the swap spent.
///         The pot is filled from the owner's side of both of a pool's payout lists: it is named on the swap-fee share
///         list (the coins come with `collect`, which anyone may call) and on the curator split (pool shares, turned
///         into coins only by the Safe's `cashOut`). Nothing else fills it.
/// @dev rebate = what the swap spent x the pool's LOWEST fee x rate / (1,000,000 x 10,000), where
///      - the lowest fee is the pool's base fee (a changing-fee pool) or its fee (a fixed-fee pool): the hook never
///        charges a swap less (its curve is base + terms, held to a cap at or above the base, and the base when
///        Chainlink has no live price), and a part filled by a waiting swap pays half the fee;
///      - the rate is the Safe's, at most `MAX_RATE_BPS`, a tenth.
///      So a rebate is at most a fifth of the least a swap pays in fees, and a round trip always costs more than it
///      gives back. It is then held to what the caller may still take today in that coin and to what the pot holds.
///      Not a verified human, no terms for the pool, an empty pot, or a payment the coin refuses: the swap goes through
///      and nothing is paid back.
///      The Safe can never take coins out: it sets the terms, names the human check once, turns pool shares into coins
///      for the pot, and may `retire` a pool's pot, which donates it to that pool's providers.
contract HumanRebate is IUnlockCallback {
    using PoolIdLibrary for PoolKey;
    using SafeERC20 for IERC20;

    /// @notice The highest rate, in basis points of the lowest fee: a tenth.
    uint256 public constant MAX_RATE_BPS = 1_000;
    /// @notice The most gas the human check may use for one answer.
    uint256 public constant HUMAN_GAS = 100_000;
    uint256 private constant BPS = 10_000;
    uint256 private constant PIPS = 1_000_000;
    uint8 private constant SWAP = 1;
    uint8 private constant DONATE = 2;

    /// @notice The Safe's terms for one pool. All zero (the start): no rebate.
    /// @param rateBps the share of the lowest fee paid back, at most MAX_RATE_BPS
    /// @param cap0 the most one caller is paid back in currency0 in one day (UTC), in its own units
    /// @param cap1 the same in currency1
    struct Terms {
        uint16 rateBps;
        uint112 cap0;
        uint112 cap1;
    }

    /// @notice What the pot holds for one pool, in each currency.
    struct Pot {
        uint128 amount0;
        uint128 amount1;
    }

    /// @notice What one caller was paid back in one pool on `day`.
    struct Used {
        uint32 day;
        uint112 used0;
        uint112 used1;
    }

    IPoolManager public immutable poolManager;
    Mandate public immutable hook;
    address public immutable safe;
    /// @notice Who answers "is this a verified human". Zero until the Safe names it, once.
    IHuman public human;

    mapping(PoolId => Terms) public termsOf;
    mapping(PoolId => Pot) public potOf;
    mapping(address caller => mapping(PoolId => Used)) private _used;

    bool private transient _entered;

    event Swapped(PoolId indexed id, address indexed caller, bool zeroForOne, uint256 amountIn, uint256 amountOut);
    event Rebated(PoolId indexed id, address indexed caller, Currency indexed coin, uint256 amount);
    event RebateRefused(PoolId indexed id, address indexed caller, Currency indexed coin, uint256 amount);
    event Collected(PoolId indexed id, uint256 amount0, uint256 amount1);
    event CashedOut(PoolId indexed id, uint256 shares, uint256 amount0, uint256 amount1);
    event Retired(PoolId indexed id, uint256 amount0, uint256 amount1);
    event TermsSet(PoolId indexed id, uint16 rateBps, uint112 cap0, uint112 cap1);
    event HumanSet(address human);

    error NotSafe();
    error NotManager();
    error NotMandate();
    error Locked();
    error NoCode();
    error BadRate();
    error HumanAlreadySet();
    error BadValue();
    error Expired();
    error PartFilled();
    error ShortArrival();
    error Slippage();
    error NothingHeld();
    error Refused();

    modifier onlySafe() {
        if (msg.sender != safe) revert NotSafe();
        _;
    }

    modifier once() {
        if (_entered) revert Locked();
        _entered = true;
        _;
        _entered = false;
    }

    constructor(Mandate hook_, address safe_) {
        if (address(hook_).code.length == 0 || safe_ == address(0)) revert NoCode();
        hook = hook_;
        poolManager = hook_.poolManager();
        safe = safe_;
    }

    // ---- the swap ----

    /// @notice SWAP exactly `amountIn` through a Mandate pool, the output to the caller, then the caller's rebate if
    ///         the caller is a verified human. Native ETH in is the call's value, exactly.
    /// @return amountOut what the pool paid the caller
    /// @return rebate what the pot paid the caller back, in the coin spent (zero for no rebate)
    function swap(PoolKey calldata key, bool zeroForOne, uint256 amountIn, uint256 minOut, uint256 deadline)
        external
        payable
        once
        returns (uint256 amountOut, uint256 rebate)
    {
        if (address(key.hooks) != address(hook)) revert NotMandate();
        if (block.timestamp > deadline) revert Expired();
        Currency coinIn = zeroForOne ? key.currency0 : key.currency1;
        if (coinIn.isAddressZero() ? msg.value != amountIn : msg.value != 0) revert BadValue();
        amountOut = abi.decode(poolManager.unlock(abi.encode(SWAP, abi.encode(key, zeroForOne, amountIn, msg.sender))), (uint256));
        if (amountOut < minOut) revert Slippage();
        PoolId id = key.toId();
        emit Swapped(id, msg.sender, zeroForOne, amountIn, amountOut);
        rebate = _rebate(key, id, zeroForOne, amountIn, msg.sender, coinIn);
    }

    /// @notice What `swap` would pay `caller` back for spending `amountIn` now (the same reads, nothing written).
    function rebateOf(PoolKey calldata key, bool zeroForOne, uint256 amountIn, address caller)
        public
        view
        returns (uint256)
    {
        if (address(key.hooks) != address(hook)) return 0;
        PoolId id = key.toId();
        Terms memory t = termsOf[id];
        if (t.rateBps == 0) return 0;
        uint256 fee = lowestFee(key);
        if (fee == 0) return 0;
        uint256 amount = FullMath.mulDiv(amountIn, fee * t.rateBps, PIPS * BPS);
        if (amount == 0) return 0;
        Used memory u = _used[caller][id];
        uint256 used = u.day == _today() ? (zeroForOne ? u.used0 : u.used1) : 0;
        uint256 cap = zeroForOne ? t.cap0 : t.cap1;
        uint256 left = cap > used ? cap - used : 0;
        Pot memory p = potOf[id];
        uint256 held = zeroForOne ? p.amount0 : p.amount1;
        if (amount > left) amount = left;
        if (amount > held) amount = held;
        if (amount == 0 || !isHuman(caller)) return 0;
        return amount;
    }

    /// @notice The least fee, in pips, a swap on this pool ever pays: a changing-fee pool's base fee, a fixed-fee
    ///         pool's fee. Zero for a pool the hook does not know, or a changing-fee pool with no curve.
    function lowestFee(PoolKey calldata key) public view returns (uint24) {
        Store.Settings memory s = hook.settingsOf(key.toId());
        if (s.curator == address(0)) return 0;
        if (s.feeCap != 0) return s.feeBase;
        if (LPFeeLibrary.isDynamicFee(key.fee)) return 0;
        return key.fee;
    }

    /// @notice Is `account` a verified human, by the check the Safe named. The check's revert, its running out of
    ///         gas, or an answer in another shape counts as "no".
    function isHuman(address account) public view returns (bool) {
        address h = address(human);
        if (h == address(0)) return false;
        bytes memory input = abi.encodeCall(IHuman.isHuman, (account));
        uint256 gasCap = HUMAN_GAS;
        bool ok;
        uint256 word;
        assembly ("memory-safe") {
            ok := staticcall(gasCap, h, add(input, 0x20), mload(input), 0, 0)
            if ok {
                ok := eq(returndatasize(), 0x20)
                if ok {
                    returndatacopy(0, 0, 0x20)
                    word := mload(0)
                }
            }
        }
        return ok && word == 1;
    }

    /// @notice What `caller` was paid back today in `id`, in each currency.
    function usedToday(address caller, PoolId id) external view returns (uint256 used0, uint256 used1) {
        Used memory u = _used[caller][id];
        if (u.day != _today()) return (0, 0);
        return (u.used0, u.used1);
    }

    /// @dev Writes the books first, then pays; a payment the coin (or the caller) refuses puts the books back.
    function _rebate(PoolKey calldata key, PoolId id, bool zeroForOne, uint256 amountIn, address caller, Currency coin)
        private
        returns (uint256 amount)
    {
        amount = rebateOf(key, zeroForOne, amountIn, caller);
        if (amount == 0) return 0;
        Used memory before = _used[caller][id];
        Used storage u = _used[caller][id];
        uint32 today = _today();
        if (u.day != today) {
            u.day = today;
            u.used0 = 0;
            u.used1 = 0;
        }
        Pot storage p = potOf[id];
        // amount <= cap - used <= 2^112 and amount <= what the pot holds, so neither line can overflow or underflow
        if (zeroForOne) {
            u.used0 += uint112(amount);
            p.amount0 -= uint128(amount);
        } else {
            u.used1 += uint112(amount);
            p.amount1 -= uint128(amount);
        }
        if (_tryPay(coin, caller, amount)) {
            emit Rebated(id, caller, coin, amount);
            return amount;
        }
        _used[caller][id] = before;
        if (zeroForOne) p.amount0 += uint128(amount);
        else p.amount1 += uint128(amount);
        emit RebateRefused(id, caller, coin, amount);
        return 0;
    }

    function _tryPay(Currency coin, address to, uint256 amount) private returns (bool ok) {
        if (coin.isAddressZero()) {
            (ok,) = to.call{value: amount}("");
            return ok;
        }
        return IERC20(Currency.unwrap(coin)).trySafeTransfer(to, amount);
    }

    function _today() private view returns (uint32) {
        return uint32(block.timestamp / 1 days);
    }

    // ---- filling the pot ----

    /// @notice COLLECT: take what a pool's swap-fee share has credited the pot, into that pool's pot. Anyone may call.
    function collect(PoolKey calldata key) external once returns (uint256 amount0, uint256 amount1) {
        if (address(key.hooks) != address(hook)) revert NotMandate();
        uint256 before0 = _balance(key.currency0);
        uint256 before1 = _balance(key.currency1);
        hook.claimShare(key);
        (amount0, amount1) = _arrived(key, before0, before1);
        emit Collected(key.toId(), amount0, amount1);
    }

    /// @notice CASH OUT: the Safe turns `shares` of the pool shares the curator split paid the pot into that pool's
    ///         coins, kept in that pool's pot. It never moves a coin out of the pot.
    function cashOut(PoolKey calldata key, uint256 shares, uint256 min0, uint256 min1, uint256 deadline)
        external
        onlySafe
        once
        returns (uint256 amount0, uint256 amount1)
    {
        if (address(key.hooks) != address(hook)) revert NotMandate();
        uint256 before0 = _balance(key.currency0);
        uint256 before1 = _balance(key.currency1);
        hook.exit(key, shares, min0, min1, address(this), deadline);
        (amount0, amount1) = _arrived(key, before0, before1);
        emit CashedOut(key.toId(), shares, amount0, amount1);
    }

    /// @dev What arrived, measured, added to the pool's pot.
    function _arrived(PoolKey calldata key, uint256 before0, uint256 before1)
        private
        returns (uint256 amount0, uint256 amount1)
    {
        amount0 = _balance(key.currency0) - before0;
        amount1 = _balance(key.currency1) - before1;
        Pot storage p = potOf[key.toId()];
        p.amount0 = SafeCast.toUint128(p.amount0 + amount0);
        p.amount1 = SafeCast.toUint128(p.amount1 + amount1);
    }

    function _balance(Currency c) private view returns (uint256) {
        return c.isAddressZero() ? address(this).balance : IERC20(Currency.unwrap(c)).balanceOf(address(this));
    }

    // ---- the Safe ----

    /// @notice The Safe's terms for one pool: the rate (0 to a tenth of the lowest fee) and each coin's daily cap.
    function setTerms(PoolKey calldata key, uint16 rateBps, uint112 cap0, uint112 cap1) external onlySafe {
        if (address(key.hooks) != address(hook)) revert NotMandate();
        if (rateBps > MAX_RATE_BPS) revert BadRate();
        PoolId id = key.toId();
        termsOf[id] = Terms(rateBps, cap0, cap1);
        emit TermsSet(id, rateBps, cap0, cap1);
    }

    /// @notice The Safe names the human check, once. Until then nobody is paid back and the pot only fills.
    function setHuman(IHuman h) external onlySafe {
        if (address(human) != address(0)) revert HumanAlreadySet();
        if (address(h).code.length == 0) revert NoCode();
        human = h;
        emit HumanSet(address(h));
    }

    /// @notice RETIRE: the Safe gives everything the pot holds for a pool to that pool's providers (the PoolManager's
    ///         donate: the liquidity in range at that moment shares it). The Safe receives nothing.
    function retire(PoolKey calldata key) external onlySafe once returns (uint256 amount0, uint256 amount1) {
        if (address(key.hooks) != address(hook)) revert NotMandate();
        PoolId id = key.toId();
        Pot memory p = potOf[id];
        amount0 = p.amount0;
        amount1 = p.amount1;
        if (amount0 == 0 && amount1 == 0) revert NothingHeld();
        delete potOf[id];
        poolManager.unlock(abi.encode(DONATE, abi.encode(key, amount0, amount1)));
        emit Retired(id, amount0, amount1);
    }

    // ---- the PoolManager ----

    /// @notice The PoolManager's call back, only ever for this contract's own `swap` and `retire`.
    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        if (msg.sender != address(poolManager)) revert NotManager();
        (uint8 action, bytes memory args) = abi.decode(data, (uint8, bytes));
        if (action == SWAP) return _swapInside(args);
        (PoolKey memory key, uint256 amount0, uint256 amount1) = abi.decode(args, (PoolKey, uint256, uint256));
        poolManager.donate(key, amount0, amount1, "");
        if (amount0 != 0) _settle(key.currency0, amount0, address(this));
        if (amount1 != 0) _settle(key.currency1, amount1, address(this));
        return "";
    }

    /// @dev Exact input, every bit of it filled (a pool that runs out first ends the swap), paid by the caller
    ///      straight to the PoolManager, the output taken straight to the caller.
    function _swapInside(bytes memory args) private returns (bytes memory) {
        (PoolKey memory key, bool zeroForOne, uint256 amountIn, address caller) =
            abi.decode(args, (PoolKey, bool, uint256, address));
        BalanceDelta delta = poolManager.swap(
            key,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -SafeCast.toInt256(amountIn),
                sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            ""
        );
        uint256 paid = uint256(uint128(-(zeroForOne ? delta.amount0() : delta.amount1())));
        uint256 out = uint256(uint128(zeroForOne ? delta.amount1() : delta.amount0()));
        if (paid != amountIn) revert PartFilled();
        _settle(zeroForOne ? key.currency0 : key.currency1, amountIn, caller);
        if (out != 0) poolManager.take(zeroForOne ? key.currency1 : key.currency0, caller, out);
        return abi.encode(out);
    }

    /// @dev Pays the PoolManager `amount` of `c`: native ETH from this contract's balance (sync first), a token from
    ///      `from` (this contract or the caller who approved it), measured by the PoolManager's own settle.
    function _settle(Currency c, uint256 amount, address from) private {
        poolManager.sync(c);
        if (c.isAddressZero()) {
            poolManager.settle{value: amount}();
            return;
        }
        IERC20 token = IERC20(Currency.unwrap(c));
        if (from == address(this)) token.safeTransfer(address(poolManager), amount);
        else token.safeTransferFrom(from, address(poolManager), amount);
        if (poolManager.settle() != amount) revert ShortArrival();
    }

    /// @notice Native ETH comes only from the PoolManager (a share claimed, shares cashed out).
    receive() external payable {
        if (msg.sender != address(poolManager)) revert NotManager();
    }
}
