// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {StrangerHookLpBase} from "test/utils/StrangerHookLp.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";

/// @notice A migration lands, or refuses with Slippage; a swap in the target pool never turns it into a panic.
abstract contract FixHookLp02Base is StrangerHookLpBase {
    function test_aSwapInTheTargetDoesNotMakeMigrateRevert() public {
        _dep(key, alice, SHARES);
        _dep(keyB, bob, SHARES);
        _dep(key, mallory, SHARES);
        _swap(keyB, true, 1e17);
        _swap(keyB, false, 1e17);
        uint256 half = _shares(key, mallory) / 2;
        vm.prank(mallory);
        uint256 got = hook.migrate(key, keyB, half, 1);
        assertGt(got, 0, "nothing bought");
        assertEq(_shares(keyB, mallory), got, "the shares are not the owner's");
    }

    function test_migrateInsideOnePoolAfterItTraded() public {
        _dep(key, alice, SHARES);
        _dep(key, mallory, SHARES);
        _swap(key, true, 1e17);
        _swap(key, false, 1e17);
        uint256 s = _shares(key, mallory);
        uint256[4] memory parts = [uint256(1), 2, 3, 4];
        for (uint256 i; i < parts.length; i++) {
            uint256 snap = vm.snapshotState();
            vm.prank(mallory);
            hook.migrate(key, key, s / parts[i], 1);
            vm.revertToState(snap);
        }
    }

    function test_theOwnerLosesNothingInAMigrationIntoATradedPool() public {
        _dep(key, alice, SHARES);
        _dep(keyB, bob, SHARES);
        _dep(key, mallory, SHARES);
        _swap(keyB, true, 1e17);
        _swap(keyB, false, 1e17);
        uint256 half = _shares(key, mallory) / 2;
        (uint256 w0, uint256 w1) = _redeemShares(key, mallory, half);
        (uint256 b0, uint256 b1) = _tok(mallory);
        vm.prank(mallory);
        hook.migrate(key, keyB, half, 1);
        (uint256 a0, uint256 a1) = _tok(mallory);
        (uint256 m0, uint256 m1) = _redeem(keyB, mallory);
        // what came back plus what the new shares redeem for is what the exit paid, less rounding
        assertGe((a0 - b0) + m0 + 5, w0, "token0 lost");
        assertGe((a1 - b1) + m1 + 5, w1, "token1 lost");
    }

    function _redeemShares(PoolKey memory k, address who, uint256 shares) internal returns (uint256 o0, uint256 o1) {
        uint256 snap = vm.snapshotState();
        vm.prank(who);
        (o0, o1) = hook.withdraw(k, shares, 0, 0, who);
        vm.revertToState(snap);
    }

    /// @dev Any amounts of trade in the target and any fraction migrated: lands or refuses with Slippage, never a panic.
    function testFuzz_migrateLandsOrRefusesWithSlippage(uint256 amt, bool dir, uint256 frac, uint8 rounds) public {
        amt = bound(amt, 1e9, 1e19);
        frac = bound(frac, 1, SHARES);
        rounds = uint8(bound(rounds, 0, 3));
        _dep(key, alice, SHARES);
        _dep(keyB, bob, SHARES);
        _dep(key, mallory, SHARES);
        for (uint256 i; i < rounds; i++) {
            _swap(keyB, dir, amt);
            _swap(keyB, !dir, amt);
        }
        vm.prank(mallory);
        try hook.migrate(key, keyB, frac, 1) {}
        catch (bytes memory err) {
            assertEq(bytes4(err), Access0x1V4Hook.Slippage.selector, "a revert that is not Slippage");
            // A refusal is for dust only: anything worth more than a few wei lands.
            assertLt(frac, 1e12, "a migration worth real money was refused");
        }
    }
}

contract FixHookLp02Routed is FixHookLp02Base {
    function _cow() internal pure override returns (bool) {
        return false;
    }
}

contract FixHookLp02CoW is FixHookLp02Base {
    function _cow() internal pure override returns (bool) {
        return true;
    }
}
