// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Mandate} from "../Mandate.sol";
import {IMandate} from "../interfaces/IMandate.sol";

/// @title StockShelf
/// @notice For a holder of ONE token (a stock, and no dollars): put it in a Mandate pool as a ladder of limit orders,
///         one per tick spacing, in one call, without selling any of it first. Each rung is liquidity in the pool: it
///         earns the pool's swap fee while the price is inside it, and when a swap carries the price across it the hook
///         turns it into the other token at prices inside that one spacing. It needs no Chainlink price, so it works
///         while a stock's market is closed.
/// @dev A helper around the hook's `placeFor`: no owner, no state, and it holds nothing after a call. Every order is the
///      PERSON'S on the hook's own ledger, never this contract's: only the person can cancel one (`cancel` on the hook),
///      and fees and proceeds are paid by the hook to the person. `takeAll` only asks the hook to pay the person.
contract StockShelf {
    using SafeERC20 for IERC20;

    /// @notice The most rungs one call places.
    uint256 public constant MAX_RUNGS = 32;

    Mandate public immutable hook;

    event Shelved(
        address indexed person, PoolId indexed id, bool zeroForOne, int24 firstTick, uint256 rungs, uint256 amountPerRung, uint256 spent
    );

    error NotMandatePool();
    error NotForNative();
    /// @notice No rungs, more than MAX_RUNGS, or nothing per rung.
    error BadShelf();
    /// @notice Less arrived than was sent: a token that keeps a fee on transfer is refused.
    error ShortArrival();
    /// @notice `ticks` and `epochs` differ in length.
    error BadList();

    constructor(Mandate hook_) {
        hook = hook_;
    }

    /// @notice Place `rungs` orders of `amountPerRung` each, selling currency0 (`zeroForOne`) upward from `firstTick`,
    ///         or currency1 downward from it, one tick spacing apart. Every order belongs to the caller. What the
    ///         orders did not cost (rounding) comes straight back.
    /// @dev `firstTick` must be on the pool's tick grid and on the far side of the price (the hook refuses it
    ///      otherwise: `BadOrder`), so every rung is the one token only.
    /// @return spent what the orders cost, of the token sold
    function shelve(PoolKey calldata key, bool zeroForOne, int24 firstTick, uint256 rungs, uint256 amountPerRung, uint256 deadline)
        external
        returns (uint256 spent)
    {
        if (block.timestamp > deadline) revert IMandate.Expired();
        if (address(key.hooks) != address(hook)) revert NotMandatePool();
        if (key.currency0.isAddressZero()) revert NotForNative();
        if (rungs == 0 || rungs > MAX_RUNGS || amountPerRung == 0) revert BadShelf();
        IERC20 token = IERC20(Currency.unwrap(zeroForOne ? key.currency0 : key.currency1));
        uint256 total = rungs * amountPerRung;
        uint256 before = token.balanceOf(address(this));
        token.safeTransferFrom(msg.sender, address(this), total);
        if (token.balanceOf(address(this)) - before != total) revert ShortArrival();

        token.forceApprove(address(hook), total);
        _place(key, zeroForOne, firstTick, rungs, amountPerRung);
        token.forceApprove(address(hook), 0);
        uint256 rest = token.balanceOf(address(this)) - before;
        spent = total - rest;
        if (rest != 0) token.safeTransfer(msg.sender, rest);
        emit Shelved(msg.sender, key.toId(), zeroForOne, firstTick, rungs, amountPerRung, spent);
    }

    /// @dev One order per rung, each the caller's own on the hook's ledger.
    function _place(PoolKey calldata key, bool zeroForOne, int24 firstTick, uint256 rungs, uint256 amountPerRung) private {
        for (uint256 i; i < rungs; ++i) {
            // forge-lint: disable-next-line(unsafe-typecast)
            int24 step = int24(int256(i)) * key.tickSpacing; // i is at most MAX_RUNGS
            int24 tick = zeroForOne ? firstTick + step : firstTick - step;
            hook.placeFor(key, tick, zeroForOne, _liquidity(tick, key.tickSpacing, zeroForOne, amountPerRung), msg.sender);
        }
    }

    /// @notice Ask the hook to pay `owner` the proceeds of their filled orders at `ticks` (each with its `epoch`, from
    ///         its OrderPlaced event). Anyone may call; the hook pays the owner and nobody else. An order that is not
    ///         filled reverts the call (`NoOrder`).
    function takeAll(PoolKey calldata key, bool zeroForOne, int24[] calldata ticks, uint256[] calldata epochs, address owner)
        external
    {
        if (ticks.length != epochs.length) revert BadList();
        for (uint256 i; i < ticks.length; ++i) {
            hook.takeFor(key, ticks[i], zeroForOne, epochs[i], owner);
        }
    }

    /// @dev The most liquidity `amount` of the one token buys in the spacing at `tick`, rounded down, so the order
    ///      never costs more than `amount`.
    function _liquidity(int24 tick, int24 spacing, bool zeroForOne, uint256 amount) private pure returns (uint128) {
        uint160 a = TickMath.getSqrtPriceAtTick(tick);
        uint160 b = TickMath.getSqrtPriceAtTick(tick + spacing);
        return zeroForOne
            ? LiquidityAmounts.getLiquidityForAmount0(a, b, amount)
            : LiquidityAmounts.getLiquidityForAmount1(a, b, amount);
    }
}
