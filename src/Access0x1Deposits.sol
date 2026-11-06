// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {CurrencySettler} from "@openzeppelin/uniswap-hooks/src/utils/CurrencySettler.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {SafeCast} from "@uniswap/v4-core/src/libraries/SafeCast.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {IAllowanceTransfer} from "permit2/src/interfaces/IAllowanceTransfer.sol";
import {Access0x1V4Hook} from "./Access0x1V4Hook.sol";
import {Access0x1V4Lens} from "./Access0x1V4Lens.sol";

/// @title Access0x1Deposits
/// @notice What: the way into a pool that costs a person one signature. The hook itself takes an ERC-20 only after an
///         approval (two signatures); this contract takes it through a standing Permit2 allowance (set once, by a
///         signature carried in the first deposit), or through a plain approval for a contract or a wallet batch
///         (EIP-5792 / EIP-7702), buys the shares and hands them to `to`. It also pays with any token Uniswap swaps:
///         the input token is swapped on the v4 pools the caller names for exactly what the shares cost, then deposited.
///         Nothing stays here: every leftover goes back to the payer in the same call.
/// @dev Why a separate contract: the hook is 12 bytes under the size limit, and the hook's own path must stay the plain
///      one every integrator can read. This contract is immutable, holds no state and no role, and is not needed for
///      an exit: withdraw is always on the hook. A pool gated by a credential refuses this contract, as it refuses any
///      address without the credential: such pools take direct deposits. The plug-in of a pool hears the deposit as this
///      contract's and the shares' transfer to `to` right after, both in the same call.
///      That plug-in is code the pool's curator chose, and it runs while this contract holds the payer's change, so two
///      things keep the change safe: the three deposit calls cannot be re-entered (a re-entry would be refunded this
///      contract's whole balance), and the hook is approved for exactly the budget, during its one call, and for
///      nothing after (an approval left to a caller-named address would let it pull the change from inside that call).
contract Access0x1Deposits is IUnlockCallback, ReentrancyGuardTransient {
    using CurrencySettler for Currency;
    using CurrencyLibrary for Currency;
    using SafeERC20 for IERC20;
    using PoolIdLibrary for PoolKey;

    /// @notice How the ERC-20s reach this contract. Native ETH always comes as the call's value.
    enum Pay {
        Approval, // the payer approved this contract: a contract, or a wallet batch (approve + deposit, one signature)
        Permit2 // a standing Permit2 allowance for this contract; `Funds.permit` sets it in the same call when given
    }

    struct Funds {
        Pay pay;
        IAllowanceTransfer.PermitBatch permit; // read only when pay is Permit2 and details is not empty
        bytes signature;
    }

    IPoolManager public immutable poolManager;
    IAllowanceTransfer public immutable permit2;
    Access0x1V4Lens public immutable lens;
    /// @dev The ETH balance a stranger had left here before the current call began (a donation, never the payer's money).
    ///      Transient: set at the start of each deposit call, gone when the transaction ends.
    uint256 private transient _stray;
    /// @notice Access0x1's swap executor on this chain: the only contract `depositThrough` will call. It is fixed at
    ///         deployment, because a caller who could name any contract and any calldata would make this contract spend,
    ///         for them, every standing allowance anyone has given it (a standing Permit2 allowance is exactly that).
    address public immutable executor;

    error NotPoolManager();
    error NoRecipient();
    error NotALeg(Currency tokenIn);
    error ShortOutput(Currency token, uint256 got, uint256 needed);
    error AddressZero();
    error NotTheExecutor(address given);

    event Deposited(
        PoolId indexed id, address indexed payer, address indexed to, uint256 shares, uint256 amount0, uint256 amount1
    );

    constructor(IPoolManager manager, IAllowanceTransfer permit, Access0x1V4Lens lens_, address executor_) {
        if (
            address(manager) == address(0) || address(permit) == address(0) || address(lens_) == address(0)
                || executor_ == address(0)
        ) revert AddressZero();
        poolManager = manager;
        permit2 = permit;
        lens = lens_;
        executor = executor_;
    }

    /// @dev The hook's ETH refund and the PoolManager's native take land here, and leave in the same call.
    receive() external payable {}

    /// @notice What: buy `shares` of the pool with its own two tokens, paying at most max0 and max1, for `to`. Native
    ///         ETH is the call's value (that is its budget); an ERC-20 comes by `funds`. The leftover of each goes back.
    function deposit(
        Access0x1V4Hook hook,
        PoolKey calldata key,
        uint256 shares,
        uint256 max0,
        uint256 max1,
        address to,
        Funds calldata funds
    ) external payable nonReentrant returns (uint256 amount0, uint256 amount1) {
        _stray = address(this).balance - msg.value;
        _permit(funds);
        _pull(key.currency0, max0, funds.pay);
        _pull(key.currency1, max1, funds.pay);
        (amount0, amount1) = _buy(hook, key, shares, max0, max1, to);
        _refund(key.currency0);
        _refund(key.currency1);
    }

    /// @notice What: buy `shares` paying with `tokenIn`, any token Uniswap swaps: it is swapped on `leg0` (tokenIn with
    ///         the pool's currency0) and `leg1` (tokenIn with currency1), each for exactly the amount the shares cost
    ///         now, spending at most `maxIn`; a leg is skipped when tokenIn is that currency. The pool is checkpointed
    ///         first, so the cost is exact to the wei. The leftover of tokenIn goes back to the payer.
    function depositAny(
        Access0x1V4Hook hook,
        PoolKey calldata key,
        uint256 shares,
        Currency tokenIn,
        uint256 maxIn,
        PoolKey calldata leg0,
        PoolKey calldata leg1,
        address to,
        Funds calldata funds
    ) external payable nonReentrant returns (uint256 amount0, uint256 amount1) {
        _stray = address(this).balance - msg.value;
        _permit(funds);
        _pull(tokenIn, maxIn, funds.pay);
        hook.checkpoint(key);
        (uint256 need0, uint256 need1) = lens.cost(hook, key.toId(), shares);
        uint256 buy0 = tokenIn == key.currency0 ? 0 : need0;
        uint256 buy1 = tokenIn == key.currency1 ? 0 : need1;
        if (buy0 > 0 || buy1 > 0) poolManager.unlock(abi.encode(tokenIn, leg0, buy0, leg1, buy1));
        (amount0, amount1) = _buy(hook, key, shares, need0, need1, to);
        _refund(tokenIn);
        _refund(key.currency0);
        _refund(key.currency1);
    }

    /// @notice The hand-off to a swap executor: which token, how much at most, who swaps, and its two calls.
    struct Through {
        Currency tokenIn;
        uint256 maxIn;
        address swapper; // must be `executor`: any other address is refused
        bytes call0; // the executor's calldata that buys the pool's currency0 for this contract; empty = not needed
        bytes call1; // the same for currency1
    }

    /// @notice What: buy `shares` paying with any token, swapped by Access0x1's own swap executor (the same contract
    ///         ClickReserv and Colmado pay through: any token, any route Uniswap offers). The token is pulled, the
    ///         executor may spend at most `maxIn` of it, its two calls run, and what arrived must cover what the shares
    ///         cost after a checkpoint; the outputs are checked here, not trusted. The leftover goes back to the payer.
    /// @dev Why a calldata hand-off and not the executor's interface: the executor is a separate kit with its own
    ///      versions, so its calls arrive as bytes. Which contract receives them is not the caller's choice: it is the
    ///      `executor` set at deployment. This contract is the spender of every standing Permit2 allowance and plain
    ///      approval given to it, and the calls run as this contract; if the caller could name the target, one call to
    ///      Permit2 or to a token would move another person's tokens here and refund them to the caller.
    function depositThrough(
        Access0x1V4Hook hook,
        PoolKey calldata key,
        uint256 shares,
        Through calldata via,
        address to,
        Funds calldata funds
    ) external payable nonReentrant returns (uint256 amount0, uint256 amount1) {
        if (via.swapper != executor) revert NotTheExecutor(via.swapper);
        _stray = address(this).balance - msg.value;
        _permit(funds);
        _pull(via.tokenIn, via.maxIn, funds.pay);
        hook.checkpoint(key);
        (uint256 need0, uint256 need1) = lens.cost(hook, key.toId(), shares);
        _through(via, key, need0, need1);
        (amount0, amount1) = _buy(hook, key, shares, need0, need1, to);
        _refund(via.tokenIn);
        _refund(key.currency0);
        _refund(key.currency1);
    }

    /// @inheritdoc IUnlockCallback
    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        if (msg.sender != address(poolManager)) revert NotPoolManager();
        (Currency tokenIn, PoolKey memory leg0, uint256 buy0, PoolKey memory leg1, uint256 buy1) =
            abi.decode(data, (Currency, PoolKey, uint256, PoolKey, uint256));
        if (buy0 > 0) _buyExact(tokenIn, leg0, buy0);
        if (buy1 > 0) _buyExact(tokenIn, leg1, buy1);
        return "";
    }

    // ── internals ────────────────────────────────────────────────────────────────────────────

    /// @dev An exact-output swap on `leg`: `out` of the other currency, paid in tokenIn from this contract's balance.
    function _buyExact(Currency tokenIn, PoolKey memory leg, uint256 out) internal {
        bool zeroForOne = leg.currency0 == tokenIn;
        if (!zeroForOne && !(leg.currency1 == tokenIn)) revert NotALeg(tokenIn);
        Currency tokenOut = zeroForOne ? leg.currency1 : leg.currency0;
        BalanceDelta d = poolManager.swap(
            leg,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: SafeCast.toInt256(out),
                sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            ""
        );
        int128 got = zeroForOne ? d.amount1() : d.amount0();
        int128 paid = zeroForOne ? d.amount0() : d.amount1();
        uint256 received = got > 0 ? uint256(uint128(got)) : 0;
        if (received < out) revert ShortOutput(tokenOut, received, out);
        tokenIn.settle(poolManager, address(this), uint256(uint128(-paid)), false);
        tokenOut.take(poolManager, address(this), received, false);
    }

    /// @dev Allows the executor the budget, runs its calls, takes the allowance back.
    function _through(Through calldata via, PoolKey calldata key, uint256 need0, uint256 need1) internal {
        // The executor may spend what is left of the budget before each of its calls, and nothing after the last.
        bool erc20 = !via.tokenIn.isAddressZero();
        if (via.call0.length > 0) {
            if (erc20) IERC20(Currency.unwrap(via.tokenIn)).forceApprove(via.swapper, via.tokenIn.balanceOfSelf());
            _swapThrough(via.swapper, via.tokenIn, via.call0, key.currency0, need0);
        }
        if (via.call1.length > 0) {
            if (erc20) IERC20(Currency.unwrap(via.tokenIn)).forceApprove(via.swapper, via.tokenIn.balanceOfSelf());
            _swapThrough(via.swapper, via.tokenIn, via.call1, key.currency1, need1);
        }
        if (erc20) IERC20(Currency.unwrap(via.tokenIn)).forceApprove(via.swapper, 0);
    }

    /// @dev One executor call, paid in native value only when tokenIn is ETH; the output must cover `need`.
    function _swapThrough(address swapper, Currency tokenIn, bytes calldata data, Currency out, uint256 need) internal {
        uint256 before = out.balanceOfSelf();
        _call(swapper, tokenIn.isAddressZero() ? address(this).balance : 0, data);
        if (out.balanceOfSelf() - before < need) revert ShortOutput(out, out.balanceOfSelf() - before, need);
    }

    function _call(address target, uint256 value, bytes calldata data) internal {
        (bool ok, bytes memory ret) = target.call{value: value}(data);
        if (!ok) {
            assembly ("memory-safe") {
                revert(add(ret, 0x20), mload(ret))
            }
        }
    }

    /// @dev Buys the shares from the hook with what this contract holds, and hands every share it received to `to`.
    function _buy(Access0x1V4Hook hook, PoolKey calldata key, uint256 shares, uint256 max0, uint256 max1, address to)
        internal
        returns (uint256 amount0, uint256 amount1)
    {
        if (to == address(0)) revert NoRecipient();
        uint256 value;
        if (key.currency0.isAddressZero()) value = max0;
        else IERC20(Currency.unwrap(key.currency0)).forceApprove(address(hook), max0);
        IERC20(Currency.unwrap(key.currency1)).forceApprove(address(hook), max1);
        (amount0, amount1) = hook.deposit{value: value}(key, shares, max0, max1);
        // Nothing stays approved: the hook is a caller's choice, and this contract holds other balances in later calls.
        if (!key.currency0.isAddressZero()) IERC20(Currency.unwrap(key.currency0)).forceApprove(address(hook), 0);
        IERC20(Currency.unwrap(key.currency1)).forceApprove(address(hook), 0);
        uint256 sid = uint256(PoolId.unwrap(key.toId()));
        // The first deposit of a pool leaves MIN_SHARES locked in the hook, so what arrived is what is handed on.
        hook.transfer(to, sid, hook.balanceOf(address(this), sid));
        emit Deposited(key.toId(), msg.sender, to, shares, amount0, amount1);
    }

    function _permit(Funds calldata funds) internal {
        if (funds.pay == Pay.Permit2 && funds.permit.details.length > 0) {
            // Anyone who sees the signature may submit it first, which only sets the same allowance and spends its nonce.
            // That must not make the payer's own call revert, so a refusal here is not final: the pull below decides, and
            // it reverts unless the allowance is there.
            try permit2.permit(msg.sender, funds.permit, funds.signature) {} catch {}
        }
    }

    function _pull(Currency c, uint256 amount, Pay pay) internal {
        if (c.isAddressZero() || amount == 0) return;
        if (pay == Pay.Approval) IERC20(Currency.unwrap(c)).safeTransferFrom(msg.sender, address(this), amount);
        else permit2.transferFrom(msg.sender, address(this), SafeCast.toUint160(amount), Currency.unwrap(c));
    }

    /// @dev Sends the payer what this call left of `c`. For native ETH that is what is above `_stray`, the balance a stranger
    ///      had left here before the call: a donation must not decide whether a payer that cannot take ETH back may deposit.
    function _refund(Currency c) internal {
        uint256 bal = c.balanceOfSelf();
        if (c.isAddressZero()) {
            uint256 stray = _stray;
            bal = bal > stray ? bal - stray : 0;
        }
        if (bal > 0) c.transfer(msg.sender, bal);
    }
}
