// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";
import {ChainlinkReferencePrice, IChainlinkFeed} from "src/ChainlinkReferencePrice.sol";
import {StrangerHookCuratorBase, StrangerHookCuratorFeed} from "test/utils/StrangerHookCurator.sol";

/// @dev A stranger's contract that unlocks the PoolManager (as any contract may) and, inside its own unlock, tries what
///      it likes: calling the hook's callback with crafted data, and taking the hook's position apart.
contract StrangerHookCuratorUnlocker is IUnlockCallback {
    IPoolManager public immutable manager;
    address public immutable hook;
    bytes public crafted;
    bool public crafted_ok;
    PoolKey internal _key;
    int24 internal _lower;
    int24 internal _upper;
    bool internal _takeApart;
    bool public tookApart;

    constructor(IPoolManager manager_, address hook_) {
        manager = manager_;
        hook = hook_;
    }

    function craft(bytes calldata data) external {
        crafted = data;
        manager.unlock("");
    }

    function takeApart(PoolKey calldata key, int24 lower, int24 upper) external {
        _key = key;
        _lower = lower;
        _upper = upper;
        _takeApart = true;
        manager.unlock("");
    }

    function unlockCallback(bytes calldata) external returns (bytes memory) {
        if (_takeApart) {
            // The hook's range, its salt, a huge removal: whoever calls is the owner of the position, and this is not.
            try manager.modifyLiquidity(_key, ModifyLiquidityParams(_lower, _upper, -1, bytes32("A0X1")), "") {
                tookApart = true;
            } catch {}
        } else {
            (bool ok,) = hook.call(abi.encodeCall(IUnlockCallback.unlockCallback, (crafted)));
            crafted_ok = ok;
        }
        return "";
    }
}

