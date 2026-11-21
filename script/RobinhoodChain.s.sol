// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {Script, console2} from "forge-std/Script.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {Mandate} from "../src/Mandate.sol";
import {Store} from "../src/libraries/Store.sol";
import {ISources} from "../src/interfaces/IReferencePrice.sol";
import {StockDoor} from "../src/helpers/StockDoor.sol";
import {StockGate, IChainlinkFeed} from "../src/helpers/StockGate.sol";
import {MandateStats} from "../src/helpers/MandateStats.sol";

/// Safe 1.4.1, the calls this script makes (safe-global/safe-deployments, v1.4.1, listed for chain 4663 as canonical).
interface ISafeProxyFactory {
    function createProxyWithNonce(address singleton, bytes memory initializer, uint256 saltNonce)
        external
        returns (address proxy);
}

interface ISafe {
    function setup(
        address[] calldata owners,
        uint256 threshold,
        address to,
        bytes calldata data,
        address fallbackHandler,
        address paymentToken,
        uint256 payment,
        address payable paymentReceiver
    ) external;
    function execTransaction(
        address to,
        uint256 value,
        bytes calldata data,
        uint8 operation,
        uint256 safeTxGas,
        uint256 baseGas,
        uint256 gasPrice,
        address gasToken,
        address payable refundReceiver,
        bytes memory signatures
    ) external payable returns (bool success);
    function getOwners() external view returns (address[] memory);
    function getThreshold() external view returns (uint256);
    function nonce() external view returns (uint256);
}

interface IBeacon {
    function implementation() external view returns (address);
}

