// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";
import {ChainlinkReferencePrice, IChainlinkFeed} from "src/ChainlinkReferencePrice.sol";
import {StrategyRegistry} from "src/StrategyRegistry.sol";
import {
    StrangerRegistryBase,
    StrangerRegistryFeed,
    StrangerRegistryStrategy,
    StrangerRegistryRegistry
} from "test/utils/StrangerRegistry.sol";
import {Test} from "forge-std/Test.sol";
import {ProviderPoints} from "src/examples/ProviderPoints.sol";
import {StrangerRegistryBase} from "test/utils/StrangerRegistry.sol";

/// @notice What a pool trusts for meaning, attacked through a live hook: a listed strategy that fails in any way never
///         blocks a swap or an exit, a removal closes pools to new money but never to exits and no stranger forces or
///         undoes one, a registry run by a pool's curator can only close that pool, and a Chainlink answer that is
///         stale, zero, negative, huge, future or failing stops deposits and checkpoints but never a swap or a withdrawal.
contract StrangerRegistryHookTest is StrangerRegistryBase {
    using PoolIdLibrary for PoolKey;

    /// @dev Moves the price of currency1 by `bps` of a dollar, so a rule re-centre sees a real move.
    function _movePrice(int256 newAnswer1) internal {
        answer1 = newAnswer1;
        _fresh();
    }

    // ── a hostile strategy, listed ───────────────────────────────────────────────────────────

    /// @notice S8: whatever a listed strategy does when asked for a range (answers, reverts, burns its gas, answers one
    ///         wrong word, the largest numbers, a 150,000-byte blob, 63 or 96 bytes, or is not a contract), every swap
    ///         goes through at a cost bounded by the strategy's gas cap, and its LP can still exit with value.
    function test_stranger_S8_aListedHostileStrategyNeverBlocksSwapsOrExits() public {
        uint256 base;
        for (uint256 mode; mode <= 8; mode++) {
            address strat = address(strategy);
            if (mode == 8) {
                strat = makeAddr("notAContract");
            } else {
                strategy = new StrangerRegistryStrategy();
                strat = address(strategy);
                strategy.setMode(uint8(mode));
            }
            address[] memory born = new address[](1);
            born[0] = strat;
            StrategyRegistry reg = new StrategyRegistry(safe, born);
            PoolKey memory k = _open(uint24(100 + mode), strat, address(reg), address(0));
            _deposit(k, alice, 1e21);
            _nextBlock();
            _movePrice(1.05e8);
            _nextBlock();
            uint256 used = _swapGas(k, true);
            if (mode == 0) base = used;
            assertLe(
                used, base + Access0x1Compass.STRATEGY_GAS + 150_000, "a strategy made a swap cost more than its cap"
            );
            _nextBlock();
            _movePrice(1e8);
            _nextBlock();
            _swap(k, false, 1e15);
            (uint256 o0, uint256 o1) = _withdrawAll(k, alice);
            assertGt(o0 + o1, 0, "a hostile strategy blocked an exit");
            _movePrice(1e8);
        }
    }

    /// @notice S13: one pool's hostile strategy never changes what another pool's swap costs or whether it goes through:
    ///         a second pool on an honest strategy swaps for the same gas while the first pool's strategy burns all of its.
    function test_stranger_S13_aHostileStrategyDoesNotTouchAnotherPool() public {
        PoolKey memory good = _open(300, address(strategy), address(registry), address(0));
        _deposit(good, alice, 1e21);
        _nextBlock();
        _movePrice(1.05e8);
        _nextBlock();
        uint256 alone = _swapGas(good, true);

        StrangerRegistryStrategy burner = new StrangerRegistryStrategy();
        burner.setMode(2);
        address[] memory born = new address[](1);
        born[0] = address(burner);
        PoolKey memory bad = _open(301, address(burner), address(new StrategyRegistry(safe, born)), address(0));
        _deposit(bad, bob, 1e21);
        _nextBlock();
        _movePrice(1e8);
        _nextBlock();
        uint256 together = _swapGas(good, false);
        assertLe(together, alone + 60_000, "another pool's strategy changed this pool's swap cost");
        assertGt(hook.balanceOf(bob, _sid(bad)), 0);
    }

    // ── removal ──────────────────────────────────────────────────────────────────────────────

    /// @notice S3: a removal runs only after 48 hours, and then every pool naming the strategy takes no new money while
    ///         everyone can still exit, trade, and migrate out. A stranger cannot force it earlier, cannot undo it, and a
    ///         pool on another registry is untouched.
    function test_stranger_S3_removalClosesPoolsButNeverExits() public {
        PoolKey memory k1 = _open(500, address(strategy), address(registry), address(0));
        PoolKey memory k2 = _open(501, address(strategy), address(registry), address(0));
        address[] memory born = new address[](1);
        born[0] = address(strategy);
        StrategyRegistry other = new StrategyRegistry(makeAddr("otherSafe"), born);
        PoolKey memory k3 = _open(502, address(strategy), address(other), address(0));
        _deposit(k1, alice, 1e21);
        _deposit(k2, bob, 1e21);
        _deposit(k3, carol, 1e21);

        vm.expectRevert(StrategyRegistry.NotSafe.selector);
        vm.prank(stranger);
        registry.queue(address(strategy), false);
        vm.prank(safe);
        registry.queue(address(strategy), false);
        uint256 ready = registry.readyAt(address(strategy));

        vm.warp(ready - 1);
        _fresh();
        vm.expectRevert(abi.encodeWithSelector(StrategyRegistry.TooEarly.selector, ready));
        vm.prank(stranger);
        registry.execute(address(strategy));
        assertFalse(lens.closeOnly(hook, k1.toId()), "a pool closed before the delay");
        _deposit(k1, carol, 1e18);

        vm.warp(ready);
        _fresh();
        vm.prank(stranger);
        registry.execute(address(strategy));
        assertTrue(lens.closeOnly(hook, k1.toId()));
        assertTrue(lens.closeOnly(hook, k2.toId()));
        assertFalse(lens.closeOnly(hook, k3.toId()), "a pool on another registry was closed");

        vm.expectRevert(Access0x1V4Hook.CloseOnly.selector);
        vm.prank(carol);
        hook.deposit(k1, 1e18, type(uint256).max, type(uint256).max);
        _deposit(k3, bob, 1e18);

        // A stranger has no way back: queue refuses, an early execute finds nothing, and the pool stays closed.
        vm.expectRevert(StrategyRegistry.NotSafe.selector);
        vm.prank(stranger);
        registry.queue(address(strategy), true);
        vm.expectRevert(StrategyRegistry.NothingQueued.selector);
        vm.prank(stranger);
        registry.execute(address(strategy));
        assertTrue(lens.closeOnly(hook, k1.toId()), "a stranger reopened a closed pool");

        _nextBlock();
        _swap(k1, true, 1e15);
        uint256 mine = hook.balanceOf(alice, _sid(k1));
        vm.prank(alice);
        uint256 out = hook.migrate(k1, k3, mine / 2, 1);
        assertGt(out, 0, "migrating out of a closed pool failed");
        (uint256 o0, uint256 o1) = _withdrawAll(k2, bob);
        assertGt(o0 + o1, 0, "an exit from a closed pool failed");
        (o0, o1) = _withdrawAll(k1, alice);
        assertGt(o0 + o1, 0);
    }

    /// @notice S4: after a removal only the Safe's own listing, 48 hours later, reopens the pool; a stranger who executes
    ///         it then only completes what the Safe queued.
    function test_stranger_S4_onlyTheSafeReopensAClosedPool() public {
        PoolKey memory k = _open(510, address(strategy), address(registry), address(0));
        vm.prank(safe);
        registry.queue(address(strategy), false);
        vm.warp(block.timestamp + 48 hours);
        _fresh();
        registry.execute(address(strategy));
        assertTrue(lens.closeOnly(hook, k.toId()));
        vm.prank(safe);
        registry.queue(address(strategy), true);
        vm.warp(block.timestamp + 48 hours - 1);
        _fresh();
        assertTrue(lens.closeOnly(hook, k.toId()), "reopened before the delay");
        vm.warp(block.timestamp + 1);
        _fresh();
        vm.prank(stranger);
        registry.execute(address(strategy));
        assertFalse(lens.closeOnly(hook, k.toId()), "the Safe's listing did not reopen the pool");
        _deposit(k, alice, 1e18);
    }

    // ── a registry the curator runs ──────────────────────────────────────────────────────────

    /// @notice S13: a pool whose curator-run registry turns hostile after opening (reverts, burns its gas, answers 2, a
    ///         blob, or too few bytes) is closed to new money and nothing else: swaps and exits go on at a bounded cost,
    ///         and a second pool is not affected.
    function test_stranger_S13_aHostileRegistryClosesOnlyItsOwnPool() public {
        PoolKey memory honest = _open(600, address(strategy), address(registry), address(0));
        _deposit(honest, bob, 1e21);
        _nextBlock();
        _movePrice(1.05e8);
        _nextBlock();
        uint256 base = _swapGas(honest, true);
        _movePrice(1e8);
        for (uint256 mode = 1; mode <= 5; mode++) {
            StrangerRegistryRegistry reg = new StrangerRegistryRegistry();
            PoolKey memory k = _open(uint24(610 + mode), address(strategy), address(reg), address(0));
            _deposit(k, alice, 1e21);
            reg.setMode(uint8(mode));
            assertTrue(lens.closeOnly(hook, k.toId()), "a failing registry did not close the pool");
            vm.expectRevert(Access0x1V4Hook.CloseOnly.selector);
            vm.prank(carol);
            hook.deposit(k, 1e18, type(uint256).max, type(uint256).max);
            _nextBlock();
            _movePrice(1.05e8);
            _nextBlock();
            uint256 used = _swapGas(k, true);
            assertLe(used, base + Access0x1Compass.READ_GAS + 150_000, "a registry made a swap cost more than its cap");
            (uint256 o0, uint256 o1) = _withdrawAll(k, alice);
            assertGt(o0 + o1, 0, "a hostile registry blocked an exit");
            assertFalse(lens.closeOnly(hook, honest.toId()), "a hostile registry closed another pool");
            _movePrice(1e8);
            _deposit(honest, carol, 1e18);
        }
    }

    /// @notice S5: a pool cannot open on a registry that does not list its strategy, and cannot open naming a registry
    ///         that is not a contract at all: the check is the registry's own answer, so a curator chooses no listing.
    function test_stranger_S5_aPoolOpensOnlyOnAListedStrategy() public {
        StrangerRegistryRegistry reg = new StrangerRegistryRegistry();
        reg.setListed(false);
        PoolKey memory k = _key(700);
        Access0x1V4Hook.Rules memory r = _rules(address(0));
        Access0x1Compass.Bounds memory b = _bounds(address(strategy), address(reg));
        vm.expectRevert(Access0x1Compass.StrategyNotListed.selector);
        vm.prank(curator);
        hook.openPool(k, r, b);
        b = _bounds(address(strategy), makeAddr("noRegistry"));
        vm.expectRevert(Access0x1Compass.StrategyNotListed.selector);
        vm.prank(curator);
        hook.openPool(k, r, b);
        b = _bounds(makeAddr("unlisted"), address(registry));
        vm.expectRevert(Access0x1Compass.StrategyNotListed.selector);
        vm.prank(curator);
        hook.openPool(k, r, b);
    }

    // ── the price source, as a pool reads it ─────────────────────────────────────────────────

    /// @dev Breaks the price in one of ten ways; 0 is the honest price.
    function _break(uint256 how) internal {
        uint256 t = block.timestamp;
        if (how == 1) feed1.set(answer1, t - 2 hours, t - 2 hours); // stale
        if (how == 2) feed1.set(0, t, t); // zero
        if (how == 3) feed1.set(-1, t, t); // negative
        if (how == 4) feed1.set(int256(1 << 128), t, t); // huge
        if (how == 5) {
            // Made in the future, on both feeds: with only one the source reports the older, honest time (finding RO-2).
            feed0.set(answer0, t + 1, t + 1);
            feed1.set(answer1, t + 1, t + 1);
        }
        if (how == 6) feed1.setMode(1); // reverts
        if (how == 7) feed1.setMode(2); // burns all its gas
        if (how == 8) feed1.setMode(3); // too few bytes
        if (how == 9) feed1.setDecimals(19); // more decimals than a price can carry
    }

    function _heal() internal {
        feed1.setMode(0);
        feed1.setDecimals(8);
        _fresh();
    }

    /// @notice S9: for every way a Chainlink answer can fail (stale, zero, negative, huge, made in the future, reverting,
    ///         gas-burning, too short, odd decimals), swaps and withdrawals go on, and deposits and checkpoints wait for a
    ///         live price; a swap's cost stays within the price read's cap; and when the feed recovers, deposits resume.
    function test_stranger_S9_aFailingPriceStopsValuationNotTrading() public {
        PoolKey memory k = _open(800, address(strategy), address(registry), address(0));
        _deposit(k, alice, 1e21);
        _deposit(k, bob, 1e21);
        _nextBlock();
        uint256 base = _swapGas(k, true);
        for (uint256 how = 1; how <= 9; how++) {
            _nextBlock();
            _break(how);
            uint256 used = _swapGas(k, false);
            assertLe(used, base + Access0x1Compass.PRICE_GAS + 150_000, "a feed made a swap cost more than its cap");
            vm.expectRevert(Access0x1V4Hook.NoPrice.selector);
            vm.prank(carol);
            hook.deposit(k, 1e18, type(uint256).max, type(uint256).max);
            vm.expectRevert(Access0x1V4Hook.NoPrice.selector);
            hook.checkpoint(k);
            _heal();
            _deposit(k, carol, 1e18);
        }
        _nextBlock();
        _break(6);
        (uint256 a0, uint256 a1) = _withdrawAll(k, alice);
        assertGt(a0 + a1, 0, "a failing price blocked an exit");
        _heal();
    }

    /// @notice S9: a pool never opens on a price that is not live, so no opening price is ever chosen by a failing or
    ///         stale feed.
    function test_stranger_S9_aPoolNeverOpensOnAFailingPrice() public {
        for (uint256 how = 1; how <= 9; how++) {
            _break(how);
            PoolKey memory k = _key(uint24(900 + how));
            Access0x1V4Hook.Rules memory r = _rules(address(0));
            Access0x1Compass.Bounds memory b = _bounds(address(strategy), address(registry));
            vm.expectRevert(Access0x1Compass.NoPrice.selector);
            vm.prank(curator);
            hook.openPool(k, r, b);
            _heal();
        }
    }

    /// @notice S9: a feed that answers correctly and then adds a large blob is no price: valuing stops (a deposit
    ///         reverts NoPrice) while swaps and exits go on, a swap costs at most the price source's gas cap more, and the
    ///         deposit works again the moment the feed answers properly. (Finding RO-1, fixed.)
    function test_stranger_S9_aBlobAfterTheAnswerIsNoPriceButTradingGoesOn() public {
        PoolKey memory k = _open(950, address(strategy), address(registry), address(0));
        _deposit(k, alice, 1e21);
        _nextBlock();
        uint256 base = _swapGas(k, true);
        feed1.setMode(4);
        _nextBlock();
        feed1.setMode(4);
        uint256 used = _swapGas(k, false);
        assertLe(used, base + Access0x1Compass.PRICE_GAS, "a blob after the answer cost a swap more than the price cap");
        vm.expectRevert(Access0x1Compass.NoPrice.selector);
        vm.prank(bob);
        hook.deposit(k, 1e18, type(uint256).max, type(uint256).max);
        feed1.setMode(0);
        _deposit(k, bob, 1e18);
    }

    /// @notice S9: a price source that routes a token through the ETH/USD feed stops valuing, not trading, when that feed
    ///         fails: a second hook over such a source keeps swapping and paying out exits while deposits wait.
    function test_stranger_S9_anEthRoutedTokenFollowsTheEthFeed() public {
        StrangerRegistryFeed ethUsd = new StrangerRegistryFeed(8);
        StrangerRegistryFeed inEth = new StrangerRegistryFeed(18);
        ethUsd.set(3000e8, block.timestamp, block.timestamp);
        inEth.set(1e18, block.timestamp, block.timestamp); // one ETH: $3,000
        Currency[] memory tokens = new Currency[](2);
        IChainlinkFeed[] memory feeds = new IChainlinkFeed[](2);
        bool[] memory route = new bool[](2);
        (tokens[0], feeds[0], route[0]) = (currency0, IChainlinkFeed(address(inEth)), true);
        (tokens[1], feeds[1]) = (currency1, IChainlinkFeed(address(feed1)));
        feed1.set(3000e8, block.timestamp, block.timestamp);
        ChainlinkReferencePrice routed = new ChainlinkReferencePrice(
            safe, IChainlinkFeed(address(0)), IChainlinkFeed(address(ethUsd)), tokens, feeds, route
        );
        hook = _newHook(routed, 2);
        _fund(alice);
        PoolKey memory k = _open(960, address(0), address(0), address(0));
        _deposit(k, alice, 1e21);
        for (uint256 how; how < 4; how++) {
            vm.roll(block.number + 1);
            vm.warp(block.timestamp + 12);
            inEth.set(1e18, block.timestamp, block.timestamp);
            feed1.set(3000e8, block.timestamp, block.timestamp);
            if (how == 0) ethUsd.set(0, block.timestamp, block.timestamp);
            if (how == 1) ethUsd.set(-5, block.timestamp, block.timestamp);
            if (how == 2) ethUsd.set(3000e8, block.timestamp - 2 hours, block.timestamp - 2 hours);
            if (how == 3) ethUsd.setMode(1);
            _swap(k, true, 1e15);
            vm.expectRevert(Access0x1V4Hook.NoPrice.selector);
            vm.prank(alice);
            hook.deposit(k, 1e18, type(uint256).max, type(uint256).max);
            ethUsd.setMode(0);
            ethUsd.set(3000e8, block.timestamp, block.timestamp);
        }
        _deposit(k, alice, 1e18);
        (uint256 a0, uint256 a1) = _withdrawAll(k, alice);
        assertGt(a0 + a1, 0);
    }
}

