// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Vm} from "forge-std/Vm.sol";
import {Fixture} from "./utils/Fixture.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {Mandate} from "../src/Mandate.sol";
import {Store} from "../src/libraries/Store.sol";
import {Intents} from "../src/libraries/Intents.sol";
import {Standing} from "../src/libraries/Standing.sol";

/// A token that, while the hook takes it from a joiner, tries every one of the hook's verbs and records each answer.
contract EveryVerbToken is MockERC20("Every", "EV", 18) {
    Mandate public hook;
    bytes[] calls;
    bytes4[] public answers;
    bool armed;

    function arm(Mandate hook_, bytes[] memory calls_) external {
        hook = hook_;
        for (uint256 i; i < calls_.length; ++i) calls.push(calls_[i]);
        armed = true;
    }

    function answerCount() external view returns (uint256) {
        return answers.length;
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        if (armed) {
            armed = false;
            for (uint256 i; i < calls.length; ++i) {
                (bool ok, bytes memory why) = address(hook).call(calls[i]);
                answers.push(ok ? bytes4(0xffffffff) : bytes4(why));
            }
        }
        return super.transferFrom(from, to, amount);
    }
}

/// Mandate's edges, from the outside: every verb is shut while another runs; a pool that was never opened is refused
/// by every verb that reaches its books; an empty wait, a late switch and a switch between two pairs are refused; and
/// a range the curator's signed width placed is not moved again by the rule in the same block.
contract MandateEdgesTest is Fixture {
    using PoolIdLibrary for PoolKey;

    uint256 constant CURATOR_KEY = 0xC0FFEE;
    address swapper = makeAddr("swapper");

    function setUp() public override {
        super.setUp();
        curator = vm.addr(CURATOR_KEY);
    }

    function _ready() internal {
        _open(); // range -600..600, offset limit 120
        _fund(alice);
        _fundSwapper(swapper);
        _join(alice, 1e18);
    }

    function _verbs(PoolKey memory k) internal view returns (bytes[] memory c) {
        uint256 shareId = uint256(PoolId.unwrap(k.toId()));
        uint256 t = block.timestamp;
        Store.Lists memory none;
        Standing.Order memory o;
        o.key = k;
        o.owner = alice;
        o.deadline = t;
        c = new bytes[](22);
        c[0] = abi.encodeCall(Mandate.open, (_keyWith(500, 10), _settings(), 1200));
        c[1] = abi.encodeCall(Mandate.openWith, (_keyWith(500, 10), _settings(), 1200, none));
        c[2] = abi.encodeCall(Mandate.join, (k, 1e18, type(uint256).max, type(uint256).max, alice, t));
        c[3] = abi.encodeCall(Mandate.exit, (k, 1, 0, 0, alice, t));
        c[4] = abi.encodeCall(Mandate.switchPool, (k, k, 1, 1, 0, 0, t));
        c[5] = abi.encodeCall(Mandate.steer, (k, 600, address(0), t, ""));
        c[6] = abi.encodeCall(Mandate.admit, (k, alice, new bytes32[](0)));
        c[7] = abi.encodeCall(Mandate.runOrder, (o, ""));
        c[8] = abi.encodeCall(Mandate.cancelOrders, ());
        c[9] = abi.encodeCall(Mandate.claimShare, (k));
        c[10] = abi.encodeCall(Mandate.place, (k, 0, true, 1));
        c[11] = abi.encodeCall(Mandate.placeFor, (k, 0, true, 1, alice));
        c[12] = abi.encodeCall(Mandate.cancel, (k, 0, true));
        c[13] = abi.encodeCall(Mandate.take, (k, 0, true, 0));
        c[14] = abi.encodeCall(Mandate.takeFor, (k, 0, true, 0, alice));
        c[15] = abi.encodeCall(Mandate.park, (k, true, 1, 0, 0));
        c[16] = abi.encodeCall(Mandate.takeBack, (k, 1));
        c[17] = abi.encodeCall(Mandate.settle, (k));
        c[18] = abi.encodeCall(Mandate.transfer, (bob, shareId, 0));
        c[19] = abi.encodeCall(Mandate.transferFrom, (alice, bob, shareId, 0));
        c[20] = abi.encodeCall(Mandate.approve, (bob, shareId, 0));
        c[21] = abi.encodeCall(Mandate.setOperator, (bob, true));
    }

    /// Every verb of the hook, tried by a token while the hook is taking it from a joiner: each one is Locked, and the
    /// join itself goes through once.
    function test_whileOneVerbRuns_everyVerbIsLocked() public {
        EveryVerbToken evil = new EveryVerbToken();
        MockERC20 plain = new MockERC20("Plain", "P", 18);
        (address a, address b) = address(evil) < address(plain) ? (address(evil), address(plain)) : (address(plain), address(evil));
        PoolKey memory k = PoolKey(Currency.wrap(a), Currency.wrap(b), FEE, SPACING, IHooks(address(hook)));
        _openPool(k, _settings(), 1200);
        evil.mint(alice, 1e30);
        plain.mint(alice, 1e30);
        vm.startPrank(alice);
        evil.approve(address(hook), type(uint256).max);
        plain.approve(address(hook), type(uint256).max);
        bytes[] memory verbs = _verbs(k);
        evil.arm(hook, verbs);
        hook.join(k, 1e18, type(uint256).max, type(uint256).max, alice, block.timestamp);
        vm.stopPrank();
        assertEq(evil.answerCount(), verbs.length);
        for (uint256 i; i < verbs.length; ++i) {
            assertEq(evil.answers(i), IMandate.Locked.selector, string.concat("verb ", vm.toString(i)));
        }
        assertEq(hook.totalSupply(uint256(PoolId.unwrap(k.toId()))), 1e18);
    }

    /// A pool this hook never opened: waits, orders, signed ranges and standing orders all refuse it.
    function test_aPoolNeverOpened_isRefusedByEveryVerbThatReachesItsBooks() public {
        PoolKey memory never = _keyWith(500, 10);
        Standing.Order memory o;
        o.key = never;
        o.owner = alice;
        o.deadline = block.timestamp;
        vm.startPrank(alice);
        vm.expectRevert(IMandate.UnknownPool.selector);
        hook.park(never, true, 1e18, 0, 0);
        vm.expectRevert(IMandate.UnknownPool.selector);
        hook.takeBack(never, 1);
        vm.expectRevert(IMandate.UnknownPool.selector);
        hook.take(never, 0, true, 0);
        vm.expectRevert(IMandate.UnknownPool.selector);
        hook.takeFor(never, 0, true, 0, bob);
        vm.expectRevert(IMandate.UnknownPool.selector);
        hook.steer(never, 600, address(0), block.timestamp, "");
        vm.expectRevert(IMandate.UnknownPool.selector);
        hook.runOrder(o, "");
        vm.stopPrank();
    }

    /// A wait of nothing is refused; nothing is pulled.
    function test_anEmptyWait_isRefused() public {
        _ready();
        uint256 before = token0.balanceOf(alice);
        vm.prank(alice);
        vm.expectRevert(IMandate.BadOrder.selector);
        hook.park(key, true, 0, 0, 0);
        assertEq(token0.balanceOf(alice), before);
    }

    /// A switch after its deadline, or between pools of two different pairs, is refused; the shares stay put.
    function test_aLateSwitch_orOneBetweenTwoPairs_isRefused() public {
        _ready();
        MockERC20 other = new MockERC20("Other", "O", 18);
        PoolKey memory elsewhere = PoolKey(key.currency0, Currency.wrap(address(other)), FEE, SPACING, IHooks(address(hook)));
        if (address(other) < Currency.unwrap(key.currency0)) {
            elsewhere = PoolKey(Currency.wrap(address(other)), key.currency1, FEE, SPACING, IHooks(address(hook)));
        }
        uint256 held = _shares(alice);
        vm.startPrank(alice);
        vm.expectRevert(IMandate.Expired.selector);
        hook.switchPool(key, _keyWith(500, 10), held / 2, 1, 0, 0, block.timestamp - 1);
        vm.expectRevert(IMandate.NotSamePair.selector);
        hook.switchPool(key, elsewhere, held / 2, 1, 0, 0, block.timestamp);
        vm.stopPrank();
        assertEq(_shares(alice), held);
    }

    function _signed(int24 width, uint256 nonce, uint256 deadline) internal view returns (bytes memory) {
        bytes32 domain = keccak256(
            abi.encode(Intents.DOMAIN_TYPEHASH, keccak256("Mandate"), keccak256("1"), block.chainid, address(hook))
        );
        bytes32 typehash = keccak256("Width(bytes32 pool,int24 width,address sender,uint256 nonce,uint256 deadline)");
        bytes32 data = keccak256(abi.encode(typehash, PoolId.unwrap(id), width, address(0), nonce, deadline));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(CURATOR_KEY, keccak256(abi.encodePacked("\x19\x01", domain, data)));
        return abi.encodePacked(r, s, v);
    }

    /// The curator signs a width and the hook places it (-300..300 in this balanced pool). Chainlink then moves in the
    /// same block and the market follows it out of that range, so the rule would be due (plan 16, D2). The swaps of
    /// that block keep the signed range (the rule does not move it again); the first swap of the next block moves it,
    /// next to the price.
    function test_aSignedRange_isNotMovedAgainByTheRuleInItsOwnBlock() public {
        _ready();
        vm.roll(block.number + 1);
        hook.steer(key, 600, address(0), block.timestamp, _signed(600, 0, block.timestamp));
        Store.Book memory b = hook.bookOf(id);
        assertEq(b.lower, -300);
        assertEq(b.upper, 300);
        _chainlinkAt(900);
        _arbitrage(swapper); // the price leaves the signed range in the same block
        _nudge();
        b = hook.bookOf(id);
        assertEq(b.lower, -300);
        assertEq(b.upper, 300);
        vm.roll(block.number + 1);
        _chainlinkAt(900);
        _nudge();
        b = hook.bookOf(id);
        assertTrue(b.lower != -300, "the next block's first swap did not move the range");
        assertEq(b.upper - b.lower, 600);
        assertLe(b.lower, 900);
        assertGe(b.upper, 840);
    }

    /// The case where the rule WOULD be due right after a signed move in the same block. The market follows Chainlink
    /// to 2000, out of the range: the pool holds token1 only and floats. The curator's width is placed next to the
    /// price, under it. Chainlink then moves to 2,160 in the same block and the block's first swap takes the empty price
    /// to 2,100, so the rule is due (a one-coin range belongs next to the nearer price, 2,100: fix round D11). The
    /// block's first swap must not move the signed range again; the next block's first swap does (the control that the
    /// rule was due).
    function test_aSignedRangeNextToAFloatingPrice_isNotMovedAgainByTheBlocksFirstSwap() public {
        _ready();
        _chainlinkAt(2000);
        vm.roll(block.number + 1);
        _arbitrage(swapper); // the pool now holds token1 only, its price 2000, outside the range
        vm.roll(block.number + 1);
        hook.steer(key, 600, address(0), block.timestamp, _signed(600, 0, block.timestamp));
        Store.Book memory placed = hook.bookOf(id);
        assertLe(placed.upper, 1980, "control: a token1-only pool's range is placed under the price");
        // S9: Chainlink falls BELOW the pool's price in the same block. A token1-only range belongs next to the lower of
        // the two prices (Compass.side, fix rounds D11 and D15), so the rule is now due; with Chainlink above the price
        // (2,160, as this test had it) the lower price stayed the pool's and the rule was never due, so the guard was
        // not held (sabotage row edge-rule-moves-a-signed-range-again survived).
        _chainlinkAt(1880);

        vm.recordLogs();
        vm.prank(swapper); // the block's first swap: one unit, it only asks the rule
        (uint160 p0,) = _poolPrice();
        router.swap(key, SwapParams({zeroForOne: false, amountSpecified: -1, sqrtPriceLimitX96: p0 + 1}), _plain(), "");
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            // MUST NEVER HAPPEN: the rule moves a range a signed width placed in the same block
            assertTrue(logs[i].emitter != address(hook) || logs[i].topics[0] != IMandate.Moved.selector, "moved twice in a block");
        }
        Store.Book memory b = hook.bookOf(id);
        assertEq(b.lower, placed.lower, "the signed range was moved again");
        assertEq(b.upper, placed.upper);

        vm.roll(block.number + 1); // control: the next block's first swap is the rule's, and it is due
        (uint160 p1,) = _poolPrice();
        vm.prank(swapper);
        router.swap(key, SwapParams({zeroForOne: false, amountSpecified: -1, sqrtPriceLimitX96: p1 + 1}), _plain(), "");
        assertTrue(hook.bookOf(id).upper != placed.upper, "control: the rule was not due after all");
    }

    /// A swap of one unit, its limit one step past the pool's price: it asks the rule and moves (almost) nothing.
    function _nudge() internal {
        (uint160 p,) = _poolPrice();
        vm.prank(swapper);
        router.swap(key, SwapParams({zeroForOne: true, amountSpecified: -1, sqrtPriceLimitX96: p - 1}), _plain(), "");
    }

    /// At the edge of the tick range. The pool opens at one for one with an honest deposit (a first deposit holds at
    /// least 1,000 of each coin, plan 16 D3, so it cannot be joined at the edge), and Chainlink then falls to just above
    /// the lowest usable tick: the arbitrage takes the pool's token1 and the pool holds token0 only. Chainlink is walked
    /// down 100 ticks a block, each block's arbitrage pulling the pool after it. A one-coin range is placed above both
    /// prices (fix round D11), so it fits at this edge: every move keeps it inside the ticks v4 allows, above the price,
    /// and any refusal is said (OutOfBounds) with the range left where it was and the swap going on.
    function test_atTheEdgeOfTheTickRange_theRuleSaysWhyAndLeavesTheRange() public {
        _open(); // Chainlink at 0, range -600..600
        _fund(alice);
        _fundSwapper(swapper);
        _join(alice, 1e12);
        _chainlinkAt(-886_200);
        vm.roll(block.number + 1);
        vm.warp(block.timestamp + 12);
        _arbitrage(swapper);
        (, int24 walked) = _poolPrice();
        assertEq(walked, -886_200); // the pool is just above the edge, as Chainlink is
        int24 ref = -886_200;
        for (uint256 i; i < 9; ++i) {
            ref -= 100;
            vm.roll(block.number + 1);
            vm.warp(block.timestamp + 12);
            _chainlinkAt(ref);
            Store.Book memory was = hook.bookOf(id);
            _arbitrage(swapper);
            vm.roll(block.number + 1);
            vm.recordLogs();
            _nudge();
            Vm.Log[] memory logs = vm.getRecordedLogs();
            bool skipped;
            for (uint256 j; j < logs.length; ++j) {
                if (logs[j].emitter != address(hook) || logs[j].topics[0] != IMandate.RecentreSkipped.selector) continue;
                assertEq(bytes4(abi.decode(logs[j].data, (bytes4))), IMandate.OutOfBounds.selector);
                skipped = true;
            }
            Store.Book memory nowB = hook.bookOf(id);
            if (skipped) {
                assertEq(nowB.lower, was.lower); // left where it was
                assertEq(nowB.upper, was.upper);
            }
            // MUST NEVER HAPPEN: a range outside what v4 allows, or a token0 range under the price
            assertGe(nowB.lower, -887_220);
            assertLe(nowB.upper, 887_220);
            (, int24 tick) = _poolPrice();
            assertGt(nowB.lower, tick, "the token0 range is not above the price");
            assertTrue(tick == ref || tick == ref - 1, "the swap did not go on"); // a wei under Chainlink's price
        }
    }
}