/// Mandate on Robinhood Chain (4663), main network: the hook, its door and its price gate, then the first two pools.
///
/// The gate is the hook's list of price sources on this chain, and its owner can never change, so a Safe owns it from the
/// first block: the Safe starts with the deployer as its one owner, and owners can be added to it later without touching
/// the gate. Every coin and route the gate lists counts only after WAIT (one day), so the deployment takes two stages:
///   kit()    the linked libraries, the Safe, the hook at an address mined for 0x28C8 that names the gate before the gate
///            exists (the deployer's next nonces break the circle: the hook takes nonce n, the door n + 1, the gate n + 2),
///            the door, the gate, the stats helper (URC-3), then through the Safe: NVDA, TSLA and USDG with their Chainlink
///            feeds, and the two pinned routes to USDG (the live hookless pools)
///   pools()  a day later, on a weekday while the stock feeds print: the NVDA/USDG and TSLA/USDG pools, every switch on,
///            each seeded with at most the amounts the owner sets
///   swaps()  ON A FORK ONLY (script/robinhood.sh check pools): a small swap each way through each new pool, so the gate
///            pricing a pool with the changing fee and every switch on is proven before anything is sent
/// Run only through script/robinhood.sh. Nothing in this file holds a key or an address of the split.
contract RobinhoodChain is Script {
    using PoolIdLibrary for PoolKey;

    // ---- the chain (every address read back on chain and checked by test/fork/RobinhoodChain.fork.t.sol) ----
    IPoolManager internal constant MANAGER = IPoolManager(0x8366a39CC670B4001A1121B8F6A443A643e40951);
    address internal constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;
    address internal constant NVDA = 0xd0601CE157Db5bdC3162BbaC2a2C8aF5320D9EEC;
    address internal constant TSLA = 0x322F0929c4625eD5bAd873c95208D54E1c003b2d;
    address internal constant USDG = 0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168;
    address internal constant NVDA_USD = 0x379EC4f7C378F34a1B47E4F3cbeBCbAC3E8E9F15;
    address internal constant TSLA_USD = 0x4A1166a659A55625345e9515b32adECea5547C38;
    address internal constant USDG_USD = 0x61B7e5650328764B076A108EFF5fa7282a1B9aD2;
    address internal constant STOCK_BEACON = 0xe10b6f6B275de231345c20D14Ab812db62151b00;
    address internal constant STOCK_IMPL = 0xb35490d6f9163DE4F80d88dc75c3516eb64C5aE2;
    bytes32 internal constant BEACON_SLOT = 0xa3f0ad74e5423aebfd80d3ef4346578335a9a72aeaee59ff6cb3582b35133d50;
    bytes32 internal constant TSLA_USDG_POOL = 0x8517f8071ae5b831b738052f12125e8e3d6c158b78728aa44ce3b25e5104d32e;
    bytes32 internal constant NVDA_USDG_POOL = 0x3bb34a44f1b2b5f32c034c38a53065a521a47b199700fa9bd19d60985ff24bf1;

    // ---- Safe 1.4.1: address and code hash from safe-global/safe-deployments (v1.4.1, "canonical", 4663 listed) ----
    ISafeProxyFactory internal constant SAFE_FACTORY = ISafeProxyFactory(0x4e1DCf7AD4e460CfD30791CCC4F9c8a4f820ec67);
    bytes32 internal constant SAFE_FACTORY_CODEHASH = 0x50c3cdc4074750a7a974204a716c999edd37482f907608d960b2b025ee0b3317;
    address internal constant SAFE_L2 = 0x29fcB43b46531BcA003ddC8FCB67FFE91900C762;
    bytes32 internal constant SAFE_L2_CODEHASH = 0xb1f926978a0f44a2c0ec8fe822418ae969bd8c3f18d61e5103100339894f81ff;
    address internal constant SAFE_FALLBACK = 0xfd0732Dc9E303f09fCEf3a7388Ad10A83459Ec99;
    bytes32 internal constant SAFE_FALLBACK_CODEHASH = 0x7c6007a5d711cea8dfd5d91f5940ec29c7f200fe511eb1fc1397b367af3c42f9;
    uint256 internal constant SAFE_SALT = uint256(keccak256("Mandate: the owner of StockGate on Robinhood Chain"));

    // ---- the gate (plan 08 part P; 02 section 13) ----
    uint160 internal constant MASK = 0x28C8;
    uint256 internal constant WAIT = 1 days; // a coin or route the gate lists counts a day after it is added
    uint256 internal constant WINDOW = 1 hours; // no price within an hour of a stock token's multiplier change
    uint256 internal constant JUMP_BPS = 2500; // an answer 25% off either of the two rounds before it is no price
    uint256 internal constant BAND_BPS = 200; // enter and swap refuse 2% under Chainlink's price
    // a stock's print limit: the gate's most (12 hours). Measured with script/feed-gaps.py 300 on 2026-11-21: while the
    // market was open the longest gap between prints was 14,794 s for NVDA and 37,451 s (10.40 h, overnight) for TSLA, so a
    // shorter limit pauses joins on a quiet night; a weekend's silence was 177,736 s and more, so 12 hours still stops
    // Friday's last print from pricing the weekend
    uint256 internal constant PRINT = 12 hours;

    // ---- the pools ----
    int24 internal constant SPACING = 60; // the live hookless NVDA/USDG and TSLA/USDG pools' spacing
    int24 internal constant WIDTH = 1200; // the opening range, about 6% each side of Chainlink's price
    uint256 internal constant LOCKED_SHARES = 1000;

    function _checkChain() internal view {
        require(block.chainid == 4663, "Robinhood Chain only");
        require(address(MANAGER).code.length != 0 && CREATE2_DEPLOYER.code.length != 0, "PoolManager or CREATE2 deployer missing");
        require(address(SAFE_FACTORY).codehash == SAFE_FACTORY_CODEHASH, "not Safe 1.4.1's proxy factory");
        require(SAFE_L2.codehash == SAFE_L2_CODEHASH, "not Safe 1.4.1's L2 singleton");
        require(SAFE_FALLBACK.codehash == SAFE_FALLBACK_CODEHASH, "not Safe 1.4.1's fallback handler");
        // the stock tokens are beacon proxies: a new implementation stops the deploy until it is read again
        require(IBeacon(STOCK_BEACON).implementation() == STOCK_IMPL, "the stock tokens' implementation changed");
        require(address(uint160(uint256(vm.load(NVDA, BEACON_SLOT)))) == STOCK_BEACON, "NVDA's beacon");
        require(address(uint160(uint256(vm.load(TSLA, BEACON_SLOT)))) == STOCK_BEACON, "TSLA's beacon");
        require(IERC20(USDG).decimals() == 6 && IERC20(NVDA).decimals() == 18 && IERC20(TSLA).decimals() == 18, "decimals");
        require(PoolId.unwrap(nvdaRoute().toId()) == NVDA_USDG_POOL, "not the live NVDA/USDG pool");
        require(PoolId.unwrap(tslaRoute().toId()) == TSLA_USDG_POOL, "not the live TSLA/USDG pool");
    }

    function nvdaRoute() public pure returns (PoolKey memory) {
        return PoolKey(Currency.wrap(USDG), Currency.wrap(NVDA), 3000, SPACING, IHooks(address(0)));
    }

    function tslaRoute() public pure returns (PoolKey memory) {
        return PoolKey(Currency.wrap(TSLA), Currency.wrap(USDG), 3000, SPACING, IHooks(address(0)));
    }

    // ================================================================ stage 1: the kit

    function kit() external returns (Mandate hook, StockDoor door, StockGate gate, MandateStats stats, address safe) {
        _checkChain();
        vm.startBroadcast();
        safe = _safe();
        (hook, door, gate) = _circle(safe);
        stats = new MandateStats(hook);
        _tables(safe, gate);
        vm.stopBroadcast();
        _readKit(hook, door, gate, stats, safe);
        console2.log("SAFE", safe);
        console2.log("HOOK", address(hook));
        console2.log("DOOR", address(door));
        console2.log("GATE", address(gate));
        console2.log("STATS", address(stats));
    }

    /// The gate's owner: a Safe 1.4.1 (L2 singleton, the standard fallback handler) with the deployer as its one owner.
    function _safe() internal returns (address) {
        address[] memory owners = new address[](1);
        owners[0] = msg.sender;
        bytes memory setup = abi.encodeCall(
            ISafe.setup, (owners, 1, address(0), "", SAFE_FALLBACK, address(0), 0, payable(address(0)))
        );
        return SAFE_FACTORY.createProxyWithNonce(SAFE_L2, setup, SAFE_SALT);
    }

    /// The circle: the hook names the gate, the gate names the door, the door names the hook. The hook takes the
    /// deployer's nonce n (a call to the CREATE2 deployer), the door n + 1, the gate n + 2.
    function _circle(address safe) internal returns (Mandate hook, StockDoor door, StockGate gate) {
        address predicted = vm.computeCreateAddress(msg.sender, vm.getNonce(msg.sender) + 2);
        bytes memory args = abi.encode(MANAGER, ISources(predicted));
        (address expected, bytes32 salt) = HookMiner.find(CREATE2_DEPLOYER, MASK, type(Mandate).creationCode, args);
        // the CREATE2 deployer is called directly (salt, then init code), so the address does not depend on how forge
        // routes a salted `new` (script/Deploy.s.sol)
        (bool ok,) = CREATE2_DEPLOYER.call(abi.encodePacked(salt, type(Mandate).creationCode, args));
        require(ok && expected.code.length != 0, "the hook's constructor refused the address");
        hook = Mandate(expected);
        door = new StockDoor(hook);
        gate = new StockGate(safe, WAIT, door, WINDOW, JUMP_BPS, BAND_BPS);
        require(address(gate) == predicted, "StockGate is not where the hook looks");
        console2.logBytes32(salt);
    }

    /// The gate's tables, through the Safe (its owner): three coins, then the two pinned routes to USDG.
    function _tables(address safe, StockGate gate) internal {
        _viaSafe(safe, address(gate), abi.encodeCall(StockGate.addCoin, (Currency.wrap(NVDA), IChainlinkFeed(NVDA_USD), PRINT)));
        _viaSafe(safe, address(gate), abi.encodeCall(StockGate.addCoin, (Currency.wrap(TSLA), IChainlinkFeed(TSLA_USD), PRINT)));
        _viaSafe(safe, address(gate), abi.encodeCall(StockGate.addCoin, (Currency.wrap(USDG), IChainlinkFeed(USDG_USD), 0)));
        PoolKey[] memory hops = new PoolKey[](1);
        hops[0] = tslaRoute();
        _viaSafe(safe, address(gate), abi.encodeCall(StockGate.addRoute, (Currency.wrap(TSLA), hops)));
        hops[0] = nvdaRoute();
        _viaSafe(safe, address(gate), abi.encodeCall(StockGate.addRoute, (Currency.wrap(NVDA), hops)));
    }

    /// Read back: the address carries the permissions; the circle closed; the Safe is the deployer alone; the tables.
    function _readKit(Mandate hook, StockDoor door, StockGate gate, MandateStats stats, address safe) internal view {
        require(uint160(address(hook)) & Hooks.ALL_HOOK_MASK == MASK, "address bits are not 0x28C8");
        require(address(hook.poolManager()) == address(MANAGER), "wrong PoolManager");
        require(address(hook.sources()) == address(gate), "the hook does not name the gate");
        require(address(door.hook()) == address(hook) && address(gate.hook()) == address(hook), "the circle");
        require(address(gate.door()) == address(door) && gate.owner() == safe && gate.wait() == WAIT, "the gate");
        address[] memory got = ISafe(safe).getOwners();
        require(got.length == 1 && got[0] == msg.sender && ISafe(safe).getThreshold() == 1, "the Safe's owners");
        require(ISafe(safe).nonce() == 5, "the Safe sent five calls");
        _checkCoin(gate, NVDA, NVDA_USD, true, PRINT);
        _checkCoin(gate, TSLA, TSLA_USD, true, PRINT);
        _checkCoin(gate, USDG, USDG_USD, false, 0);
        (, PoolKey[] memory r1) = gate.routeOf(Currency.wrap(TSLA), Currency.wrap(USDG));
        (, PoolKey[] memory r2) = gate.routeOf(Currency.wrap(NVDA), Currency.wrap(USDG));
        require(r1.length == 1 && r2.length == 1, "the routes");
        require(stats.hook() == address(hook), "the stats helper");
    }

    /// One call from the Safe, signed by the deployer as its one owner: a "pre-validated" signature (r = the owner,
    /// s = 0, v = 1), which the Safe accepts only when the owner itself sends the transaction. safeTxGas and gasPrice 0
    /// make the Safe revert the whole transaction if the call fails.
    function _viaSafe(address safe, address to, bytes memory data) internal {
        bytes memory signature = abi.encodePacked(uint256(uint160(msg.sender)), uint256(0), uint8(1));
        bool done = ISafe(safe).execTransaction(to, 0, data, 0, 0, 0, 0, address(0), payable(address(0)), signature);
        require(done, "the Safe's call failed");
    }

    function _checkCoin(StockGate gate, address coin, address feed, bool stock, uint256 print) internal view {
        (IChainlinkFeed f,,, bool isStock, uint40 activeAt, uint32 maxPrint) = gate.coins(Currency.wrap(coin));
        require(address(f) == feed && isStock == stock && maxPrint == print, "a coin's entry");
        require(activeAt == block.timestamp + WAIT, "a coin's wait");
    }

    // ================================================================ stage 2: the first pools

    /// @notice Every switch on, as the public test pool on Unichain Sepolia, with the stock pools' own numbers: a 0.30%
    ///         base (the live hookless pools' fee), a price age that outlasts USDG's one-day heartbeat, and the range limits
    ///         the fork suite proved on these tokens.
    function poolSettings(address curator, address source, uint16 shareBps)
        public
        pure
        returns (Store.Settings memory s)
    {
        s.curator = curator;
        s.feeCapBps = 2000; // the curator's share of fees, at most 20%
        s.vestPeriod = 1 days; // the hook's minimum
        // USDG prints once a day (longest gap measured 86,487 s); a stock's own limit is the gate's 12 hours
        s.maxAge = 90_000;
        s.source = source;
        s.widthMin = 600;
        s.widthMax = 6000;
        s.offsetMax = 120; // at least the spacing, and 2 x offsetMax under widthMin
        s.capacity = 1e30;
        s.feeBase = 3000; // 0.30% when the pool's price sits on Chainlink's
        s.feeCap = 10_000; // never above 1%
        s.gapSlope = 10; // + 0.001% per tick the swap leaves between the pool's price and Chainlink's
        s.moveSlope = 20; // + 0.002% per tick Chainlink moved in the block
        s.flow = 1; // the gap term is paid only by swaps that move the price AWAY from Chainlink's
        s.receipts = 1; // any payee, through any router
        s.standing = 1; // signed standing exits
        s.shareBps = shareBps;
        // no registry: nothing can make these pools close-only; no window, router, plug-in or gate
    }

    function nvdaKey(address hook) public pure returns (PoolKey memory) {
        return PoolKey(Currency.wrap(USDG), Currency.wrap(NVDA), LPFeeLibrary.DYNAMIC_FEE_FLAG, SPACING, IHooks(hook));
    }

    function tslaKey(address hook) public pure returns (PoolKey memory) {
        return PoolKey(Currency.wrap(TSLA), Currency.wrap(USDG), LPFeeLibrary.DYNAMIC_FEE_FLAG, SPACING, IHooks(hook));
    }

    /// @notice The split, from the environment the wrapper fills from a private file (never from this repository).
    function lists() public view returns (Store.Lists memory l, uint16 shareBps) {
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

    /// @notice The seeds (raw token units): SEED_NVDA_USDG and SEED_NVDA for the NVDA pool, SEED_TSLA and SEED_TSLA_USDG
    ///         for the TSLA pool. Each is the most the seed may take; the hook sends back what the range does not use.
    function pools() external returns (PoolId nvdaId, PoolId tslaId) {
        _checkChain();
        Mandate hook = Mandate(vm.envAddress("HOOK"));
        address gate = _pricedGate(hook);
        (Store.Lists memory l, uint16 shareBps) = lists();
        vm.startBroadcast();
        nvdaId = _pool(hook, nvdaKey(address(hook)), gate, l, shareBps, vm.envUint("SEED_NVDA_USDG"), vm.envUint("SEED_NVDA"));
        tslaId = _pool(hook, tslaKey(address(hook)), gate, l, shareBps, vm.envUint("SEED_TSLA"), vm.envUint("SEED_TSLA_USDG"));
        vm.stopBroadcast();
        _checkPool(hook, nvdaId, gate, shareBps, l);
        _checkPool(hook, tslaId, gate, shareBps, l);
        console2.log("NVDA_POOL");
        console2.logBytes32(PoolId.unwrap(nvdaId));
        console2.log("TSLA_POOL");
        console2.logBytes32(PoolId.unwrap(tslaId));
    }

    /// The hook's gate, which must name it and price both pools now.
    function _pricedGate(Mandate hook) internal view returns (address) {
        StockGate gate = StockGate(address(hook.sources()));
        require(address(gate.hook()) == address(hook), "the hook's gate does not name it");
        PoolKey memory nk = nvdaKey(address(hook));
        PoolKey memory tk = tslaKey(address(hook));
        (uint160 pn,) = gate.price(nk.currency0, nk.currency1);
        (uint160 pt,) = gate.price(tk.currency0, tk.currency1);
        require(pn != 0 && pt != 0, "no price: the coins' wait has not passed, or a stock's last print is past 12 hours");
        return address(gate);
    }

    /// Open one pool, approve exactly its seed's most-amounts, seed it; the shares land with the deployer.
    function _pool(
        Mandate hook,
        PoolKey memory k,
        address gate,
        Store.Lists memory l,
        uint16 shareBps,
        uint256 max0,
        uint256 max1
    ) internal returns (PoolId id) {
        id = hook.openWith(k, poolSettings(msg.sender, gate, shareBps), WIDTH, l);
        IERC20(Currency.unwrap(k.currency0)).approve(address(hook), max0);
        IERC20(Currency.unwrap(k.currency1)).approve(address(hook), max1);
        uint256 shares = _seed(hook, k, max0, max1);
        require(hook.balanceOf(msg.sender, uint256(PoolId.unwrap(id))) == shares - LOCKED_SHARES, "shares readback");
        console2.log("SHARES", shares);
    }

    /// The shares the two most-amounts buy at the pool's price over its range, less 1% for the hook's rounding up.
    function _seed(Mandate hook, PoolKey memory k, uint256 max0, uint256 max1) internal returns (uint256 shares) {
        Store.Book memory b = hook.bookOf(k.toId());
        (uint160 sqrtP,,,) = StateLibrary.getSlot0(MANAGER, k.toId());
        uint128 liq = LiquidityAmounts.getLiquidityForAmounts(
            sqrtP, TickMath.getSqrtPriceAtTick(b.lower), TickMath.getSqrtPriceAtTick(b.upper), max0, max1
        );
        shares = uint256(liq) * 99 / 100;
        require(shares > LOCKED_SHARES * 100, "the seed is too small for the range");
        hook.join(k, shares, max0, max1, msg.sender, block.timestamp + 1 hours);
    }

    function _checkPool(Mandate hook, PoolId id, address gate, uint16 shareBps, Store.Lists memory l) internal view {
        Store.Settings memory got = hook.settingsOf(id);
        require(
            got.source == gate && got.curator == msg.sender && got.feeBase == 3000 && got.feeCap == 10_000
                && got.flow == 1 && got.receipts == 1 && got.standing == 1 && got.shareBps == shareBps
                && got.maxAge == 90_000 && got.registry == address(0),
            "settings readback"
        );
        require(hook.splitOf(id).to.length == l.splitTo.length && hook.shareOf(id).to.length == l.shareTo.length, "lists");
        Store.Book memory b = hook.bookOf(id);
        require(b.upper - b.lower == WIDTH, "range readback");
    }

    // ================================================================ fork only: the pools trade

    /// @notice ON A FORK ONLY, after pools(): a small swap each way through each pool. Never run against the live chain
    ///         (script/robinhood.sh calls it only on its local fork, and it deploys a test router).
    function swaps() external {
        require(block.chainid == 4663, "Robinhood Chain fork only");
        Mandate hook = Mandate(vm.envAddress("HOOK"));
        PoolKey memory nk = nvdaKey(address(hook));
        PoolKey memory tk = tslaKey(address(hook));
        vm.startBroadcast();
        PoolSwapTest router = new PoolSwapTest(MANAGER);
        IERC20(USDG).approve(address(router), type(uint256).max);
        IERC20(NVDA).approve(address(router), type(uint256).max);
        IERC20(TSLA).approve(address(router), type(uint256).max);
        _swap(router, nk, true, 10e6); // 10 USDG for NVDA
        _swap(router, nk, false, 0.01e18); // 0.01 NVDA for USDG
        _swap(router, tk, true, 0.01e18); // 0.01 TSLA for USDG
        _swap(router, tk, false, 10e6); // 10 USDG for TSLA
        vm.stopBroadcast();
        console2.log("SWAPS 4");
    }

    function _swap(PoolSwapTest router, PoolKey memory k, bool zeroForOne, uint256 amountIn) internal {
        router.swap(
            k,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -int256(amountIn),
                sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
    }
}
