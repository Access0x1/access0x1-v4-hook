// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {Store} from "../src/libraries/Store.sol";
import {StrategyRegistry} from "../src/helpers/StrategyRegistry.sol";

/// A registry whose answer the test chooses: listed, not listed, revert, burn gas, or an odd answer.
contract Moody {
    uint8 public mood; // 0 no, 1 yes, 2 revert, 3 burn gas, 4 answers 2, 5 answers 33 bytes of 1

    function set(uint8 m) external {
        mood = m;
    }

    function listed(address) external view returns (bool) {
        uint8 m = mood;
        if (m == 1) return true;
        if (m == 2) revert("no");
        if (m == 3) while (true) {}
        if (m == 4) {
            assembly {
                mstore(0, 2)
                return(0, 32)
            }
        }
        if (m == 5) {
            assembly {
                mstore(0, 1)
                mstore(32, 0)
                return(0, 33)
            }
        }
        return false;
    }
}

/// M10, the strategy registry, from the outside: OPEN needs the curator listed, JOIN asks again every time, a
/// removal (after 48 hours in public) makes the pool close-only, and nothing about leaving ever asks the registry.
contract MandateRegistryTest is Fixture {
    using PoolIdLibrary for PoolKey;

    address safe = makeAddr("safe");
    address app = makeAddr("app");
    StrategyRegistry registry;

    function setUp() public override {
        super.setUp();
        address[] memory first = new address[](1);
        first[0] = curator;
        registry = new StrategyRegistry(safe, first);
    }

    function _openRegistered(address reg) internal {
        Store.Settings memory s = _settings();
        s.registry = reg;
        _openPool(key, s, 1200);
    }

    function _remove() internal {
        vm.prank(safe);
        registry.propose(curator, false);
        vm.warp(block.timestamp + 48 hours);
        registry.execute(curator, false);
        source.set(source.sqrtPriceX96(), block.timestamp); // Chainlink kept reporting: the price is live
    }

    // ---- OPEN ----

    function test_open_needsTheCuratorListed() public {
        Store.Settings memory s = _settings();
        s.registry = address(registry);
        s.curator = stranger;
        vm.prank(stranger);
        vm.expectRevert(IMandate.NotListed.selector);
        hook.open(key, s, 1200);
        _openRegistered(address(registry));
        assertEq(hook.settingsOf(id).registry, address(registry));
    }

    function test_open_refusesARegistryThatIsNotOne() public {
        Moody m = new Moody();
        Store.Settings memory s = _settings();
        address[4] memory bad = [makeAddr("eoa"), address(m), address(m), address(m)];
        uint8[4] memory moods = [0, 2, 3, 4];
        for (uint256 i; i < 4; ++i) {
            m.set(moods[i]);
            s.registry = bad[i];
            vm.prank(curator);
            vm.expectRevert(IMandate.NotListed.selector);
            hook.open(key, s, 1200);
        }
        m.set(5);
        s.registry = address(m);
        vm.prank(curator);
        vm.expectRevert(IMandate.NotListed.selector);
        hook.open(key, s, 1200);
    }

    // ---- removal: close only, exits untouched ----

    function test_removal_makesThePoolCloseOnly_andEveryWayOutStillWorks() public {
        Store.Settings memory s = _settings();
        s.registry = address(registry);
        s.shareBps = 1_000;
        address[] memory to = new address[](1);
        uint16[] memory bps = new uint16[](1);
        (to[0], bps[0]) = (app, 10_000);
        vm.prank(curator);
        hook.openWith(key, s, 1200, Store.Lists(new address[](0), new uint16[](0), to, bps));
        PoolKey memory other = _keyWith(FEE, 10);
        _openPool(other, _settings(), 1200);

        _fund(alice);
        _fund(bob);
        _join(alice, 1e18);
        _fundSwapper(stranger);
        _churn(stranger, 1e17, 3);
        hook.settle(key);

        _remove();
        vm.prank(bob);
        vm.expectRevert(IMandate.CloseOnly.selector);
        hook.join(key, 1e17, type(uint256).max, type(uint256).max, bob, block.timestamp);

        uint256 had = _shares(alice);
        _exit(alice, 1e17); // LEAVE
        vm.prank(alice);
        hook.switchPool(key, other, 2e17, 1e17, 0, 0, block.timestamp); // SWITCH out
        assertEq(_shares(alice), had - 3e17);
        vm.prank(app);
        (uint256 c0, uint256 c1) = hook.claimShare(key); // CLAIM SHARE
        assertGt(c0 + c1, 0);
        hook.settle(key); // SETTLE UP
        _exit(alice, _shares(alice)); // everything out
        assertEq(_shares(alice), 0);
    }

    function test_aRegistryThatBreaksAfterOpen_stopsNewMoney_andNothingElse() public {
        Moody m = new Moody();
        m.set(1);
        _openRegistered(address(m));
        _fund(alice);
        _join(alice, 1e18);
        uint8[4] memory moods = [2, 3, 4, 5];
        for (uint256 i; i < 4; ++i) {
            m.set(moods[i]);
            vm.prank(alice);
            vm.expectRevert(IMandate.CloseOnly.selector);
            hook.join(key, 1e15, type(uint256).max, type(uint256).max, alice, block.timestamp);
            _exit(alice, 1e15);
        }
        m.set(1);
        _join(alice, 1e15); // listed again: open again
    }

    function test_readdingTheCurator_reopensThePool() public {
        _openRegistered(address(registry));
        _fund(alice);
        _join(alice, 1e18);
        _remove();
        vm.prank(alice);
        vm.expectRevert(IMandate.CloseOnly.selector);
        hook.join(key, 1e17, type(uint256).max, type(uint256).max, alice, block.timestamp);
        vm.prank(safe);
        registry.propose(curator, true);
        vm.warp(block.timestamp + 48 hours);
        registry.execute(curator, true);
        source.set(source.sqrtPriceX96(), block.timestamp);
        _join(alice, 1e17);
    }

    // ---- the registry itself ----

    function testFuzz_aChange_runsOnlyAfterExactly48Hours(uint256 wait) public {
        wait = bound(wait, 0, 96 hours);
        vm.prank(safe);
        registry.propose(alice, true);
        uint256 t0 = block.timestamp;
        vm.warp(t0 + wait);
        if (wait < 48 hours) {
            vm.expectRevert(StrategyRegistry.TooEarly.selector);
            registry.execute(alice, true);
            assertFalse(registry.listed(alice));
        } else {
            vm.prank(stranger); // anyone may carry it out once the wait is over
            registry.execute(alice, true);
            assertTrue(registry.listed(alice));
        }
    }

    function test_onlyTheOwnerProposesOrCancels_andACancelledChangeNeverRuns() public {
        vm.prank(stranger);
        vm.expectRevert(StrategyRegistry.NotOwner.selector);
        registry.propose(stranger, true);
        vm.startPrank(safe);
        registry.propose(curator, false);
        vm.expectRevert(StrategyRegistry.AlreadyProposed.selector);
        registry.propose(curator, false);
        vm.stopPrank();
        vm.prank(stranger);
        vm.expectRevert(StrategyRegistry.NotOwner.selector);
        registry.cancel(curator, false);
        vm.prank(safe);
        registry.cancel(curator, false);
        vm.warp(block.timestamp + 48 hours);
        vm.expectRevert(StrategyRegistry.NotProposed.selector);
        registry.execute(curator, false);
        assertTrue(registry.listed(curator));
        vm.expectRevert(StrategyRegistry.BadOwner.selector);
        new StrategyRegistry(address(0), new address[](0));
    }

    /// The Safe cannot withdraw a proposal nobody made; one that was made and withdrawn cannot be withdrawn twice.
    function test_cancel_ofNothingProposed_isRefused() public {
        vm.startPrank(safe);
        vm.expectRevert(StrategyRegistry.NotProposed.selector);
        registry.cancel(stranger, true);
        registry.propose(stranger, true);
        registry.cancel(stranger, true);
        vm.expectRevert(StrategyRegistry.NotProposed.selector);
        registry.cancel(stranger, true);
        vm.stopPrank();
        assertFalse(registry.listed(stranger));
    }
}
