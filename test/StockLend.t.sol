// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {Vm} from "forge-std/Vm.sol";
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

/// A gate stand-in for lending with any coin: it takes what it is sent and pays `pay` USDG, whatever the minimum, so the
/// lend's own checks are the ones under test. Its hook and manager are blank stand-ins: a pool there has shares and no coins.
contract FakeGate {
    address public immutable hook;
    address public immutable manager;
    MockERC20 public immutable usdg;
    uint256 public pay;

    constructor(MockERC20 usdg_) {
        hook = address(new BlankHook());
        manager = address(new BlankManager());
        usdg = usdg_;
    }

    function setPay(uint256 pay_) external {
        pay = pay_;
    }

    function swap(Currency tokenIn, Currency, uint256 amountIn, uint256, address to, uint256)
        external
        payable
        returns (uint256)
    {
        if (tokenIn.isAddressZero()) require(msg.value == amountIn, "value");
        else IERC20(Currency.unwrap(tokenIn)).transferFrom(msg.sender, address(this), amountIn);
        usdg.mint(to, pay);
        return pay;
    }
}

/// A hook whose every pool has one share and nothing in it.
contract BlankHook {
    function totalSupply(uint256) external pure returns (uint256) {
        return 1;
    }

    function bookOf(PoolId) external pure returns (Store.Book memory b) {}
}

/// A pool manager whose every slot reads zero.
contract BlankManager {
    function extsload(bytes32) external pure returns (bytes32) {
        return 0;
    }
}

