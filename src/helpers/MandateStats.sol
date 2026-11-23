// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {Mandate} from "../Mandate.sol";
import {IMandate} from "../interfaces/IMandate.sol";
import {Store} from "../libraries/Store.sol";
import {Range} from "../libraries/Range.sol";

/// @notice URC-3 (Final): how a v4 hook reports its TVL and immediately swappable liquidity.
interface IHookStats {
    function getReserves(PoolKey calldata key) external view returns (uint256 token0, uint256 token1);
    function getEffectiveLiquidity(PoolKey calldata key) external view returns (uint256 token0, uint256 token1);
    function hook() external view returns (address);
}

/// @title MandateStats
/// @notice The hook's URC-3 stats, from a separate contract: no owner, no state, nothing it can change. Deployed by the
///         hook's deployer, so by URC-3's default it is the canonical stats contract of the hook.
/// @dev ACCOUNTING BASIS (URC-3 asks for it). Direct token amounts, in currency0 and currency1 units, rounded down:
///      - reserves = the providers' range, valued at the POOL's own price, plus the pool's idle claims (ERC-6909 claims
///        on the PoolManager that the hook counts per pool in its book);
///      - effective liquidity = the range alone: idle claims are not in the AMM, so a swap cannot take them now.
///      NOT counted: the escrow of limit orders and waiting swaps, which belongs to each owner and not to the pool's
///      providers (no per-pool running total is kept, which would cost gas on every swap); and range fees not yet
///      collected, which every JOIN, EXIT and move collects into idle.
contract MandateStats is IHookStats {
    using PoolIdLibrary for PoolKey;

    Mandate public immutable mandate;
    IPoolManager public immutable manager;

    constructor(Mandate mandate_) {
        mandate = mandate_;
        manager = mandate_.poolManager();
    }

    /// @inheritdoc IHookStats
    function hook() external view returns (address) {
        return address(mandate);
    }

    /// @inheritdoc IHookStats
    function getReserves(PoolKey calldata key) external view returns (uint256 token0, uint256 token1) {
        Store.Book memory book;
        (book, token0, token1) = _range(key);
        token0 += book.idle0;
        token1 += book.idle1;
    }

    /// @inheritdoc IHookStats
    function getEffectiveLiquidity(PoolKey calldata key) external view returns (uint256 token0, uint256 token1) {
        (, token0, token1) = _range(key);
    }

    /// @dev The pool's book and what its range holds at the pool's price. A pool that is not the hook's reverts.
    function _range(PoolKey calldata key) private view returns (Store.Book memory book, uint256 a0, uint256 a1) {
        // the pool id hashes the hook's address too, so another hook's key never names an opened pool here
        PoolId id = key.toId();
        if (mandate.settingsOf(id).curator == address(0)) revert IMandate.UnknownPool();
        book = mandate.bookOf(id);
        // the PoolManager's key for the range: keccak256(owner, lower, upper, salt 0), as in Range.liquidity
        bytes32 position = keccak256(abi.encodePacked(address(mandate), book.lower, book.upper, bytes32(0)));
        uint128 liquidity = StateLibrary.getPositionLiquidity(manager, id, position);
        (uint160 sqrtPriceX96,,,) = StateLibrary.getSlot0(manager, id);
        (a0, a1) = Range.amountsAt(sqrtPriceX96, book.lower, book.upper, liquidity);
    }
}
