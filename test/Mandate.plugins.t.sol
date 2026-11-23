// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Vm} from "forge-std/Vm.sol";
import {Fixture} from "./utils/Fixture.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {Store} from "../src/libraries/Store.sol";
import {IMandatePlugin} from "../src/libraries/Plugins.sol";
import {Mandate} from "../src/Mandate.sol";
import {Standing} from "../src/libraries/Standing.sol";

/// Keeps its own book of who holds what, from the notices alone (what a rewards plug-in would do).
contract Recorder is IMandatePlugin {
    mapping(address => int256) public tally;
    uint256 public calls;

    function onMandate(PoolId, uint8 what, address from, address to, uint256 shares) external {
        if (what == 1) tally[to] += int256(shares);
        else if (what == 2) tally[from] -= int256(shares);
        else {
            tally[from] -= int256(shares);
            tally[to] += int256(shares);
        }
        ++calls;
    }
}

contract Reverts is IMandatePlugin {
    function onMandate(PoolId, uint8, address, address, uint256) external pure {
        revert("no");
    }
}

contract BurnsGas is IMandatePlugin {
    uint256 public n;

    function onMandate(PoolId, uint8, address, address, uint256) external {
        while (true) ++n;
    }
}

contract HugeAnswer {
    fallback() external {
        assembly {
            return(0, 60000)
        }
    }
}

contract ReEnters is IMandatePlugin {
    Mandate immutable hook;
    PoolKey key;
    bool public got;

    constructor(Mandate h) {
        hook = h;
    }

    function setKey(PoolKey memory k) external {
        key = k;
    }

    function onMandate(PoolId, uint8, address, address, uint256) external {
        // try to take shares out while the hook is mid-action; the lock must refuse
        try hook.exit(key, 1, 0, 0, address(this), block.timestamp) {
            got = true;
        } catch {}
    }
}

