// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {MockV3PositionManager} from "./utils/MockV3PositionManager.sol";
import {StrangerMigrateGapsBase, StrangerMigrateGapsHook} from "./utils/StrangerMigrateGaps.sol";
import {Access0x1Migrate} from "src/Access0x1Migrate.sol";
import {IV3PositionManager} from "src/interfaces/IV3PositionManager.sol";

/// @title StrangerMigrateGapsClaimsTest
/// @notice A hostile `Plan.hook` also answers: how many tokens it used, how many shares the migrator holds. And it need
///         not be the hook of the pool the plan's key names. None of that may create shares of a real pool, take from
///         anyone, or leave a native pool's ETH or WETH in the migrator.
contract StrangerMigrateGapsClaimsTest is StrangerMigrateGapsBase {
    using PoolIdLibrary for PoolKey;

    function setUp() public {
        _gapsSetUp();
    }

    function _positionFor(address who, uint256 p0, uint256 p1) internal returns (uint256 id) {
        _token(currency0).mint(address(pm), p0);
        _token(currency1).mint(address(pm), p1);
        id = pm.mint(who, _t0(), _t1(), 1e18, p0, p1, 0, 0);
    }

    /// @dev A position of WETH and currency1 of `who`, the pair in the order asked (v3 sorts by address; the pool wants
    ///      ETH first whichever side WETH sat on).
    function _wethPositionFor(address who, uint256 wethAmt, uint256 tokAmt, bool wethFirst) internal returns (uint256) {
        vm.deal(address(this), wethAmt);
        weth.deposit{value: wethAmt}();
        weth.transfer(address(pm), wethAmt);
        _token(currency1).mint(address(pm), tokAmt);
        if (wethFirst) return pm.mint(who, address(weth), _t1(), 1e18, wethAmt, tokAmt, 0, 0);
        return pm.mint(who, _t1(), address(weth), 1e18, tokAmt, wethAmt, 0, 0);
    }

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

    function runExternal(bool twoStep, uint256 id, address who, Access0x1Migrate.Plan memory p) external {
        _run(twoStep, id, who, p);
    }

    // ── S2: answers larger than what was given ───────────────────────────────────────────────

    /// @notice A hook that says it used more of each token than it was given cannot make the move go through with an
    ///         invented figure: it is refused by the checked subtraction of what came back, with a panic, and the NFT
    ///         stays with its holder, nothing is minted, nothing stays, no approval remains.
    function test_stranger_S2_aHookThatSaysItUsedMoreThanItWasGivenRefusesTheWholeMove() public {
        for (uint8 way; way < 2; way++) {
            uint256 mine = _positionFor(mallory, 1e19, 1e19);
            StrangerMigrateGapsHook h = new StrangerMigrateGapsHook(address(hook), migrate);
            h.arm(StrangerMigrateGapsHook.Attack.Inflate, StrangerMigrateGapsHook.Phase.Deposit);
            h.armAnswers(1e19 + 1, 1e19 + 1, 0);
            uint256 supply = hook.totalSupply(_sid(key));
            vm.expectRevert(abi.encodeWithSignature("Panic(uint256)", 0x11));
            this.runExternal(way == 0, mine, mallory, _planWith(address(h), key, mallory));
            assertEq(pm.ownerOf(mine), mallory, "the NFT left its holder");
            assertEq(hook.totalSupply(_sid(key)), supply, "shares were minted");
            _nothingStays();
            _noApproval(address(h));
        }
    }

    // ── S5, S13: a hook that is not the pool's ───────────────────────────────────────────────

    /// @notice A plan may name a contract as its hook that is not the hook of the pool its key names, and answer
    ///         anything. It still mints no share of the real pool, for the recipient or for anyone: the real hook's
    ///         supply and every balance in it are what they were, and the recipient (a bystander named as such) loses
    ///         nothing and is not made to hold shares.
    function test_stranger_S13_aHookThatIsNotThePoolsHookMintsNoShareOfThePool() public {
        _token(currency0).mint(alice, 4e18);
        _token(currency1).mint(alice, 4e18);
        vm.startPrank(alice);
        _token(currency0).approve(address(hook), type(uint256).max);
        _token(currency1).approve(address(hook), type(uint256).max);
        hook.deposit(key, 1e18, type(uint256).max, type(uint256).max);
        vm.stopPrank();
        uint256 sid = _sid(key);
        uint256 supply = hook.totalSupply(sid);
        uint256 aliceShares = hook.balanceOf(alice, sid);
        uint256 bobShares = hook.balanceOf(bob, sid);
        (uint256 a0, uint256 a1) = (_token(currency0).balanceOf(alice), _token(currency1).balanceOf(alice));
        for (uint8 way; way < 2; way++) {
            uint256 mine = _positionFor(mallory, 1e19, 3e19);
            StrangerMigrateGapsHook h = new StrangerMigrateGapsHook(address(hook), migrate);
            h.arm(StrangerMigrateGapsHook.Attack.Inflate, StrangerMigrateGapsHook.Phase.BalanceOf);
            h.armAnswers(0, 0, type(uint128).max); // it says the migrator holds a great many shares
            _run(way == 0, mine, mallory, _planWith(address(h), key, alice));
            assertEq(hook.totalSupply(sid), supply, "shares of the real pool were minted");
            assertEq(hook.balanceOf(alice, sid), aliceShares, "the named recipient's shares changed");
            assertEq(hook.balanceOf(bob, sid), bobShares, "a bystander's shares changed");
            assertEq(hook.balanceOf(mallory, sid), 0, "the caller got shares of the real pool");
            _nothingStays();
            _noApproval(address(h));
            a0 += 1e19;
            a1 += 3e19;
            // The recipient is only ever given what the caller's own position paid out.
            assertEq(_token(currency0).balanceOf(alice), a0, "the recipient's token0 is not what the position paid");
            assertEq(_token(currency1).balanceOf(alice), a1, "the recipient's token1 is not what the position paid");
        }
    }

    // ── S7: a native pool and a hook that keeps the ETH ──────────────────────────────────────

    /// @notice A pool of ETH, WETH on either side of the position's pair, a hook that keeps whatever it is sent or
    ///         approved: the ETH, the WETH and the token are all gone from the migrator after the call, no approval
    ///         remains in the token, and the position's holder loses only what the position paid into the hook.
    function testFuzz_stranger_S7_nativePoolWithAHookThatKeepsTheEthLeavesNothing(
        uint256 wethAmt,
        uint256 tokAmt,
        bool wethFirst,
        bool take,
        bool twoStep
    ) public {
        wethAmt = bound(wethAmt, 1e15, 1e21);
        tokAmt = bound(tokAmt, 1e15, 1e21);
        uint256 mine = _wethPositionFor(mallory, wethAmt, tokAmt, wethFirst);
        StrangerMigrateGapsHook h = new StrangerMigrateGapsHook(address(hook), migrate);
        h.arm(
            take ? StrangerMigrateGapsHook.Attack.Take : StrangerMigrateGapsHook.Attack.Nothing,
            StrangerMigrateGapsHook.Phase.Deposit
        );
        h.armTake(thief, alice);
        uint256 ethBefore = mallory.balance;
        _run(twoStep, mine, mallory, _planWith(address(h), keyN, mallory));
        assertEq(h.deposits(), 1, "the hook was not asked to deposit");
        assertEq(address(h).balance, wethAmt, "the hook was sent other than the position's ETH");
        assertEq(mallory.balance, ethBefore, "the caller got ETH the hook kept");
        _nothingStays();
        _noApproval(address(h));
        _noApproval(address(hook));
        assertEq(_token(currency1).balanceOf(mallory), take ? 0 : tokAmt, "the token did not come back as it should");
    }
}
