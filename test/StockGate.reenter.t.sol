// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {StockDoor} from "../src/helpers/StockDoor.sol";
import {StockGate} from "../src/helpers/StockGate.sol";

/// A coin that, once aimed, calls the gate's swap again from inside the gate's own pull of it.
contract GateBackCoin is MockERC20("Back", "BK", 18) {
    StockGate gate;

    function aim(StockGate g) external {
        gate = g;
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        StockGate g = gate;
        if (address(g) != address(0) && to == address(g)) {
            gate = StockGate(address(0)); // once
            g.swap(Currency.wrap(address(this)), Currency.wrap(address(1)), 1, 0, from, block.timestamp);
        }
        return super.transferFrom(from, to, amount);
    }
}

/// Must never happen: a coin calls the gate back while the gate is in the middle of a swap and runs a second swap
/// inside the first. The gate pulls the coin paid in before it looks at the route, so any coin, listed or not, is
/// called by the gate before anything else is checked; the gate's guard is what stands there.
contract StockGateReenterTest is Fixture {
    StockGate gate;
    GateBackCoin back;
    address safe = makeAddr("safe");

    function setUp() public override {
        super.setUp();
        gate = new StockGate(safe, 0, new StockDoor(hook), 3600, 2500, 200);
        back = new GateBackCoin();
        back.mint(alice, 1e18);
        vm.prank(alice);
        back.approve(address(gate), type(uint256).max);
    }

    function test_aCoinCallingBackMidSwapIsRefused() public {
        back.aim(gate);
        vm.prank(alice);
        vm.expectRevert(StockGate.Busy.selector);
        gate.swap(Currency.wrap(address(back)), Currency.wrap(address(token1)), 1e18, 0, alice, block.timestamp);
        assertEq(back.balanceOf(alice), 1e18, "the coin left alice");
    }

    /// The control: the same swap with the coin not aimed is refused for its route, after the pull; so the refusal
    /// above is the guard's, met inside the pull.
    function test_theSameSwapUnaimedStopsAtTheRoute() public {
        vm.prank(alice);
        vm.expectRevert(StockGate.NoRoute.selector);
        gate.swap(Currency.wrap(address(back)), Currency.wrap(address(token1)), 1e18, 0, alice, block.timestamp);
    }
}