/// M9, the plug-in, from the outside: it is told exactly what happened after the money moved, it can never stop
/// JOIN, LEAVE, TRANSFER, SWITCH or a standing order, and a caller cannot starve its notice by choosing the gas.
contract MandatePluginsTest is Fixture {
    using PoolIdLibrary for PoolKey;

    uint256 constant LOCKED = 1_000; // PoolMath.LOCKED_SHARES, locked for ever by the first deposit

    function _openWith(address plugin) internal {
        Store.Settings memory s = _settings();
        s.plugin = plugin;
        _openPool(key, s, 1200);
    }

    function _shareId() internal view returns (uint256) {
        return uint256(PoolId.unwrap(id));
    }

    // ---- told exactly ----

    function test_join_leave_transfer_eachTellThePluginExactlyWhatHappened() public {
        Recorder r = new Recorder();
        _openWith(address(r));
        _fund(alice);
        vm.expectCall(address(r), abi.encodeCall(IMandatePlugin.onMandate, (id, 1, alice, bob, 1e18 - LOCKED)));
        vm.prank(alice);
        hook.join(key, 1e18, type(uint256).max, type(uint256).max, bob, block.timestamp);

        vm.expectCall(address(r), abi.encodeCall(IMandatePlugin.onMandate, (id, 3, bob, alice, 3e17)));
        vm.prank(bob);
        hook.transfer(alice, _shareId(), 3e17);

        vm.prank(alice);
        hook.setOperator(stranger, true);
        vm.expectCall(address(r), abi.encodeCall(IMandatePlugin.onMandate, (id, 3, alice, bob, 1e17)));
        vm.prank(stranger);
        hook.transferFrom(alice, bob, _shareId(), 1e17);

        vm.expectCall(address(r), abi.encodeCall(IMandatePlugin.onMandate, (id, 2, bob, stranger, 2e17)));
        vm.prank(bob);
        hook.exit(key, 2e17, 0, 0, stranger, block.timestamp);

        assertEq(r.calls(), 4);
        assertEq(r.tally(alice), int256(_shares(alice)));
        assertEq(r.tally(bob), int256(_shares(bob)));
    }

    function test_switch_tellsALeaveOfTheOldPoolAndAJoinOfTheNew() public {
        Recorder r = new Recorder();
        _openWith(address(r));
        PoolKey memory other = _keyWith(FEE, 10);
        Store.Settings memory s = _settings();
        s.plugin = address(r);
        _openPool(other, s, 1200);
        _fund(alice);
        _join(alice, 1e18);
        vm.expectCall(address(r), abi.encodeCall(IMandatePlugin.onMandate, (id, 2, alice, alice, 5e17)));
        vm.expectCall(address(r), abi.encodeCall(IMandatePlugin.onMandate, (other.toId(), 1, alice, alice, 1e17 - LOCKED)));
        vm.prank(alice);
        hook.switchPool(key, other, 5e17, 1e17, 0, 0, block.timestamp);
        assertEq(r.calls(), 3);
    }

    function test_aPoolWithoutAPlugin_tellsNobody_andOpenRefusesOneWithNoCode() public {
        Store.Settings memory s = _settings();
        s.plugin = makeAddr("eoa");
        vm.prank(curator);
        vm.expectRevert(IMandate.BadPlugin.selector);
        hook.open(key, s, 1200);
        _open();
        _fund(alice);
        vm.recordLogs();
        _join(alice, 1e18);
        _exit(alice, 1e17);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            assertTrue(logs[i].topics.length == 0 || logs[i].topics[0] != IMandate.PluginSkipped.selector);
        }
        assertEq(hook.settingsOf(id).plugin, address(0));
    }

    // ---- a hostile plug-in stops nothing ----

    function _hostile(address plugin, bool skips) internal {
        _openWith(plugin);
        _fund(alice);
        if (skips) {
            vm.expectEmit(true, false, false, true, address(hook));
            emit IMandate.PluginSkipped(id, 1);
        }
        _join(alice, 1e18);
        uint256 a = _shares(alice);
        assertEq(a, 1e18 - LOCKED);
        if (skips) {
            vm.expectEmit(true, false, false, true, address(hook));
            emit IMandate.PluginSkipped(id, 3);
        }
        vm.prank(alice);
        hook.transfer(bob, _shareId(), 1e17);
        assertEq(_shares(bob), 1e17);
        if (skips) {
            vm.expectEmit(true, false, false, true, address(hook));
            emit IMandate.PluginSkipped(id, 2);
        }
        _exit(alice, 4e17);
        assertEq(_shares(alice), a - 5e17);
        _exit(bob, 1e17);
        assertEq(_shares(bob), 0);
    }

    function test_aPluginThatReverts_stopsNothing() public {
        _hostile(address(new Reverts()), true);
    }

    function test_aPluginThatBurnsAllItsGas_stopsNothing() public {
        _hostile(address(new BurnsGas()), true);
    }

    function test_aPluginWithAHugeAnswer_stopsNothing() public {
        _hostile(address(new HugeAnswer()), false);
    }

    function test_aPluginThatReEnters_isRefusedByTheLock_andStopsNothing() public {
        ReEnters p = new ReEnters(hook);
        p.setKey(key);
        _hostile(address(p), false);
        assertFalse(p.got());
    }

    // ---- the notice cannot be starved ----

    /// Every gas limit from too little to plenty: either the whole exit reverts, or it went through AND the
    /// plug-in was told. Never an exit that the plug-in did not hear about.
    function test_noGasLimitGivesAnExitThePluginDidNotHear() public {
        Recorder r = new Recorder();
        _openWith(address(r));
        _fund(alice);
        _join(alice, 1e18);
        uint256 told;
        uint256 refused;
        for (uint256 g = 120_000; g <= 700_000; g += 4_000) {
            uint256 snap = vm.snapshotState();
            uint256 before = r.calls();
            vm.prank(alice);
            (bool ok,) = address(hook).call{gas: g}(
                abi.encodeCall(hook.exit, (key, 1e17, 0, 0, alice, block.timestamp))
            );
            if (ok) {
                assertEq(r.calls(), before + 1, "an exit went through unheard");
                assertEq(r.tally(alice), int256(_shares(alice)));
                ++told;
            } else {
                assertEq(_shares(alice), 1e18 - LOCKED);
                ++refused;
            }
            vm.revertToState(snap);
        }
        assertGt(told, 0);
        assertGt(refused, 0);
    }

    function test_tooLittleGasForThePlugin_revertsByName() public {
        Recorder r = new Recorder();
        _openWith(address(r));
        _fund(alice);
        _join(alice, 1e18);
        // find the smallest gas at which the exit goes through, then show one step below it names PluginGas
        uint256 g = 120_000;
        while (true) {
            uint256 snap = vm.snapshotState();
            vm.prank(alice);
            (bool ok,) = address(hook).call{gas: g}(abi.encodeCall(hook.transfer, (bob, _shareId(), 1)));
            vm.revertToState(snap);
            if (ok) break;
            g += 500;
        }
        vm.prank(alice);
        (bool ok2, bytes memory why) = address(hook).call{gas: g - 500}(abi.encodeCall(hook.transfer, (bob, _shareId(), 1)));
        assertFalse(ok2);
        assertEq(bytes4(why), IMandate.PluginGas.selector);
    }

    // ---- the tally equals the book ----

    function testFuzz_aRecordersTally_equalsBalanceOf(uint256 seed) public {
        Recorder r = new Recorder();
        _openWith(address(r));
        _fund(alice);
        _fund(bob);
        _join(alice, 1e18);
        address[2] memory who = [alice, bob];
        for (uint256 i; i < 12; ++i) {
            uint256 x = uint256(keccak256(abi.encode(seed, i)));
            address a = who[x % 2];
            address b = who[(x >> 1) % 2];
            uint256 have = _shares(a);
            uint256 amount = bound(x >> 8, 1, 1e18);
            uint256 op = (x >> 4) % 3;
            if (op == 0) {
                vm.prank(a);
                hook.join(key, amount, type(uint256).max, type(uint256).max, b, block.timestamp);
            } else if (have == 0) {
                continue;
            } else if (op == 1) {
                _exit(a, bound(amount, 1, have));
            } else {
                vm.prank(a);
                hook.transfer(b, _shareId(), bound(amount, 1, have));
            }
        }
        assertEq(r.tally(alice), int256(_shares(alice)));
        assertEq(r.tally(bob), int256(_shares(bob)));
    }

    function test_aStandingOrder_isToldAsALeaveOfItsOwner() public {
        Recorder r = new Recorder();
        Store.Settings memory s = _settings();
        s.plugin = address(r);
        s.standing = 1;
        _openPool(key, s, 1200);
        (address owner, uint256 pk) = makeAddrAndKey("owner");
        _fund(owner);
        _join(owner, 1e18);
        Standing.Order memory o = Standing.Order({
            key: key,
            owner: owner,
            kind: Standing.EXIT_ABOVE,
            trigger: 0, // any live price is at or above it
            shares: 3e17,
            min0: 0,
            min1: 0,
            tipBps: 0,
            epoch: hook.orderEpochOf(owner),
            deadline: block.timestamp + 1 days
        });
        (uint8 v, bytes32 rr, bytes32 ss) = vm.sign(pk, hook.orderDigest(o));
        vm.expectCall(address(r), abi.encodeCall(IMandatePlugin.onMandate, (id, 2, owner, owner, 3e17)));
        vm.prank(stranger);
        hook.runOrder(o, abi.encodePacked(rr, ss, v));
        assertEq(r.tally(owner), int256(_shares(owner)));
    }
}
