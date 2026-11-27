// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {StockDoor} from "../src/helpers/StockDoor.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";

/// The one-sided join, from the outside: a holder of ONE token gets shares for it, the rest
/// comes back small, nothing stays in the door, and the two guards (minShares, and the hook's own price rule) hold.
contract StockDoorOneSidedTest is Fixture {
    using PoolIdLibrary for PoolKey;

    StockDoor door;
    address swapper = makeAddr("swapper");

    function setUp() public override {
        super.setUp();
        _open();
        door = new StockDoor(hook);
        _fund(alice);
        _join(alice, 1e20); // the range holds about 5.8e18 of each token
        _fundSwapper(swapper);
        token0.mint(bob, 1e30);
        token1.mint(bob, 1e30);
        vm.startPrank(bob);
        token0.approve(address(door), type(uint256).max);
        token1.approve(address(door), type(uint256).max);
        vm.stopPrank();
    }

    function _swapTo(int24 tick) internal {
        (, int24 spot) = _poolPrice();
        if (spot == tick) return;
        bool zeroForOne = tick < spot;
        vm.prank(swapper);
        router.swap(
            key,
            SwapParams({
                zeroForOne: zeroForOne, amountSpecified: -int256(1e30), sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(tick)
            }),
            _plain(),
            ""
        );
    }

    /// The custody rule (StockDoor.sol:26, "it holds nothing between calls"): after any call, refused or not, the door
    /// holds no token0, no token1, no shares of the pool, no approval to the hook, and no ETH.
    function _doorHoldsNothing() internal view {
        assertEq(token0.balanceOf(address(door)), 0, "token0 stayed in the door");
        assertEq(token1.balanceOf(address(door)), 0, "token1 stayed in the door");
        assertEq(_shares(address(door)), 0, "shares stayed in the door");
        assertEq(token0.allowance(address(door), address(hook)), 0, "a token0 approval stayed open");
        assertEq(token1.allowance(address(door), address(hook)), 0, "a token1 approval stayed open");
        assertEq(address(door).balance, 0, "ETH stayed in the door");
    }

    struct Seen {
        uint256 in0;
        uint256 in1;
        uint256 shares;
        uint256 back0;
        uint256 back1;
    }

    /// Pays `amount` of one token through the door and checks every promise that holds for any such join.
    function _one(bool payIn0, uint256 amount) internal returns (Seen memory s) {
        uint256 b0 = token0.balanceOf(bob);
        uint256 b1 = token1.balanceOf(bob);
        uint256 sharesBefore = _shares(bob);
        vm.prank(bob);
        (s.shares, s.back0, s.back1) = door.joinOne(key, payIn0, amount, 1, bob, block.timestamp);
        assertGt(s.shares, 0);
        assertEq(_shares(bob) - sharesBefore, s.shares); // the shares are the caller's
        // only the one token was paid; the other only ever came back
        if (payIn0) {
            assertEq(b0 - token0.balanceOf(bob), amount - s.back0);
            assertEq(token1.balanceOf(bob) - b1, s.back1);
        } else {
            assertEq(b1 - token1.balanceOf(bob), amount - s.back1);
            assertEq(token0.balanceOf(bob) - b0, s.back0);
        }
        // the door keeps nothing: no tokens, no shares, no approvals left to the hook
        assertEq(token0.balanceOf(address(door)) + token1.balanceOf(address(door)), 0);
        assertEq(_shares(address(door)), 0);
        assertEq(token0.allowance(address(door), address(hook)) + token1.allowance(address(door), address(hook)), 0);
    }

    function test_joinOne_withToken0Only_givesShares_andTheRestBackSmall() public {
        uint256 amount = 1e17;
        Seen memory s = _one(true, amount);
        // what came back is small: the split counts the swap's own move of the price and the pool's fee
        // (measured 2026-11-17: 2,454,275,391,130 + 50,743,293,764 on 1e17, about 0.0025%)
        assertLe(s.back0 + s.back1, amount / 10_000);
        // and the shares are worth the deposit less the swap's cost: leave at once and count
        (uint256 out0, uint256 out1) = _exit(bob, s.shares);
        assertGe(out0 + out1 + s.back0 + s.back1, amount * 99 / 100);
        assertLe(out0 + out1 + s.back0 + s.back1, amount); // never more than was paid
        _doorHoldsNothing();
    }

    function test_joinOne_withToken1Only_givesShares_andTheRestBackSmall() public {
        uint256 amount = 1e17;
        Seen memory s = _one(false, amount);
        assertLe(s.back0 + s.back1, amount / 10_000);
        (uint256 out0, uint256 out1) = _exit(bob, s.shares);
        assertGe(out0 + out1 + s.back0 + s.back1, amount * 99 / 100);
        assertLe(out0 + out1 + s.back0 + s.back1, amount);
        _doorHoldsNothing();
    }

    function test_joinOne_refusesFewerSharesThanNamed_andAfterTheDeadline() public {
        vm.startPrank(bob);
        vm.expectRevert(StockDoor.TooFewShares.selector);
        door.joinOne(key, true, 1e17, 1e30, bob, block.timestamp);
        vm.expectRevert(IMandate.Expired.selector);
        door.joinOne(key, true, 1e17, 1, bob, block.timestamp - 1);
        vm.stopPrank();
        _doorHoldsNothing();
    }

    /// A sandwich: the price is pushed past offsetMax just before. The hook's own rule refuses the join (F2 A3).
    function test_joinOne_afterThePoolsPriceWasPushed_isRefused() public {
        _swapTo(300); // Chainlink says tick 0; offsetMax is 120
        vm.prank(bob);
        vm.expectRevert(IMandate.PoolPriceOff.selector);
        door.joinOne(key, true, 1e17, 1, bob, block.timestamp);
        _doorHoldsNothing();
    }

    /// A join so large that its own swap pushes the price past offsetMax is refused too: the rule working.
    function test_joinOne_largeEnoughToPushThePriceItself_isRefused() public {
        vm.prank(bob);
        vm.expectRevert(IMandate.PoolPriceOff.selector);
        door.joinOne(key, true, 1e19, 1, bob, block.timestamp);
        _doorHoldsNothing();
    }

    function test_joinOne_refusesAnEmptyPool_andNativeETH() public {
        PoolKey memory other = _keyWith(500, 10);
        _openPool(other, _settings(), 1200);
        vm.prank(bob);
        vm.expectRevert(StockDoor.Empty.selector);
        door.joinOne(other, true, 1e17, 1, bob, block.timestamp);

        PoolKey memory native =
            PoolKey(Currency.wrap(address(0)), Currency.wrap(address(token1)), FEE, SPACING, IHooks(address(hook)));
        vm.prank(bob);
        vm.expectRevert(StockDoor.NotForNative.selector);
        door.joinOne(native, true, 1e17, 1, bob, block.timestamp);
        assertEq(hook.balanceOf(address(door), uint256(PoolId.unwrap(other.toId()))), 0, "shares of the empty pool stayed in the door");
        _doorHoldsNothing();
    }

    /// Chainlink jumps 800 ticks at once: the rule cannot re-centre (the pool's own price is too far off it), so the
    /// market's swap carries the price out of the range, where no liquidity is working. A one-sided join then has
    /// nothing to swap: the pool holds only token1, and token1 alone buys the shares.
    function test_joinOne_whenThePriceHasLeftTheRange_swapsNothing_andJoinsWithTheOneToken() public {
        _chainlinkAt(800);
        _arbitrage(swapper);
        (, int24 spot) = _poolPrice();
        assertGt(spot, 600, "the price left the range");
        assertEq(StateLibrary.getLiquidity(manager, id), 0, "no liquidity works at this price");
        uint256 before0 = token0.balanceOf(bob);
        uint256 before1 = token1.balanceOf(bob);
        uint256 supply = _supply();
        vm.prank(bob);
        (uint256 shares, uint256 back0, uint256 back1) = door.joinOne(key, false, 1e18, 1, bob, block.timestamp);
        assertGt(shares, 0);
        assertEq(_shares(bob), shares);
        assertEq(_supply(), supply + shares);
        assertEq(back0, 0, "no token0 was bought");
        assertEq(token0.balanceOf(bob), before0);
        assertEq(token1.balanceOf(bob), before1 - 1e18 + back1);
        assertEq(token0.balanceOf(address(door)) + token1.balanceOf(address(door)), 0);
        _doorHoldsNothing();
    }

    /// Only the PoolManager may call the door back: a stranger cannot make it swap or pay.
    function test_unlockCallback_fromAStranger_isRefused() public {
        vm.prank(stranger);
        vm.expectRevert(StockDoor.NotManager.selector);
        door.unlockCallback(abi.encode(key, true, uint256(1e17)));
        _doorHoldsNothing();
    }

    /// A helper that routes someone's payment names the person: the shares are the person's, the rest comes back to
    /// the caller (who forwards it), and nothing at all lands with the caller as shares.
    function test_joinOne_sharesGoToTheNamedOwner_theRestBackToTheCaller() public {
        address person = makeAddr("person");
        uint256 b0 = token0.balanceOf(bob);
        uint256 b1 = token1.balanceOf(bob);
        uint256 bobShares = _shares(bob);
        vm.prank(bob);
        (uint256 shares, uint256 back0, uint256 back1) = door.joinOne(key, true, 1e17, 1, person, block.timestamp);
        assertGt(shares, 0);
        assertEq(_shares(person), shares);
        assertEq(_shares(bob), bobShares);
        assertEq(b0 - token0.balanceOf(bob), 1e17 - back0);
        assertEq(token1.balanceOf(bob) - b1, back1);
        assertEq(token0.balanceOf(person) + token1.balanceOf(person), 0);
        assertEq(token0.balanceOf(address(door)) + token1.balanceOf(address(door)), 0);
        _doorHoldsNothing();
    }

    /// No owner is no join: the hook's own rule, reached through the door.
    function test_joinOne_toNobody_isRefused() public {
        vm.prank(bob);
        vm.expectRevert(IMandate.BadRecipient.selector);
        door.joinOne(key, true, 1e17, 1, address(0), block.timestamp);
        _doorHoldsNothing();
    }

    function test_joinOne_withAStalePrice_isRefused() public {
        vm.warp(block.timestamp + 3601);
        vm.prank(bob);
        vm.expectRevert(IMandate.NoPrice.selector);
        door.joinOne(key, true, 1e17, 1, bob, block.timestamp);
        _doorHoldsNothing();
    }

    /// Any amount, either token, the pool's price anywhere inside offsetMax: shares out, the rest small, the door empty,
    /// and never more value back than was paid.
    function testFuzz_joinOne_anyAmountAnySideAnyNearPrice(uint256 amount, bool payIn0, int24 tick) public {
        amount = bound(amount, 1e6, 1e17);
        tick = int24(bound(tick, -60, 60));
        _swapTo(tick);
        Seen memory s = _one(payIn0, amount);
        assertLe(s.back0 + s.back1, amount / 500 + 100);
        (uint256 out0, uint256 out1) = _exit(bob, s.shares);
        assertLe(out0 + out1 + s.back0 + s.back1, amount + amount / 100); // a price near one, so tokens count about even
        _doorHoldsNothing();
    }

    /// The door has no native path: no receive, no fallback, nothing payable, and joinOne refuses a native pool
    /// (StockDoor.sol:94). Any amount of ETH sent to it, bare or along with a join, is refused, and it holds nothing.
    function testFuzz_ethSentToTheDoor_anyAmount_isRefused(uint256 amount) public {
        amount = bound(amount, 1, 1e24);
        vm.deal(bob, 2 * amount);
        vm.prank(bob);
        (bool bare,) = address(door).call{value: amount}("");
        assertFalse(bare, "the door took bare ETH");
        vm.prank(bob);
        (bool withJoin,) = address(door).call{value: amount}(
            abi.encodeCall(StockDoor.joinOne, (key, true, uint256(1e17), uint256(1), bob, block.timestamp))
        );
        assertFalse(withJoin, "the door took ETH with a join");
        assertEq(bob.balance, 2 * amount, "the ETH did not stay with the sender");
        _doorHoldsNothing();
    }
}
