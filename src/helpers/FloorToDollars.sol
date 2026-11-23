// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Mandate} from "../Mandate.sol";

/// @notice NFTX's wrapped ETH, as far as this helper meets it: burn flETH, receive ETH.
interface IFlEth {
    function withdraw(uint256 amount) external;
}

/// @title FloorToDollars
/// @notice NFTX v4 trades each collection's floor token against flETH in its own v4 pool. A floor token has no Chainlink
///         feed, so it never gets a Mandate pool (Mandate's price is Chainlink only). This helper is the route between the
///         two: a holder of a floor token reaches dollars in one transaction, through a Mandate ETH pool, so that flow pays
///         Mandate's providers. No owner and nothing to set; it holds nothing between calls.
/// @dev One unlock of the PoolManager, two exact-input swaps and an unwrap between them:
///      1. exactly `amountIn` of the floor token for flETH in the floor pool (any v4 pool with flETH on one side and a
///         token on the other), every bit filled;
///      2. the flETH taken and withdrawn; the ETH that ARRIVED is what step 3 sells;
///      3. exactly that ETH for the dollar coin in a Mandate pool whose currency0 is native ETH, every bit filled;
///      4. the ETH and the floor token settled (the floor token pulled only from the caller, counted by the PoolManager's
///         own settle), the dollars taken to `to`.
///      `quote` runs steps 1 to 3 and reverts with the answer, so a quote is the execution's number (call it with
///      eth_call). The swaps carry empty hookData. It pays no rebate: HumanRebate's rebate is for its own one-pool swap,
///      and one unlock cannot hold another.
contract FloorToDollars is IUnlockCallback {
    using PoolIdLibrary for PoolKey;
    using SafeERC20 for IERC20;

    IPoolManager public immutable poolManager;
    /// @notice The hook whose pools are the dollar side of every route.
    Mandate public immutable hook;
    /// @notice The wrapped ETH the floor pools quote in, fixed at deploy (one per chain, from NFTX's address book).
    IFlEth public immutable flEth;

    bool private transient _entered;

    event Sold(
        PoolId indexed floorPool,
        PoolId indexed dollarPool,
        address indexed seller,
        address to,
        uint256 amountIn,
        uint256 eth,
        uint256 amountOut
    );

    error NoCode();
    error NotMandate();
    error NotEthPool();
    error NotFloorPool();
    error NoRecipient();
    error Nothing();
    error Expired();
    error Locked();
    error NotManager();
    error NotFlEth();
    error PartFilled();
    error ShortArrival();
    error Slippage();
    error NoQuote();
    /// @notice How `quote` carries its answer out of the unlock.
    error Quoted(uint256 amountOut, uint256 eth);

    modifier once() {
        if (_entered) revert Locked();
        _entered = true;
        _;
        _entered = false;
    }

    constructor(Mandate hook_, IFlEth flEth_) {
        if (address(hook_).code.length == 0 || address(flEth_).code.length == 0) revert NoCode();
        hook = hook_;
        poolManager = hook_.poolManager();
        flEth = flEth_;
    }

    /// @notice Sells exactly `amountIn` of a floor token for the dollar coin of a Mandate ETH pool, paid to `to`.
    /// @param floorPool a v4 pool with flETH on one side and the floor token on the other
    /// @param dollarPool a Mandate pool: native ETH as currency0, the dollar coin as currency1
    /// @param minOut the least `to` must receive, in the dollar coin's own units
    /// @return amountOut what `to` received
    /// @return eth the ETH the unwrap paid, sold in the Mandate pool
    function sell(
        PoolKey calldata floorPool,
        PoolKey calldata dollarPool,
        uint256 amountIn,
        uint256 minOut,
        address to,
        uint256 deadline
    ) external once returns (uint256 amountOut, uint256 eth) {
        if (block.timestamp > deadline) revert Expired();
        if (to == address(0)) revert NoRecipient();
        _check(floorPool, dollarPool, amountIn);
        (amountOut, eth) = abi.decode(
            poolManager.unlock(abi.encode(false, floorPool, dollarPool, amountIn, msg.sender, to)), (uint256, uint256)
        );
        if (amountOut < minOut) revert Slippage();
        emit Sold(floorPool.toId(), dollarPool.toId(), msg.sender, to, amountIn, eth, amountOut);
    }

    /// @notice What `sell` would pay for `amountIn` now, and the ETH between the two pools: the same swaps and the same
    ///         unwrap, all undone. Not a view (it unlocks the PoolManager); call it with eth_call.
    function quote(PoolKey calldata floorPool, PoolKey calldata dollarPool, uint256 amountIn)
        external
        once
        returns (uint256 amountOut, uint256 eth)
    {
        _check(floorPool, dollarPool, amountIn);
        try poolManager.unlock(abi.encode(true, floorPool, dollarPool, amountIn, address(0), address(0))) {
            revert NoQuote();
        } catch (bytes memory reason) {
            if (reason.length != 68 || bytes4(reason) != Quoted.selector) {
                assembly ("memory-safe") {
                    revert(add(reason, 32), mload(reason))
                }
            }
            assembly ("memory-safe") {
                amountOut := mload(add(reason, 36))
                eth := mload(add(reason, 68))
            }
        }
    }

    /// @dev The PoolManager's call back, only inside this contract's own `sell` or `quote`.
    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        if (msg.sender != address(poolManager)) revert NotManager();
        if (!_entered) revert Locked();
        (bool quoting, PoolKey memory floorPool, PoolKey memory dollarPool, uint256 amountIn, address payer, address to) =
            abi.decode(data, (bool, PoolKey, PoolKey, uint256, address, address));
        Currency wrapped = Currency.wrap(address(flEth));
        // the floor token is currency0 when flETH is currency1, so selling it is zero for one
        bool floorIsZero = floorPool.currency1 == wrapped;

        // 1. the floor token for flETH
        uint256 flOut = _swapExact(floorPool, floorIsZero, amountIn);
        // 2. the flETH to ETH, counted as it arrives
        poolManager.take(wrapped, address(this), flOut);
        uint256 before = address(this).balance;
        flEth.withdraw(flOut);
        uint256 eth = address(this).balance - before;
        if (eth == 0) revert Nothing();
        // 3. the ETH for dollars
        uint256 out = _swapExact(dollarPool, true, eth);
        if (quoting) revert Quoted(out, eth);

        // 4. pay what is owed, then take the dollars
        poolManager.sync(CurrencyLibrary.ADDRESS_ZERO);
        poolManager.settle{value: eth}();
        Currency floorToken = floorIsZero ? floorPool.currency0 : floorPool.currency1;
        poolManager.sync(floorToken);
        IERC20(Currency.unwrap(floorToken)).safeTransferFrom(payer, address(poolManager), amountIn);
        if (poolManager.settle() != amountIn) revert ShortArrival();
        if (out != 0) poolManager.take(dollarPool.currency1, to, out);
        return abi.encode(out, eth);
    }

    /// @notice ETH only from flETH, only while this contract is unwrapping inside its own `sell` or `quote`.
    receive() external payable {
        if (msg.sender != address(flEth) || !_entered) revert NotFlEth();
    }

    /// @dev Exact input, every bit of it filled (a pool that runs out first ends the swap short, which is refused), and
    ///      the output read from the caller's own delta (what a hook takes or adds is already in it).
    function _swapExact(PoolKey memory k, bool zeroForOne, uint256 amountIn) private returns (uint256 out) {
        BalanceDelta d = poolManager.swap(
            k,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -SafeCast.toInt256(amountIn),
                sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            ""
        );
        int128 paid = zeroForOne ? d.amount0() : d.amount1();
        int128 got = zeroForOne ? d.amount1() : d.amount0();
        if (SafeCast.toUint256(-int256(paid)) != amountIn) revert PartFilled();
        out = SafeCast.toUint256(int256(got));
    }

    /// @dev The two pools are the right shapes: the dollar pool is Mandate's with native ETH as currency0; the floor
    ///      pool has flETH on exactly one side and a token, not native ETH, on the other.
    function _check(PoolKey calldata floorPool, PoolKey calldata dollarPool, uint256 amountIn) private view {
        if (amountIn == 0) revert Nothing();
        if (address(dollarPool.hooks) != address(hook)) revert NotMandate();
        if (!dollarPool.currency0.isAddressZero()) revert NotEthPool();
        Currency wrapped = Currency.wrap(address(flEth));
        bool atZero = floorPool.currency0 == wrapped;
        if (atZero == (floorPool.currency1 == wrapped)) revert NotFloorPool();
        if ((atZero ? floorPool.currency1 : floorPool.currency0).isAddressZero()) revert NotFloorPool();
    }
}
