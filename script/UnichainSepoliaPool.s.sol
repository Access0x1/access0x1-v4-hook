// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {Script, console2} from "forge-std/Script.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {Mandate} from "../src/Mandate.sol";
import {Store} from "../src/libraries/Store.sol";
import {ISources} from "../src/interfaces/IReferencePrice.sol";
import {ChainlinkSource, IAggregator} from "../src/price/ChainlinkSource.sol";
import {StrategyRegistry} from "../src/helpers/StrategyRegistry.sol";
import {MandateStats} from "../src/helpers/MandateStats.sol";

/// The Mandate hook and its pools on Unichain Sepolia (chain 1301), so the pages at access0x1.com/hook read real pools.
/// The price source makes an added coin wait SOURCE_WAIT seconds before it counts, so the deployment takes two stages:
///   kit()      the linked libraries, the price source (owned by the deployer), the hook at an address mined for 0x28C8, and the
///              pool's two coins on the source: native ETH and Circle's testnet USDC, with the real Chainlink feeds
///   ethUsdc()  the public test pool, ETH / USDC, every setting the hook has turned on, seeded; it names the registry and the stats
///              helper sent with the first ETH/USDC pool (nonces 209 and 210), which serve every pool of this hook
/// The first deployment of 2026-11-20 (hook 0xAd28...68c8, a pool of two demo coins) was built before the hook's changes of that night;
/// this script replaces it with a new address. What is on chain from it is named in uhi11 from-scratch/README.md, "What is what".
/// Run only through script/unichain-sepolia.sh (check, live, read). Nothing in this file holds a key or an address of the split.
contract UnichainSepoliaPool is Script {
    IPoolManager internal constant MANAGER = IPoolManager(0x00B036B58a818B1BC34d502D3fE730Db729e62AC); // Uniswap v4, Unichain Sepolia
    address internal constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;
    IAggregator internal constant ETH_USD = IAggregator(0xd9c93081210dFc33326B2af4C2c11848095E6a9a); // "ETH / USD", 8 decimals
    IAggregator internal constant USDC_USD = IAggregator(0x25DdD2fEd0d51fe79d292Da47dd9f10AbdB4b3EC); // "USDC / USD", 8 decimals
    uint160 internal constant MASK = 0x28C8;
    uint256 internal constant SOURCE_WAIT = 600; // testnet: 10 minutes before an added coin counts
    uint24 internal constant FEE = 500; // 0.05%, the hook's fee tier (decision 11-05)
    int24 internal constant SPACING = 20; // a new key (spacing 10 is the first ETH/USDC pool's): the widths below are multiples of it
    // the opening range: 2,000 ticks, about 10% each side of Chainlink's price, so Chainlink's price stays inside the range while the pool
    // drifts on a test network with nobody trading it back (script/nudge.sh moves it back only from inside; the first pool's range of 400
    // ticks was left behind on 2026-11-21, the-hook.md T35)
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

    function kit() external returns (Mandate hook, ChainlinkSource source) {
        require(block.chainid == 1301, "Unichain Sepolia only");
        require(
            address(MANAGER).code.length != 0 && CREATE2_DEPLOYER.code.length != 0,
            "PoolManager or CREATE2 deployer missing"
        );
        require(USDC.code.length != 0 && IERC20(USDC).decimals() == 6, "USDC is not Circle's 6-decimal coin here");
        vm.startBroadcast();
        source = new ChainlinkSource(msg.sender, SOURCE_WAIT, IAggregator(address(0)));
        bytes memory args = abi.encode(MANAGER, ISources(address(source)));
        (address expected, bytes32 salt) = HookMiner.find(CREATE2_DEPLOYER, MASK, type(Mandate).creationCode, args);
        (bool ok,) = CREATE2_DEPLOYER.call(abi.encodePacked(salt, type(Mandate).creationCode, args));
        require(ok && expected.code.length != 0, "the hook's constructor refused the address");
        hook = Mandate(expected);
        source.addCoin(Currency.wrap(address(0)), ETH_USD);
        source.addCoin(Currency.wrap(USDC), USDC_USD);
        vm.stopBroadcast();

        // read back: the address carries the permissions, the hook points at this PoolManager and this source
        require(uint160(address(hook)) & Hooks.ALL_HOOK_MASK == MASK, "address bits are not 0x28C8");
        require(address(hook.poolManager()) == address(MANAGER), "wrong PoolManager");
        require(address(hook.sources()) == address(source), "wrong sources");
        require(source.owner() == msg.sender, "source owner");
        console2.log("SOURCE", address(source));
        console2.log("HOOK", address(hook));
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

    /// @notice The split, read from the environment the wrapper fills from a private file (never from this repository):
    ///         SPLIT_TO and SPLIT_BPS (comma lists, the same wallets for the curator's fee and the swap-fee share), SHARE_BPS.
    function liveLists() public view returns (Store.Lists memory l, uint16 shareBps) {
        address[] memory to = vm.envAddress("SPLIT_TO", ",");
        uint256[] memory raw = vm.envUint("SPLIT_BPS", ",");
        require(to.length != 0 && to.length <= 8 && to.length == raw.length, "SPLIT_TO and SPLIT_BPS");
        uint16[] memory bps = new uint16[](raw.length);
        uint256 sum;
        for (uint256 i; i < raw.length; ++i) {
            require(raw[i] != 0 && raw[i] <= 10_000, "a share of 1 to 10,000 basis points");
            bps[i] = uint16(raw[i]);
            sum += raw[i];
        }
        require(sum == 10_000, "the split must sum to 10,000 basis points");
        uint256 share = vm.envUint("SHARE_BPS");
        require(share != 0 && share <= 3000, "SHARE_BPS: 1 to 3,000");
        l = Store.Lists(to, bps, to, bps);
        shareBps = uint16(share);
    }

    function ethUsdc() external returns (PoolId id, StrategyRegistry registry, MandateStats stats) {
        require(block.chainid == 1301, "Unichain Sepolia only");
        Mandate hook = Mandate(vm.envAddress("HOOK"));
        registry = StrategyRegistry(vm.envAddress("REGISTRY"));
        stats = MandateStats(vm.envAddress("STATS"));
        require(registry.listed(msg.sender) && registry.owner() == msg.sender, "the registry must list and be owned by the curator");
        require(stats.hook() == address(hook), "the stats helper must read this hook");
        address source = address(hook.sources());
        (uint160 sqrtP,) = ChainlinkSource(source).price(Currency.wrap(address(0)), Currency.wrap(USDC));
        require(sqrtP != 0, "no price yet: the coins' wait has not passed, or a feed is stale");
        (Store.Lists memory lists, uint16 shareBps) = liveLists();
        PoolKey memory k = liveKey(address(hook));

        vm.startBroadcast();
        id = hook.openWith(k, liveSettings(msg.sender, source, address(registry), shareBps), WIDTH, lists);
        IERC20(USDC).approve(address(hook), LIVE_MAX1);
        (uint256 paid0, uint256 paid1) =
            hook.join{value: LIVE_MAX0}(k, LIVE_SHARES, LIVE_MAX0, LIVE_MAX1, msg.sender, block.timestamp + 1 hours);
        vm.stopBroadcast();

        // read back: the shares, the range, every switch, both lists
        require(
            hook.balanceOf(msg.sender, uint256(PoolId.unwrap(id))) == LIVE_SHARES - LOCKED_SHARES, "shares readback"
        );
        Store.Settings memory got = hook.settingsOf(id);
        require(
            got.registry == address(registry) && got.shareBps == shareBps && got.flow == 1 && got.receipts == 1
                && got.standing == 1 && got.feeCap == 10_000 && got.vestPeriod == 1 days,
            "settings readback"
        );
        require(hook.splitOf(id).to.length == lists.splitTo.length, "split readback");
        require(hook.shareOf(id).to.length == lists.shareTo.length, "share list readback");
        Store.Book memory b = hook.bookOf(id);
        require(b.upper - b.lower == WIDTH, "range readback");
        console2.log("POOL_ID");
        console2.logBytes32(PoolId.unwrap(id));
        console2.log("REGISTRY", address(registry));
        console2.log("STATS", address(stats));
        console2.log("PAID0", paid0);
        console2.log("PAID1", paid1);
    }
}