/// A coin whose transferFrom calls back into the lend first, as a hostile coin would.
contract ReenteringCoin is MockERC20 {
    address public target;
    bytes public data;

    constructor() MockERC20("Hostile", "HST", 18) {}

    function arm(address target_, bytes calldata data_) external {
        (target, data) = (target_, data_);
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        if (target != address(0)) {
            (bool ok, bytes memory r) = target.call(data);
            if (!ok) {
                assembly ("memory-safe") {
                    revert(add(r, 32), mload(r))
                }
            }
        }
        return super.transferFrom(from, to, amount);
    }
}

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
    address carol = makeAddr("carol");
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

    // ---- every setting, every refusal ----

    function _new(uint256 openBps, uint256 liqBps, uint256 bonusBps, uint256 base, uint256 slope, uint256 maxAge, uint256 fee, address to)
        internal
        returns (StockLend)
    {
        return new StockLend(gate, c(usdg), openBps, liqBps, bonusBps, base, slope, maxAge, fee, to);
    }

    /// Each bad setting is refused on its own, and each edge that is still right is taken.
    function test_constructor_refusesEachBadSetting_andTakesTheEdges() public {
        vm.expectRevert(StockLend.BadSettings.selector);
        _new(0, 8000, 500, 200, 1800, 3600, 1000, feeTo); // nothing may be borrowed
        vm.expectRevert(StockLend.BadSettings.selector);
        _new(5000, 10_000, 0, 200, 1800, 3600, 1000, feeTo); // liq x (1 + bonus) is the whole value exactly
        _new(5000, 9999, 0, 200, 1800, 3600, 1000, feeTo); // one under it
        vm.expectRevert(StockLend.BadSettings.selector);
        _new(6000, 8000, 500, 5000, 5001, 3600, 1000, feeTo); // a rate past 100% a year
        _new(6000, 8000, 500, 5000, 5000, 3600, 1000, feeTo); // 100% exactly
        vm.expectRevert(StockLend.BadSettings.selector);
        _new(6000, 8000, 500, 200, 1800, 0, 1000, feeTo); // no price is ever fresh enough
        vm.expectRevert(StockLend.BadSettings.selector);
        new StockLend(gate, Currency.wrap(address(0)), 6000, 8000, 500, 200, 1800, 3600, 1000, feeTo); // no dollar
        vm.expectRevert(StockLend.BadSettings.selector);
        _new(6000, 8000, 500, 200, 1800, 3600, 5001, feeTo); // a fee past half the interest
        _new(6000, 8000, 500, 200, 1800, 3600, 5000, feeTo); // half exactly
        vm.expectRevert(StockLend.BadSettings.selector);
        _new(6000, 8000, 500, 200, 1800, 3600, 1000, address(0)); // a fee to nobody
        _new(6000, 8000, 500, 200, 1800, 3600, 0, address(0)); // no fee, so no receiver needed
    }

    function test_constructor_keepsEverySetting() public {
        vm.warp(NOW + 77);
        StockLend l = _new(6100, 8100, 400, 300, 1700, 1234, 900, feeTo);
        assertEq(address(l.gate()), address(gate));
        assertEq(address(l.hook()), address(hook));
        assertEq(address(l.manager()), address(gate.manager()));
        assertEq(Currency.unwrap(l.usdg()), address(usdg));
        assertEq(l.openBps(), 6100);
        assertEq(l.liqBps(), 8100);
        assertEq(l.bonusBps(), 400);
        assertEq(l.baseRateBps(), 300);
        assertEq(l.slopeBps(), 1700);
        assertEq(l.maxAge(), 1234);
        assertEq(l.feeBps(), 900);
        assertEq(l.feeTo(), feeTo);
        assertEq(l.lastAccrual(), NOW + 77);
        assertEq(l.index(), 1e18);
        assertEq(l.nextId(), 1);
        assertEq(l.rateBps(), 300, "an empty pot charges the base rate");
        assertEq(l.totalAssets(), 0);
    }

    // ---- the pot, exactly ----

    function _backed(StockLend l) internal view {
        assertEq(usdg.balanceOf(address(l)), l.cash(), "the pot's cash is not the USDG it holds");
    }

    function test_lend_andWithdraw_atThePotsPrice_exactly() public {
        _bring(BRING);
        vm.warp(block.timestamp + 30 days);
        fNvda.set(180e8, block.timestamp);
        usdg.mint(alice, 500e6);
        vm.startPrank(alice);
        usdg.approve(address(lend), type(uint256).max);
        lend.lend(1, alice); // accrue first, so the price below is the one lend sees
        uint256 supply = lend.totalSupply();
        uint256 assets = lend.totalAssets();
        uint256 want = 500e6 * (supply + lend.VIRTUAL()) / (assets + 1);
        vm.expectEmit(true, false, false, true, address(lend));
        emit StockLend.Lent(bob, 500e6, want);
        uint256 shares = lend.lend(500e6, bob);
        vm.stopPrank();
        assertEq(shares, want);
        assertEq(lend.balanceOf(bob), want);
        _backed(lend);

        supply = lend.totalSupply();
        assets = lend.totalAssets();
        uint256 out = shares * (assets + 1) / (supply + lend.VIRTUAL());
        uint256 cash0 = lend.cash();
        vm.expectEmit(true, false, false, true, address(lend));
        emit StockLend.Withdrawn(bob, out, shares);
        vm.prank(bob);
        assertEq(lend.withdraw(shares, carol), out);
        assertEq(usdg.balanceOf(carol), out, "paid to `to`");
        assertEq(lend.balanceOf(bob), 0);
        assertEq(lend.cash(), cash0 - out);
        assertLe(out, 500e6, "a lender takes out no more than it put in and earned");
        assertGe(out + 1, 500e6);
        _backed(lend);
    }

    function test_nothingIn_isRefused_everywhere() public {
        vm.deal(lender, 1);
        vm.startPrank(lender);
        vm.expectRevert(StockLend.NothingIn.selector);
        lend.lend(0, lender);
        vm.expectRevert(StockLend.NothingIn.selector);
        lend.withdraw(0, lender);
        vm.expectRevert(StockLend.NothingIn.selector);
        lend.lendWith(c(usdg), 0, 0, lender, block.timestamp);
        vm.expectRevert(StockLend.NothingIn.selector);
        lend.lendWith{value: 1}(c(usdg), 1, 0, lender, block.timestamp); // USDG with value
        vm.stopPrank();
        uint256 id = _bring(BRING);
        vm.startPrank(holder);
        vm.expectRevert(StockLend.NothingIn.selector);
        lend.bring(pkey, 0, type(uint256).max, 1, block.timestamp);
        vm.expectRevert(StockLend.NothingIn.selector);
        lend.repay(id, 0);
        vm.stopPrank();
    }

    function test_rate_isTheBasePlusTheSlopeTimesTheShareLent() public {
        assertEq(lend.rateBps(), 200, "nothing lent: the base");
        uint256 id = _bring(BRING);
        uint256 debt = lend.debtOf(id);
        uint256 cash = lend.cash();
        assertEq(lend.rateBps(), 200 + 1800 * debt / (cash + debt));
        assertGt(lend.rateBps(), 200);
    }

    // ---- positions that do not exist ----

    function test_aPositionThatDoesNotExist_isRefused_everywhere() public {
        vm.expectRevert(StockLend.NoPosition.selector);
        lend.valueOf(7);
        vm.startPrank(closer);
        vm.expectRevert(StockLend.NoPosition.selector);
        lend.repay(7, 1);
        vm.expectRevert(StockLend.NoPosition.selector);
        lend.exit(7, 0, 0, block.timestamp);
        vm.expectRevert(StockLend.NoPosition.selector);
        lend.liquidate(7, type(uint256).max);
        vm.stopPrank();
        uint256 id = _bring(BRING);
        vm.prank(holder);
        lend.exit(id, 0, 0, block.timestamp);
        vm.expectRevert(StockLend.NoPosition.selector);
        lend.valueOf(id); // a position left is gone
        vm.prank(closer);
        vm.expectRevert(StockLend.NoPosition.selector);
        lend.repay(id, 1);
    }

    // ---- bringing: every refusal, and the record ----

    function test_bring_refusesALateDeadline_andTooFewShares() public {
        vm.startPrank(holder);
        vm.expectRevert(StockLend.Expired.selector);
        lend.bring(pkey, BRING, type(uint256).max, 1, block.timestamp - 1);
        vm.expectRevert(StockLend.TooFewShares.selector);
        lend.bring(pkey, BRING, type(uint256).max, type(uint256).max, block.timestamp);
        vm.stopPrank();
    }

    function test_bring_refusesAnotherHook_aNativeStock_andAPoolNobodyStarted() public {
        PoolKey memory k = pkey;
        k.hooks = IHooks(address(0xBEEF));
        vm.startPrank(holder);
        vm.expectRevert(StockLend.NotUsdgPool.selector);
        lend.bring(k, BRING, type(uint256).max, 1, block.timestamp);
        PoolKey memory native = PoolKey(Currency.wrap(address(0)), c(usdg), FEE, SPACING, IHooks(address(hook)));
        vm.expectRevert(StockLend.NotUsdgPool.selector);
        lend.bring(native, BRING, type(uint256).max, 1, block.timestamp);
        vm.stopPrank();
        (PoolKey memory empty,) = _otherSidePool(false);
        vm.prank(holder);
        vm.expectRevert(StockLend.NotUsdgPool.selector);
        lend.bring(empty, BRING, type(uint256).max, 1, block.timestamp);
    }

    /// A pool with shares and no coins at all prices no shares: refused, never a division by nothing.
    function test_bring_refusesAPoolWithSharesAndNoCoins() public {
        FakeGate fg = new FakeGate(usdg);
        StockLend fl = new StockLend(StockGate(address(fg)), c(usdg), 6000, 8000, 500, 200, 1800, 3600, 1000, feeTo);
        PoolKey memory k = PoolKey(c(nvda), c(usdg), FEE, SPACING, IHooks(fg.hook()));
        if (!stockIs0) k = PoolKey(c(usdg), c(nvda), FEE, SPACING, IHooks(fg.hook()));
        vm.prank(holder);
        vm.expectRevert(StockLend.TooFewShares.selector);
        fl.bring(k, BRING, 0, 1, block.timestamp);
    }

    function test_bring_recordsThePosition_andReturnsTheStockNotUsed() public {
        uint256 before = nvda.balanceOf(holder);
        vm.recordLogs();
        uint256 id = _bring(BRING);
        StockLend.Position memory p = lend.positionOf(id);
        assertEq(id, 1);
        assertEq(lend.nextId(), 2);
        assertEq(p.holder, holder);
        assertEq(PoolId.unwrap(p.key.toId()), PoolId.unwrap(pkey.toId()));
        assertEq(p.scaledDebt, lend.totalScaledDebt());
        uint256 debt = lend.debtOf(id);
        assertEq(nvda.balanceOf(address(lend)), 0, "the stock not used went back");
        uint256 used = before - nvda.balanceOf(holder);
        assertLt(used, BRING, "the join left some stock unused, and it came back");
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bool seen;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(lend) || logs[i].topics[0] != StockLend.Brought.selector) continue;
            (uint256 stockIn, uint256 borrowed, uint256 shares) = abi.decode(logs[i].data, (uint256, uint256, uint256));
            assertEq(uint256(logs[i].topics[1]), id);
            assertEq(address(uint160(uint256(logs[i].topics[2]))), holder);
            assertEq(logs[i].topics[3], PoolId.unwrap(pkey.toId()));
            assertEq(stockIn, used);
            assertEq(borrowed, debt);
            assertEq(shares, p.shares);
            seen = true;
        }
        assertTrue(seen, "no Brought");
        _backed(lend);
    }

    // ---- repaying, exactly ----

    function test_repay_partThenAll_exactly_byAnyone() public {
        uint256 id = _bring(BRING);
        uint256 debt = lend.debtOf(id);
        uint256 half = debt / 2;
        uint256 c0 = usdg.balanceOf(closer);
        vm.expectEmit(true, true, false, true, address(lend));
        emit StockLend.Repaid(id, closer, half);
        vm.prank(closer);
        assertEq(lend.repay(id, half), half);
        assertEq(c0 - usdg.balanceOf(closer), half);
        assertApproxEqAbs(lend.debtOf(id), debt - half, 1, "the debt did not fall by what was paid");
        assertGe(lend.debtOf(id), debt - half, "a payment never takes off more than it pays");
        assertEq(lend.totalScaledDebt(), lend.positionOf(id).scaledDebt);
        _backed(lend);
        uint256 rest = lend.debtOf(id);
        vm.prank(closer);
        assertEq(lend.repay(id, type(uint256).max), rest, "only the debt is taken");
        assertEq(lend.debtOf(id), 0);
        assertEq(lend.positionOf(id).scaledDebt, 0);
        assertEq(lend.totalScaledDebt(), 0);
        assertEq(lend.cash(), POT, "the pot is whole");
        _backed(lend);
    }

    // ---- leaving with more dollars than the debt ----

    /// After the pool sold stock for dollars, a holder leaving gets the dollars past the debt, and pays nothing in.
    function test_exit_withDollarsPastTheDebt_paysTheRestToTheHolder() public {
        uint256 id = _bring(BRING);
        _push(false, 5000e6); // dollars in, stock out: the range holds more dollars than it borrowed
        uint256 debt = lend.debtOf(id);
        uint256 u0 = usdg.balanceOf(holder);
        uint256 s0 = nvda.balanceOf(holder);
        uint256 cash0 = lend.cash();
        vm.recordLogs();
        vm.prank(holder);
        (uint256 stockOut, uint256 usdgOut) = lend.exit(id, 0, 0, block.timestamp);
        assertGt(usdgOut, 0, "the push should leave dollars past the debt");
        assertEq(usdg.balanceOf(holder) - u0, usdgOut, "the dollars past the debt reach the holder");
        assertEq(nvda.balanceOf(holder) - s0, stockOut);
        assertEq(lend.cash(), cash0 + debt, "the debt went back into the pot");
        assertEq(lend.totalScaledDebt(), 0);
        _backed(lend);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        Vm.Log memory left = logs[logs.length - 1];
        assertEq(left.topics[0], StockLend.Left.selector);
        (uint256 so, uint256 uo, uint256 repaid) = abi.decode(left.data, (uint256, uint256, uint256));
        assertEq(so, stockOut);
        assertEq(uo, usdgOut);
        assertEq(repaid, debt);
    }

    // ---- lending with any coin: the lend's own checks, against a gate stand-in ----

    function _fake() internal returns (FakeGate fg, StockLend fl) {
        fg = new FakeGate(usdg);
        fl = new StockLend(StockGate(address(fg)), c(usdg), 6000, 8000, 500, 200, 1800, 3600, 1000, feeTo);
    }

    function test_lendWith_nativeEth_isSwapped_andLent() public {
        (FakeGate fg, StockLend fl) = _fake();
        fg.setPay(2500e6);
        vm.deal(alice, 1 ether);
        vm.expectEmit(true, false, false, true, address(fl));
        emit StockLend.LentWith(bob, Currency.wrap(address(0)), 1 ether, 2500e6);
        vm.prank(alice);
        uint256 shares = fl.lendWith{value: 1 ether}(Currency.wrap(address(0)), 1 ether, 2500e6, bob, block.timestamp);
        assertEq(shares, 2500e6 * fl.VIRTUAL(), "the first lender's shares: the amount at the virtual price");
        assertEq(fl.balanceOf(bob), shares);
        assertEq(fl.cash(), 2500e6);
        assertEq(address(fg).balance, 1 ether, "the ETH went to the gate");
        _backed(fl);
    }

    function test_lendWith_nativeEth_refusesAValueThatIsNotTheAmount() public {
        (FakeGate fg, StockLend fl) = _fake();
        fg.setPay(1e6);
        vm.deal(alice, 2 ether);
        vm.startPrank(alice);
        vm.expectRevert(StockLend.NothingIn.selector);
        fl.lendWith{value: 1 ether - 1}(Currency.wrap(address(0)), 1 ether, 0, alice, block.timestamp);
        vm.expectRevert(StockLend.NothingIn.selector);
        fl.lendWith{value: 1 ether + 1}(Currency.wrap(address(0)), 1 ether, 0, alice, block.timestamp);
        vm.stopPrank();
    }

    function test_lendWith_aCoin_isPulled_approvedToTheGate_andLent() public {
        (FakeGate fg, StockLend fl) = _fake();
        fg.setPay(700e6);
        MockERC20 coin = new MockERC20("Coin", "CN", 18);
        coin.mint(alice, 5e18);
        vm.startPrank(alice);
        coin.approve(address(fl), type(uint256).max);
        vm.deal(alice, 1);
        vm.expectRevert(StockLend.NothingIn.selector);
        fl.lendWith{value: 1}(c(coin), 5e18, 0, alice, block.timestamp); // a coin with value
        vm.expectEmit(true, false, false, true, address(fl));
        emit StockLend.LentWith(alice, c(coin), 5e18, 700e6);
        fl.lendWith(c(coin), 5e18, 700e6, alice, block.timestamp);
        vm.stopPrank();
        assertEq(coin.balanceOf(address(fg)), 5e18, "the gate took the coin");
        assertEq(coin.balanceOf(address(fl)), 0);
        assertEq(fl.cash(), 700e6);
        _backed(fl);
    }

    /// The lend checks the minimum itself, whatever the gate says: one dollar short is refused, the minimum is taken.
    function test_lendWith_refusesLessThanTheMinimum_evenIfTheGatePays() public {
        (FakeGate fg, StockLend fl) = _fake();
        MockERC20 coin = new MockERC20("Coin", "CN", 18);
        coin.mint(alice, 2e18);
        vm.startPrank(alice);
        coin.approve(address(fl), type(uint256).max);
        fg.setPay(100e6 - 1);
        vm.expectRevert(StockLend.TooFewShares.selector);
        fl.lendWith(c(coin), 1e18, 100e6, alice, block.timestamp);
        fg.setPay(100e6);
        fl.lendWith(c(coin), 1e18, 100e6, alice, block.timestamp);
        vm.stopPrank();
        assertEq(fl.cash(), 100e6);
    }

    /// A coin that calls back into the lend mid-call finds every entry locked.
    function test_reentry_isRefused_atEveryEntry() public {
        (FakeGate fg, StockLend fl) = _fake();
        fg.setPay(1e6);
        ReenteringCoin rc = new ReenteringCoin();
        rc.mint(alice, 10e18);
        usdg.mint(address(rc), 1e6);
        vm.prank(address(rc));
        usdg.approve(address(fl), type(uint256).max);
        vm.prank(alice);
        rc.approve(address(fl), type(uint256).max);
        bytes[] memory calls = new bytes[](7);
        calls[0] = abi.encodeCall(StockLend.lend, (1e6, alice));
        calls[1] = abi.encodeCall(StockLend.lendWith, (c(usdg), 1e6, 0, alice, block.timestamp));
        calls[2] = abi.encodeCall(StockLend.withdraw, (1, alice));
        calls[3] = abi.encodeCall(StockLend.bring, (pkey, 1, 0, 0, block.timestamp));
        calls[4] = abi.encodeCall(StockLend.repay, (1, 1));
        calls[5] = abi.encodeCall(StockLend.exit, (1, 0, 0, block.timestamp));
        calls[6] = abi.encodeCall(StockLend.liquidate, (1, 0));
        for (uint256 i; i < calls.length; ++i) {
            rc.arm(address(fl), calls[i]);
            vm.prank(alice);
            vm.expectRevert(StockLend.Busy.selector);
            fl.lendWith(c(rc), 1e18, 0, alice, block.timestamp);
        }
        rc.arm(address(0), "");
        vm.prank(alice);
        fl.lendWith(c(rc), 1e18, 0, alice, block.timestamp); // unarmed, the same call goes through
        assertEq(fl.cash(), 1e6);
    }

    /// Once a lend share is worth more than a unit of USDG (decades of full lending at 100% a year), a deposit too small
    /// to buy one share is refused, never taken for nothing.
    function test_lend_refusesADepositThatBuysNoShare() public {
        StockLend l = _new(6000, 8000, 500, 5000, 5000, 3600, 0, address(0));
        usdg.mint(lender, 2000e6);
        vm.startPrank(lender);
        usdg.approve(address(l), type(uint256).max);
        l.lend(1000e6, lender);
        vm.stopPrank();
        vm.startPrank(holder);
        nvda.approve(address(l), type(uint256).max);
        usdg.approve(address(l), type(uint256).max);
        uint256 id = l.bring(pkey, 100e18, type(uint256).max, 1, block.timestamp); // borrows the whole pot
        vm.stopPrank();
        assertLt(l.cash(), 1e6, "the pot is all but lent");
        for (uint256 y; y < 24; ++y) {
            vm.warp(block.timestamp + 365 days);
            vm.prank(holder);
            l.repay(id, 1); // any action accrues: about double each year
        }
        assertGt(l.totalAssets() + 1, l.totalSupply() + l.VIRTUAL(), "a share is not yet worth a unit");
        vm.prank(lender);
        vm.expectRevert(StockLend.NothingIn.selector);
        l.lend(1, lender);
        vm.prank(lender);
        uint256 shares = l.lend(1000e6, lender); // a real deposit still buys shares
        assertGt(shares, 0);
    }

    // ---- closing: the closer's limit ----

    function test_liquidate_refusesPayingPastTheClosersLimit_andTakesItExactly() public {
        uint256 id = _bring(BRING);
        int256[] memory steps = new int256[](3);
        (steps[0], steps[1], steps[2]) = (int256(140e8), int256(110e8), int256(PRICE_CLOSABLE));
        _priceTo(steps);
        uint256 debt = lend.debtOf(id);
        vm.startPrank(closer);
        vm.expectRevert(StockLend.TooMuchDebt.selector);
        lend.liquidate(id, debt - 1);
        uint256 c0 = usdg.balanceOf(closer);
        lend.liquidate(id, debt);
        vm.stopPrank();
        assertEq(c0 - usdg.balanceOf(closer), debt);
        _backed(lend);
    }

    // ---- the fee: none set, and none on dust ----

    function test_noFeeSet_mintsNothing_andTheLenderKeepsAllTheInterest() public {
        StockLend l = _new(6000, 8000, 500, 200, 1800, 3600, 0, address(0));
        usdg.mint(lender, POT);
        vm.startPrank(lender);
        usdg.approve(address(l), type(uint256).max);
        l.lend(POT, lender);
        vm.stopPrank();
        vm.startPrank(holder);
        nvda.approve(address(l), type(uint256).max);
        usdg.approve(address(l), type(uint256).max);
        uint256 id = l.bring(pkey, BRING, type(uint256).max, 1, block.timestamp);
        uint256 supply = l.totalSupply();
        vm.warp(block.timestamp + 365 days);
        usdg.mint(holder, l.debtOf(id));
        l.repay(id, type(uint256).max);
        vm.stopPrank();
        assertGt(l.index(), 1e18, "a year of interest");
        assertEq(l.totalSupply(), supply, "no fee shares");
        uint256 all = l.balanceOf(lender);
        vm.prank(lender);
        assertGt(l.withdraw(all, lender), POT, "the lender has every dollar of interest");
        assertLe(l.cash(), 1, "only the virtual share's rounding dust stays");
    }

    /// Interest too small for a tenth of it to be a unit mints no fee shares, while the index still moves.
    function test_dustInterest_mintsNoFee_butTheIndexMoves() public {
        uint256 id = _bring(BRING);
        uint256 supply = lend.totalSupply();
        uint256 index0 = lend.index();
        vm.warp(block.timestamp + 1);
        vm.recordLogs();
        vm.prank(holder);
        lend.repay(id, 1);
        assertGt(lend.index(), index0, "a second of interest moved nothing");
        assertEq(lend.totalSupply(), supply, "a fee was minted from dust");
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) assertTrue(logs[i].topics[0] != StockLend.Fee.selector, "a Fee for dust");
    }

    // ---- the other side of the pair: the stock as currency1 ----

    /// A pool for a new stock on the side of USDG that setUp's NVDA is not (or the same side when `sameSide`), listed on
    /// the gate at $180 and, when `join`, with someone else's liquidity in it as setUp's pool has.
    function _otherSidePool(bool join) internal returns (PoolKey memory k, MockFeed f) {
        PausingStock s;
        while (true) {
            s = new PausingStock("Tesla", "TSLA");
            if ((address(s) < address(usdg)) != stockIs0) break;
        }
        f = new MockFeed();
        f.set(180e8, block.timestamp);
        vm.prank(safe);
        gate.addCoin(c(s), IChainlinkFeed(address(f)), 4 hours);
        k = address(s) < address(usdg)
            ? PoolKey(c(s), c(usdg), FEE, SPACING, IHooks(address(hook)))
            : PoolKey(c(usdg), c(s), FEE, SPACING, IHooks(address(hook)));
        Store.Settings memory st = _settings();
        st.source = address(gate);
        _openPool(k, st, 1200);
        s.mint(holder, 1000e18);
        vm.prank(holder);
        s.approve(address(lend), type(uint256).max);
        if (!join) return (k, f);
        s.mint(alice, 1e30);
        vm.startPrank(alice);
        s.approve(address(hook), type(uint256).max);
        hook.join(k, 3e15, type(uint256).max, type(uint256).max, alice, block.timestamp);
        vm.stopPrank();
    }

    /// On either side of USDG, a position just brought is worth what went in at Chainlink's price (the stock used at $180
    /// plus the dollars borrowed), and the whole life (bring, value, a fall, a close, a leave) works on that side too.
    function test_theOtherSideOfThePair_isWorthWhatWentIn_andWorks() public {
        (PoolKey memory k, MockFeed f) = _otherSidePool(true);
        assertTrue((Currency.unwrap(k.currency0) == address(usdg)) == stockIs0, "the pool is not on the other side");
        IERC20 s = IERC20(Currency.unwrap(Currency.unwrap(k.currency0) == address(usdg) ? k.currency1 : k.currency0));
        uint256 n0 = nvda.balanceOf(holder);
        uint256 here = _bring(BRING);
        uint256 hereIn = (n0 - nvda.balanceOf(holder)) * 180 / 1e12 + lend.debtOf(here);
        assertApproxEqRel(lend.valueOf(here), hereIn, 0.002e18, "setUp's side is not worth what went in");
        uint256 s0 = s.balanceOf(holder);
        vm.prank(holder);
        uint256 there = lend.bring(k, BRING, type(uint256).max, 1, block.timestamp);
        uint256 thereIn = (s0 - s.balanceOf(holder)) * 180 / 1e12 + lend.debtOf(there);
        assertApproxEqRel(lend.valueOf(there), thereIn, 0.002e18, "the other side is not worth what went in");
        // a fall on that side: closable, closed, the rest back to the holder
        for (uint256 j; j < 3; ++j) f.set(140e8, block.timestamp);
        for (uint256 j; j < 3; ++j) f.set(110e8, block.timestamp);
        for (uint256 j; j < 3; ++j) f.set(100e8, block.timestamp);
        uint256 sid = uint256(PoolId.unwrap(k.toId()));
        StockLend.Position memory p = lend.positionOf(there);
        vm.prank(closer);
        uint256 taken = lend.liquidate(there, type(uint256).max);
        assertLt(taken, p.shares);
        assertEq(hook.balanceOf(holder, sid), p.shares - taken);
        // and the first position, on setUp's side, still leaves whole
        vm.prank(holder);
        lend.exit(here, 0, 0, block.timestamp);
        _backed(lend);
    }

    function test_theOtherSideOfThePair_leavesWithTheStockBack() public {
        (PoolKey memory k,) = _otherSidePool(true);
        IERC20 s = IERC20(Currency.unwrap(Currency.unwrap(k.currency0) == address(usdg) ? k.currency1 : k.currency0));
        uint256 before = s.balanceOf(holder);
        vm.prank(holder);
        uint256 id = lend.bring(k, BRING, type(uint256).max, 1, block.timestamp);
        vm.prank(holder);
        (uint256 stockOut,) = lend.exit(id, 0, 0, block.timestamp);
        assertApproxEqAbs(s.balanceOf(holder), before, 1e12, "the holder lost stock on that side");
        assertGt(stockOut, 0);
        assertEq(lend.cash(), POT);
        _backed(lend);
    }
}
