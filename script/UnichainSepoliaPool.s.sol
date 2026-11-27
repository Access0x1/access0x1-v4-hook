// SPDX-License-Identifier: UNLICENSED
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
import {UnichainSepoliaBase} from "./utils/UnichainSepoliaBase.sol";

/// The Mandate hook and its pools on Unichain Sepolia (chain 1301), so the pages at access0x1.com/hook read real pools.
/// The price source makes an added coin wait SOURCE_WAIT seconds before it counts, so the deployment takes two stages:
///   kit()      the linked libraries, the price source (owned by the deployer), the hook at an address mined for 0x28C8, and the
///              pool's two coins on the source: native ETH and Circle's testnet USDC, with the real Chainlink feeds
///   ethUsdc()  the public test pool, ETH / USDC, every setting the hook has turned on, seeded; it names the registry and the stats
///              helper sent with the first ETH/USDC pool (nonces 209 and 210), which serve every pool of this hook
/// The first deployment of 2026-11-20 (hook 0xAd28...68c8, a pool of two demo coins) was built before the hook's changes of that night;
/// this script replaces it with a new address. What is on chain from it is named in docs/ON-CHAIN.md.
/// Run only through script/unichain-sepolia.sh (check, live, read). Nothing in this file holds a key or an address of the split.
contract UnichainSepoliaPool is UnichainSepoliaBase {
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
        source.addCoin(Currency.wrap(address(0)), ETH_USD, ETH_USD_AGE_LIMIT);
        source.addCoin(Currency.wrap(USDC), USDC_USD, USDC_USD_LIMIT);
        vm.stopBroadcast();

        // read back: the address carries the permissions, the hook points at this PoolManager and this source
        require(uint160(address(hook)) & Hooks.ALL_HOOK_MASK == MASK, "address bits are not 0x28C8");
        require(address(hook.poolManager()) == address(MANAGER), "wrong PoolManager");
        require(address(hook.sources()) == address(source), "wrong sources");
        require(source.owner() == msg.sender, "source owner");
        console2.log("SOURCE", address(source));
        console2.log("HOOK", address(hook));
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
