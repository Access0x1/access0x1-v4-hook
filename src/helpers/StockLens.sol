// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {Mandate} from "../Mandate.sol";
import {Store} from "../libraries/Store.sol";
import {Range} from "../libraries/Range.sol";
import {StockGate, IChainlinkFeed} from "./StockGate.sol";

/// @notice The reads the lens makes on a Robinhood Chain stock token (its verified "Stock" code).
interface IStockReads {
    function oraclePaused() external view returns (bool);
    function paused() external view returns (bool);
    function uiMultiplier() external view returns (uint256);
    function newUIMultiplier() external view returns (uint256);
    function effectiveAt() external view returns (uint256);
}

/// @title StockLens
/// @notice Read-only: what a holder of a Mandate stock pool should see before acting. For a coin: whether StockGate
///         lists it, its feed's last answer and how old it is against the coin's print limit, the issuer's oracle pause
///         and token pause, and the ERC-8056 multiplier (how many underlying shares one token stands for) with any
///         change that is scheduled and its date. For a holder's position: the two token amounts an exit would pay at
///         the pool's price now, and each stock amount in underlying shares.
/// @dev No state, no owner, nothing to approve, and nothing the hook or the gate depends on: an app calls it, or reads
///      the same facts itself. Every read on a token is a capped staticcall; a read that fails shows as zero or false
///      and never reverts the view.
contract StockLens {
    /// @notice The gas a token read may use, the same cap StockGate gives its own.
    uint256 public constant READ_GAS = 40_000;
    uint256 private constant ONE = 1e18;
    uint256 private constant WORD = 32;

    StockGate public immutable gate;
    Mandate public immutable hook;
    IPoolManager public immutable manager;

    struct CoinView {
        bool listed; // StockGate has a feed for it
        bool stock; // StockGate reads its pause and multiplier-change reads at every price
        address feed;
        uint8 feedDecimals;
        uint256 usd; // the feed's last answer (0: none, or not positive)
        uint256 printAge; // seconds since that answer
        uint256 maxPrint; // the coin's print limit (0: none): past it the gate gives no price
        bool oraclePaused; // the issuer paused the token's oracle (a corporate action): no price
        bool tokenPaused; // the issuer paused the token itself: an exit that pays it reverts until it is lifted
        uint256 multiplier; // underlying shares per token, 18 decimals (0: not answered)
        uint256 newMultiplier; // the multiplier from `effectiveAt` on
        uint256 effectiveAt; // when the last scheduled change applies, or applied (0: never scheduled)
        bool changePending; // `effectiveAt` is still ahead
    }

    struct Position {
        uint256 shares;
        uint256 supply;
        uint256 amount0; // what an exit of all `shares` pays at the pool's price now, before fees not yet collected
        uint256 amount1;
        uint256 underlying0; // amount0 in underlying shares when currency0 is a stock (0 otherwise)
        uint256 underlying1;
        bool priced; // StockGate has a price for the pair now (it says nothing of the pool's own maxAge)
        CoinView coin0;
        CoinView coin1;
    }

    constructor(StockGate gate_) {
        gate = gate_;
        hook = gate_.hook();
        manager = gate_.manager();
    }

    /// @notice What the gate and the token itself say about one coin.
    function coin(Currency c) public view returns (CoinView memory v) {
        (IChainlinkFeed feed, uint8 feedDecimals,, bool stock,, uint32 maxPrint) = gate.coins(c);
        if (address(feed) != address(0)) {
            v.listed = true;
            v.stock = stock;
            v.feed = address(feed);
            v.feedDecimals = feedDecimals;
            v.maxPrint = maxPrint;
            try feed.latestRoundData() returns (uint80, int256 answer, uint256, uint256 updatedAt, uint80) {
                if (answer > 0) v.usd = uint256(answer);
                if (updatedAt != 0 && updatedAt <= block.timestamp) v.printAge = block.timestamp - updatedAt;
            } catch {}
        }
        if (c.isAddressZero()) return v;
        address token = Currency.unwrap(c);
        v.oraclePaused = _read(token, IStockReads.oraclePaused.selector) != 0;
        v.tokenPaused = _read(token, IStockReads.paused.selector) != 0;
        v.multiplier = _read(token, IStockReads.uiMultiplier.selector);
        v.newMultiplier = _read(token, IStockReads.newUIMultiplier.selector);
        v.effectiveAt = _read(token, IStockReads.effectiveAt.selector);
        v.changePending = v.effectiveAt > block.timestamp;
    }

    /// @notice A holder's position in `key`'s pool: the shares, what they would pay out now, and the coins' state.
    function position(PoolKey calldata key, address holder) external view returns (Position memory p) {
        PoolId id = key.toId();
        uint256 shareId = uint256(PoolId.unwrap(id));
        p.shares = hook.balanceOf(holder, shareId);
        p.supply = hook.totalSupply(shareId);
        p.coin0 = coin(key.currency0);
        p.coin1 = coin(key.currency1);
        (uint160 gatePrice,) = gate.price(key.currency0, key.currency1);
        p.priced = gatePrice != 0;
        if (p.shares == 0 || p.supply == 0) return p;

        Store.Book memory book = hook.bookOf(id);
        (uint160 sqrtP,,,) = StateLibrary.getSlot0(manager, id);
        uint128 range = StateLibrary.getPositionLiquidity(
            manager, id, keccak256(abi.encodePacked(address(hook), book.lower, book.upper, bytes32(0)))
        );
        // the holder's slice of the range and of idle, each rounded down, as the hook's own exit pays it
        uint128 slice = SafeCast.toUint128(FullMath.mulDiv(range, p.shares, p.supply));
        (p.amount0, p.amount1) = Range.amountsAt(sqrtP, book.lower, book.upper, slice);
        p.amount0 += FullMath.mulDiv(book.idle0, p.shares, p.supply);
        p.amount1 += FullMath.mulDiv(book.idle1, p.shares, p.supply);
        if (p.coin0.stock) p.underlying0 = FullMath.mulDiv(p.amount0, p.coin0.multiplier, ONE);
        if (p.coin1.stock) p.underlying1 = FullMath.mulDiv(p.amount1, p.coin1.multiplier, ONE);
    }

    /// @dev One word from the token under the gas cap, copied into scratch space only (a huge answer costs no memory);
    ///      a revert or an answer shorter than a word is zero.
    function _read(address token, bytes4 selector) private view returns (uint256 word) {
        uint256 gasCap = READ_GAS;
        bool done;
        uint256 size;
        assembly ("memory-safe") {
            mstore(0x00, selector)
            done := staticcall(gasCap, token, 0x00, 0x04, 0x00, 0x20)
            size := returndatasize()
            word := mload(0x00)
        }
        if (!done || size < WORD) word = 0;
    }
}
