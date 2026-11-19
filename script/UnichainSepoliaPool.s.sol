// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {Script, console2} from "forge-std/Script.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {Mandate} from "../src/Mandate.sol";
import {Store} from "../src/libraries/Store.sol";
import {ISources} from "../src/interfaces/IReferencePrice.sol";
import {ChainlinkSource, IAggregator} from "../src/price/ChainlinkSource.sol";

/// The Mandate hook and one pool on Unichain Sepolia (chain 1301), so the pages at access0x1.com/hook read a real pool.
/// Two stages, because the price source makes an added coin wait SOURCE_WAIT seconds before it counts:
///   kit()   the price source (owned by the deployer), the hook at an address mined for 0x28C8, two test tokens (anyone may
///           mint them: they are testnet tokens with no value), and both coins added with the REAL Chainlink feeds
///   pool()  after the wait: open the pool at the feeds' price and seed it
/// Run only through script/unichain-sepolia.sh (check, rehearse, live). Nothing in this file holds a key.
contract UnichainSepoliaPool is Script {
    using PoolIdLibrary for PoolKey;

    IPoolManager internal constant MANAGER = IPoolManager(0x00B036B58a818B1BC34d502D3fE730Db729e62AC); // Uniswap v4, Unichain Sepolia
    address internal constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;
    IAggregator internal constant ETH_USD = IAggregator(0xd9c93081210dFc33326B2af4C2c11848095E6a9a); // "ETH / USD", 8 decimals
    IAggregator internal constant USDC_USD = IAggregator(0x25DdD2fEd0d51fe79d292Da47dd9f10AbdB4b3EC); // "USDC / USD", 8 decimals
    uint160 internal constant MASK = 0x28C8;
    uint256 internal constant SOURCE_WAIT = 600; // testnet: 10 minutes before an added coin counts
    uint24 internal constant FEE = 500; // 0.05%, the hook's fee tier (decision 11-05)
    int24 internal constant SPACING = 10;
    int24 internal constant WIDTH = 400; // the opening range: 400 ticks, about 4% around the feeds' price
    uint256 internal constant MINT_ETH = 1_000_000e18; // the deployer's test ETH
    uint256 internal constant MINT_USDC = 1_000_000_000e6; // the deployer's test USDC
    uint256 internal constant SHARES = 1e15; // the seed; its cost is measured by the rehearsal and printed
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

    function key(address hook, address t0, address t1) public pure returns (PoolKey memory) {
        require(t0 < t1, "currency0 must be the lower address");
        return PoolKey(Currency.wrap(t0), Currency.wrap(t1), FEE, SPACING, IHooks(hook));
    }

    function kit() external returns (Mandate hook, ChainlinkSource source, MockERC20 eth, MockERC20 usdc) {
        require(block.chainid == 1301, "Unichain Sepolia only");
        require(address(MANAGER).code.length != 0 && CREATE2_DEPLOYER.code.length != 0, "PoolManager or CREATE2 deployer missing");
        vm.startBroadcast();
        source = new ChainlinkSource(msg.sender, SOURCE_WAIT, IAggregator(address(0)));
        bytes memory args = abi.encode(MANAGER, ISources(address(source)));
        (address expected, bytes32 salt) = HookMiner.find(CREATE2_DEPLOYER, MASK, type(Mandate).creationCode, args);
        (bool ok,) = CREATE2_DEPLOYER.call(abi.encodePacked(salt, type(Mandate).creationCode, args));
        require(ok && expected.code.length != 0, "the hook's constructor refused the address");
        hook = Mandate(expected);
        eth = new MockERC20("Test ETH (Mandate demo)", "tETH", 18);
        usdc = new MockERC20("Test USDC (Mandate demo)", "tUSDC", 6);
        eth.mint(msg.sender, MINT_ETH);
        usdc.mint(msg.sender, MINT_USDC);
        source.addCoin(Currency.wrap(address(eth)), ETH_USD);
        source.addCoin(Currency.wrap(address(usdc)), USDC_USD);
        vm.stopBroadcast();

        // read back: the address carries the permissions, the hook points at this PoolManager and this source
        require(uint160(address(hook)) & Hooks.ALL_HOOK_MASK == MASK, "address bits are not 0x28C8");
        require(address(hook.poolManager()) == address(MANAGER), "wrong PoolManager");
        require(address(hook.sources()) == address(source), "wrong sources");
        require(source.owner() == msg.sender, "source owner");
        console2.log("SOURCE", address(source));
        console2.log("HOOK", address(hook));
        console2.log("TETH", address(eth));
        console2.log("TUSDC", address(usdc));
    }

    function pool() external returns (PoolId id) {
        require(block.chainid == 1301, "Unichain Sepolia only");
        Mandate hook = Mandate(vm.envAddress("HOOK"));
        address a = vm.envAddress("TETH");
        address b = vm.envAddress("TUSDC");
        (address t0, address t1) = a < b ? (a, b) : (b, a);
        address source = address(hook.sources());
        (uint160 sqrtP,) = ChainlinkSource(source).price(Currency.wrap(t0), Currency.wrap(t1));
        require(sqrtP != 0, "no price yet: the coins' wait has not passed, or a feed is stale");
        PoolKey memory k = key(address(hook), t0, t1);
        Store.Settings memory s = settings(msg.sender, source);

        vm.startBroadcast();
        id = hook.open(k, s, WIDTH);
        MockERC20(t0).approve(address(hook), type(uint256).max);
        MockERC20(t1).approve(address(hook), type(uint256).max);
        (uint256 paid0, uint256 paid1) = hook.join(k, SHARES, type(uint256).max, type(uint256).max, msg.sender, block.timestamp + 1 hours);
        vm.stopBroadcast();

        require(hook.balanceOf(msg.sender, uint256(PoolId.unwrap(id))) == SHARES - LOCKED_SHARES, "shares readback");
        console2.log("POOL_ID");
        console2.logBytes32(PoolId.unwrap(id));
        console2.log("CURRENCY0", t0);
        console2.log("CURRENCY1", t1);
        console2.log("PAID0", paid0);
        console2.log("PAID1", paid1);
    }
}
