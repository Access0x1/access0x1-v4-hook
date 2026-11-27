// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Script} from "forge-std/Script.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {Store} from "../../src/libraries/Store.sol";
import {IAggregator} from "../../src/price/ChainlinkSource.sol";

/// What every Unichain Sepolia (1301) stage shares: the chain's addresses, the pool's coins, settings and seed. Kept apart from
/// script/UnichainSepoliaPool.s.sol, whose kit() carries the hook's creation code and with it the hook's linked libraries, so a stage
/// that creates no hook (script/UnichainSepoliaPot.s.sol) never makes forge send those libraries again.
abstract contract UnichainSepoliaBase is Script {
    IPoolManager internal constant MANAGER = IPoolManager(0x00B036B58a818B1BC34d502D3fE730Db729e62AC); // Uniswap v4, Unichain Sepolia
    address internal constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;
    IAggregator internal constant ETH_USD = IAggregator(0xd9c93081210dFc33326B2af4C2c11848095E6a9a); // "ETH / USD", 8 decimals
    // ETH / USD's own age limit (ChainlinkSource.addCoin): no heartbeat is stated in this repository for this feed (app/extend/live.ts
    // measured only gaps, 30 s to 19,171 s), so the pool's maxAge (2 days, settings() below) until it is measured on chain
    uint32 internal constant ETH_USD_AGE_LIMIT = 2 days;
    IAggregator internal constant USDC_USD = IAggregator(0x25DdD2fEd0d51fe79d292Da47dd9f10AbdB4b3EC); // "USDC / USD", 8 decimals
    // USDC / USD's own age limit: its heartbeat (86,400 s, app/extend/live.ts: updates every 86,402 s to 86,429 s) plus a tenth
    uint32 internal constant USDC_USD_LIMIT = 86_400 + 8640;
    uint160 internal constant MASK = 0x28C8;
    uint256 internal constant SOURCE_WAIT = 600; // testnet: 10 minutes before an added coin counts
    uint24 internal constant FEE = 500; // 0.05%, the hook's fee tier (chosen 2026-11-05)
    int24 internal constant SPACING = 20; // a new key (spacing 10 is the first ETH/USDC pool's): the widths below are multiples of it
    // the opening range: 2,000 ticks, about 10% each side of Chainlink's price, so Chainlink's price stays inside the range while the pool
    // drifts on a test network with nobody trading it back (script/nudge.sh moves it back only from inside; the first pool's range of 400
    // ticks was left behind on 2026-11-21, docs/ON-CHAIN.md)
    int24 internal constant WIDTH = 2000;
    uint256 internal constant LOCKED_SHARES = 1000; // the first join leaves these with the pool for ever

    function settings(address curator, address source) public pure returns (Store.Settings memory s) {
        s.curator = curator;
        s.feeCapBps = 2000; // the curator's share of fees, at most 20%
        s.vestPeriod = 30 days;
        s.maxAge = 2 days; // testnet feeds have long heartbeats; a shorter age would stop the pool most days
        s.source = source;
        s.widthMin = 200;
        s.widthMax = 2000;
        s.offsetMax = 60; // at least the spacing, and 2 x offsetMax under widthMin
        s.capacity = 1e30;
        // every other field stays 0: a fixed 0.05% fee, no receipts, no window, no router, no split, no plug-in, no gate
    }

    // ---- the public test pool: native ETH and Circle's testnet USDC, every setting on ----

    address internal constant USDC = 0x31d0220469e10c4E71834a79b1f276d740d3768F; // Circle's USDC on Unichain Sepolia, 6 decimals
    uint256 internal constant LIVE_SHARES = 2e12; // the seed: a first deposit gets one share per unit of liquidity (about 0.0024 ETH
    // and 4 USDC over 2,000 ticks)
    uint256 internal constant LIVE_MAX0 = 0.004 ether; // the most ETH the seed may spend; the hook sends the rest back
    uint256 internal constant LIVE_MAX1 = 6e6; // the most USDC the seed may spend (6 USDC)

    /// @notice The changing-fee curve and every switch the hook has, on the first pool's bounds, age and capacity.
    function liveSettings(address curator, address source, address registry, uint16 shareBps)
        public
        pure
        returns (Store.Settings memory s)
    {
        s = settings(curator, source);
        s.vestPeriod = 1 days; // the hook's minimum, so a curator's fee is seen within a day
        s.feeBase = 500; // 0.05% when the pool's price sits on Chainlink's
        s.feeCap = 10_000; // never above 1%
        s.gapSlope = 10; // + 0.001% per tick the swap leaves between the pool's price and Chainlink's
        s.moveSlope = 20; // + 0.002% per tick Chainlink moved in the block
        s.flow = 1; // the gap term is paid only by swaps that move the price AWAY from Chainlink's
        s.receipts = 1; // any payee, through any router
        s.standing = 1; // signed standing exits
        s.shareBps = shareBps; // this part of the swap fees goes to the share list, pulled with claimShare
        s.registry = registry; // the curator must stay listed, or the pool becomes close-only
    }

    function liveKey(address hook) public pure returns (PoolKey memory) {
        return
            PoolKey(
                Currency.wrap(address(0)), Currency.wrap(USDC), LPFeeLibrary.DYNAMIC_FEE_FLAG, SPACING, IHooks(hook)
            );
    }

}