/// @dev A stand-in for the hook's side of the plug-in conversation: it keeps share balances, and after each change it
///      tells the plug-in exactly as the real hook does. Anyone can drive it: it only lets a test exercise the plug-in
///      at the speed a fuzz test needs.
contract StrangerRegistryMockHook {
    mapping(address => mapping(uint256 => uint256)) public balanceOf;
    ProviderPoints public plugin;

    function setPlugin(ProviderPoints p) external {
        plugin = p;
    }

    function mint(PoolId id, address to, uint256 amount) external {
        balanceOf[to][uint256(PoolId.unwrap(id))] += amount;
        plugin.onDeposit(id, to, amount, 0, 0);
    }

    function burn(PoolId id, address from, uint256 amount) external {
        balanceOf[from][uint256(PoolId.unwrap(id))] -= amount;
        plugin.onWithdraw(id, from, amount, 0, 0);
    }

    function move(PoolId id, address from, address to, uint256 amount) external {
        uint256 sid = uint256(PoolId.unwrap(id));
        balanceOf[from][sid] -= amount;
        balanceOf[to][sid] += amount;
        plugin.onTransfer(id, from, to, amount);
    }

    function migrate(PoolId from, PoolId to, address owner, uint256 amount) external {
        balanceOf[owner][uint256(PoolId.unwrap(from))] -= amount;
        balanceOf[owner][uint256(PoolId.unwrap(to))] += amount;
        plugin.onMigrate(from, to, owner, amount, amount);
    }
}

