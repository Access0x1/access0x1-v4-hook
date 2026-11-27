// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Vm} from "forge-std/Vm.sol";
import {Fixture} from "./utils/Fixture.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {StockShelf} from "../src/helpers/StockShelf.sol";

/// A token that keeps 1% of every transfer it is asked to make.
contract ShelfFeeToken is MockERC20("Fee", "FEE", 18) {
    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        uint256 fee = amount / 100;
        _burn(from, fee);
        return super.transferFrom(from, to, amount - fee);
    }
}

/// THE SHELF, from the outside. Bob holds token0 only (the stock) and not one unit of token1 (the dollar). He puts it in
/// the pool as a ladder of orders in one call, with Chainlink's price stale the whole time. Must never happen: the
/// shelf keeps a token or owns an order; bob is paid for a rung the price did not cross, or not paid for one it did;
/// anyone but bob gets his proceeds or cancels his rungs; bob needs a dollar or a live price to do any of it.
contract StockShelfTest is Fixture {
    StockShelf shelf;
    address swapper = makeAddr("swapper");
    uint256 constant RUNG = 1e18;
    /// each rung's epoch, read from the OrderPlaced events the hook wrote while the shelf placed the ladder (never typed)
    mapping(int24 => uint256) epochAt;
    mapping(int24 => bool) placedAt;

    function setUp() public override {
        super.setUp();
        _open();
        _fund(alice);
        _fundSwapper(swapper);
        _join(alice, 1e21);
        shelf = new StockShelf(hook);
        token0.mint(bob, 100e18); // the stock, and no token1 at all
        vm.prank(bob);
        token0.approve(address(shelf), type(uint256).max);
        vm.warp(block.timestamp + 2 hours); // Chainlink's price is stale from here on: nothing below needs it
    }

    function _ladder() internal returns (uint256 spent) {
        vm.recordLogs();
        vm.prank(bob);
        spent = shelf.shelve(key, true, 60, 10, RUNG, block.timestamp); // ten rungs, ticks 60 to 660
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(hook) || logs[i].topics[0] != IMandate.OrderPlaced.selector) continue;
            assertEq(logs[i].topics[2], bytes32(uint256(uint160(bob))), "a rung placed for someone other than bob");
            (int24 t,, uint256 e,) = abi.decode(logs[i].data, (int24, bool, uint256, uint128));
            epochAt[t] = e;
            placedAt[t] = true;
        }
    }

    /// A buyer pushes the price up to `tick` and no further.
    function _buyUpTo(int24 tick) internal {
        vm.prank(swapper);
        router.swap(
            key,
            SwapParams({zeroForOne: false, amountSpecified: -1e30, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(tick)}),
            _plain(),
            ""
        );
    }

    /// `n` rungs of the ladder from `first`, each with the epoch its OrderPlaced event named.
    function _ticks(int24 first, uint256 n) internal view returns (int24[] memory ticks, uint256[] memory epochs) {
        ticks = new int24[](n);
        epochs = new uint256[](n);
        for (uint256 i; i < n; ++i) {
            ticks[i] = first + int24(int256(i)) * 60;
            assertTrue(placedAt[ticks[i]], "no rung was placed at this tick");
            epochs[i] = epochAt[ticks[i]];
        }
    }

    /// G14: the shelf holds nothing between calls (src/helpers/StockShelf.sol:20, "it holds nothing after a call"):
    /// no token0, no token1, no ETH, and no approval left open to the hook.
    function _shelfHoldsNothing() internal view {
        assertEq(token0.balanceOf(address(shelf)), 0, "token0 stayed in the shelf");
        assertEq(token1.balanceOf(address(shelf)), 0, "token1 stayed in the shelf");
        assertEq(address(shelf).balance, 0, "ETH stayed in the shelf");
        assertEq(token0.allowance(address(shelf), address(hook)), 0, "token0 approval left open");
        assertEq(token1.allowance(address(shelf), address(hook)), 0, "token1 approval left open");
    }

    /// The same, and nothing of two more tokens a test brought in.
    function _shelfHoldsNothing(address a, address b) internal view {
        _shelfHoldsNothing();
        assertEq(MockERC20(a).balanceOf(address(shelf)), 0, "a test token stayed in the shelf");
        assertEq(MockERC20(b).balanceOf(address(shelf)), 0, "a test token stayed in the shelf");
        assertEq(MockERC20(a).allowance(address(shelf), address(hook)), 0, "a test token approval left open");
        assertEq(MockERC20(b).allowance(address(shelf), address(hook)), 0, "a test token approval left open");
    }

    /// The ladder costs the stock only, at most what was named, and the shelf holds nothing and owns nothing after.
    function test_shelve_costsTheOneTokenOnly_andTheShelfKeepsNothing() public {
        uint256 b0 = token0.balanceOf(bob);
        uint256 spent = _ladder();
        assertEq(b0 - token0.balanceOf(bob), spent);
        assertLe(spent, 10 * RUNG);
        assertGe(spent, 10 * RUNG - 10, "more than rounding came back");
        assertEq(token1.balanceOf(bob), 0);
        assertEq(token0.balanceOf(address(shelf)) + token1.balanceOf(address(shelf)), 0, "the shelf kept a token");
        assertEq(token0.allowance(address(shelf), address(hook)), 0, "the shelf left an approval open");
        _shelfHoldsNothing();
    }

    /// The one the owner asked for: a buyer carries the price across 3 of the 10 spacings. Bob is paid for exactly
    /// those 3, in the other token, at prices inside each spacing (never under the rung's own price), with the swap fee
    /// his rungs earned; the other 7 are not filled and cannot be taken; and the 6 the price never reached come back
    /// whole when he cancels them.
    function test_aBuyerCrossingThreeOfTenRungs_paysExactlyThoseThree() public {
        _ladder();
        _buyUpTo(250); // across 60-120, 120-180 and 180-240; inside 240-300
        (int24[] memory three, uint256[] memory epochs) = _ticks(60, 3);
        vm.prank(stranger);
        shelf.takeAll(key, true, three, epochs, bob); // anyone asks; bob is paid
        uint256 got1 = token1.balanceOf(bob);
        // each rung of 1e18 sold between its two ticks: at least 1.0001^tick, at most 1.0001^(tick+60), plus 0.30% fee
        uint256 least = RUNG * (1_006_017 + 1_012_071 + 1_018_161) / 1_000_000; // 1.0001^60, ^120, ^180
        uint256 most = RUNG * (1_012_072 + 1_018_162 + 1_024_290) / 1_000_000; // 1.0001^120, ^180, ^240
        assertGe(got1, least, "paid under the rungs' own prices");
        assertLe(got1, most * 1_0031 / 1_0000, "paid for more than the three rungs");
        assertEq(token1.balanceOf(stranger), 0, "the caller of takeAll was paid");
        assertEq(token1.balanceOf(address(shelf)) + token0.balanceOf(address(shelf)), 0);

        // the other seven are not filled: nothing to take, for bob or for anyone
        for (uint256 i = 3; i < 10; ++i) {
            (int24[] memory one, uint256[] memory e) = _ticks(60 + int24(int256(i)) * 60, 1);
            vm.expectRevert(IMandate.NoOrder.selector);
            shelf.takeAll(key, true, one, e, bob);
        }
        // and the three cannot be taken twice
        vm.expectRevert(IMandate.NoOrder.selector);
        shelf.takeAll(key, true, three, epochs, bob);

        // the six rungs the price never reached come back whole, to bob, and only he can cancel them
        uint256 b0 = token0.balanceOf(bob);
        for (uint256 i = 5; i < 10; ++i) {
            int24 tick = 60 + int24(int256(i)) * 60;
            vm.prank(stranger);
            vm.expectRevert(IMandate.NoOrder.selector);
            hook.cancel(key, tick, true);
            vm.prank(bob);
            hook.cancel(key, tick, true);
        }
        vm.prank(bob);
        hook.cancel(key, 300, true);
        assertGe(token0.balanceOf(bob) - b0, 6 * RUNG - 12, "an untouched rung came back short");
        assertLe(token0.balanceOf(bob) - b0, 6 * RUNG);
        assertEq(token1.balanceOf(bob), got1, "an untouched rung paid dollars");
        // the rung the price stopped inside is part sold: bob takes it out as it is, both tokens
        vm.prank(bob);
        hook.cancel(key, 240, true);
        assertGt(token1.balanceOf(bob), got1);
        _shelfHoldsNothing();
    }

    /// Whatever the number of rungs and the amount, the shelf keeps nothing, never spends more than was named, and
    /// every rung is bob's: he cancels each one and gets back what it cost, to the rounding.
    function testFuzz_shelve_anyLadder_isTheCallersToCancel_andNothingStays(uint256 rungs, uint256 amount) public {
        rungs = bound(rungs, 1, 32);
        amount = bound(amount, 1e9, 3e18);
        uint256 b0 = token0.balanceOf(bob);
        vm.prank(bob);
        uint256 spent = shelf.shelve(key, true, 120, rungs, amount, block.timestamp);
        assertLe(spent, rungs * amount);
        assertEq(b0 - token0.balanceOf(bob), spent);
        assertEq(token0.balanceOf(address(shelf)), 0);
        for (uint256 i; i < rungs; ++i) {
            vm.prank(bob);
            hook.cancel(key, 120 + int24(int256(i)) * 60, true);
        }
        assertGe(token0.balanceOf(bob) + 2 * rungs, b0, "a rung did not come back to the caller");
        assertLe(token0.balanceOf(bob), b0);
        _shelfHoldsNothing();
    }

    /// Either direction, any rung count and amount: the token sold leaves bob by exactly what the orders cost, the
    /// other token is untouched, and the shelf keeps nothing of either (nor ETH, nor an approval).
    function testFuzz_shelve_eitherDirection_theShelfHoldsNothing(bool zeroForOne, uint256 rungs, uint256 amount) public {
        rungs = bound(rungs, 1, 32);
        amount = bound(amount, 1e9, 3e18);
        token1.mint(bob, 100e18);
        vm.prank(bob);
        token1.approve(address(shelf), type(uint256).max);
        (MockERC20 sold, MockERC20 kept) = zeroForOne ? (token0, token1) : (token1, token0);
        uint256 s0 = sold.balanceOf(bob);
        uint256 k0 = kept.balanceOf(bob);
        vm.prank(bob);
        // the far side of the price (tick 0): upward from 120 selling token0, downward from -180 selling token1
        uint256 spent = shelf.shelve(key, zeroForOne, zeroForOne ? int24(120) : int24(-180), rungs, amount, block.timestamp);
        assertLe(spent, rungs * amount, "spent more than named");
        assertEq(s0 - sold.balanceOf(bob), spent, "bob paid other than what the orders cost");
        assertEq(kept.balanceOf(bob), k0, "the other token moved");
        _shelfHoldsNothing();
    }

    /// The shelf has no native path: it takes no ETH sent to it, and its only spending call is not payable.
    function test_shelf_takesNoEth() public {
        vm.deal(bob, 1 ether);
        vm.prank(bob);
        (bool ok,) = address(shelf).call{value: 1}("");
        assertFalse(ok, "the shelf took ETH");
        vm.prank(bob);
        (ok,) = address(shelf).call{value: 1}(
            abi.encodeCall(StockShelf.shelve, (key, true, int24(60), uint256(1), RUNG, block.timestamp))
        );
        assertFalse(ok, "shelve took ETH");
        _shelfHoldsNothing();
    }

    /// A pool priced like a stock token of 18 decimals against a dollar of 6 (the pool's tick is near -200,000): there
    /// one unit of an order's liquidity costs many units of the stock, so a rung cannot use its amount to the unit.
    /// What the rungs did not use comes back to the holder in the same call, and the shelf's approval is closed.
    function test_shelve_whereARungCannotUseItsAmountToTheUnit_theRestComesBack_andNoApprovalStaysOpen() public {
        PoolKey memory low = _keyWith(500, 60);
        source.set(TickMath.getSqrtPriceAtTick(-200_040), block.timestamp);
        _openPool(low, _settings(), 1200);
        uint256 b0 = token0.balanceOf(bob);
        uint256 amount = 1e18 + 7;
        vm.prank(bob);
        uint256 spent = shelf.shelve(low, true, -199_980, 5, amount, block.timestamp);
        assertLt(spent, 5 * amount, "every rung used its amount to the unit: this pool does not show the case");
        assertEq(b0 - token0.balanceOf(bob), spent, "the rest did not come back");
        assertEq(token0.balanceOf(address(shelf)), 0, "the shelf kept the rest");
        assertEq(token0.allowance(address(shelf), address(hook)), 0, "the shelf left an approval open");
        _shelfHoldsNothing();
    }

    /// The other side: a holder of token1 only ladders downward from below the price.
    function test_shelve_theOtherToken_laddersDownward() public {
        token1.mint(bob, 10e18);
        vm.startPrank(bob);
        token1.approve(address(shelf), type(uint256).max);
        uint256 b0 = token0.balanceOf(bob);
        shelf.shelve(key, false, -120, 3, RUNG, block.timestamp); // -120, -180, -240
        vm.stopPrank();
        assertEq(token0.balanceOf(bob), b0);
        vm.startPrank(bob);
        hook.cancel(key, -120, false);
        hook.cancel(key, -180, false);
        hook.cancel(key, -240, false);
        vm.expectRevert(IMandate.NoOrder.selector);
        hook.cancel(key, -300, false);
        vm.stopPrank();
        assertGe(token1.balanceOf(bob), 10e18 - 6);
        _shelfHoldsNothing();
    }

    function test_shelve_refusesTheWrongCall() public {
        vm.startPrank(bob);
        vm.expectRevert(IMandate.Expired.selector);
        shelf.shelve(key, true, 60, 10, RUNG, block.timestamp - 1);
        vm.expectRevert(StockShelf.BadShelf.selector);
        shelf.shelve(key, true, 60, 0, RUNG, block.timestamp);
        vm.expectRevert(StockShelf.BadShelf.selector);
        shelf.shelve(key, true, 60, 33, RUNG, block.timestamp);
        vm.expectRevert(StockShelf.BadShelf.selector);
        shelf.shelve(key, true, 60, 10, 0, block.timestamp);
        PoolKey memory other = key;
        other.hooks = IHooks(address(0));
        vm.expectRevert(StockShelf.NotMandatePool.selector);
        shelf.shelve(other, true, 60, 10, RUNG, block.timestamp);
        PoolKey memory native = PoolKey(Currency.wrap(address(0)), key.currency1, FEE, SPACING, IHooks(address(hook)));
        vm.expectRevert(StockShelf.NotForNative.selector);
        shelf.shelve(native, false, -120, 1, RUNG, block.timestamp);
        vm.expectRevert(IMandate.BadOrder.selector); // on the near side of the price: it would not be the one token only
        shelf.shelve(key, true, -60, 10, RUNG, block.timestamp);
        vm.expectRevert(IMandate.BadOrder.selector); // off the tick grid
        shelf.shelve(key, true, 61, 10, RUNG, block.timestamp);
        vm.stopPrank();
        int24[] memory ticks = new int24[](2);
        (ticks[0], ticks[1]) = (60, 120);
        vm.expectRevert(StockShelf.BadList.selector); // two ticks, one epoch: the lists' lengths differ (no epoch is read)
        shelf.takeAll(key, true, ticks, new uint256[](1), bob);
        assertEq(token0.balanceOf(bob), 100e18);
        _shelfHoldsNothing();
    }

    function test_shelve_aTokenThatArrivesShort_isRefused() public {
        ShelfFeeToken fee = new ShelfFeeToken();
        MockERC20 other = new MockERC20("Other", "OTH", 18);
        (Currency c0, Currency c1) = address(fee) < address(other)
            ? (Currency.wrap(address(fee)), Currency.wrap(address(other)))
            : (Currency.wrap(address(other)), Currency.wrap(address(fee)));
        PoolKey memory k = PoolKey(c0, c1, FEE, SPACING, IHooks(address(hook)));
        fee.mint(bob, 10e18);
        vm.startPrank(bob);
        fee.approve(address(shelf), type(uint256).max);
        vm.expectRevert(StockShelf.ShortArrival.selector);
        shelf.shelve(k, Currency.unwrap(c0) == address(fee), 60, 1, RUNG, block.timestamp);
        vm.stopPrank();
        _shelfHoldsNothing(address(fee), address(other));
    }
}
