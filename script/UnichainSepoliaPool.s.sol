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
import {KitPool} from "./utils/KitPool.sol";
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
///   kit()      the linked libraries, the price source (owned by the deployer), the hook at an address mined for 0x28C8, the
///              pool's two coins on the source (native ETH and Circle's testnet USDC, with the real Chainlink feeds), then the
///              strategy registry (owned by and listing the deployer) and the stats helper, which serve every pool of this hook
///   ethUsdc()  the public test pool, ETH / USDC, every setting the hook has turned on, opened AND given its first deposit in one
///              run (script/utils/KitPool.sol): SEED1 raw USDC, the ETH side at Chainlink's price read now
///   seed()     read only: the first deposit ethUsdc() would make now
/// The first deployment of 2026-11-20 (hook 0xAd28...68c8, a pool of two demo coins) was built before the hook's changes of that night;
/// this script replaces it with a new address. What is on chain from it is named in docs/ON-CHAIN.md.
/// Run only through script/unichain-sepolia.sh (check, live, read). Nothing in this file holds a key or an address of the split.
contract UnichainSepoliaPool is UnichainSepoliaBase {
    function kit() external returns (Mandate hook, ChainlinkSource source, StrategyRegistry registry, MandateStats stats) {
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
        address[] memory first = new address[](1);
        first[0] = msg.sender;
        registry = new StrategyRegistry(msg.sender, first);
        stats = new MandateStats(hook);
        vm.stopBroadcast();

        // read back: the address carries the permissions, the hook points at this PoolManager and this source
        require(uint160(address(hook)) & Hooks.ALL_HOOK_MASK == MASK, "address bits are not 0x28C8");
        require(address(hook.poolManager()) == address(MANAGER), "wrong PoolManager");
        require(address(hook.sources()) == address(source), "wrong sources");
        require(source.owner() == msg.sender, "source owner");
        require(registry.listed(msg.sender) && registry.owner() == msg.sender, "registry readback");
        require(stats.hook() == address(hook), "stats readback");
        console2.log("SOURCE", address(source));
        console2.log("HOOK", address(hook));
        console2.log("REGISTRY", address(registry));
        console2.log("STATS", address(stats));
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
        (Store.Lists memory lists, uint16 shareBps) = liveLists();
        PoolKey memory k = liveKey(address(hook));
        Store.Settings memory s = liveSettings(msg.sender, address(hook.sources()), address(registry), shareBps);
        (uint160 sqrtRef, KitPool.Plan memory p) = _firstDeposit(hook, k, s, _spacings());

        vm.startBroadcast();
        (PoolId opened, uint256 paid0, uint256 paid1) = KitPool.openAndSeed(hook, k, s, WIDTH, lists, p, msg.sender);
        vm.stopBroadcast();
        id = opened;

        // read back: the first deposit (shares, range, the price within the move gap), every switch, both lists
        KitPool.checkSeeded(hook, k, s, sqrtRef, p, msg.sender);
        _readBack(hook, id, s, lists);
        _logPlan(p);
        console2.log("POOL_ID");
        console2.logBytes32(PoolId.unwrap(id));
        console2.log("REGISTRY", address(registry));
        console2.log("STATS", address(stats));
        console2.log("PAID0", paid0);
        console2.log("PAID1", paid1);
    }

    function _readBack(Mandate hook, PoolId id, Store.Settings memory s, Store.Lists memory lists) internal view {
        Store.Settings memory got = hook.settingsOf(id);
        require(
            got.registry == s.registry && got.shareBps == s.shareBps && got.flow == 1 && got.receipts == 1
                && got.standing == 1 && got.feeCap == 10_000 && got.vestPeriod == 1 days,
            "settings readback"
        );
        require(hook.splitOf(id).to.length == lists.splitTo.length, "split readback");
        require(hook.shareOf(id).to.length == lists.shareTo.length, "share list readback");
        Store.Book memory b = hook.bookOf(id);
        require(b.upper - b.lower == WIDTH, "range readback");
    }

    /// @notice Read only: the first deposit ethUsdc() would make now (the wrapper checks the deployer's coins by it).
    function seed() external view {
        require(block.chainid == 1301, "Unichain Sepolia only");
        Mandate hook = Mandate(vm.envAddress("HOOK"));
        PoolKey memory k = liveKey(address(hook));
        Store.Settings memory s = liveSettings(msg.sender, address(hook.sources()), vm.envAddress("REGISTRY"), 1);
        (, KitPool.Plan memory p) = _firstDeposit(hook, k, s, _spacings());
        _logPlan(p);
    }

    /// The spacings a taken key's next free one is looked for in (fix round D9): every one dividing the bounds and the width.
    function _spacings() internal pure returns (int24[] memory l) {
        l = new int24[](2);
        (l[0], l[1]) = (20, 40); // the bounds 200 and 2,000, the width 2,000 and the offset 60 allow these
    }
}
