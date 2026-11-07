// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {StrangerMigrateGapsBase} from "./utils/StrangerMigrateGaps.sol";
import {Access0x1Migrate} from "src/Access0x1Migrate.sol";
import {IV3PositionManager} from "src/interfaces/IV3PositionManager.sol";

/// @dev A smart account that can send ETH but has no way to receive it.
contract StrangerMigrateGapsNoReceive {}

/// @title StrangerMigrateGapsDustTest
/// @notice Anyone can send a wei of ETH to the migrator. A native pool's move sends the migrator's whole ETH balance to
///         the recipient, so that wei travels with it. What must never happen: a holder loses the NFT or is locked out
///         of moving it because of a stranger's wei.
contract StrangerMigrateGapsDustTest is StrangerMigrateGapsBase {
    using PoolIdLibrary for PoolKey;

    function setUp() public {
        _gapsSetUp();
    }

    /// @dev Alice's position of exactly what 1e20 shares of the ETH pool cost, so that no ETH dust is left to refund.
    function _exactWethPosition() internal returns (uint256 id) {
        hook.checkpoint(keyN);
        (uint256 c0, uint256 c1) = lens.cost(hook, keyN.toId(), 1e20);
        vm.deal(address(this), c0);
        weth.deposit{value: c0}();
        weth.transfer(address(pm), c0);
        _token(currency1).mint(address(pm), c1);
        id = pm.mint(alice, address(weth), _t1(), 1e18, c0, c1, 0, 0);
    }

    function _try(uint256 id, address to) internal returns (bool ok) {
        vm.startPrank(alice);
        pm.approve(address(migrate), id);
        try migrate.migrate(IV3PositionManager(address(pm)), id, _planFor(keyN, 0, to)) {
            ok = true;
        } catch {}
        vm.stopPrank();
    }

    /// @notice A wei sent to the migrator before a native-pool move to a recipient that cannot receive ETH may make that
    ///         move fail (the wei is paid out with the rest). It must fail whole: the NFT stays with its holder and no
    ///         share is minted; and the holder is never locked out: naming a recipient that can receive ETH moves the
    ///         position, and so does the same recipient when nothing was sent.
    function test_stranger_S3_aDonatedWeiNeverCostsTheHolderHerPositionOrHerWayOut() public {
        StrangerMigrateGapsNoReceive noReceive = new StrangerMigrateGapsNoReceive();
        uint256 id = _exactWethPosition();
        uint256 supply = hook.totalSupply(_sid(keyN));
        vm.deal(thief, 1);
        vm.prank(thief);
        (bool sent,) = address(migrate).call{value: 1}("");
        assertTrue(sent, "the migrator refused a wei");
        bool moved = _try(id, address(noReceive));
        address holder = moved ? address(noReceive) : alice;
        if (!moved) {
            assertEq(pm.ownerOf(id), alice, "the NFT left its holder");
            assertEq(hook.totalSupply(_sid(keyN)), supply, "shares were minted");
            assertEq(address(migrate).balance, 1, "the wei was spent");
            // The way out is open: a recipient that can receive ETH takes the position, and the wei with it.
            assertTrue(_try(id, alice), "naming a recipient that can receive ETH did not move the position");
        }
        assertGt(hook.balanceOf(holder, _sid(keyN)), 0, "the position did not become shares");
        assertEq(address(migrate).balance, 0, "ETH stayed");
    }
}
