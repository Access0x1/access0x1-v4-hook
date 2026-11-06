// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {MockV3PositionManager, MockWETH9} from "./utils/MockV3PositionManager.sol";
import {StrangerPeripheryBase, StrangerPeripheryHostilePM} from "./utils/StrangerPeriphery.sol";
import {Access0x1Migrate} from "src/Access0x1Migrate.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {IV3PositionManager} from "src/interfaces/IV3PositionManager.sol";

/// @title StrangerPeripheryMigrateTest
/// @notice What a stranger can make Access0x1Migrate do with another holder's position, tokens and shares: the callback
///         that anyone can call, a position manager that is not one, a position that is not the caller's, donations,
///         and every pair the move can be refused for. Alice holds the position; Mallory has nothing.
contract StrangerPeripheryMigrateTest is StrangerPeripheryBase {
    using PoolIdLibrary for PoolKey;

    Access0x1Migrate internal migrate;
    MockWETH9 internal weth;
    MockV3PositionManager internal pm;
    address internal alice = makeAddr("strangerAlice");
    address internal bob = makeAddr("strangerBob");
    address internal mallory = makeAddr("strangerMallory");

    function setUp() public {
        _baseSetUp();
        migrate = new Access0x1Migrate(lens);
        weth = new MockWETH9();
        pm = new MockV3PositionManager(address(weth));
        // Someone is already in each pool, so the migrating holder is not the first depositor.
        _token(currency0).mint(bob, 1e24);
        _token(currency1).mint(bob, 1e24);
        vm.deal(bob, 1e24);
        vm.startPrank(bob);
        _token(currency0).approve(address(hook), type(uint256).max);
        _token(currency1).approve(address(hook), type(uint256).max);
        hook.deposit(key, 1e21, type(uint256).max, type(uint256).max);
        hook.deposit{value: 1e23}(keyN, 1e21, 1e23, type(uint256).max);
        vm.stopPrank();
    }

    // ── helpers ──────────────────────────────────────────────────────────────────────────────

    function _t0() internal view returns (address) {
        return Currency.unwrap(currency0);
    }

    function _t1() internal view returns (address) {
        return Currency.unwrap(currency1);
    }

    function _positionAt(
        MockV3PositionManager p,
        address t0,
        address t1,
        uint256 p0,
        uint256 p1,
        uint128 f0,
        uint128 f1
    ) internal returns (uint256 id) {
        MockERC20(t0).mint(address(p), p0 + f0);
        MockERC20(t1).mint(address(p), p1 + f1);
        id = p.mint(alice, t0, t1, p0 + p1 > 0 ? 1e18 : 0, p0, p1, f0, f1);
    }

    function _position(uint256 p0, uint256 p1, uint128 f0, uint128 f1) internal returns (uint256) {
        return _positionAt(pm, _t0(), _t1(), p0, p1, f0, f1);
    }

    function _planFor(PoolKey memory k, uint256 minShares, address to)
        internal
        view
        returns (Access0x1Migrate.Plan memory)
    {
        return Access0x1Migrate.Plan(hook, k, minShares, block.timestamp + 1 hours, to);
    }

    function _plan(PoolKey memory k, uint256 minShares, address to) internal view returns (bytes memory) {
        return abi.encode(_planFor(k, minShares, to));
    }

    function _nothingStays() internal view {
        assertEq(_token(currency0).balanceOf(address(migrate)), 0, "token0 stayed");
        assertEq(_token(currency1).balanceOf(address(migrate)), 0, "token1 stayed");
        assertEq(weth.balanceOf(address(migrate)), 0, "weth stayed");
        assertEq(address(migrate).balance, 0, "eth stayed");
        assertEq(hook.balanceOf(address(migrate), _sid(key)), 0, "shares stayed");
        assertEq(hook.balanceOf(address(migrate), _sid(keyN)), 0, "shares stayed");
    }

    /// @dev A WETH and a position manager for it whose WETH sorts before (or after) currency1, as a v3 pair would.
    function _wethOn(bool first) internal returns (MockWETH9 w, MockV3PositionManager p) {
        for (uint256 i; i < 64; i++) {
            w = new MockWETH9();
            if ((address(w) < _t1()) == first) break;
        }
        require((address(w) < _t1()) == first, "no WETH on the wanted side");
        p = new MockV3PositionManager(address(w));
    }

    /// @dev Alice's position of `wethAmt` WETH and `tokAmt` of currency1 on `p`, sorted as v3 sorts them.
    function _wethPosition(MockWETH9 w, MockV3PositionManager p, uint256 wethAmt, uint256 tokAmt)
        internal
        returns (uint256 id)
    {
        vm.deal(address(this), wethAmt);
        w.deposit{value: wethAmt}();
        w.transfer(address(p), wethAmt);
        _token(currency1).mint(address(p), tokAmt);
        bool wethFirst = address(w) < _t1();
        (address a, address b) = wethFirst ? (address(w), _t1()) : (_t1(), address(w));
        (uint256 x, uint256 y) = wethFirst ? (wethAmt, tokAmt) : (tokAmt, wethAmt);
        id = p.mint(alice, a, b, 1e18, x, y, 0, 0);
    }

    // ── onERC721Received: callable by anyone, acts only for the position manager that calls it (S4, S1) ───────────────

    /// @notice Alice has approved the migrator for her NFT (the first step of the two-step way). A stranger who calls the
    ///         callback himself, as an account or as a contract that is not the position manager, with a plan that pays
    ///         himself, cannot make it act on her position: the position manager is whoever calls, and holds no one's NFT.
    function test_stranger_S4_aStrangerCallingTheCallbackCannotMoveAnApprovedPosition() public {
        uint256 id = _position(1e20, 1e20, 0, 0);
        vm.prank(alice);
        pm.approve(address(migrate), id);
        bytes memory evil = _plan(key, 0, mallory);
        vm.prank(mallory);
        vm.expectRevert();
        migrate.onERC721Received(address(0), alice, id, evil);
        // A contract that is not the position manager (here, a token) is no better.
        vm.prank(_t0());
        vm.expectRevert();
        migrate.onERC721Received(address(0), alice, id, evil);
        assertEq(pm.ownerOf(id), alice, "Alice's position moved");
        assertEq(hook.balanceOf(mallory, _sid(key)), 0, "the stranger got shares");
        assertEq(_token(currency0).balanceOf(mallory), 0, "the stranger got tokens");
        _nothingStays();
    }

    /// @notice A stranger cannot migrate a position he does not hold, whatever Alice has approved: not by `migrate`, with
    ///         her approval on the NFT or for all her NFTs, and not by naming her as the holder.
    function test_stranger_S1_aStrangerCannotMigrateAPositionHeldByAnotherEvenWhenApproved() public {
        uint256 id = _position(1e20, 1e20, 0, 0);
        vm.startPrank(alice);
        pm.approve(address(migrate), id);
        pm.setApprovalForAll(address(migrate), true);
        vm.stopPrank();
        vm.prank(mallory);
        vm.expectRevert(Access0x1Migrate.NotTheOwner.selector);
        migrate.migrate(IV3PositionManager(address(pm)), id, _planFor(key, 0, mallory));
        assertEq(pm.ownerOf(id), alice, "Alice's position moved");
        assertEq(hook.balanceOf(mallory, _sid(key)), 0, "the stranger got shares");
        _nothingStays();
        // And Alice's own use of what she approved still works.
        vm.prank(alice);
        migrate.migrate(IV3PositionManager(address(pm)), id, _planFor(key, 0, address(0)));
        assertGt(hook.balanceOf(alice, _sid(key)), 0, "Alice's own migration did not work");
        _nothingStays();
    }

    /// @notice The migrator asks the position manager who owns the position: a position that does not exist is refused.
    function test_stranger_S1_aPositionThatDoesNotExistIsRefused() public {
        vm.prank(mallory);
        vm.expectRevert(MockV3PositionManager.NotOwner.selector);
        migrate.migrate(IV3PositionManager(address(pm)), 777, _planFor(key, 0, mallory));
    }

    // ── a position manager that is not one (S1, S2, S5, S6) ──────────────────────────────────

    function _hostilePM(uint128 liq, uint256 claim, uint256 send) internal returns (StrangerPeripheryHostilePM h) {
        h = new StrangerPeripheryHostilePM(address(weth));
        _token(currency0).mint(address(h), send);
        _token(currency1).mint(address(h), send);
        h.set(_t0(), _t1(), liq, claim, claim, send, send);
    }

    /// @notice A position manager that is not one is the caller's own risk: it pays in the tokens it really sends, and
    ///         the shares are the most those buy, to the recipient, no more (checked against the lens).
    function test_stranger_S2_aPositionManagerThatPaysInFullMintsExactlyWhatItPaid() public {
        StrangerPeripheryHostilePM h = _hostilePM(0, 1e19, 1e19);
        h.arm(migrate, IV3PositionManager(address(pm)), 0, "", false);
        hook.checkpoint(key);
        uint256 expect = lens.sharesFor(hook, key.toId(), 1e19, 1e19);
        (uint256 c0, uint256 c1) = lens.cost(hook, key.toId(), expect);
        h.fire(mallory, 1, _plan(key, expect, mallory));
        assertEq(hook.balanceOf(mallory, _sid(key)), expect, "the shares are not what the tokens buy");
        assertEq(_token(currency0).balanceOf(mallory), 1e19 - c0, "the dust did not come back");
        assertEq(_token(currency1).balanceOf(mallory), 1e19 - c1, "the dust did not come back");
        _nothingStays();
    }

    /// @notice A position manager that claims to have paid more than it sent cannot make the migrator buy shares with
    ///         tokens that are not there: the move is refused whole, and nothing is minted.
    function test_stranger_S2_aPositionManagerThatClaimsMoreThanItSentMintsNothing() public {
        StrangerPeripheryHostilePM h = _hostilePM(0, 1e24, 1e19);
        h.arm(migrate, IV3PositionManager(address(pm)), 0, "", false);
        uint256 supply = hook.totalSupply(_sid(key));
        vm.expectRevert();
        h.fire(mallory, 1, _plan(key, 0, mallory));
        assertEq(hook.totalSupply(_sid(key)), supply, "shares were minted for tokens that were never sent");
        assertEq(hook.balanceOf(mallory, _sid(key)), 0);
        _nothingStays();
    }

    /// @notice Re-entry from inside the position manager's own `collect`, aimed at a real position Alice approved: the
    ///         call arrives from the hostile contract, which is not the holder, so the real position stays hers and the
    ///         migration of the stranger's own funds is all that happens.
    function test_stranger_S6_aPositionManagerReenteringCannotReachARealPosition() public {
        uint256 id = _position(1e20, 1e20, 0, 0);
        vm.startPrank(alice);
        pm.approve(address(migrate), id);
        pm.setApprovalForAll(address(migrate), true);
        vm.stopPrank();
        StrangerPeripheryHostilePM h = _hostilePM(0, 1e19, 1e19);
        h.setOwner(alice);
        bytes memory plan = _plan(key, 0, mallory);
        h.arm(migrate, IV3PositionManager(address(pm)), id, plan, true);
        h.fire(mallory, 1, plan);
        assertEq(h.tries(), 1, "the nested attack did not run (the test proves nothing)");
        assertEq(h.hits(), 0, "the real position was reached");
        assertEq(pm.ownerOf(id), alice, "Alice's position moved");
        assertEq(_token(currency0).balanceOf(address(pm)), 1e20, "the real position's tokens moved");
        assertEq(_token(currency1).balanceOf(address(pm)), 1e20, "the real position's tokens moved");
        _nothingStays();
    }

    // ── value and leftovers (S2, S7) ─────────────────────────────────────────────────────────

    /// @notice Over fuzzed holdings and recipients: the shares and the dust go to the recipient (the holder when the plan
    ///         names none), the holder's own balances never move when someone else is named, no approval to the hook
    ///         remains, nothing stays, the NFT is gone, and what went in plus what came back is what the position held.
    /// @dev Each run migrates a whole position (7 to 9 million gas), so this one runs 2,000 times, not 10,000.
    /// forge-config: default.fuzz.runs = 2000
    function testFuzz_stranger_S7_sharesAndDustGoToTheRecipientAndNothingStays(
        uint256 p0,
        uint256 p1,
        uint64 f0,
        uint64 f1,
        uint256 who
    ) public {
        p0 = bound(p0, 1e15, 1e22);
        p1 = bound(p1, 1e15, 1e22);
        address to = who % 3 == 0 ? address(0) : (who % 3 == 1 ? bob : makeAddr("strangerRecipient"));
        uint256 id = _position(p0, p1, f0, f1);
        hook.checkpoint(key);
        uint256 expect = lens.sharesFor(hook, key.toId(), p0 + f0, p1 + f1);
        (uint256 c0, uint256 c1) = lens.cost(hook, key.toId(), expect);
        address recipient = to == address(0) ? alice : to;
        Before memory b = Before(
            hook.balanceOf(recipient, _sid(key)),
            _token(currency0).balanceOf(recipient),
            _token(currency1).balanceOf(recipient)
        );
        vm.prank(alice);
        pm.safeTransferFrom(alice, address(migrate), id, _plan(key, expect, to));
        assertEq(hook.balanceOf(recipient, _sid(key)) - b.shares, expect, "the recipient did not get the most shares");
        assertEq(_token(currency0).balanceOf(recipient) - b.t0, p0 + f0 - c0, "the dust of token0 is wrong");
        assertEq(_token(currency1).balanceOf(recipient) - b.t1, p1 + f1 - c1, "the dust of token1 is wrong");
        _holderAndApprovalsUntouched(recipient, id);
    }

    struct Before {
        uint256 shares;
        uint256 t0;
        uint256 t1;
    }

    function _holderAndApprovalsUntouched(address recipient, uint256 id) internal {
        if (recipient != alice) {
            assertEq(hook.balanceOf(alice, _sid(key)), 0, "the holder got shares meant for another");
            assertEq(_token(currency0).balanceOf(alice), 0, "the holder got dust meant for another");
        }
        assertEq(_token(currency0).allowance(address(migrate), address(hook)), 0, "an approval to the hook remains");
        assertEq(_token(currency1).allowance(address(migrate), address(hook)), 0, "an approval to the hook remains");
        vm.expectRevert(MockV3PositionManager.NotOwner.selector);
        pm.ownerOf(id);
        _nothingStays();
    }

    /// @notice The two-step way with no recipient named gives the holder the shares and the dust, and a position that
    ///         holds only fees (no liquidity) is moved as well.
    function test_stranger_S7_twoStepWithNoRecipientPaysTheHolderAndAFeesOnlyPositionMoves() public {
        MockERC20(_t0()).mint(address(pm), 5e19);
        MockERC20(_t1()).mint(address(pm), 5e19);
        uint256 id = pm.mint(alice, _t0(), _t1(), 0, 0, 0, 5e19, 5e19); // no liquidity, only fees owed
        hook.checkpoint(key);
        uint256 expect = lens.sharesFor(hook, key.toId(), 5e19, 5e19);
        vm.startPrank(alice);
        pm.approve(address(migrate), id);
        migrate.migrate(IV3PositionManager(address(pm)), id, _planFor(key, expect, address(0)));
        vm.stopPrank();
        assertEq(hook.balanceOf(alice, _sid(key)), expect, "the holder did not get the shares");
        _nothingStays();
    }

    /// @notice Tokens or shares sent to the migrator by anyone are a donation to the next migrator: they reach that
    ///         holder's recipient, nobody else is touched, and a donation cannot make another holder's move fail.
    function test_stranger_S3_donationsToTheMigratorNeverBlockAHoldersMove() public {
        _token(currency0).mint(address(migrate), 3e18);
        vm.prank(bob);
        hook.transfer(address(migrate), _sid(key), 5e20);
        (bool ok,) = address(migrate).call{value: 1 wei}("");
        assertTrue(ok, "the migrator refused a donation of ETH");
        uint256 id = _position(1e20, 1e20, 0, 0);
        hook.checkpoint(key);
        uint256 expect = lens.sharesFor(hook, key.toId(), 1e20, 1e20);
        vm.prank(alice);
        pm.safeTransferFrom(alice, address(migrate), id, _plan(key, expect, address(0)));
        assertEq(hook.balanceOf(alice, _sid(key)), expect + 5e20, "the move did not carry the donation out");
        assertGe(_token(currency0).balanceOf(alice), 3e18, "the donated token0 stayed");
        assertEq(address(migrate).balance, 1 wei, "the donated ETH is not the pool's and stays until a native move");
    }

    /// @notice A position worth nothing is refused, never turned into shares.
    function test_stranger_S2_aPositionWorthNothingIsRefused() public {
        uint256 id = _position(0, 0, 0, 0);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Access0x1Migrate.TooFewShares.selector, 0, 0));
        pm.safeTransferFrom(alice, address(migrate), id, _plan(key, 0, address(0)));
        assertEq(pm.ownerOf(id), alice);
    }

    // ── the pair: ERC-20, WETH on either side, and what is refused (S5, S2) ──────────────────

    /// @notice A pool of ETH takes WETH whichever side of the v3 pair it sat on: ETH is unwrapped, the ETH side of the
    ///         dust comes back as ETH, shares exactly as the lens says, nothing stays.
    /// @dev Each run migrates a whole position (7 to 9 million gas), so this one runs 2,000 times, not 10,000.
    /// forge-config: default.fuzz.runs = 2000
    function testFuzz_stranger_S7_wethOnEitherSideBecomesEthAndTheDustComesBack(
        uint256 wethAmt,
        uint256 tokAmt,
        bool first
    ) public {
        wethAmt = bound(wethAmt, 1e16, 1e21);
        tokAmt = bound(tokAmt, 1e16, 1e21);
        (MockWETH9 w, MockV3PositionManager p) = _wethOn(first);
        uint256 id = _wethPosition(w, p, wethAmt, tokAmt);
        hook.checkpoint(keyN);
        uint256 expect = lens.sharesFor(hook, keyN.toId(), wethAmt, tokAmt);
        (uint256 c0, uint256 c1) = lens.cost(hook, keyN.toId(), expect);
        uint256 eth = alice.balance;
        vm.prank(alice);
        p.safeTransferFrom(alice, address(migrate), id, _plan(keyN, expect, address(0)));
        assertEq(hook.balanceOf(alice, _sid(keyN)), expect, "shares of the ETH pool");
        assertEq(alice.balance - eth, wethAmt - c0, "the ETH dust did not come back as ETH");
        assertEq(_token(currency1).balanceOf(alice), tokAmt - c1, "the token dust did not come back");
        assertEq(w.balanceOf(address(migrate)), 0, "WETH stayed");
        _nothingStays();
    }

    /// @notice Pairs that are not the pool's are refused with nothing moved: another token, the same two tokens the
    ///         wrong way round, WETH with a token that is not the pool's, and a plain token pool offered a WETH pair.
    function test_stranger_S5_aPairThatIsNotThePoolsIsRefusedAndTheNftStaysWithItsHolder() public {
        MockERC20 other = new MockERC20("Other", "OTH", 18);
        // The same two tokens, the other way round.
        uint256 id = _positionAt(pm, _t1(), _t0(), 1e19, 1e19, 0, 0);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Access0x1Migrate.PairMismatch.selector, _t1(), _t0()));
        pm.safeTransferFrom(alice, address(migrate), id, _plan(key, 0, address(0)));
        assertEq(pm.ownerOf(id), alice);
        // WETH with a token that is not the ETH pool's second currency.
        uint256 id2 = _positionAt(pm, address(weth), address(other), 1e19, 1e19, 0, 0);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Access0x1Migrate.PairMismatch.selector, address(weth), address(other)));
        pm.safeTransferFrom(alice, address(migrate), id2, _plan(keyN, 0, address(0)));
        // The ETH pool offered a pair with no WETH in it.
        uint256 id3 = _positionAt(pm, _t0(), _t1(), 1e19, 1e19, 0, 0);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Access0x1Migrate.PairMismatch.selector, _t0(), _t1()));
        pm.safeTransferFrom(alice, address(migrate), id3, _plan(keyN, 0, address(0)));
        // A plain token pool offered a WETH pair.
        uint256 id4 = _positionAt(pm, address(weth), _t1(), 1e19, 1e19, 0, 0);
        vm.prank(alice);
        vm.expectRevert();
        pm.safeTransferFrom(alice, address(migrate), id4, _plan(key, 0, address(0)));
        assertEq(pm.ownerOf(id4), alice);
        _nothingStays();
    }

    /// @notice A plan whose deadline has passed, or whose minimum the position cannot reach, is refused whatever the
    ///         recipient: the holder's protection is not something a stranger's plan data can lower.
    function test_stranger_S5_theHoldersMinimumAndDeadlineBindWhoeverNamesTheRecipient() public {
        uint256 id = _position(1e19, 1e19, 0, 0);
        hook.checkpoint(key);
        uint256 most = lens.sharesFor(hook, key.toId(), 1e19, 1e19);
        bytes memory tooHigh = _plan(key, most + 1, mallory);
        bytes memory soon = _plan(key, 0, mallory);
        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(Access0x1Migrate.TooFewShares.selector, most, most + 1));
        pm.safeTransferFrom(alice, address(migrate), id, tooHigh);
        vm.warp(block.timestamp + 2 hours);
        vm.expectRevert(Access0x1Migrate.Expired.selector);
        pm.safeTransferFrom(alice, address(migrate), id, soon);
        vm.stopPrank();
        assertEq(pm.ownerOf(id), alice);
        assertEq(hook.balanceOf(mallory, _sid(key)), 0);
    }

    function test_stranger_S4_theConstructorRefusesAZeroLens() public {
        vm.expectRevert(Access0x1Migrate.AddressZero.selector);
        new Access0x1Migrate(Access0x1V4Lens(address(0)));
    }
}