/// @notice The example plug-in must trust only its hook, and its points must add up exactly: one per share per second
///         held, for every account, whatever transfers, self-transfers, zero amounts, withdrawals and migrations happen.
contract StrangerRegistryPointsTest is Test {
    StrangerRegistryMockHook internal mock;
    ProviderPoints internal points;
    address[3] internal who;
    PoolId[2] internal pools;
    address internal stranger = makeAddr("stranger");

    // The model: for each pool and account, the shares since the last told change, when, and the points to then.
    mapping(uint256 => mapping(address => uint256)) internal bal;
    mapping(uint256 => mapping(address => uint256)) internal at;
    mapping(uint256 => mapping(address => uint256)) internal pts;
    // And for each pool the same for its whole supply.
    uint256[2] internal supply;
    uint256[2] internal supplyAt;
    uint256[2] internal supplyPts;

    function setUp() public {
        vm.warp(1_800_000_000);
        mock = new StrangerRegistryMockHook();
        points = new ProviderPoints(Access0x1V4Hook(payable(address(mock))));
        mock.setPlugin(points);
        who = [makeAddr("alice"), makeAddr("bob"), makeAddr("carol")];
        pools = [PoolId.wrap(keccak256("poolA")), PoolId.wrap(keccak256("poolB"))];
    }

    // ── only the hook ────────────────────────────────────────────────────────────────────────

    /// @notice S4: nobody but the hook can tell the plug-in anything: each of the four calls reverts NotTheHook for any
    ///         caller, pool, account and amount, and no account's points move.
    function testFuzz_stranger_S4_onlyTheHookTellsThePlugin(address caller, bytes32 pid, address acct, uint256 n)
        public
    {
        vm.assume(caller != address(mock));
        PoolId id = PoolId.wrap(pid);
        vm.startPrank(caller);
        vm.expectRevert(ProviderPoints.NotTheHook.selector);
        points.onDeposit(id, acct, n, n, n);
        vm.expectRevert(ProviderPoints.NotTheHook.selector);
        points.onWithdraw(id, acct, n, n, n);
        vm.expectRevert(ProviderPoints.NotTheHook.selector);
        points.onMigrate(id, id, acct, n, n);
        vm.expectRevert(ProviderPoints.NotTheHook.selector);
        points.onTransfer(id, acct, caller, n);
        vm.stopPrank();
        assertEq(points.points(id, acct), 0);
        assertEq(points.points(id, caller), 0);
    }

    /// @notice S2: an account that never held a share has no points however long it waits and whoever it asks to tell the
    ///         plug-in; points come only from shares the hook says the account holds.
    function testFuzz_stranger_S2_noSharesNoPoints(uint256 wait) public {
        wait = bound(wait, 0, 100 * 365 days);
        mock.mint(pools[0], who[0], 1e21);
        vm.startPrank(stranger);
        vm.expectRevert(ProviderPoints.NotTheHook.selector);
        points.onDeposit(pools[0], stranger, 1e30, 0, 0);
        vm.stopPrank();
        vm.warp(block.timestamp + wait);
        assertEq(points.points(pools[0], stranger), 0, "points from nothing");
        assertEq(points.points(pools[1], who[0]), 0, "points in a pool the account never held");
        assertEq(points.points(pools[0], who[0]), 1e21 * wait);
    }

    // ── the model ────────────────────────────────────────────────────────────────────────────

    function _sync(uint256 p, address a) internal {
        pts[p][a] += bal[p][a] * (block.timestamp - at[p][a]);
        at[p][a] = block.timestamp;
        bal[p][a] = mock.balanceOf(a, uint256(PoolId.unwrap(pools[p])));
    }

    function _syncSupply(uint256 p, uint256 newSupply) internal {
        supplyPts[p] += supply[p] * (block.timestamp - supplyAt[p]);
        supplyAt[p] = block.timestamp;
        supply[p] = newSupply;
    }

    function _expected(uint256 p, address a) internal view returns (uint256) {
        return pts[p][a] + bal[p][a] * (block.timestamp - at[p][a]);
    }

    function _check(uint256[2][3] memory last) internal returns (uint256[2][3] memory now_) {
        uint256 total0;
        uint256 total1;
        for (uint256 a; a < 3; a++) {
            for (uint256 p; p < 2; p++) {
                uint256 got = points.points(pools[p], who[a]);
                assertEq(got, _expected(p, who[a]), "points are not shares times seconds held");
                assertGe(got, last[a][p], "an account's points went down");
                now_[a][p] = got;
                if (p == 0) total0 += got;
                else total1 += got;
            }
        }
        // Points add up: what every account holds is exactly the integral of the pool's supply.
        assertEq(total0, supplyPts[0] + supply[0] * (block.timestamp - supplyAt[0]), "pool 0 points do not add up");
        assertEq(total1, supplyPts[1] + supply[1] * (block.timestamp - supplyAt[1]), "pool 1 points do not add up");
    }

    /// @notice S2: for any sequence of deposits, withdrawals, transfers (including to oneself and of zero), migrations
    ///         and waits, each account's points are exactly the shares it held times the seconds it held them, never fall,
    ///         and together add up to the integral of the pool's supply: nobody mints points by moving shares around.
    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_stranger_S2_pointsAddUpExactly(uint256 seed, uint8 steps) public {
        steps = uint8(bound(steps, 1, 12));
        uint256[2][3] memory last;
        for (uint256 i; i < steps; i++) {
            uint256 r = uint256(keccak256(abi.encode(seed, i)));
            vm.warp(block.timestamp + (r >> 200) % 3 days);
            uint256 p = (r >> 8) % 2;
            address a = who[(r >> 16) % 3];
            address b = who[(r >> 24) % 3];
            uint256 have = mock.balanceOf(a, uint256(PoolId.unwrap(pools[p])));
            uint256 op = r % 6;
            if (op == 0) {
                uint256 amt = (r >> 32) % 1e24;
                _syncSupply(p, supply[p] + amt);
                mock.mint(pools[p], a, amt);
                _sync(p, a);
            } else if (op == 1) {
                uint256 amt = have == 0 ? 0 : (r >> 32) % (have + 1);
                _syncSupply(p, supply[p] - amt);
                mock.burn(pools[p], a, amt);
                _sync(p, a);
            } else if (op == 2 || op == 3) {
                uint256 amt = have == 0 ? 0 : (r >> 32) % (have + 1);
                if (op == 3) b = a; // to oneself
                mock.move(pools[p], a, b, amt);
                _sync(p, a);
                _sync(p, b);
            } else if (op == 4) {
                mock.move(pools[p], a, b, 0); // zero
                _sync(p, a);
                _sync(p, b);
            } else {
                uint256 amt = have == 0 ? 0 : (r >> 32) % (have + 1);
                uint256 q = 1 - p;
                _syncSupply(p, supply[p] - amt);
                _syncSupply(q, supply[q] + amt);
                mock.migrate(pools[p], pools[q], a, amt);
                _sync(p, a);
                _sync(q, a);
            }
            last = _check(last);
        }
    }
}

