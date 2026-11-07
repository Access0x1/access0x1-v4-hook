// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {MockV3PositionManager} from "./utils/MockV3PositionManager.sol";
import {StrangerMigrateGapsBase, StrangerMigrateGapsWeth, StrangerMigrateGapsPM} from "./utils/StrangerMigrateGaps.sol";
import {Access0x1Migrate} from "src/Access0x1Migrate.sol";
import {IV3PositionManager} from "src/interfaces/IV3PositionManager.sol";

/// @title StrangerMigrateGapsWethTest
/// @notice The migrator unwraps WETH by calling `withdraw` on whatever address the position manager names as its WETH,
///         in a pool of ETH. Here that contract is hostile. What must never happen: it takes tokens the migrator holds,
///         calls back in to move someone else's position, leaves anything in the migrator, or keeps a holder's NFT.
contract StrangerMigrateGapsWethTest is StrangerMigrateGapsBase {
    using PoolIdLibrary for PoolKey;

    bytes4 internal constant GUARD = ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector;
    uint256 internal constant W_AMT = 4e19;
    uint256 internal constant T_AMT = 6e19;

    function setUp() public {
        _gapsSetUp();
    }

    // ── helpers ──────────────────────────────────────────────────────────────────────────────

    function _hostileWeth(StrangerMigrateGapsWeth.Mode m, uint256 extra)
        internal
        returns (StrangerMigrateGapsWeth w, MockV3PositionManager p)
    {
        w = new StrangerMigrateGapsWeth();
        vm.deal(address(w), 1000 ether);
        w.setMode(m, extra);
        p = new MockV3PositionManager(address(w));
    }

    /// @dev Alice's position of the hostile WETH and currency1, the pair in the order asked.
    function _wPosition(StrangerMigrateGapsWeth w, MockV3PositionManager p, bool wethFirst) internal returns (uint256) {
        w.mint(address(p), W_AMT);
        _token(currency1).mint(address(p), T_AMT);
        if (wethFirst) return p.mint(alice, address(w), _t1(), 1e18, W_AMT, T_AMT, 0, 0);
        return p.mint(alice, _t1(), address(w), 1e18, T_AMT, W_AMT, 0, 0);
    }

    function _go(MockV3PositionManager p, uint256 id, bool callback) internal {
        Access0x1Migrate.Plan memory plan = _planFor(keyN, 0, address(0));
        vm.startPrank(alice);
        if (callback) {
            p.safeTransferFrom(alice, address(migrate), id, abi.encode(plan));
        } else {
            p.approve(address(migrate), id);
            migrate.migrate(IV3PositionManager(address(p)), id, plan);
        }
        vm.stopPrank();
    }

    function _wethNothingStays(StrangerMigrateGapsWeth w) internal view {
        assertEq(w.balanceOf(address(migrate)), 0, "hostile WETH stayed");
        _nothingStays();
        _noApproval(address(w));
        _noApproval(address(hook));
    }

    // ── S4, S7: a WETH that refuses ──────────────────────────────────────────────────────────

    /// @notice A WETH whose `withdraw` reverts undoes the whole move with its own error, WETH on either side of the pair
    ///         and by either entry path: the NFT stays with its holder, nothing is minted, nothing is left.
    function test_stranger_S7_aWethThatRefusesToUnwrapUndoesTheWholeMove() public {
        uint256 supply = hook.totalSupply(_sid(keyN));
        for (uint8 v; v < 4; v++) {
            (StrangerMigrateGapsWeth w, MockV3PositionManager p) = _hostileWeth(StrangerMigrateGapsWeth.Mode.Revert, 0);
            uint256 id = _wPosition(w, p, v & 1 == 0);
            vm.expectRevert(StrangerMigrateGapsWeth.Boom.selector);
            this.goExternal(p, id, v & 2 == 0);
            assertEq(p.ownerOf(id), alice, "the NFT left its holder");
            assertEq(hook.totalSupply(_sid(keyN)), supply, "shares were minted");
            _wethNothingStays(w);
        }
    }

    function goExternal(MockV3PositionManager p, uint256 id, bool callback) external {
        _go(p, id, callback);
    }

    /// @notice A WETH that burns the WETH and sends no ETH cannot make the migrator pay ETH it does not hold: the
    ///         deposit has nothing to send, the move reverts, the NFT stays, nothing is minted.
    function test_stranger_S2_aWethThatSendsNoEthMintsNothing() public {
        uint256 supply = hook.totalSupply(_sid(keyN));
        for (uint8 v; v < 2; v++) {
            (StrangerMigrateGapsWeth w, MockV3PositionManager p) = _hostileWeth(StrangerMigrateGapsWeth.Mode.Under, 0);
            uint256 id = _wPosition(w, p, v == 0);
            vm.expectRevert(bytes(""));
            this.goExternal(p, id, v == 0);
            assertEq(p.ownerOf(id), alice, "the NFT left its holder");
            assertEq(hook.totalSupply(_sid(keyN)), supply, "shares were minted");
            _wethNothingStays(w);
        }
    }

    // ── S7: a WETH that sends more ETH than asked ────────────────────────────────────────────

    /// @notice A WETH that sends more ETH than the amount it unwraps cannot leave the excess in the migrator: all of it
    ///         goes to the recipient, with the ETH dust, and nothing stays.
    function test_stranger_S7_ethASurplusWethSendsGoesToTheRecipientAndNothingStays() public {
        for (uint8 v; v < 2; v++) {
            (StrangerMigrateGapsWeth w, MockV3PositionManager p) = _hostileWeth(StrangerMigrateGapsWeth.Mode.Over, 3e18);
            uint256 id = _wPosition(w, p, v == 0);
            hook.checkpoint(keyN);
            uint256 expect = lens.sharesFor(hook, keyN.toId(), W_AMT, T_AMT);
            (uint256 c0, uint256 c1) = lens.cost(hook, keyN.toId(), expect);
            uint256 eth = alice.balance;
            uint256 had = hook.balanceOf(alice, _sid(keyN));
            _go(p, id, v == 0);
            assertEq(hook.balanceOf(alice, _sid(keyN)) - had, expect, "the shares are not what the position buys");
            assertEq(alice.balance - eth, W_AMT - c0 + 3e18, "the surplus ETH did not reach the recipient");
            assertEq(_token(currency1).balanceOf(alice), (T_AMT - c1) * (v + 1), "the token dust is wrong");
            _wethNothingStays(w);
        }
    }

    // ── S6: a WETH that calls back in ────────────────────────────────────────────────────────

    /// @notice A WETH that, inside `withdraw`, calls the migrator to move another holder's approved position (`migrate`
    ///         and the NFT callback) is refused by the re-entrancy guard's own error; the other holder's position stays
    ///         hers and the unwrapping move goes through as it always does.
    function test_stranger_S6_aWethCallingBackInIsRefusedByTheGuard() public {
        for (uint8 v; v < 4; v++) {
            (StrangerMigrateGapsWeth w, MockV3PositionManager p) = _hostileWeth(StrangerMigrateGapsWeth.Mode.Reenter, 0);
            // Bob's real, approved position on the honest manager is what the WETH would like to move.
            _token(currency0).mint(address(pm), 2e19);
            _token(currency1).mint(address(pm), 2e19);
            uint256 bobId = pm.mint(bob, _t0(), _t1(), 1e18, 2e19, 2e19, 0, 0);
            vm.startPrank(bob);
            pm.approve(address(migrate), bobId);
            pm.setApprovalForAll(address(migrate), true);
            vm.stopPrank();
            w.armReenter(migrate, IV3PositionManager(address(pm)), bobId, bob, abi.encode(_planFor(key, 0, alice)));
            uint256 id = _wPosition(w, p, v & 1 == 0);
            hook.checkpoint(keyN);
            uint256 expect = lens.sharesFor(hook, keyN.toId(), W_AMT, T_AMT);
            uint256 had = hook.balanceOf(alice, _sid(keyN));
            _go(p, id, v & 2 == 0);
            assertEq(w.viaMigrateLength(), 1, "the nested move was not tried");
            assertEq(w.viaCallbackLength(), 1, "the nested callback was not tried");
            assertEq(w.viaMigrate(0), GUARD, "the nested move was not refused by the guard");
            assertEq(w.viaCallback(0), GUARD, "the nested callback was not refused by the guard");
            assertEq(pm.ownerOf(bobId), bob, "Bob's position moved");
            assertEq(hook.balanceOf(alice, _sid(keyN)) - had, expect, "the unwrapping move changed");
            _wethNothingStays(w);
        }
    }

    // ── S1: a WETH that takes what the migrator holds ────────────────────────────────────────

    /// @notice A WETH that tries, inside `withdraw`, to pull the token the migrator holds at that moment (the position's
    ///         other side, just collected) has no allowance to do it: the attempt is made, fails, and the move goes on.
    function test_stranger_S1_aWethCannotPullTheTokenTheMigratorHoldsWhileItUnwraps() public {
        for (uint8 v; v < 2; v++) {
            (StrangerMigrateGapsWeth w, MockV3PositionManager p) = _hostileWeth(StrangerMigrateGapsWeth.Mode.Steal, 0);
            w.armSteal(thief, _t1());
            uint256 id = _wPosition(w, p, v == 0);
            hook.checkpoint(keyN);
            uint256 expect = lens.sharesFor(hook, keyN.toId(), W_AMT, T_AMT);
            uint256 had = hook.balanceOf(alice, _sid(keyN));
            _go(p, id, true);
            assertEq(w.steals(), 1, "the WETH did not try");
            assertEq(w.stolen(), 0, "the WETH took the migrator's token");
            assertEq(_token(currency1).balanceOf(thief), 0, "the thief holds the token");
            assertEq(hook.balanceOf(alice, _sid(keyN)) - had, expect, "the move changed");
            _wethNothingStays(w);
        }
    }

    // ── S3: a WETH that burns the gas ────────────────────────────────────────────────────────

    /// @notice A WETH that burns all the gas it is given makes the move fail with no data and nothing changed; the NFT
    ///         stays with its holder and the next holder's move is exactly what it always was.
    function test_stranger_S3_aWethThatBurnsAllItsGasChangesNothingAndBlocksNoOne() public {
        (StrangerMigrateGapsWeth w, MockV3PositionManager p) = _hostileWeth(StrangerMigrateGapsWeth.Mode.Burn, 0);
        uint256 id = _wPosition(w, p, true);
        vm.startPrank(alice);
        p.approve(address(migrate), id);
        vm.expectRevert(bytes(""));
        migrate.migrate{gas: 100_000_000}(IV3PositionManager(address(p)), id, _planFor(keyN, 0, address(0)));
        vm.stopPrank();
        assertEq(p.ownerOf(id), alice, "the NFT left its holder");
        _wethNothingStays(w);
        // Someone else, on an honest manager and WETH, moves right after.
        w.setMode(StrangerMigrateGapsWeth.Mode.Honest, 0);
        uint256 id2 = _wPosition(w, p, false);
        hook.checkpoint(keyN);
        uint256 expect = lens.sharesFor(hook, keyN.toId(), W_AMT, T_AMT);
        uint256 had = hook.balanceOf(alice, _sid(keyN));
        _go(p, id2, true);
        assertEq(hook.balanceOf(alice, _sid(keyN)) - had, expect, "the next move changed");
        _wethNothingStays(w);
    }

    // ── S5: a manager whose WETH is not a contract ───────────────────────────────────────────

    /// @notice A manager that names an address with no code as its WETH, for a pair that asks for unwrapping, is refused
    ///         with no data before anything is minted: the call to `withdraw` on nothing does not count as an unwrap, even
    ///         when the migrator happens to hold the ETH the claimed amount asks for (someone sent it).
    function test_stranger_S5_aWethAddressWithNoCodeCannotStandInForAnUnwrap() public {
        address nowhere = makeAddr("gapsNowhere");
        StrangerMigrateGapsPM h = new StrangerMigrateGapsPM(IV3PositionManager(address(pm)));
        h.aim(migrate);
        h.setOwner(mallory);
        h.setWeth(nowhere);
        _token(currency1).mint(address(h), 1e19);
        h.setPay(nowhere, _t1(), 0, 1e19, 1e19, 1e19); // says it paid 1e19 "WETH"; sends only the token
        uint256 supply = hook.totalSupply(_sid(keyN));
        vm.deal(address(migrate), 1e19);
        vm.expectRevert(bytes(""));
        h.fire(mallory, 1, abi.encode(_planFor(keyN, 0, mallory)));
        assertEq(hook.totalSupply(_sid(keyN)), supply, "shares were minted");
        assertEq(address(migrate).balance, 1e19, "the ETH someone sent was spent");
        assertEq(hook.balanceOf(mallory, _sid(keyN)), 0, "the stranger got shares");
    }
}
