// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {MockV3PositionManager} from "./utils/MockV3PositionManager.sol";
import {StrangerMigrateGapsBase, StrangerMigrateGapsHook} from "./utils/StrangerMigrateGaps.sol";
import {Access0x1Migrate} from "src/Access0x1Migrate.sol";
import {IV3PositionManager} from "src/interfaces/IV3PositionManager.sol";

/// @title StrangerMigrateGapsHookTest
/// @notice `Plan.hook` is a contract the caller names; the migrator calls it (checkpoint, deposit, transfer, balanceOf)
///         and approves it the position's tokens. Here it is hostile in each of those four calls. What must never
///         happen: anyone but the caller loses anything, anything is left in the migrator, or an approval remains.
contract StrangerMigrateGapsHookTest is StrangerMigrateGapsBase {
    using PoolIdLibrary for PoolKey;

    uint8 internal constant PHASES = 4;
    bytes4 internal constant GUARD = ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector;

    function setUp() public {
        _gapsSetUp();
    }

    // ── helpers ──────────────────────────────────────────────────────────────────────────────

    function _positionFor(address who, uint256 p0, uint256 p1) internal returns (uint256 id) {
        _token(currency0).mint(address(pm), p0);
        _token(currency1).mint(address(pm), p1);
        id = pm.mint(who, _t0(), _t1(), 1e18, p0, p1, 0, 0);
    }

    function _hostile(StrangerMigrateGapsHook.Attack a, StrangerMigrateGapsHook.Phase p)
        internal
        returns (StrangerMigrateGapsHook h)
    {
        h = new StrangerMigrateGapsHook(address(hook), migrate);
        h.arm(a, p);
    }

    /// @dev `who` moves position `id` by the two-step way or by the one-signature way, with `p` as the plan.
    function _run(bool twoStep, uint256 id, address who, Access0x1Migrate.Plan memory p) internal {
        vm.startPrank(who);
        if (twoStep) {
            pm.approve(address(migrate), id);
            migrate.migrate(IV3PositionManager(address(pm)), id, p);
        } else {
            pm.safeTransferFrom(who, address(migrate), id, abi.encode(p));
        }
        vm.stopPrank();
    }

    /// @dev Alice's position, standing approvals and balances: what a hostile plan must leave alone.
    function _aliceStands() internal returns (uint256 id) {
        id = _position(1e20, 1e20, 0, 0);
        _token(currency0).mint(alice, 7e18);
        _token(currency1).mint(alice, 7e18);
        vm.startPrank(alice);
        pm.approve(address(migrate), id);
        pm.setApprovalForAll(address(migrate), true);
        _token(currency0).approve(address(migrate), type(uint256).max);
        _token(currency1).approve(address(migrate), type(uint256).max);
        _token(currency0).approve(address(hook), type(uint256).max);
        _token(currency1).approve(address(hook), type(uint256).max);
        vm.stopPrank();
    }

    /// @dev Her NFT still stands, with all its liquidity in the manager; her wallet and shares are as they were.
    function _aliceIntact(uint256 id) internal view {
        assertEq(pm.ownerOf(id), alice, "Alice's position moved");
        (,,,,,,, uint128 liquidity,,,,) = pm.positions(id);
        assertEq(liquidity, 1e18, "Alice's liquidity was taken apart");
        assertEq(_token(currency0).balanceOf(alice), 7e18, "Alice's token0 moved");
        assertEq(_token(currency1).balanceOf(alice), 7e18, "Alice's token1 moved");
        assertEq(hook.balanceOf(alice, _sid(key)), 0, "Alice got shares she did not ask for");
    }

    // ── S6: a hook that calls back in, in each of its four calls ─────────────────────────────

    /// @notice Whatever the hook calls back into the migrator (a move of Alice's approved position, and the NFT callback
    ///         with her as the holder), in checkpoint, deposit, transfer or balanceOf, is refused with the re-entrancy
    ///         guard's own error, by either entry path. Alice's position and tokens are where they were.
    function test_stranger_S6_aHookCallingBackInEveryPhaseIsRefusedByTheGuard() public {
        uint256 aliceId = _aliceStands();
        for (uint8 ph; ph < PHASES; ph++) {
            for (uint8 way; way < 2; way++) {
                uint256 mine = _positionFor(mallory, 1e19, 1e19);
                StrangerMigrateGapsHook h =
                    _hostile(StrangerMigrateGapsHook.Attack.Reenter, StrangerMigrateGapsHook.Phase(ph));
                Access0x1Migrate.Plan memory victimPlan = _planFor(key, 0, mallory);
                h.armReenter(IV3PositionManager(address(pm)), aliceId, alice, abi.encode(victimPlan));
                if (ph == uint8(StrangerMigrateGapsHook.Phase.BalanceOf)) {
                    // A view call can only make a static call: prove it was made, to the callback.
                    vm.expectCall(
                        address(migrate),
                        abi.encodeCall(migrate.onERC721Received, (address(0), alice, aliceId, abi.encode(victimPlan)))
                    );
                }
                _run(way == 0, mine, mallory, _planWith(address(h), key, mallory));
                if (ph != uint8(StrangerMigrateGapsHook.Phase.BalanceOf)) {
                    assertEq(h.viaMigrateLength(), 1, "the nested move was not tried");
                    assertEq(h.viaCallbackLength(), 1, "the nested callback was not tried");
                    assertEq(h.viaMigrate(0), GUARD, "the nested move was not refused by the guard");
                    assertEq(h.viaCallback(0), GUARD, "the nested callback was not refused by the guard");
                }
                _aliceIntact(aliceId);
                assertEq(
                    hook.balanceOf(mallory, _sid(key)), 0, "no share can come out of a hook that deposited nothing"
                );
                _nothingStays();
                _noApproval(address(h));
                _noApproval(address(hook));
            }
        }
    }

    // ── S1: a hook that takes what it can ────────────────────────────────────────────────────

    /// @notice The hook is approved exactly what the position paid out, token by token, and no more: with more of both
    ///         tokens sitting in the migrator (donated by someone), a pull above the approval fails, and so does a pull
    ///         from a bystander who has approved the migrator and the real hook. Nothing is left, no approval remains.
    function test_stranger_S1_aHookCanPullOnlyWhatTheMoveApprovedAndNothingOfAnyoneElse() public {
        uint256 aliceId = _aliceStands();
        _token(currency0).mint(address(migrate), 3e18);
        _token(currency1).mint(address(migrate), 5e18);
        uint256 mine = _positionFor(mallory, 1e19, 2e19);
        StrangerMigrateGapsHook h = _hostile(StrangerMigrateGapsHook.Attack.Take, StrangerMigrateGapsHook.Phase.Deposit);
        h.armTake(thief, alice);
        _run(true, mine, mallory, _planWith(address(h), key, mallory));
        assertEq(h.deposits(), 1, "the hook was not asked to deposit");
        assertEq(h.allowedSeen0(), 1e19, "the hook was approved other than the position's token0");
        assertEq(h.allowedSeen1(), 2e19, "the hook was approved other than the position's token1");
        assertEq(h.overHits(), 0, "the hook pulled more than it was approved");
        assertEq(h.bystanderHits(), 0, "the hook pulled from a bystander");
        assertEq(_token(currency0).balanceOf(thief), 1e19, "the thief took other than the approved token0");
        assertEq(_token(currency1).balanceOf(thief), 2e19, "the thief took other than the approved token1");
        _aliceIntact(aliceId);
        _nothingStays();
        _noApproval(address(h));
    }

    // ── S7: no approval remains, whatever the hook did with it ───────────────────────────────

    /// @notice A hook that spends none of its approval, or all of it, leaves the migrator with no approval to it in
    ///         either token and nothing at rest, by either entry path and over any amounts.
    function testFuzz_stranger_S7_noApprovalRemainsWhateverTheHookTook(uint256 p0, uint256 p1, bool take, bool twoStep)
        public
    {
        p0 = bound(p0, 1e15, 1e22);
        p1 = bound(p1, 1e15, 1e22);
        uint256 mine = _positionFor(mallory, p0, p1);
        StrangerMigrateGapsHook h = _hostile(
            take ? StrangerMigrateGapsHook.Attack.Take : StrangerMigrateGapsHook.Attack.Nothing,
            StrangerMigrateGapsHook.Phase.Deposit
        );
        h.armTake(thief, alice);
        _run(twoStep, mine, mallory, _planWith(address(h), key, mallory));
        assertEq(h.deposits(), 1, "the hook was not asked to deposit");
        _noApproval(address(h));
        _noApproval(address(hook));
        _nothingStays();
        if (take) {
            assertEq(_token(currency0).balanceOf(mallory), 0, "the caller got back what the hook took");
        } else {
            assertEq(_token(currency0).balanceOf(mallory), p0, "the untouched token0 did not come back");
            assertEq(_token(currency1).balanceOf(mallory), p1, "the untouched token1 did not come back");
        }
    }

    // ── S3, S7: a hook that reverts or burns the gas, in each phase ──────────────────────────

    /// @notice A hook that reverts in any of its four calls undoes the whole move with its own error: the NFT stays with
    ///         its holder by either entry path, nothing is left in the migrator, no approval remains.
    function test_stranger_S7_aHookThatRevertsInAnyPhaseUndoesTheWholeMove() public {
        for (uint8 ph; ph < PHASES; ph++) {
            for (uint8 way; way < 2; way++) {
                uint256 mine = _positionFor(mallory, 1e19, 1e19);
                StrangerMigrateGapsHook h =
                    _hostile(StrangerMigrateGapsHook.Attack.Revert, StrangerMigrateGapsHook.Phase(ph));
                uint256 supply = hook.totalSupply(_sid(key));
                vm.expectRevert(abi.encodeWithSelector(StrangerMigrateGapsHook.Boom.selector, ph));
                this.runExternal(way == 0, mine, mallory, _planWith(address(h), key, mallory));
                assertEq(pm.ownerOf(mine), mallory, "the NFT left its holder");
                assertEq(hook.totalSupply(_sid(key)), supply, "shares were minted");
                _nothingStays();
                _noApproval(address(h));
                _noApproval(address(hook));
            }
        }
    }

    /// @dev `_run` through an external call so that `expectRevert` sees the revert of the whole move.
    function runExternal(bool twoStep, uint256 id, address who, Access0x1Migrate.Plan memory p) external {
        _run(twoStep, id, who, p);
    }

    /// @notice A hook that burns every unit of gas it is given, in any of its four calls, makes the move fail with
    ///         nothing (not the migrator, not the NFT's holder) changed, and does not poison the migrator: Alice's
    ///         own move, right after, buys exactly the shares the lens said.
    function test_stranger_S3_aHookThatBurnsAllItsGasInAnyPhaseChangesNothingAndBlocksNoOne() public {
        for (uint8 ph; ph < PHASES; ph++) {
            uint256 mine = _positionFor(mallory, 1e19, 1e19);
            StrangerMigrateGapsHook h = _hostile(StrangerMigrateGapsHook.Attack.Burn, StrangerMigrateGapsHook.Phase(ph));
            vm.prank(mallory);
            pm.approve(address(migrate), mine);
            Access0x1Migrate.Plan memory p = _planWith(address(h), key, mallory);
            vm.prank(mallory);
            vm.expectRevert(bytes(""));
            migrate.migrate{gas: 100_000_000}(IV3PositionManager(address(pm)), mine, p);
            assertEq(pm.ownerOf(mine), mallory, "the NFT left its holder");
            _nothingStays();
            _noApproval(address(h));
            // Right after, an honest move by someone else is exactly what it always was.
            uint256 id = _position(1e19, 1e19, 0, 0);
            hook.checkpoint(key);
            uint256 expect = lens.sharesFor(hook, key.toId(), 1e19, 1e19);
            uint256 had = hook.balanceOf(alice, _sid(key));
            _run(true, id, alice, _planFor(key, expect, address(0)));
            assertEq(hook.balanceOf(alice, _sid(key)) - had, expect, "Alice's move after the attack changed");
            _nothingStays();
        }
    }
}