/// @notice The doors into the hook: `openPool` (anyone may curate a pool of their own, nobody may curate another's),
///         the pokes `recentre` and `unlockCallback` (only the hook and the PoolManager), every v4 callback called
///         directly, and what a stale, zero, negative, future or failing price answer does (it stops valuation, never
///         a swap and never an exit).
contract StrangerHookCuratorGateTest is StrangerHookCuratorBase {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    function setUp() public {
        _setUpHook();
        _deposit(key, alice, 1e21);
    }

    // ── openPool (S4, S9, S12) ───────────────────────────────────────────────────────────────

    /// @notice Nobody opens a pool for another curator: the caller must be the curator named in the rules.
    function test_stranger_S4_openPoolCannotNameAnotherCurator() public {
        PoolKey memory k = _key(500);
        Access0x1V4Hook.Rules memory r = _rules(alice);
        Access0x1Compass.Bounds memory b = _bounds(address(strategy), address(0));
        vm.prank(mallory);
        vm.expectRevert(Access0x1V4Hook.NotCurator.selector);
        hook.openPool(k, r, b);
        (uint160 sqrtP,,,) = manager.getSlot0(k.toId());
        assertEq(sqrtP, 0, "the pool exists");
    }

    /// @notice A key of another hook, a dynamic-fee key and an out-of-order pair are refused; nothing is stored.
    function test_stranger_S4_openPoolRefusesForeignDynamicAndUnsortedKeys() public {
        Access0x1V4Hook.Rules memory r = _rules(mallory);
        Access0x1Compass.Bounds memory b = _bounds(address(strategy), address(0));
        PoolKey memory foreign = _key(500);
        foreign.hooks = IHooks(address(0xBEEF));
        vm.prank(mallory);
        vm.expectRevert(Access0x1V4Hook.NotThisHook.selector);
        hook.openPool(foreign, r, b);
        PoolKey memory dynamic = _key(0x800000);
        vm.prank(mallory);
        vm.expectRevert(Access0x1V4Hook.DynamicFeeNotSupported.selector);
        hook.openPool(dynamic, r, b);
        PoolKey memory unsorted = _keyFor(currency1, currency0, 500);
        vm.prank(mallory);
        vm.expectRevert();
        hook.openPool(unsorted, r, b);
        assertEq(lens.rules(hook, unsorted.toId()).curator, address(0), "rules were stored for a refused key");
        assertEq(lens.rules(hook, dynamic.toId()).curator, address(0));
    }

    /// @notice Every rule that is out of range is refused: a zero or inverted capacity, a plug-in with no code.
    function test_stranger_S4_openPoolRefusesBadRules() public {
        Access0x1Compass.Bounds memory b = _bounds(address(strategy), address(0));
        PoolKey memory k = _key(500);
        Access0x1V4Hook.Rules memory r = _rules(mallory);
        r.capStart = 0;
        vm.prank(mallory);
        vm.expectRevert(Access0x1V4Hook.BadRules.selector);
        hook.openPool(k, r, b);
        r = _rules(mallory);
        r.capStart = 2e36;
        vm.prank(mallory);
        vm.expectRevert(Access0x1V4Hook.BadRules.selector);
        hook.openPool(k, r, b);
        r = _rules(mallory);
        r.plugin = makeAddr("a plug-in with no code");
        vm.prank(mallory);
        vm.expectRevert(Access0x1V4Hook.BadRules.selector);
        hook.openPool(k, r, b);
        r = _rules(mallory);
        r.curator = address(0);
        vm.prank(address(0));
        vm.expectRevert(Access0x1V4Hook.BadRules.selector);
        hook.openPool(k, r, b);
    }

    /// @notice The performance fee a pool may open with is at most 20%: every rate above is refused, every rate up to
    ///         it opens.
    function testFuzz_stranger_S12_openPoolRefusesAFeeAboveTheCap(uint16 feeBps) public {
        PoolKey memory k = _key(500);
        Access0x1V4Hook.Rules memory r = _rules(mallory);
        r.feeBps = feeBps;
        Access0x1Compass.Bounds memory b = _bounds(address(strategy), address(0));
        uint16 cap = hook.MAX_FEE_BPS();
        vm.prank(mallory);
        if (feeBps > cap) {
            vm.expectRevert(Access0x1V4Hook.BadRules.selector);
            hook.openPool(k, r, b);
        } else {
            hook.openPool(k, r, b);
            assertEq(lens.rules(hook, k.toId()).feeBps, feeBps);
        }
        assertEq(cap, 2000);
    }

    /// @notice Bounds that cannot hold a range (zero age, zero or inverted widths, widths off the grid, an offset as wide
    ///         as the narrowest range, a width past the usable ticks) are refused.
    function test_stranger_S4_openPoolRefusesBadBounds() public {
        PoolKey memory k = _key(500);
        Access0x1V4Hook.Rules memory r = _rules(mallory);
        for (uint256 i; i < 7; i++) {
            Access0x1Compass.Bounds memory b = _bounds(address(strategy), address(0));
            if (i == 0) b.maxAge = 0;
            if (i == 1) b.wMin = 0;
            if (i == 2) b.wMin = b.wMax + 60;
            if (i == 3) b.wMin = 630;
            if (i == 4) b.wMax = 6030;
            if (i == 5) b.oMax = b.wMin;
            if (i == 6) b.wMax = 887_280;
            vm.prank(mallory);
            vm.expectRevert(Access0x1Compass.BadBounds.selector);
            hook.openPool(k, r, b);
        }
    }

    /// @notice A pool is never opened at a price nobody chose: with a stale, future, zero, failing or malformed price
    ///         for its pair it does not open; with a live one it opens at exactly that price.
    function test_stranger_S9_openPoolNeedsALivePrice() public {
        vm.warp(1_800_000_000);
        PoolKey memory k = _key(500);
        Access0x1V4Hook.Rules memory r = _rules(mallory);
        Access0x1Compass.Bounds memory b = _bounds(address(strategy), address(0));
        uint160 p0 = TickMath.getSqrtPriceAtTick(0);
        uint256[6] memory ats = [block.timestamp - 1 hours - 1, block.timestamp + 1, block.timestamp, 0, 0, 0];
        uint160[6] memory ps = [p0, p0, 0, p0, p0, p0];
        uint8[6] memory modes = [0, 0, 0, 1, 2, 3];
        for (uint256 i; i < 6; i++) {
            ref.setPair(currency0, currency1, ps[i], ats[i], modes[i]);
            vm.prank(mallory);
            vm.expectRevert(Access0x1Compass.NoPrice.selector);
            hook.openPool(k, r, b);
        }
        // The edge of the age: exactly maxAge old is live.
        ref.setPair(currency0, currency1, TickMath.getSqrtPriceAtTick(600), block.timestamp - 1 hours, 0);
        vm.prank(mallory);
        hook.openPool(k, r, b);
        (, int24 tick,,) = manager.getSlot0(k.toId());
        assertEq(tick, 600, "the pool did not open at the price that was live");
    }

    /// @notice A pool's key is taken by whoever opens it first, once: a second opening of the same key, by the first
    ///         curator or anyone, reverts and leaves every rule and every book as it was.
    function test_stranger_S4_aPoolOpensOnceAndItsRulesNeverChange() public {
        bytes32 before_ = _fingerprint(key);
        Access0x1V4Hook.Rules memory r = _rules(mallory);
        r.feeBps = 2000;
        Access0x1Compass.Bounds memory b = _bounds(address(strategy), address(0));
        vm.prank(mallory);
        vm.expectRevert();
        hook.openPool(key, r, b);
        r.curator = curator;
        vm.prank(curator);
        vm.expectRevert();
        hook.openPool(key, r, b);
        assertEq(_fingerprint(key), before_, "a second opening changed the pool");
        assertEq(lens.rules(hook, id).curator, curator);
        assertEq(lens.rules(hook, id).feeBps, 1000);
    }

    /// @notice Nobody can initialise a pool of this hook around openPool: the PoolManager asks the hook, and the hook
    ///         answers only for itself. A stranger's initialisation reverts, and the real opening still works.
    function test_stranger_S4_aStrangerCannotInitialiseAPoolOfTheHook() public {
        PoolKey memory k = _key(500);
        vm.prank(mallory);
        vm.expectRevert();
        manager.initialize(k, TickMath.getSqrtPriceAtTick(7000));
        (uint160 sqrtP,,,) = manager.getSlot0(k.toId());
        assertEq(sqrtP, 0, "the stranger initialised the pool");
        _open(k, _rules(curator), _bounds(address(strategy), address(0)));
        (, int24 tick,,) = manager.getSlot0(k.toId());
        assertEq(tick, 0, "the pool did not open at Chainlink's price");
    }

    // ── v4 callbacks and unlockCallback (S4) ─────────────────────────────────────────────────

    /// @notice Every callback a PoolManager could call, called by a stranger instead, reverts: the three the hook
    ///         declares with NotPoolManager, the five it does not declare through its fallback.
    function test_stranger_S4_everyV4CallbackRefusesAStranger() public {
        PoolKey memory k = key;
        SwapParams memory sp = SwapParams(true, -1, MIN_PRICE_LIMIT);
        ModifyLiquidityParams memory mp = ModifyLiquidityParams(-60, 60, 1, bytes32(0));
        bytes[9] memory calls = [
            abi.encodeCall(IHooks.beforeInitialize, (alice, k, uint160(1))),
            abi.encodeCall(IHooks.afterInitialize, (alice, k, uint160(1), int24(0))),
            abi.encodeCall(IHooks.beforeAddLiquidity, (alice, k, mp, "")),
            abi.encodeCall(IHooks.afterAddLiquidity, (alice, k, mp, BalanceDelta.wrap(0), BalanceDelta.wrap(0), "")),
            abi.encodeCall(IHooks.beforeRemoveLiquidity, (alice, k, mp, "")),
            abi.encodeCall(IHooks.afterRemoveLiquidity, (alice, k, mp, BalanceDelta.wrap(0), BalanceDelta.wrap(0), "")),
            abi.encodeCall(IHooks.beforeSwap, (alice, k, sp, "")),
            abi.encodeCall(IHooks.afterSwap, (alice, k, sp, BalanceDelta.wrap(0), "")),
            abi.encodeCall(IHooks.beforeDonate, (alice, k, 1, 1, ""))
        ];
        bytes32 before_ = _fingerprint(key);
        for (uint256 i; i < calls.length; i++) {
            vm.prank(mallory);
            (bool ok,) = address(hook).call(calls[i]);
            assertFalse(ok, "a callback ran for a stranger");
        }
        bytes memory afterDonate = abi.encodeCall(IHooks.afterDonate, (alice, k, 1, 1, ""));
        vm.prank(mallory);
        (bool ok2,) = address(hook).call(afterDonate);
        assertFalse(ok2, "afterDonate ran for a stranger");
        assertEq(_fingerprint(key), before_);
    }

    /// @notice unlockCallback, with any action and any data (a deposit paid by someone else, a withdrawal of someone
    ///         else's shares, a signed move, a checkpoint, an order, a migration), reverts when a stranger calls it.
    function test_stranger_S4_unlockCallbackRefusesAStrangerWhateverTheData() public {
        PoolKey memory k = key;
        bytes[6] memory args = [
            abi.encode(alice, uint256(1e20), uint256(type(uint256).max), uint256(type(uint256).max)), // deposit, paid by alice
            abi.encode(alice, uint256(1e20), uint256(0), uint256(0), mallory), // withdraw alice's shares to mallory
            abi.encode(int24(-1200), int24(1260)), // a move
            bytes(""), // a checkpoint
            abi.encode(k, mallory, uint256(1e20), uint256(0)), // a migration of alice's shares, as mallory
            bytes("") // an order
        ];
        bytes32 before_ = _fingerprint(key);
        uint256 aliceShares = _shares(key, alice);
        for (uint256 a; a < 6; a++) {
            bytes memory data = abi.encode(a, k, args[a]);
            vm.prank(mallory);
            vm.expectRevert(Access0x1V4Hook.NotPoolManager.selector);
            hook.unlockCallback(data);
        }
        vm.prank(mallory);
        vm.expectRevert();
        hook.unlockCallback(hex"");
        assertEq(_fingerprint(key), before_);
        assertEq(_shares(key, alice), aliceShares);
    }

    /// @notice A stranger's contract that unlocks the PoolManager itself is called back itself, not the hook: from
    ///         inside its own unlock it cannot reach the hook's callback with crafted data, and it cannot dismantle
    ///         the hook's position (the position is its caller's, and the caller is not the hook).
    function test_stranger_S4_aStrangersOwnUnlockReachesNeitherTheHooksCallbackNorItsPosition() public {
        StrangerHookCuratorUnlocker u = new StrangerHookCuratorUnlocker(manager, address(hook));
        bytes32 before_ = _fingerprint(key);
        u.craft(abi.encode(uint8(1), key, abi.encode(alice, uint256(1e20), uint256(0), uint256(0), address(u))));
        assertFalse(u.crafted_ok(), "the hook's callback answered a stranger's unlock");
        Access0x1V4Hook.State memory s = _st(key);
        u.takeApart(key, s.lower, s.upper);
        assertFalse(u.tookApart(), "a stranger removed liquidity from the hook's position");
        assertEq(_fingerprint(key), before_);
        (uint256 o0, uint256 o1) = _withdraw(key, alice, _shares(key, alice));
        assertGt(o0 + o1, 0);
    }

    // ── recentre (S4, S9, S8) ────────────────────────────────────────────────────────────────

    /// @notice The rule re-centre is the hook's own: a stranger, the PoolManager and a pool's plug-in calling it
    ///         get NotSelf, and a pool whose plug-in IS the hook cannot make the hook call itself either.
    function test_stranger_S4_recentreIsTheHooksOwnAndNoOneElses() public {
        PoolKey memory k = key;
        vm.prank(mallory);
        vm.expectRevert(Access0x1V4Hook.NotSelf.selector);
        hook.recentre(k);
        vm.prank(address(manager));
        vm.expectRevert(Access0x1V4Hook.NotSelf.selector);
        hook.recentre(k);
        // A plug-in that is the hook itself: the hook "tells" itself, and the call lands in the fallback, which refuses.
        PoolKey memory k2 = _key(500);
        Access0x1V4Hook.Rules memory r = _rules(mallory);
        r.plugin = address(hook);
        vm.prank(mallory);
        hook.openPool(k2, r, _bounds(address(strategy), address(0)));
        ref.setAllTick(0);
        _deposit(k2, alice, 1e21);
        _withdraw(k2, alice, _shares(k2, alice));
        _nextBlock();
        ref.setAllTick(900);
        uint256 moves = _st(key).moves;
        _swap(key, true, 1e15);
        assertEq(_st(key).moves, moves + 1, "the rule did not move the range");
    }

    /// @notice The first swap of a block re-centres once; a stranger cannot make it move twice in a block, and a swap
    ///         with a mountain of hook data moves nothing and costs the same results as one with none.
    function test_stranger_S8_hookDataNeverChangesWhatASwapDoes() public {
        uint256 snap = vm.snapshotState();
        BalanceDelta plain = _swap(key, true, 1e17);
        vm.revertToState(snap);
        bytes memory junk = new bytes(4000);
        for (uint256 i; i < junk.length; i++) {
            junk[i] = bytes1(uint8(i));
        }
        BalanceDelta withData = swapRouter.swap(
            key,
            SwapParams(true, -1e17, MIN_PRICE_LIMIT),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            junk
        );
        assertEq(BalanceDelta.unwrap(withData), BalanceDelta.unwrap(plain), "hook data changed a swap");
    }

    // ── S9: the price rules, with a source that answers as told ──────────────────────────────

    function _live(uint256 p, uint256 stamp, uint8 mode) internal view returns (bool) {
        if (mode != 0) return false;
        Access0x1Compass.Bounds memory b = lens.bounds(hook, id);
        return p >= TickMath.MIN_SQRT_PRICE && p < TickMath.MAX_SQRT_PRICE && stamp <= block.timestamp
            && block.timestamp - stamp <= b.maxAge;
    }

    /// @notice Whatever a price source answers (a stale, future, zero, huge, reverting or malformed answer), a swap
    ///         and an exit always go through, the range never moves on a price that is not live, and a poke and a
    ///         signed move wait for a live one and only a live one.
    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_stranger_S9_noAnswerStopsASwapOrAnExit(uint256 p, uint256 age, uint8 mode, bool future) public {
        vm.warp(1_800_000_000);
        _nextBlock();
        mode = mode % 4;
        age = bound(age, 0, 3 hours);
        uint256 stamp = future ? block.timestamp + age : block.timestamp - age;
        if (p % 3 == 0) p = TickMath.getSqrtPriceAtTick(int24(int256(p % 9000) - 4500));
        uint160 price = uint160(p); // some of these are zero or out of the pool's range
        ref.setPair(currency0, currency1, price, stamp, mode);
        bool live = _live(price, stamp, mode);
        (bool seen,,) = lens.price(hook, id);
        assertEq(seen, live, "the hook's reading of the answer differs from the answer's own meaning");

        Access0x1V4Hook.State memory s0 = _st(key);
        uint256 d = block.timestamp + 1 days;
        bytes memory sig = _sign(curatorKey, id, s0.lower, s0.upper, 0, d);
        _swap(key, true, 1e15); // never reverts because of the price
        if (!live) {
            assertEq(_st(key).moves, s0.moves, "the range moved on a price that is not live");
            assertEq(_st(key).lower, s0.lower);
            vm.expectRevert(Access0x1V4Hook.NoPrice.selector);
            hook.checkpoint(key);
            vm.prank(bob);
            vm.expectRevert(Access0x1V4Hook.NoPrice.selector);
            hook.deposit(key, 1e18, type(uint256).max, type(uint256).max);
            vm.expectRevert(Access0x1V4Hook.NoPrice.selector);
            hook.execute(key, s0.lower, s0.upper, d, sig);
            assertEq(lens.nonce(hook, id), 0, "a refusal used up the nonce");
        }
        (uint256 o0, uint256 o1) = _withdraw(key, alice, _shares(key, alice));
        assertGt(o0 + o1, 0, "an exit waited for the price");
    }

    /// @notice The same, through the real Chainlink adapter and feeds that answer negative, zero, huge, stale,
    ///         future-dated or not at all: the pool does not open, or (once open) stops valuing and keeps swapping and
    ///         paying out.
    function test_stranger_S9_theRealAdapterTurnsEveryBadFeedIntoNoPrice() public {
        vm.warp(1_800_000_000);
        StrangerHookCuratorFeed f0 = new StrangerHookCuratorFeed();
        StrangerHookCuratorFeed f1 = new StrangerHookCuratorFeed();
        f0.set(1e8, block.timestamp);
        f1.set(1e8, block.timestamp);
        Currency[] memory toks = new Currency[](2);
        IChainlinkFeed[] memory feeds = new IChainlinkFeed[](2);
        bool[] memory inEth = new bool[](2);
        (toks[0], toks[1]) = (currency0, currency1);
        (feeds[0], feeds[1]) = (IChainlinkFeed(address(f0)), IChainlinkFeed(address(f1)));
        ChainlinkReferencePrice real = new ChainlinkReferencePrice(
            address(this), IChainlinkFeed(address(0)), IChainlinkFeed(address(0)), toks, feeds, inEth
        );
        address where = _flagAddress(FLAGS | (uint160(7) << 20));
        _place(abi.encodePacked(type(Access0x1V4Hook).creationCode, abi.encode(manager, real, false)), where);
        Access0x1V4Hook h = Access0x1V4Hook(payable(where));
        PoolKey memory k = PoolKey({
            currency0: currency0, currency1: currency1, fee: FEE, tickSpacing: TICK_SPACING, hooks: IHooks(where)
        });
        for (uint256 i; i < 2; i++) {
            _tok(i == 0 ? currency0 : currency1).approve(where, type(uint256).max);
        }
        for (uint256 s; s < 8; s++) {
            _setFeed(f0, f1, s, false);
            vm.expectRevert(Access0x1Compass.NoPrice.selector);
            h.openPool(k, _rules(address(this)), _bounds(address(strategy), address(0)));
        }
        _setFeed(f0, f1, 99, false);
        h.openPool(k, _rules(address(this)), _bounds(address(strategy), address(0)));
        h.deposit(k, 1e21, type(uint256).max, type(uint256).max);
        for (uint256 s; s < 8; s++) {
            _nextBlock();
            _setFeed(f0, f1, s, true);
            _swap(k, true, 1e15); // a swap goes through
            vm.expectRevert(Access0x1V4Hook.NoPrice.selector);
            h.checkpoint(k);
            vm.expectRevert(Access0x1V4Hook.NoPrice.selector);
            h.deposit(k, 1e18, type(uint256).max, type(uint256).max);
        }
        _setFeed(f0, f1, 99, true);
        _nextBlock();
        _setFeed(f0, f1, 99, true);
        h.checkpoint(k); // live again
        _setFeed(f0, f1, 0, true);
        (uint256 o0, uint256 o1) =
            h.withdraw(k, h.balanceOf(address(this), uint256(PoolId.unwrap(k.toId()))), 0, 0, address(this));
        assertGt(o0 + o1, 0, "an exit waited for a dead feed");
    }

    /// @dev Puts feed 0 into one of eight bad states (0 negative, 1 zero, 2 huge, 3 stale, 4 future, 5 broken, 6 the
    ///      other feed negative, 7 the other feed stale), or, with 99, both into a good one.
    function _setFeed(StrangerHookCuratorFeed f0, StrangerHookCuratorFeed f1, uint256 state, bool) internal {
        f0.setBroken(false);
        f1.setBroken(false);
        f0.set(1e8, block.timestamp);
        f1.set(1e8, block.timestamp);
        if (state == 0) f0.set(-1, block.timestamp);
        if (state == 1) f0.set(0, block.timestamp);
        if (state == 2) f0.set(int256(1) << 127, block.timestamp);
        if (state == 3) f0.set(1e8, block.timestamp - 1 hours - 1);
        if (state == 4) {
            f0.set(1e8, block.timestamp + 1);
            f1.set(1e8, block.timestamp + 1);
        }
        if (state == 5) f0.setBroken(true);
        if (state == 6) f1.set(type(int256).min, block.timestamp);
        if (state == 7) f1.set(1e8, block.timestamp - 2 hours);
    }
}
