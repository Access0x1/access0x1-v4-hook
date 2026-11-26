// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {console2} from "forge-std/Script.sol";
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
import {IVRFCoordinatorV2Plus} from "@chainlink/contracts/src/v0.8/vrf/interfaces/IVRFCoordinatorV2Plus.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {Mandate} from "../src/Mandate.sol";
import {Store} from "../src/libraries/Store.sol";
import {ISources} from "../src/interfaces/IReferencePrice.sol";
import {StockDoor} from "../src/helpers/StockDoor.sol";
import {StockGate, IChainlinkFeed} from "../src/helpers/StockGate.sol";
import {MandateStats} from "../src/helpers/MandateStats.sol";
import {HumanRebate} from "../src/helpers/HumanRebate.sol";
import {TipJar} from "../src/helpers/TipJar.sol";
import {StockLens} from "../src/helpers/StockLens.sol";
import {StockShelf} from "../src/helpers/StockShelf.sol";
import {AgentFloat} from "../src/helpers/AgentFloat.sol";
import {SafeOwner} from "./utils/SafeOwner.sol";
import {PotLists} from "./utils/PotLists.sol";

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
///            the door, the gate, the stats helper (URC-3), then through the Safe: NVDA, TSLA, USDG, native ETH and WETH with
///            their Chainlink feeds, and the four pinned routes to USDG (the live hookless pools), the pot (HumanRebate, plan 08 part R),
///            which must exist before the pools open because a pool's lists are fixed then, and last the tip jar (TipJar,
///            part R3: DONATE only, since Chainlink's VRF v2.5 does not list Robinhood Chain), so DONATE works from the pools'
///            first block, then the three helpers around the stock pools, none with an owner or a setting: StockLens (what
///            a holder should see before acting), StockShelf (one stock as a ladder of limit orders) and AgentFloat (an AI
///            agent's money inside caps its owner sets) (script/robinhood.sh check pins what the transactions produce)
///   pools()  a day later, on a weekday while the stock feeds print: the NVDA/USDG and TSLA/USDG pools, every switch on,
///            the pot at 1,000 of 10,000 on both lists of each, each seeded with at most the amounts the owner sets; then
///            through the Safe the pot's terms for each pool
///   swaps()  ON A FORK ONLY (script/robinhood.sh check pools): a small swap each way through each new pool, so the gate
///            pricing a pool with the changing fee and every switch on is proven before anything is sent
/// Run only through script/robinhood.sh. Nothing in this file holds a key or an address of the split.
contract RobinhoodChain is SafeOwner {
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
    // Native ETH and WETH on 4663 (owner, 2026-11-22: "some tokens will also be on robinhood anyway like eth they just have the usdg
    // instead"): a holder of either joins or swaps on the chain itself. Chainlink's reference-data directory for 4663 lists one ETH
    // feed, "ETH / USD" shared SVR (eth-usd-shared-svr, for use by any protocol: plan 08 part Q's rule), 8 decimals, 86,400 s
    // heartbeat; read live 2026-11-22 at block 120,849,748: description "ETH / USD", answer 171739977421. WETH from the chain's own
    // token list (hookathon/robinhood-hub/scripts/rh_rpc.py), priced on the same feed (one WETH is one ETH).
    address internal constant WETH = 0x0Bd7D308f8E1639FAb988df18A8011f41EAcAD73;
    address internal constant ETH_USD = 0x78F3556b67E17Df817D51Ef5a990cDaF09E8d3A9;
    // the deepest live hookless pool of each against USDG, read 2026-11-22 (StateView.getLiquidity at the four standard tiers):
    // native ETH/USDG 0.05% (liquidity 41,705,340,083,101,651), WETH/USDG 0.30% (389,195,347,014,331)
    bytes32 internal constant ETH_USDG_POOL = 0x387bf619da4d3fb62bb276482693dba1b9b3520f573cabdfe033384a24125982;
    bytes32 internal constant WETH_USDG_POOL = 0x77c25b9386d47de62e0155c393696e9f43f7e6d036c6ca52f66735ccbb8808a7;
    address internal constant STOCK_BEACON = 0xe10b6f6B275de231345c20D14Ab812db62151b00;
    address internal constant STOCK_IMPL = 0xb35490d6f9163DE4F80d88dc75c3516eb64C5aE2;
    bytes32 internal constant BEACON_SLOT = 0xa3f0ad74e5423aebfd80d3ef4346578335a9a72aeaee59ff6cb3582b35133d50;
    bytes32 internal constant TSLA_USDG_POOL = 0x8517f8071ae5b831b738052f12125e8e3d6c158b78728aa44ce3b25e5104d32e;
    bytes32 internal constant NVDA_USDG_POOL = 0x3bb34a44f1b2b5f32c034c38a53065a521a47b199700fa9bd19d60985ff24bf1;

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
    /// The calls stage 1 makes through the Safe: five coins (NVDA, TSLA, USDG, native ETH, WETH) and four routes. Stage 2 counts on.
    uint256 internal constant KIT_SAFE_CALLS = 9;

    function _checkChain() internal view {
        require(block.chainid == 4663, "Robinhood Chain only");
        require(
            address(MANAGER).code.length != 0 && CREATE2_DEPLOYER.code.length != 0,
            "PoolManager or CREATE2 deployer missing"
        );
        _checkSafeCode();
        // the stock tokens are beacon proxies: a new implementation stops the deploy until it is read again
        require(IBeacon(STOCK_BEACON).implementation() == STOCK_IMPL, "the stock tokens' implementation changed");
        require(address(uint160(uint256(vm.load(NVDA, BEACON_SLOT)))) == STOCK_BEACON, "NVDA's beacon");
        require(address(uint160(uint256(vm.load(TSLA, BEACON_SLOT)))) == STOCK_BEACON, "TSLA's beacon");
        require(
            IERC20(USDG).decimals() == 6 && IERC20(NVDA).decimals() == 18 && IERC20(TSLA).decimals() == 18, "decimals"
        );
        require(PoolId.unwrap(nvdaRoute().toId()) == NVDA_USDG_POOL, "not the live NVDA/USDG pool");
        require(PoolId.unwrap(tslaRoute().toId()) == TSLA_USDG_POOL, "not the live TSLA/USDG pool");
        require(PoolId.unwrap(ethRoute().toId()) == ETH_USDG_POOL, "not the live ETH/USDG pool");
        require(PoolId.unwrap(wethRoute().toId()) == WETH_USDG_POOL, "not the live WETH/USDG pool");
        require(IERC20(WETH).decimals() == 18, "WETH's decimals");
    }

    function ethRoute() public pure returns (PoolKey memory) {
        return PoolKey(Currency.wrap(address(0)), Currency.wrap(USDG), 500, 10, IHooks(address(0)));
    }

    function wethRoute() public pure returns (PoolKey memory) {
        return PoolKey(Currency.wrap(WETH), Currency.wrap(USDG), 3000, SPACING, IHooks(address(0))); // WETH 0x0Bd7 sorts first
    }

    function nvdaRoute() public pure returns (PoolKey memory) {
        return PoolKey(Currency.wrap(USDG), Currency.wrap(NVDA), 3000, SPACING, IHooks(address(0)));
    }

    function tslaRoute() public pure returns (PoolKey memory) {
        return PoolKey(Currency.wrap(TSLA), Currency.wrap(USDG), 3000, SPACING, IHooks(address(0)));
    }

    // ================================================================ stage 1: the kit

    function kit()
        external
        returns (
            Mandate hook,
            StockDoor door,
            StockGate gate,
            MandateStats stats,
            address safe,
            HumanRebate pot,
            TipJar tipJar
        )
    {
        _checkChain();
        vm.startBroadcast();
        safe = _safe();
        (hook, door, gate) = _circle(safe);
        stats = new MandateStats(hook);
        _tables(safe, gate);
        pot = new HumanRebate(hook, safe);
        // no VRF v2.5 on this chain (docs.chain.link/vrf/v2-5/supported-networks, read 2026-11-21): no coordinator, no lane, no
        // prize coins, so the jar only donates
        tipJar = new TipJar(hook, safe, IVRFCoordinatorV2Plus(address(0)), bytes32(0), 0, new Currency[](0));
        _satellite(hook, door, gate);
        vm.stopBroadcast();
        _readKit(hook, door, gate, stats, safe);
        _checkPot(pot, hook, safe);
        _checkJar(tipJar, hook, safe);
        console2.log("SAFE", safe);
        console2.log("HOOK", address(hook));
        console2.log("DOOR", address(door));
        console2.log("GATE", address(gate));
        console2.log("STATS", address(stats));
        console2.log("POT", address(pot));
        console2.log("TIPJAR", address(tipJar));
    }

    /// The helpers around the stock pools, last in stage 1 so every earlier address is unchanged: each names only the hook,
    /// the door or the gate, set once in its constructor, and none has an owner. Read back before the stage ends; the wrapper
    /// takes their addresses from the transactions by contract name.
    function _satellite(Mandate hook, StockDoor door, StockGate gate) internal {
        StockLens lens = new StockLens(gate);
        StockShelf shelf = new StockShelf(hook);
        AgentFloat float_ = new AgentFloat(gate);
        require(address(lens.gate()) == address(gate) && address(lens.hook()) == address(hook), "the lens");
        require(address(lens.manager()) == address(MANAGER), "the lens's PoolManager");
        require(address(shelf.hook()) == address(hook), "the shelf");
        require(address(float_.gate()) == address(gate) && address(float_.hook()) == address(hook), "the float");
        require(address(float_.door()) == address(door) && address(float_.manager()) == address(MANAGER), "the float's door and PoolManager");
        console2.log("LENS", address(lens));
        console2.log("SHELF", address(shelf));
        console2.log("FLOAT", address(float_));
    }

    /// Read back: the tip jar donates through this hook only, the Safe is its one setter, it has no draw (no coordinator, key
    /// hash, confirmations or prize coins), and no human check or subscription is named yet.
    function _checkJar(TipJar tipJar, Mandate hook, address safe) internal view {
        require(address(tipJar).code.length != 0, "no code at the tip jar");
        require(address(tipJar.hook()) == address(hook) && tipJar.safe() == safe, "the tip jar's hook and Safe");
        require(address(tipJar.poolManager()) == address(MANAGER), "the tip jar's PoolManager");
        require(
            address(tipJar.coordinator()) == address(0) && tipJar.keyHash() == bytes32(0) && tipJar.confirmations() == 0
                && tipJar.coins().length == 0,
            "the tip jar has a draw on a chain with no VRF"
        );
        require(address(tipJar.human()) == address(0) && tipJar.subId() == 0, "the new tip jar names a human check or subscription");
    }

    /// Read back: the pot swaps through this hook only, the Safe is its one setter, and no human check is named yet (the Safe
    /// names one once, when the chain's human badge contract exists; until then nobody is paid back).
    function _checkPot(HumanRebate pot, Mandate hook, address safe) internal view {
        require(address(pot).code.length != 0, "no code at the pot");
        require(address(pot.hook()) == address(hook) && pot.safe() == safe, "the pot's hook and Safe");
        require(address(pot.poolManager()) == address(MANAGER), "the pot's PoolManager");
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

    /// The gate's tables, through the Safe (its owner): five coins (NVDA, TSLA, USDG, native ETH, WETH), then the four pinned routes
    /// to USDG.
    function _tables(address safe, StockGate gate) internal {
        _viaSafe(
            safe,
            address(gate),
            abi.encodeCall(StockGate.addCoin, (Currency.wrap(NVDA), IChainlinkFeed(NVDA_USD), PRINT))
        );
        _viaSafe(
            safe,
            address(gate),
            abi.encodeCall(StockGate.addCoin, (Currency.wrap(TSLA), IChainlinkFeed(TSLA_USD), PRINT))
        );
        _viaSafe(
            safe, address(gate), abi.encodeCall(StockGate.addCoin, (Currency.wrap(USDG), IChainlinkFeed(USDG_USD), 0))
        );
        PoolKey[] memory hops = new PoolKey[](1);
        hops[0] = tslaRoute();
        _viaSafe(safe, address(gate), abi.encodeCall(StockGate.addRoute, (Currency.wrap(TSLA), hops)));
        hops[0] = nvdaRoute();
        _viaSafe(safe, address(gate), abi.encodeCall(StockGate.addRoute, (Currency.wrap(NVDA), hops)));
        _viaSafe(safe, address(gate), abi.encodeCall(StockGate.addCoin, (Currency.wrap(address(0)), IChainlinkFeed(ETH_USD), 0)));
        _viaSafe(safe, address(gate), abi.encodeCall(StockGate.addCoin, (Currency.wrap(WETH), IChainlinkFeed(ETH_USD), 0)));
        hops[0] = ethRoute();
        _viaSafe(safe, address(gate), abi.encodeCall(StockGate.addRoute, (Currency.wrap(address(0)), hops)));
        hops[0] = wethRoute();
        _viaSafe(safe, address(gate), abi.encodeCall(StockGate.addRoute, (Currency.wrap(WETH), hops)));
    }

    /// Read back: the address carries the permissions; the circle closed; the Safe is the deployer alone; the tables.
    function _readKit(Mandate hook, StockDoor door, StockGate gate, MandateStats stats, address safe) internal view {
        require(uint160(address(hook)) & Hooks.ALL_HOOK_MASK == MASK, "address bits are not 0x28C8");
        require(address(hook.poolManager()) == address(MANAGER), "wrong PoolManager");
        require(address(hook.sources()) == address(gate), "the hook does not name the gate");
        require(address(door.hook()) == address(hook) && address(gate.hook()) == address(hook), "the circle");
        require(address(gate.door()) == address(door) && gate.owner() == safe && gate.wait() == WAIT, "the gate");
        _checkSafe(safe, KIT_SAFE_CALLS);
        _checkCoin(gate, NVDA, NVDA_USD, true, PRINT);
        _checkCoin(gate, TSLA, TSLA_USD, true, PRINT);
        _checkCoin(gate, USDG, USDG_USD, false, 0);
        _checkCoin(gate, address(0), ETH_USD, false, 0);
        _checkCoin(gate, WETH, ETH_USD, false, 0);
        (, PoolKey[] memory r1) = gate.routeOf(Currency.wrap(TSLA), Currency.wrap(USDG));
        (, PoolKey[] memory r2) = gate.routeOf(Currency.wrap(NVDA), Currency.wrap(USDG));
        (, PoolKey[] memory r3) = gate.routeOf(Currency.wrap(address(0)), Currency.wrap(USDG));
        (, PoolKey[] memory r4) = gate.routeOf(Currency.wrap(WETH), Currency.wrap(USDG));
        require(r1.length == 1 && r2.length == 1 && r3.length == 1 && r4.length == 1, "the routes");
        require(stats.hook() == address(hook), "the stats helper");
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

    /// @notice The lists: the split from the environment the wrapper fills from a private file (never from this repository),
    ///         each owner wallet at 9/10 of its file weight, then the pot (POT) at 1,000 of 10,000, the same on both lists.
    function lists() public view returns (Store.Lists memory l, uint16 shareBps) {
        (address[] memory to, uint16[] memory bps) =
            PotLists.build(vm.envAddress("SPLIT_TO", ","), vm.envUint("SPLIT_BPS", ","), vm.envAddress("POT"));
        uint256 share = vm.envUint("SHARE_BPS");
        require(share != 0 && share <= 3000, "SHARE_BPS: 1 to 3,000");
        l = Store.Lists(to, bps, to, bps);
        shareBps = uint16(share);
    }

    /// @notice No seed by default: both pools open EMPTY and anyone fills them through the public JOIN (owner, 2026-11-22: the
    ///         deployer buys nothing; Mandate is an open hook). A seed, if wanted, is all four of SEED_NVDA_USDG and SEED_NVDA
    ///         (the NVDA pool), SEED_TSLA and SEED_TSLA_USDG (the TSLA pool), raw token units, each the most the seed may take;
    ///         some set and some 0 is refused.
    function pools() external returns (PoolId nvdaId, PoolId tslaId) {
        _checkChain();
        Mandate hook = Mandate(vm.envAddress("HOOK"));
        address gate = _pricedGate(hook);
        HumanRebate pot = HumanRebate(payable(vm.envAddress("POT")));
        address safe = StockGate(gate).owner();
        _checkPot(pot, hook, safe);
        (Store.Lists memory l, uint16 shareBps) = lists();
        uint256[4] memory seed = _seeds();
        vm.startBroadcast();
        nvdaId = _pool(hook, nvdaKey(address(hook)), gate, l, shareBps, seed[0], seed[1]);
        tslaId = _pool(hook, tslaKey(address(hook)), gate, l, shareBps, seed[2], seed[3]);
        vm.stopBroadcast();
        _checkPool(hook, nvdaId, gate, shareBps, address(pot));
        _checkPool(hook, tslaId, gate, shareBps, address(pot));
        _potTerms(pot, safe, nvdaKey(address(hook)));
        _potTerms(pot, safe, tslaKey(address(hook)));
        _checkSafe(safe, KIT_SAFE_CALLS + 2); // and the pot's terms for each of the two pools
        console2.log("NVDA_POOL");
        console2.logBytes32(PoolId.unwrap(nvdaId));
        console2.log("TSLA_POOL");
        console2.logBytes32(PoolId.unwrap(tslaId));
    }

    /// 5 dollars' worth of one of the pools' coins, from the feed the gate lists it with.
    function _dailyCap(Currency coin) internal view returns (uint112) {
        address c = Currency.unwrap(coin);
        address feed = c == NVDA ? NVDA_USD : c == TSLA ? TSLA_USD : c == USDG ? USDG_USD : address(0);
        require(feed != address(0), "a coin the kit has no feed for");
        return PotLists.dailyCap(c, feed, 90_000);
    }

    /// Through the Safe, the pot's terms for one pool: a tenth of the pool's lowest fee (the most the pot allows), and at most
    /// 5 dollars' worth of each coin paid back to one caller a day, in each coin's own units at its Chainlink feed's last answer.
    function _potTerms(HumanRebate pot, address safe, PoolKey memory k) internal {
        uint16 rate = uint16(pot.MAX_RATE_BPS());
        uint112 cap0 = _dailyCap(k.currency0);
        uint112 cap1 = _dailyCap(k.currency1);
        vm.startBroadcast();
        _viaSafe(safe, address(pot), abi.encodeCall(HumanRebate.setTerms, (k, rate, cap0, cap1)));
        vm.stopBroadcast();
        (uint16 gotRate, uint112 got0, uint112 got1) = pot.termsOf(k.toId());
        require(gotRate == rate && got0 == cap0 && got1 == cap1, "the pot's terms");
        console2.log("POT_CAP0", cap0);
        console2.log("POT_CAP1", cap1);
    }

    /// The hook's gate, which must name it and price both pools now.
    function _pricedGate(Mandate hook) internal view returns (address) {
        StockGate gate = StockGate(address(hook.sources()));
        require(address(gate.hook()) == address(hook), "the hook's gate does not name it");
        PoolKey memory nk = nvdaKey(address(hook));
        PoolKey memory tk = tslaKey(address(hook));
        (uint160 pn,) = gate.price(nk.currency0, nk.currency1);
        (uint160 pt,) = gate.price(tk.currency0, tk.currency1);
        require(
            pn != 0 && pt != 0, "no price: the coins' wait has not passed, or a stock's last print is past 12 hours"
        );
        return address(gate);
    }

    /// The four seeds in pools() order: all 0 (the default, both pools open empty) or all set.
    function _seeds() internal view returns (uint256[4] memory s) {
        s[0] = vm.envOr("SEED_NVDA_USDG", uint256(0));
        s[1] = vm.envOr("SEED_NVDA", uint256(0));
        s[2] = vm.envOr("SEED_TSLA", uint256(0));
        s[3] = vm.envOr("SEED_TSLA_USDG", uint256(0));
        bool none = s[0] == 0 && s[1] == 0 && s[2] == 0 && s[3] == 0;
        require(none || (s[0] != 0 && s[1] != 0 && s[2] != 0 && s[3] != 0), "the seeds: all four set, or all 0 to open empty");
        if (none) console2.log("OPENED_EMPTY");
    }

    /// Open one pool; with a seed, approve exactly its most-amounts and seed it (the shares land with the deployer); without
    /// one, the pool stays empty and the deployer holds no shares.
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
        if (max0 == 0 && max1 == 0) {
            require(hook.balanceOf(msg.sender, uint256(PoolId.unwrap(id))) == 0, "shares readback");
            return id;
        }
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

    function _checkPool(Mandate hook, PoolId id, address gate, uint16 shareBps, address pot) internal view {
        Store.Settings memory got = hook.settingsOf(id);
        require(
            got.source == gate && got.curator == msg.sender && got.feeBase == 3000 && got.feeCap == 10_000
                && got.flow == 1 && got.receipts == 1 && got.standing == 1 && got.shareBps == shareBps
                && got.maxAge == 90_000 && got.registry == address(0),
            "settings readback"
        );
        // both lists from the hook against the private file: every owner at 9/10 of its weight, the pot last at 1,000
        address[] memory owners = vm.envAddress("SPLIT_TO", ",");
        uint256[] memory fileBps = vm.envUint("SPLIT_BPS", ",");
        PotLists.check(hook.splitOf(id), owners, fileBps, pot);
        PotLists.check(hook.shareOf(id), owners, fileBps, pot);
        Store.Book memory b = hook.bookOf(id);
        require(b.upper - b.lower == WIDTH, "range readback");
    }

    // ================================================================ fork only: the pools trade

    /// @notice ON A FORK ONLY, after pools() opened both pools empty: an address with no part in the kit (the wrapper's stand-in
    ///         provider, impersonated) joins each pool through the public JOIN with JOIN_NVDA_USDG and JOIN_NVDA, JOIN_TSLA and
    ///         JOIN_TSLA_USDG, so the swaps and gate G-R3 run on pools anyone filled.
    function joinAny() external {
        require(block.chainid == 4663, "Robinhood Chain fork only");
        Mandate hook = Mandate(vm.envAddress("HOOK"));
        _joinOne(hook, nvdaKey(address(hook)), vm.envUint("JOIN_NVDA_USDG"), vm.envUint("JOIN_NVDA"));
        _joinOne(hook, tslaKey(address(hook)), vm.envUint("JOIN_TSLA"), vm.envUint("JOIN_TSLA_USDG"));
    }

    function _joinOne(Mandate hook, PoolKey memory k, uint256 max0, uint256 max1) internal {
        uint256 id = uint256(PoolId.unwrap(k.toId()));
        require(hook.balanceOf(msg.sender, id) == 0, "the provider already holds shares");
        vm.startBroadcast();
        IERC20(Currency.unwrap(k.currency0)).approve(address(hook), max0);
        IERC20(Currency.unwrap(k.currency1)).approve(address(hook), max1);
        uint256 shares = _seed(hook, k, max0, max1);
        vm.stopBroadcast();
        require(hook.balanceOf(msg.sender, id) == shares - LOCKED_SHARES, "the provider's shares");
        console2.log("JOINED", shares);
    }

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

    /// @notice ROBINHOOD CHAIN FORK ONLY, after swaps(): gate G-R3 (plan 08 part R2) on both pools. For each, SETTLE UP
    ///         (anyone) collects the swaps' fees, which credits each name on the share list its part; then the pot's COLLECT
    ///         (anyone) must move exactly every part the hook ever logged for the pot in that pool (ShareCredited, read from the
    ///         fork's first own block FROM_BLOCK to TO_BLOCK, both the node's own numbers: the EVM's block.number here is
    ///         Ethereum's) into the pot's ledger for the pool, and leave nothing owed. Prints amounts only.
    function collectShare() external {
        require(block.chainid == 4663, "Robinhood Chain fork only");
        Mandate hook = Mandate(vm.envAddress("HOOK"));
        HumanRebate pot = HumanRebate(payable(vm.envAddress("POT")));
        _collectShare(hook, pot, nvdaKey(address(hook)), "NVDA");
        _collectShare(hook, pot, tslaKey(address(hook)), "TSLA");
    }

    function _collectShare(Mandate hook, HumanRebate pot, PoolKey memory k, string memory name) internal {
        PotLists.Before memory b = PotLists.before(hook, pot, k, vm.envUint("FROM_BLOCK"), vm.envUint("TO_BLOCK"));
        vm.recordLogs();
        vm.startBroadcast();
        hook.settle(k);
        (uint256 got0, uint256 got1) = pot.collect(k);
        vm.stopBroadcast();
        (uint256 credited0, uint256 credited1, uint256 logs) = PotLists.afterCollect(b, hook, pot, k, got0, got1);
        console2.log(string.concat(name, "_POT_CREDIT_LOGS"), logs);
        console2.log(string.concat(name, "_POT_COLLECTED0"), credited0);
        console2.log(string.concat(name, "_POT_COLLECTED1"), credited1);
        console2.log(string.concat(name, "_POOL_ID"));
        console2.logBytes32(PoolId.unwrap(k.toId()));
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
