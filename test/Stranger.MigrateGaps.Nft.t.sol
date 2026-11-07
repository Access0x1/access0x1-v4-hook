// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary, PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {
    StrangerMigrateGapsBase,
    StrangerMigrateGapsPM,
    StrangerMigrateGapsNft,
    StrangerMigrateGapsFakePoolHook
} from "./utils/StrangerMigrateGaps.sol";
import {Access0x1Migrate} from "src/Access0x1Migrate.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {IV3PositionManager} from "src/interfaces/IV3PositionManager.sol";

/// @title StrangerMigrateGapsNftTest
/// @notice The migrator approves the plan's hook for whatever tokens the plan's key names, in the amounts the position
///         manager says it paid. Here a key names a standard NFT contract as a token and the manager claims a holder's
///         token id as the amount. What must never happen: a holder's position changes hands or keeps an approval.
contract StrangerMigrateGapsNftTest is StrangerMigrateGapsBase {
    using PoolIdLibrary for PoolKey;

    uint256 internal constant VICTIM_ID = 7;
    StrangerMigrateGapsNft internal nft;
    MockERC20 internal tokA;

    function setUp() public {
        _gapsSetUp();
        nft = new StrangerMigrateGapsNft();
        tokA = new MockERC20("A", "A", 18);
        nft.mint(alice, VICTIM_ID);
    }

    /// @dev Everything the stranger needs: a key of (token, NFT contract) in either order for a pool that does not exist, a
    ///      hook that answers the lens for it and tries to take the NFT, and a manager that pays 1e18 of the token and
    ///      claims the NFT's id as the other amount.
    function _attack(bool nftIsCurrency1)
        internal
        returns (StrangerMigrateGapsFakePoolHook fake, Access0x1Migrate.Plan memory p, StrangerMigrateGapsPM hp)
    {
        Currency a = Currency.wrap(address(tokA));
        Currency n = Currency.wrap(address(nft));
        PoolKey memory k =
            PoolKey(nftIsCurrency1 ? a : n, nftIsCurrency1 ? n : a, FEE, TICK_SPACING, IHooks(address(0)));
        fake = new StrangerMigrateGapsFakePoolHook(
            address(hook),
            PoolId.unwrap(k.toId()),
            PoolId.unwrap(key.toId()),
            nftIsCurrency1 ? int24(6000) : int24(-12000),
            nftIsCurrency1 ? int24(12000) : int24(-6000),
            uint160(1 << 96) // tick 0
        );
        fake.aim(nft, alice, VICTIM_ID, thief);
        hp = new StrangerMigrateGapsPM(IV3PositionManager(address(pm)));
        hp.setOwner(mallory);
        hp.aim(migrate);
        tokA.mint(address(hp), 1e18);
        if (nftIsCurrency1) hp.setPay(address(tokA), address(nft), 1e18, 0, 1e18, VICTIM_ID);
        else hp.setPay(address(nft), address(tokA), 0, 1e18, VICTIM_ID, 1e18);
        p = Access0x1Migrate.Plan(Access0x1V4Hook(payable(address(fake))), k, 0, block.timestamp + 1 hours, mallory);
    }

    function _tryTheft(bool nftIsCurrency1, bool callback, bool operatorForAll) internal {
        vm.prank(alice);
        if (operatorForAll) nft.setApprovalForAll(address(migrate), true);
        else nft.approve(address(migrate), VICTIM_ID);
        (StrangerMigrateGapsFakePoolHook fake, Access0x1Migrate.Plan memory p, StrangerMigrateGapsPM hp) =
            _attack(nftIsCurrency1);
        if (operatorForAll) {
            // The migrator did approve the hook for Alice's NFT (the amount the manager claimed is the id) ...
            vm.expectCall(address(nft), abi.encodeCall(nft.approve, (address(fake), VICTIM_ID)));
            // ... and the hook did try to take it.
            vm.expectCall(address(nft), abi.encodeCall(nft.transferFrom, (alice, thief, VICTIM_ID)));
        }
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 0));
        if (callback) {
            hp.fire(mallory, 1, abi.encode(p));
        } else {
            vm.prank(mallory);
            migrate.migrate(IV3PositionManager(address(hp)), 1, p);
        }
        assertEq(nft.ownerOf(VICTIM_ID), alice, "Alice's NFT left her");
        // Only the approval Alice gave stands: the migrator's own, or none.
        assertEq(nft.getApproved(VICTIM_ID), operatorForAll ? address(0) : address(migrate), "an approval on the NFT");
        assertEq(nft.balanceOf(thief), 0, "the thief holds an NFT");
        _nothingStays();
    }

    /// @notice The token a plan names is whatever address its key holds, and the migrator calls `approve(hook, amount)`
    ///         on it, with the amount the manager claims it paid. Name a position manager's own NFT contract as a token
    ///         and claim the id of a holder's position as the amount, and that call is `approve(hook, tokenId)` made with
    ///         the migrator's rights over every holder who approved it for all their positions. The hook is then able to
    ///         take that NFT inside its `deposit`. It must never keep it: the move is undone, the NFT is still its
    ///         holder's, no approval on it remains. What undoes it is the migrator's reset, `approve(hook, 0)`, which
    ///         reverts on a standard NFT because id 0 does not exist.
    function test_stranger_S5_aKeyNamingTheNftContractAsATokenCannotTakeAnApprovedPosition() public {
        for (uint8 v; v < 8; v++) {
            _tryTheft(v & 1 == 0, v & 2 == 0, v & 4 == 0);
        }
    }
}
