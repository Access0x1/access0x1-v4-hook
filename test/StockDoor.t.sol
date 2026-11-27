// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {StockDoor} from "../src/helpers/StockDoor.sol";

/// A stock token stand-in that keeps 1% of every transfer.
contract FeeOnTransferStock is MockERC20("Stock", "STK", 18) {
    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        super.transferFrom(from, to, amount);
        balanceOf[to] -= amount / 100;
        return true;
    }
}

/// The door's one money test: in and out returns at most what was paid, also for one share, the leftover
/// comes back, a stale price stops the join and not the leave, and a fee-on-transfer token is refused.
contract StockDoorTest is Fixture {
    StockDoor door;

    function setUp() public override {
        super.setUp();
        _open();
        door = new StockDoor(hook);
        _fund(alice);
        _join(alice, 1e18);
        token0.mint(bob, 1e30);
        token1.mint(bob, 1e30);
        vm.startPrank(bob);
        token0.approve(address(door), type(uint256).max);
        token1.approve(address(door), type(uint256).max);
        vm.stopPrank();
    }

    /// The door keeps nothing after a join: no token, no shares, no approval left to the hook, and no ETH (it takes none:
    /// a native pool is refused, see StockDoor.one).
    function _doorKeepsNothing() internal view {
        assertEq(token0.balanceOf(address(door)) + token1.balanceOf(address(door)), 0, "a token stayed in the door");
        assertEq(_shares(address(door)), 0, "shares stayed in the door");
        assertEq(token0.allowance(address(door), address(hook)) + token1.allowance(address(door), address(hook)), 0, "an approval stayed open");
        assertEq(address(door).balance, 0, "ETH stayed in the door");
    }

    function test_joinThenLeave_returnsAtMostWhatWasPaid_andNothingStaysInTheDoor() public {
        uint256[2] memory sizes = [uint256(1e18), uint256(1)];
        for (uint256 i; i < 2; ++i) {
            uint256 b0 = token0.balanceOf(bob);
            uint256 b1 = token1.balanceOf(bob);
            vm.prank(bob);
            (uint256 paid0, uint256 paid1) = door.join(key, sizes[i], 1e20, 1e20, bob, block.timestamp);
            assertEq(b0 - token0.balanceOf(bob), paid0); // the rest of the 1e20 came back
            assertEq(b1 - token1.balanceOf(bob), paid1);
            assertEq(_shares(bob), sizes[i]); // the shares are the user's, not the door's
            vm.warp(block.timestamp + 3601); // the market closes: the price is stale
            vm.prank(bob);
            vm.expectRevert(IMandate.NoPrice.selector);
            door.join(key, sizes[i], 1e20, 1e20, bob, block.timestamp);
            vm.prank(bob);
            (uint256 out0, uint256 out1) = hook.exit(key, sizes[i], 0, 0, bob, block.timestamp); // leaving still works, through the hook
            assertLe(out0, paid0);
            assertLe(out1, paid1);
            assertEq(token0.balanceOf(bob), b0 - paid0 + out0);
            assertEq(token0.balanceOf(address(door)) + token1.balanceOf(address(door)), 0);
            assertEq(_shares(address(door)), 0);
            source.set(PRICE_ONE, block.timestamp);
        }
        _doorKeepsNothing();
    }

    function test_join_withATokenThatKeepsAFeeOnTransfer_isRefused() public {
        FeeOnTransferStock stock = new FeeOnTransferStock();
        (address a, address b) = address(stock) < address(token1) ? (address(stock), address(token1)) : (address(token1), address(stock));
        PoolKey memory k = PoolKey(Currency.wrap(a), Currency.wrap(b), FEE, SPACING, IHooks(address(hook)));
        _openPool(k, _settings(), 1200);
        stock.mint(bob, 1e30);
        vm.startPrank(bob);
        stock.approve(address(door), type(uint256).max);
        vm.expectRevert(StockDoor.ShortArrival.selector);
        door.join(k, 1e18, 1e20, 1e20, bob, block.timestamp);
        vm.stopPrank();
    }

    /// The shares go to the named owner; the rest comes back to the caller.
    function test_join_toAnotherOwner_givesThemTheShares_andTheCallerTheRest() public {
        address person = makeAddr("person");
        uint256 b0 = token0.balanceOf(bob);
        uint256 b1 = token1.balanceOf(bob);
        vm.prank(bob);
        (uint256 paid0, uint256 paid1) = door.join(key, 1e18, 1e20, 1e20, person, block.timestamp);
        assertEq(_shares(person), 1e18);
        assertEq(_shares(bob), 0);
        assertEq(b0 - token0.balanceOf(bob), paid0);
        assertEq(b1 - token1.balanceOf(bob), paid1);
        assertEq(token0.balanceOf(address(door)) + token1.balanceOf(address(door)), 0);
        _doorKeepsNothing();
    }
}
