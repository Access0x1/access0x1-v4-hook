// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {StockDoor} from "../src/helpers/StockDoor.sol";
import {StockGate} from "../src/helpers/StockGate.sol";

/// A coin that, once aimed, calls one of the gate's three guarded entries (0 enter, 1 enter with a permit, 2 swap) from
/// inside the gate's own pull of it.
contract GateBackCoin is MockERC20("Back", "BK", 18) {
    StockGate gate;
    uint8 entry;

    function aim(StockGate g, uint8 entry_) external {
        (gate, entry) = (g, entry_);
    }

    /// The same three calls, made on their own, outside any pull; what the gate answered.
    function fire(StockGate g, uint8 e) external returns (bytes memory reason) {
        PoolKey memory k;
        Currency me = Currency.wrap(address(this));
        if (e == 0) {
            try g.enter(k, true, me, 1, 0, block.timestamp) {}
            catch (bytes memory r) {
                reason = r;
            }
        } else if (e == 1) {
            try g.enterWithPermit(k, true, me, 1, 0, block.timestamp, StockGate.Permit(0, 0, bytes32(0), bytes32(0))) {}
            catch (bytes memory r) {
                reason = r;
            }
        } else {
            try g.swap(me, Currency.wrap(address(1)), 1, 0, address(this), block.timestamp) {}
            catch (bytes memory r) {
                reason = r;
            }
        }
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        StockGate g = gate;
        if (address(g) != address(0) && to == address(g)) {
            gate = StockGate(address(0)); // once
            PoolKey memory k;
            Currency me = Currency.wrap(address(this));
            if (entry == 0) g.enter(k, true, me, 1, 0, block.timestamp);
            else if (entry == 1) g.enterWithPermit(k, true, me, 1, 0, block.timestamp, StockGate.Permit(0, 0, bytes32(0), bytes32(0)));
            else g.swap(me, Currency.wrap(address(1)), 1, 0, from, block.timestamp);
        }
        return super.transferFrom(from, to, amount);
    }
}

/// Must never happen: a coin calls the gate back while the gate is in the middle of a swap and runs a second action
/// inside the first. The gate pulls the coin paid in before it looks at the route, so any coin, listed or not, is
/// called by the gate before anything else is checked; the gate's guard is what stands there. The guard is copied into
/// each of the three entries, so each copy is proven on its own.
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

    function _refusedMidPull(uint8 entry) internal {
        back.aim(gate, entry);
        vm.prank(alice);
        vm.expectRevert(StockGate.Busy.selector);
        gate.swap(Currency.wrap(address(back)), Currency.wrap(address(token1)), 1e18, 0, alice, block.timestamp);
        assertEq(back.balanceOf(alice), 1e18, "the coin left alice");
    }

    function test_anEnterCalledMidSwapIsRefused() public {
        _refusedMidPull(0);
    }

    function test_anEnterWithAPermitCalledMidSwapIsRefused() public {
        _refusedMidPull(1);
    }

    function test_aSwapCalledMidSwapIsRefused() public {
        _refusedMidPull(2);
    }

    /// The control: the same swap with the coin not aimed is refused for its route, after the pull; so the refusals
    /// above are the guard's, met inside the pull.
    function test_theSameSwapUnaimedStopsAtTheRoute() public {
        vm.prank(alice);
        vm.expectRevert(StockGate.NoRoute.selector);
        gate.swap(Currency.wrap(address(back)), Currency.wrap(address(token1)), 1e18, 0, alice, block.timestamp);
    }

    /// The control for each entry: called on its own, outside any pull, each is answered by its own rule (a key that is
    /// not a Mandate pool's, a permit that gives nothing, a coin with no approval), never by the guard.
    function test_theSameCallsOutsideAPullPassTheGuard() public {
        bytes memory busy = abi.encodeWithSelector(StockGate.Busy.selector);
        for (uint8 e; e < 3; ++e) {
            bytes memory r = back.fire(gate, e);
            assertGt(r.length, 0, "control: the call went through, so it cannot show the guard");
            assertTrue(keccak256(r) != keccak256(busy), "the guard refused a call made outside any pull");
        }
    }
}
