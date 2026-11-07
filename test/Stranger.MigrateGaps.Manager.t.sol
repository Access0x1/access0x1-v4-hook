// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {MockV3PositionManager} from "./utils/MockV3PositionManager.sol";
import {StrangerMigrateGapsBase, StrangerMigrateGapsPM} from "./utils/StrangerMigrateGaps.sol";
import {Access0x1Migrate} from "src/Access0x1Migrate.sol";
import {IV3PositionManager} from "src/interfaces/IV3PositionManager.sol";

/// @title StrangerMigrateGapsManagerTest
/// @notice The position manager is a contract the caller names, to `migrate` directly as well as through the NFT
///         callback. It answers `ownerOf`, `positions`, `decreaseLiquidity`, `collect`, `burn` and `WETH9` however it
///         likes. What must never happen: it moves a position that is not the caller's, takes from the holder it names,
///         blocks anyone else, or leaves anything in the migrator.
contract StrangerMigrateGapsManagerTest is StrangerMigrateGapsBase {
    using PoolIdLibrary for PoolKey;

    function setUp() public {
        _gapsSetUp();
    }

    // ── helpers ──────────────────────────────────────────────────────────────────────────────

    /// @dev A manager that is not one, set to pay `send` of each pool token and to say it paid `say`.
    function _liar(uint256 send, uint256 say) internal returns (StrangerMigrateGapsPM h) {
        h = new StrangerMigrateGapsPM(IV3PositionManager(address(pm)));
        h.aim(migrate);
        h.setOwner(mallory);
        _token(currency0).mint(address(h), send);
        _token(currency1).mint(address(h), send);
        h.setPay(_t0(), _t1(), send, send, say, say);
    }

    /// @dev Alice holds a real position that she has approved the migrator for, in both ways, and some tokens, shares
    ///      and standing approvals of her own: everything a hostile manager would like to reach.
    function _aliceStands(uint128 f0, uint128 f1, uint256 liq) internal returns (uint256 id) {
        _token(currency0).mint(address(pm), 1e20 + f0);
        _token(currency1).mint(address(pm), 1e20 + f1);
        id = pm.mint(alice, _t0(), _t1(), uint128(liq), liq == 0 ? 0 : 1e20, liq == 0 ? 0 : 1e20, f0, f1);
        _token(currency0).mint(alice, 9e18);
        _token(currency1).mint(alice, 9e18);
        vm.startPrank(alice);
        pm.approve(address(migrate), id);
        pm.setApprovalForAll(address(migrate), true);
        _token(currency0).approve(address(migrate), type(uint256).max);
        _token(currency1).approve(address(migrate), type(uint256).max);
        _token(currency0).approve(address(hook), type(uint256).max);
        _token(currency1).approve(address(hook), type(uint256).max);
        hook.deposit(key, 1e18, type(uint256).max, type(uint256).max);
        vm.stopPrank();
    }

    struct Alice {
        uint256 t0;
        uint256 t1;
        uint256 shares;
    }

    function _aliceNow() internal view returns (Alice memory a) {
        a = Alice(
            _token(currency0).balanceOf(alice), _token(currency1).balanceOf(alice), hook.balanceOf(alice, _sid(key))
        );
    }

    function _aliceUnmoved(Alice memory before) internal view {
        Alice memory a = _aliceNow();
        assertEq(a.t0, before.t0, "Alice's token0 moved");
        assertEq(a.t1, before.t1, "Alice's token1 moved");
        assertEq(a.shares, before.shares, "Alice's shares moved");
        assertEq(_token(currency0).allowance(alice, address(migrate)), type(uint256).max, "her approval was spent");
        assertEq(_token(currency1).allowance(alice, address(migrate)), type(uint256).max, "her approval was spent");
    }

    function _planTo(address to) internal view returns (Access0x1Migrate.Plan memory) {
        return _planFor(key, 0, to);
    }

    // ── S1: a manager that reads an approved position but acts as itself ─────────────────────

    /// @notice A stranger names a manager that reads Alice's real, approved position and forwards the calls that take it
    ///         apart to the real manager, and says the stranger owns it. The real manager sees the calls come from the
    ///         impostor, which Alice never approved: it refuses with its own error, by either entry path and whether the
    ///         position holds liquidity or only fees. Alice's NFT, tokens, shares and approvals are as they were.
    function test_stranger_S1_aManagerForwardingToARealPositionActsWithNoAuthorityOfTheMigrator() public {
        for (uint8 v; v < 4; v++) {
            bool feesOnly = v & 1 == 1;
            bool callback = v & 2 == 2;
            uint256 id = _aliceStands(feesOnly ? 5e19 : 0, feesOnly ? 5e19 : 0, feesOnly ? 0 : 1e18);
            Alice memory before = _aliceNow();
            StrangerMigrateGapsPM h = new StrangerMigrateGapsPM(IV3PositionManager(address(pm)));
            h.aim(migrate);
            h.setOwner(mallory);
            h.setForward(true);
            vm.expectRevert(MockV3PositionManager.NotApproved.selector);
            if (callback) {
                h.fire(mallory, id, abi.encode(_planTo(mallory)));
            } else {
                vm.prank(mallory);
                migrate.migrate(IV3PositionManager(address(h)), id, _planTo(mallory));
            }
            assertEq(pm.ownerOf(id), alice, "Alice's position moved");
            (,,,,,,, uint128 liquidity,,,, uint128 owed1) = pm.positions(id);
            assertEq(liquidity, feesOnly ? 0 : 1e18, "her liquidity was taken apart");
            assertEq(owed1, feesOnly ? 5e19 : 0, "her fees were collected");
            assertEq(hook.balanceOf(mallory, _sid(key)), 0, "the stranger got shares");
            assertEq(_token(currency0).balanceOf(mallory), 0, "the stranger got tokens");
            _aliceUnmoved(before);
            _nothingStays();
        }
    }

    /// @notice A manager that says Alice owns the position is refused by the migrator's own owner check, with its own
    ///         error, before the manager is asked to move anything: the caller is not Alice.
    function test_stranger_S1_aManagerThatNamesAnotherHolderAsTheOwnerIsRefusedByTheOwnerCheck() public {
        uint256 id = _aliceStands(0, 0, 1e18);
        Alice memory before = _aliceNow();
        StrangerMigrateGapsPM h = _liar(1e19, 1e19);
        h.setOwner(alice);
        vm.prank(mallory);
        vm.expectRevert(Access0x1Migrate.NotTheOwner.selector);
        migrate.migrate(IV3PositionManager(address(h)), id, _planTo(mallory));
        assertEq(h.calls(), 0, "the impostor was asked to move something");
        assertEq(hook.balanceOf(mallory, _sid(key)), 0, "the stranger got shares");
        _aliceUnmoved(before);
        _nothingStays();
    }

    // ── S1: an NFT that was sent here the unsafe way ─────────────────────────────────────────

    /// @notice A position NFT that its holder sent to the migrator with a plain `transferFrom` (no callback, so no
    ///         move) is the migrator's by the manager's books. A stranger cannot take it: `migrate` refuses him with the
    ///         owner check's error, and a manager that forwards to the real one acts with no authority there.
    function test_stranger_S1_aPositionSentHereWithoutTheCallbackCannotBeTakenByAStranger() public {
        uint256 id = _aliceStands(0, 0, 1e18);
        vm.prank(alice);
        pm.transferFrom(alice, address(migrate), id);
        vm.prank(mallory);
        vm.expectRevert(Access0x1Migrate.NotTheOwner.selector);
        migrate.migrate(IV3PositionManager(address(pm)), id, _planTo(mallory));
        StrangerMigrateGapsPM h = new StrangerMigrateGapsPM(IV3PositionManager(address(pm)));
        h.aim(migrate);
        h.setForward(true);
        vm.expectRevert(MockV3PositionManager.NotApproved.selector);
        h.fire(mallory, id, abi.encode(_planTo(mallory)));
        assertEq(pm.ownerOf(id), address(migrate), "the position left the migrator");
        assertEq(hook.balanceOf(mallory, _sid(key)), 0, "the stranger got shares");
    }

    // ── S1: a manager that names a holder who did not ask ────────────────────────────────────

    /// @notice A contract that answers `positions` but is not a manager calls the callback naming Alice as the holder, with
    ///         the recipient left empty (so the shares and the dust go to her) or set to the stranger. It pays with its
    ///         own tokens: Alice's tokens, shares and approvals are never touched, and what is created is exactly what
    ///         those tokens buy, for the one named.
    function test_stranger_S1_aManagerNamingAliceAsHolderCreatesOnlyWhatItPaidAndTakesNothingFromHer() public {
        _aliceStands(0, 0, 1e18);
        _naming(address(0), alice);
        _naming(mallory, mallory);
    }

    function _naming(address to, address who) internal {
        StrangerMigrateGapsPM h = _liar(1e19, 1e19);
        Alice memory before = _aliceNow();
        Alice memory had =
            Alice(_token(currency0).balanceOf(who), _token(currency1).balanceOf(who), hook.balanceOf(who, _sid(key)));
        hook.checkpoint(key);
        uint256 expect = lens.sharesFor(hook, key.toId(), 1e19, 1e19);
        (uint256 c0, uint256 c1) = lens.cost(hook, key.toId(), expect);
        h.fire(alice, 1, abi.encode(_planFor(key, expect, to)));
        assertEq(hook.balanceOf(who, _sid(key)) - had.shares, expect, "the shares are not what the tokens buy");
        assertEq(_token(currency0).balanceOf(who) - had.t0, 1e19 - c0, "the dust of token0 is wrong");
        assertEq(_token(currency1).balanceOf(who) - had.t1, 1e19 - c1, "the dust of token1 is wrong");
        // Alice's own tokens and shares are what they were, apart from what was given to her; her approvals stand.
        if (who != alice) _aliceUnmoved(before);
        assertEq(_token(currency0).allowance(alice, address(migrate)), type(uint256).max, "her approval was spent");
        assertEq(_token(currency1).allowance(alice, address(migrate)), type(uint256).max, "her approval was spent");
        _nothingStays();
        _noApproval(address(h));
    }
}