/// @notice The same plug-in behind the real hook: points follow the hook's own balances through deposits, transfers and
///         withdrawals, and a stranger can neither tell the plug-in nor get points for shares it does not hold.
contract StrangerRegistryHookPointsTest is StrangerRegistryBase {
    using PoolIdLibrary for PoolKey;

    ProviderPoints internal points;
    PoolKey internal k;
    PoolId internal id;

    function setUp() public override {
        super.setUp();
        points = new ProviderPoints(hook);
        k = _open(1100, address(strategy), address(registry), address(points));
        id = k.toId();
    }

    /// @notice S2: through the real hook, points are the hook's balance times time: after a deposit, a partial transfer, a
    ///         transfer of zero, a transfer to oneself and a withdrawal, every account holds exactly shares times seconds.
    /// forge-config: default.fuzz.runs = 64
    function testFuzz_stranger_S2_realHookPointsAreSharesTimesSeconds(uint256 move, uint256 dt1, uint256 dt2) public {
        _deposit(k, alice, 1e21);
        uint256 t0 = block.timestamp;
        uint256 held = hook.balanceOf(alice, _sid(k));
        move = bound(move, 0, held);
        dt1 = bound(dt1, 0, 30 days);
        dt2 = bound(dt2, 0, 30 days);
        vm.warp(t0 + dt1);
        vm.prank(alice);
        hook.transfer(bob, _sid(k), move);
        vm.prank(alice);
        hook.transfer(alice, _sid(k), held - move); // to oneself
        vm.prank(bob);
        hook.transfer(bob, _sid(k), 0); // zero
        vm.warp(block.timestamp + dt2);
        assertEq(points.points(id, alice), held * dt1 + (held - move) * dt2, "alice's points");
        assertEq(points.points(id, bob), move * dt2, "bob's points");
        assertEq(points.points(id, carol), 0, "carol was never in it");
        assertEq(points.points(id, stranger), 0);
        // After a full exit, the shares stop earning.
        _withdrawAll(k, alice);
        uint256 frozen = points.points(id, alice);
        vm.warp(block.timestamp + 365 days);
        assertEq(points.points(id, alice), frozen, "points kept growing after a full exit");
    }

    /// @notice S4: no one but the real hook tells the plug-in: a stranger, the pool's curator and the pool's Safe all
    ///         revert NotTheHook, and a transfer that only they ask for moves nobody's points.
    function test_stranger_S4_onlyTheRealHookTellsThePlugin() public {
        _deposit(k, alice, 1e21);
        address[3] memory callers = [stranger, curator, safe];
        for (uint256 i; i < callers.length; i++) {
            vm.prank(callers[i]);
            vm.expectRevert(ProviderPoints.NotTheHook.selector);
            points.onTransfer(id, alice, callers[i], 1e21);
        }
        vm.warp(block.timestamp + 1 days);
        assertEq(points.points(id, stranger), 0);
        assertEq(points.points(id, alice), hook.balanceOf(alice, _sid(k)) * 1 days);
    }
}
