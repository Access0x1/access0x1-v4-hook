// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {Store} from "../src/libraries/Store.sol";
import {StockDoor} from "../src/helpers/StockDoor.sol";
import {StockGate, IChainlinkFeed} from "../src/helpers/StockGate.sol";
import {StockLend} from "../src/helpers/StockLend.sol";
import {MockFeed, PausingStock} from "./mocks/StockMocks.sol";
import {LenderPot} from "../src/helpers/LenderPot.sol";
import {IHuman} from "../src/interfaces/IHuman.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SetHuman} from "./mocks/HumanMocks.sol";

/// STOCKLEND, from the outside. What must never happen:
/// - a holder loses the stock they brought by bringing it and leaving (beyond the join's own rounding);
/// - the pot pays out more than it holds, or a lender's USDG is lent past the pot's cash;
/// - a position borrows past openBps of its value, or is closed while it is under liqBps;
/// - pushing the Uniswap pool's price, either way, changes what a position is worth to this contract;
/// - a holder is kept from leaving because Chainlink has no price;
/// - a closer takes more than the debt plus the bonus, or the holder loses the shares left over.
contract StockLendTest is Fixture {
    StockGate gate;
    StockLend lend;
    address safe = makeAddr("safe");
    address holder = makeAddr("holder");
    address lender = makeAddr("lender");
    address closer = makeAddr("closer");
    address pusher = makeAddr("pusher");
    address feeTo = makeAddr("fee to");
    PausingStock nvda;
    MockERC20 usdg;
    MockFeed fNvda;
    MockFeed fUsdg;
    PoolKey pkey;
    uint256 shareId;
    bool stockIs0;

    uint256 constant POT = 1_000_000e6; // one million USDG lent
    uint256 constant BRING = 10e18; // ten NVDA at $180
    int256 constant PRICE_CLOSABLE = 100e8; // NVDA at $100: closable (debt past 80% of value) but not under water

    function setUp() public override {
        super.setUp();
        gate = new StockGate(safe, 0, new StockDoor(hook), 3600, 2500, 200);
        sources.approve(address(gate));
        nvda = new PausingStock("NVIDIA", "NVDA");
        usdg = new MockERC20("Global Dollar", "USDG", 6);
        fNvda = new MockFeed();
        fUsdg = new MockFeed();
        fNvda.set(180e8, NOW);
        fUsdg.set(1e8, NOW);
        vm.startPrank(safe);
        gate.addCoin(c(nvda), IChainlinkFeed(address(fNvda)), 4 hours);
        gate.addCoin(c(usdg), IChainlinkFeed(address(fUsdg)), 0);
        vm.stopPrank();

        stockIs0 = address(nvda) < address(usdg);
        pkey = stockIs0
            ? PoolKey(c(nvda), c(usdg), FEE, SPACING, IHooks(address(hook)))
            : PoolKey(c(usdg), c(nvda), FEE, SPACING, IHooks(address(hook)));
        shareId = uint256(PoolId.unwrap(pkey.toId()));
        Store.Settings memory s = _settings();
        s.source = address(gate);
        _openPool(pkey, s, 1200);

        // someone else's liquidity is already in the pool
        nvda.mint(alice, 1e30);
        usdg.mint(alice, 1e30);
        vm.startPrank(alice);
        nvda.approve(address(hook), type(uint256).max);
        usdg.approve(address(hook), type(uint256).max);
        hook.join(pkey, 3e15, type(uint256).max, type(uint256).max, alice, block.timestamp);
        vm.stopPrank();

        lend = new StockLend(gate, c(usdg), 6000, 8000, 500, 200, 1800, 3600, 1000, feeTo);

        usdg.mint(lender, POT);
        vm.startPrank(lender);
        usdg.approve(address(lend), type(uint256).max);
        lend.lend(POT, lender);
        vm.stopPrank();

        nvda.mint(holder, 1000e18);
        usdg.mint(holder, 1e12);
        vm.startPrank(holder);
        nvda.approve(address(lend), type(uint256).max);
        usdg.approve(address(lend), type(uint256).max);
        vm.stopPrank();

        usdg.mint(closer, 1e15);
        vm.prank(closer);
        usdg.approve(address(lend), type(uint256).max);

        nvda.mint(pusher, 1e30);
        usdg.mint(pusher, 1e30);
        vm.startPrank(pusher);
        nvda.approve(address(router), type(uint256).max);
        usdg.approve(address(router), type(uint256).max);
        vm.stopPrank();
    }

    function c(MockERC20 t) internal pure returns (Currency) {
        return Currency.wrap(address(t));
    }

    function _bring(uint256 amount) internal returns (uint256 id) {
        vm.prank(holder);
        id = lend.bring(pkey, amount, type(uint256).max, 1, block.timestamp);
    }

    function _push(bool stockIn, uint256 amountIn) internal {
        bool zeroForOne = stockIn == stockIs0;
        vm.prank(pusher);
        router.swap(
            pkey,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -int256(amountIn),
                sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            _plain(),
            ""
        );
    }

    /// A feed may not jump more than the gate's 25% from either of its two rounds before: step it, each value thrice.
    function _priceTo(int256[] memory steps) internal {
        for (uint256 i; i < steps.length; ++i) {
            for (uint256 j; j < 3; ++j) fNvda.set(steps[i], block.timestamp);
        }
    }

    // ---- bringing and leaving ----

    function test_bring_putsTheStockAndTheLoanInThePool_andTheHolderKeepsTheRest() public {
        uint256 before = nvda.balanceOf(holder);
        uint256 id = _bring(BRING);
        StockLend.Position memory p = lend.positionOf(id);
        assertEq(p.holder, holder);
        assertEq(hook.balanceOf(address(lend), shareId), p.shares, "the shares are held here for the holder");
        uint256 debt = lend.debtOf(id);
        assertGt(debt, 0, "nothing was borrowed");
        assertEq(lend.cash(), POT - debt, "the pot's cash did not pay the loan");
        uint256 used = before - nvda.balanceOf(holder);
        assertLe(used, BRING);
        assertGt(used, BRING * 99 / 100, "most of the stock should go in");
        // the loan is the dollar half: at about half the position's value, under openBps
        uint256 value = lend.valueOf(id);
        assertGt(debt * 10_000, value * 4500);
        assertLt(debt * 10_000, value * 6000);
    }

    function test_bringThenLeave_givesTheStockBack_andThePotIsWhole() public {
        uint256 before = nvda.balanceOf(holder);
        uint256 usdBefore = usdg.balanceOf(holder);
        uint256 id = _bring(BRING);
        vm.prank(holder);
        lend.exit(id, 0, 0, block.timestamp);
        assertApproxEqAbs(nvda.balanceOf(holder), before, 1e12, "the holder lost stock");
        assertGe(usdg.balanceOf(holder) + 2, usdBefore, "the holder lost dollars beyond rounding");
        assertEq(lend.cash(), POT, "the pot is not whole");
        assertEq(lend.totalScaledDebt(), 0);
        assertEq(hook.balanceOf(address(lend), shareId), 0);
    }

    function test_leave_onlyTheHolder() public {
        uint256 id = _bring(BRING);
        vm.prank(closer);
        vm.expectRevert(StockLend.NotHolder.selector);
        lend.exit(id, 0, 0, block.timestamp);
    }

    function test_leave_needsNoPrice() public {
        uint256 id = _bring(BRING);
        vm.warp(block.timestamp + 2 days); // every feed is stale now
        vm.expectRevert(StockLend.NoPrice.selector);
        lend.valueOf(id);
        uint256 debt = lend.debtOf(id);
        vm.prank(holder);
        lend.exit(id, 0, 0, block.timestamp);
        assertEq(lend.totalScaledDebt(), 0);
        assertGt(debt, 0);
        assertGt(lend.cash(), POT, "two days of interest were not paid in");
    }

    function test_bring_refusesAStalePrice() public {
        vm.warp(block.timestamp + 2 hours);
        vm.prank(holder);
        vm.expectRevert(StockLend.NoPrice.selector);
        lend.bring(pkey, BRING, type(uint256).max, 1, block.timestamp);
    }

    function test_bring_refusesBorrowingPastOpenBps() public {
        StockLend tight = new StockLend(gate, c(usdg), 4000, 8000, 500, 200, 1800, 3600, 1000, feeTo);
        vm.startPrank(lender);
        usdg.mint(lender, POT);
        usdg.approve(address(tight), type(uint256).max);
        tight.lend(POT, lender);
        vm.stopPrank();
        vm.startPrank(holder);
        nvda.approve(address(tight), type(uint256).max);
        vm.expectRevert(StockLend.TooMuchDebt.selector);
        tight.bring(pkey, BRING, type(uint256).max, 1, block.timestamp);
        vm.stopPrank();
    }

    function test_bring_neverLendsPastThePotsCash() public {
        StockLend small = new StockLend(gate, c(usdg), 6000, 8000, 500, 200, 1800, 3600, 1000, feeTo);
        vm.startPrank(lender);
        usdg.mint(lender, 100e6);
        usdg.approve(address(small), type(uint256).max);
        small.lend(100e6, lender);
        vm.stopPrank();
        vm.startPrank(holder);
        nvda.approve(address(small), type(uint256).max);
        uint256 id = small.bring(pkey, BRING, type(uint256).max, 1, block.timestamp);
        vm.stopPrank();
        assertLe(small.debtOf(id), 100e6);
        assertEq(small.cash() + small.debtOf(id), 100e6);
    }

    function test_bring_refusesAPoolThatIsNotStockAgainstUsdg() public {
        vm.prank(holder);
        vm.expectRevert(StockLend.NotUsdgPool.selector);
        lend.bring(key, BRING, type(uint256).max, 1, block.timestamp);
    }

    // ---- the pool's price cannot move a position's value ----

    /// Valued at the pool's price, a pushed pool would make a position look RICHER (the range bought stock below the
    /// fair price), so a holder could push, borrow more, and leave the pot short. Pushed either way, the value stays.
    function test_value_isNotMovedByPushingThePool_eitherWay() public {
        uint256 id = _bring(BRING);
        uint256 before = lend.valueOf(id);
        _push(true, 50e18); // dump stock: the pool's price runs to its floor
        assertApproxEqRel(lend.valueOf(id), before, 0.001e18, "a push down moved the value");
        _push(false, 1e30); // and up to its ceiling
        assertApproxEqRel(lend.valueOf(id), before, 0.001e18, "a push up moved the value");
        vm.prank(closer);
        vm.expectRevert(StockLend.NotLiquidatable.selector);
        lend.liquidate(id, type(uint256).max);
    }

    // ---- closing ----

    function test_liquidate_refusedWhileHealthy() public {
        uint256 id = _bring(BRING);
        vm.prank(closer);
        vm.expectRevert(StockLend.NotLiquidatable.selector);
        lend.liquidate(id, type(uint256).max);
    }

    function test_liquidate_afterAFall_closerTakesDebtPlusBonus_holderGetsTheRest() public {
        uint256 id = _bring(BRING);
        StockLend.Position memory p = lend.positionOf(id);
        int256[] memory steps = new int256[](3);
        (steps[0], steps[1], steps[2]) = (int256(140e8), int256(110e8), int256(PRICE_CLOSABLE));
        _priceTo(steps);
        uint256 debt = lend.debtOf(id);
        uint256 value = lend.valueOf(id);
        assertGt(debt * 10_000, value * 8000, "the fall should make it closable");
        assertLt(debt * 10_500, value * 10_000, "but not under water");

        uint256 cashBefore = lend.cash();
        vm.prank(closer);
        uint256 taken = lend.liquidate(id, type(uint256).max);
        assertEq(lend.cash(), cashBefore + debt, "the pot was not repaid");
        assertEq(hook.balanceOf(closer, shareId), taken);
        assertEq(hook.balanceOf(holder, shareId), p.shares - taken, "the holder lost the shares left over");
        assertLt(taken, p.shares, "the holder keeps the shares the debt and bonus did not need");
        // the closer's shares are worth the debt plus the bonus, not more
        assertLe(taken * value, p.shares * debt * 10_500 / 10_000 + p.shares);
        assertEq(lend.positionOf(id).holder, address(0));
        assertEq(hook.balanceOf(address(lend), shareId), 0);
    }

    /// @notice A position worth less than its debt plus the bonus can still be closed: the closer pays what the shares
    ///         are worth less the bonus and takes them all, and the pot writes the rest of the debt off at once, so
    ///         lend shares never carry a debt nobody will repay.
    function test_liquidate_underwater_closerPaysTheValue_andThePotWritesTheRestOff() public {
        uint256 id = _bring(BRING);
        StockLend.Position memory p = lend.positionOf(id);
        int256[] memory steps = new int256[](8);
        (steps[0], steps[1], steps[2], steps[3]) = (int256(140e8), int256(110e8), int256(90e8), int256(70e8));
        (steps[4], steps[5], steps[6], steps[7]) = (int256(55e8), int256(43e8), int256(34e8), int256(27e8));
        _priceTo(steps);
        uint256 debt = lend.debtOf(id);
        uint256 value = lend.valueOf(id);
        uint256 cover = value * 10_000 / 10_500;
        assertGt(debt, cover, "the fall should leave the position under water");

        uint256 cashBefore = lend.cash();
        uint256 assetsBefore = lend.totalAssets();
        uint256 closerBefore = usdg.balanceOf(closer);
        vm.prank(closer);
        uint256 taken = lend.liquidate(id, type(uint256).max);
        uint256 paid = closerBefore - usdg.balanceOf(closer);
        assertEq(paid, cover, "the closer pays the shares' value less the bonus");
        assertEq(taken, p.shares, "the closer takes every share");
        assertEq(hook.balanceOf(closer, shareId), p.shares);
        assertEq(lend.cash(), cashBefore + paid);
        assertEq(lend.totalScaledDebt(), 0);
        assertEq(lend.totalAssets(), assetsBefore - debt + paid, "the rest of the debt is written off");
    }

    // ---- the pot ----

    function test_withdraw_onlyCash() public {
        _bring(BRING);
        uint256 all = lend.balanceOf(lender);
        vm.prank(lender);
        vm.expectRevert(StockLend.ShortCash.selector);
        lend.withdraw(all, lender);
    }

    function test_interest_goesToTheLender() public {
        uint256 id = _bring(BRING);
        vm.warp(block.timestamp + 365 days);
        uint256 debt = lend.debtOf(id);
        fNvda.set(180e8, block.timestamp);
        fUsdg.set(1e8, block.timestamp);
        vm.prank(holder);
        lend.exit(id, 0, 0, block.timestamp);
        uint256 all = lend.balanceOf(lender);
        vm.prank(lender);
        uint256 out = lend.withdraw(all, lender);
        assertGt(out, POT, "a year of lending earned nothing");
        assertLe(out, lend.cash() + out);
        assertGt(debt, 0);
        // the borrowed dollars a year on, at no more than base + slope
        assertLe(out - POT, (debt * 2000) / 10_000 + 1);
    }

    function test_constructor_refusesACloserWhoCouldNotBeRepaid() public {
        vm.expectRevert(StockLend.BadSettings.selector);
        new StockLend(gate, c(usdg), 6000, 9600, 500, 200, 1800, 3600, 1000, feeTo); // 96% + 5% bonus is past the whole value
        vm.expectRevert(StockLend.BadSettings.selector);
        new StockLend(gate, c(usdg), 8000, 8000, 500, 200, 1800, 3600, 1000, feeTo);
    }


    // ---- the fee, World ID and lending with any coin ----

    /// A tenth of the interest is minted to feeTo as lend shares worth exactly that tenth; the lender keeps the rest.
    function test_fee_isATenthOfTheInterest_mintedAsLendShares() public {
        uint256 id = _bring(BRING);
        vm.warp(block.timestamp + 365 days);
        uint256 debt0 = lend.debtOf(id);
        fNvda.set(180e8, block.timestamp);
        fUsdg.set(1e8, block.timestamp);
        _cover(id);
        vm.prank(holder);
        lend.exit(id, 0, 0, block.timestamp);
        uint256 feeShares = lend.balanceOf(feeTo);
        assertGt(feeShares, 0, "no fee was minted");
        vm.prank(feeTo);
        uint256 feeOut = lend.withdraw(feeShares, feeTo);
        uint256 lenderShares = lend.balanceOf(lender);
        vm.prank(lender);
        uint256 lenderOut = lend.withdraw(lenderShares, lender);
        uint256 interest = feeOut + lenderOut - POT;
        assertApproxEqAbs(feeOut * 10, interest, 20, "the fee is not a tenth of the interest");
        assertGt(debt0, 0);
    }

    /// The fee goes to a LenderPot over this contract's own lend shares: owners get nine tenths, and only a verified human
    /// can stake lend shares to share the pot's tenth (World ID through the pot's human check).
    function test_lenderPot_overLendShares_paysOwners_andVerifiedHumans() public {
        SetHuman human = new SetHuman();
        address[] memory owners = new address[](1);
        owners[0] = makeAddr("owner");
        uint16[] memory bps = new uint16[](1);
        bps[0] = 9000;
        address potAt = vm.computeCreateAddress(address(this), vm.getNonce(address(this)) + 1);
        StockLend l2 = new StockLend(gate, c(usdg), 6000, 8000, 500, 200, 1800, 3600, 1000, potAt);
        LenderPot pot = new LenderPot(IERC20(address(l2)), IHuman(address(human)), owners, bps);
        assertEq(address(pot), potAt);

        usdg.mint(lender, POT);
        vm.startPrank(lender);
        usdg.approve(address(l2), type(uint256).max);
        l2.lend(POT, lender);
        vm.stopPrank();
        vm.startPrank(holder);
        nvda.approve(address(l2), type(uint256).max);
        usdg.approve(address(l2), type(uint256).max);
        uint256 id = l2.bring(pkey, BRING, type(uint256).max, 1, block.timestamp);
        vm.stopPrank();
        vm.warp(block.timestamp + 30 days);
        fNvda.set(180e8, block.timestamp);
        fUsdg.set(1e8, block.timestamp);
        vm.prank(holder);
        l2.repay(id, 1); // any action accrues
        assertGt(l2.balanceOf(address(pot)), 0, "the fee did not reach the pot");

        vm.prank(lender);
        vm.expectRevert(LenderPot.NotHuman.selector);
        pot.stake(1);
        human.set(lender, true);
        vm.startPrank(lender);
        l2.approve(address(pot), type(uint256).max);
        uint256 half = l2.balanceOf(lender) / 2;
        pot.stake(half);
        vm.stopPrank();
        pot.split();
        assertGt(l2.balanceOf(owners[0]), 0, "the owners got nothing");
        vm.warp(block.timestamp + 7 days);
        vm.prank(lender);
        assertGt(pot.claim(), 0, "the verified lender got nothing from the pot");
    }

    function test_lendWith_usdg_isLend_andAnUnlistedCoinIsRefused() public {
        usdg.mint(alice, 100e6);
        vm.startPrank(alice);
        usdg.approve(address(lend), type(uint256).max);
        uint256 shares = lend.lendWith(c(usdg), 100e6, 100e6, alice, block.timestamp);
        assertEq(lend.balanceOf(alice), shares);
        assertEq(lend.cash(), POT + 100e6);
        MockERC20 other = new MockERC20("Other", "OTH", 18);
        other.mint(alice, 1e18);
        other.approve(address(lend), type(uint256).max);
        vm.expectRevert(StockGate.NoRoute.selector);
        lend.lendWith(c(other), 1e18, 1, alice, block.timestamp);
        vm.stopPrank();
    }

    function _cover(uint256 id) internal {
        uint256 d = lend.debtOf(id);
        usdg.mint(holder, d);
    }

    // ---- fuzz ----

    function testFuzz_bringThenLeave_keepsTheStock(uint256 amount, uint256 pushIn) public {
        amount = bound(amount, 1e15, 200e18);
        pushIn = bound(pushIn, 0, 20e18);
        uint256 before = nvda.balanceOf(holder);
        uint256 id = _bring(amount);
        if (pushIn != 0) _push(true, pushIn);
        vm.prank(holder);
        lend.exit(id, 0, 0, block.timestamp);
        assertEq(lend.totalScaledDebt(), 0);
        assertEq(lend.cash(), POT, "the pot is not whole");
        // after a push the holder holds more stock and fewer dollars (the pool sold them stock), never less value
        if (pushIn == 0) assertApproxEqAbs(nvda.balanceOf(holder), before, amount / 1e6 + 1e9);
    }
}
