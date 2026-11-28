// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {Mandate} from "../src/Mandate.sol";
import {Store} from "../src/libraries/Store.sol";
import {KitPool} from "../script/utils/KitPool.sol";
import {Fixture} from "./utils/Fixture.sol";

/// A kit's run as one call: the checks before any send, OPEN, the first deposit and the read-back. A forge script run is
/// simulated whole before anything is sent, so a run that reverts here is a run that sends nothing.
contract KitRun {
    receive() external payable {}

    function checkKey(PoolKey memory k, Store.Settings memory s) external pure {
        KitPool.checkKey(k, s);
    }

    function checkFree(Mandate hook, PoolKey memory k, Store.Settings memory s, int24 width, int24[] memory spacings)
        external
        view
    {
        KitPool.checkFree(hook, k, s, width, spacings);
    }

    function plan(uint160 sqrtRef, int24 width, int24 spacing, bool given1, uint256 given)
        external
        pure
        returns (KitPool.Plan memory)
    {
        return KitPool.plan(sqrtRef, width, spacing, given1, given);
    }

    function run(Mandate hook, PoolKey memory k, Store.Settings memory s, int24 width, uint160 sqrtRef, uint256 given1)
        external
        returns (PoolId id, KitPool.Plan memory p)
    {
        KitPool.checkKey(k, s);
        p = KitPool.plan(sqrtRef, width, k.tickSpacing, true, given1);
        Store.Lists memory none;
        (id,,) = KitPool.openAndSeed(hook, k, s, width, none, p, address(this));
        KitPool.checkSeeded(hook, k, s, sqrtRef, p, address(this));
    }
}

contract KitPoolTest is Fixture {
    using PoolIdLibrary for PoolKey;

    KitRun kit;

    function setUp() public override {
        super.setUp();
        kit = new KitRun();
    }

    /// The kit's curve: a changing fee with this base, as the kits open their pools.
    function _curve(uint24 base) internal view returns (PoolKey memory k, Store.Settings memory s) {
        k = _keyWith(LPFeeLibrary.DYNAMIC_FEE_FLAG, 10);
        s = _settings();
        s.curator = address(kit);
        (s.feeBase, s.feeCap, s.gapSlope, s.moveSlope, s.flow) = (base, 10_000, 10, 20, 1);
    }

    function _fixed(uint24 fee, int24 spacing) internal view returns (PoolKey memory k, Store.Settings memory s) {
        k = _keyWith(fee, spacing);
        s = _settings();
        s.curator = address(kit);
    }

    function _withSpacing(PoolKey memory k, int24 spacing) internal pure returns (PoolKey memory) {
        k.tickSpacing = spacing;
        return k;
    }

    // ------------------------------------------------------------------ the refusals before any send

    function test_kit_refusesSpacingUnder10_withA500PipFee() public {
        (PoolKey memory k, Store.Settings memory s) = _curve(500);
        vm.expectRevert(bytes("KitPool: a tick spacing under 10 with a base fee of 500 pips or more"));
        kit.checkKey(_withSpacing(k, 9), s);
        (k, s) = _fixed(500, 1);
        vm.expectRevert(bytes("KitPool: a tick spacing under 10 with a base fee of 500 pips or more"));
        kit.checkKey(k, s);
        // the reviewer's case: spacing 1 with a fee of 3,000 pips
        (k, s) = _fixed(3000, 1);
        vm.expectRevert(bytes("KitPool: a tick spacing under 10 with a base fee of 500 pips or more"));
        kit.checkKey(k, s);
    }

    function test_kit_takesSpacing10_withA500PipFee_andAnySpacingUnder500Pips() public view {
        (PoolKey memory k, Store.Settings memory s) = _curve(500);
        kit.checkKey(k, s); // spacing 10: the kits' own
        (k, s) = _curve(499);
        kit.checkKey(_withSpacing(k, 1), s); // under 500 pips one swap's fee is under a grid step at spacing 1
    }

    function test_kit_refusesABaseFeeOf49() public {
        (PoolKey memory k, Store.Settings memory s) = _curve(49);
        vm.expectRevert(bytes("KitPool: a base fee under 50 pips (the move gap would be 0)"));
        kit.checkKey(k, s);
        (k, s) = _fixed(49, 10);
        vm.expectRevert(bytes("KitPool: a base fee under 50 pips (the move gap would be 0)"));
        kit.checkKey(k, s);
        (k, s) = _curve(50);
        kit.checkKey(k, s); // the hook's own floor (Opening.MIN_BASE_FEE)
    }

    /// A first deposit the hook would refuse as dust is refused by the plan, before the pool is opened.
    function test_kit_refusesADustFirstDeposit_beforeAnythingIsSent() public {
        vm.expectRevert(bytes("KitPool: the first deposit is too small for the range"));
        kit.plan(PRICE_ONE, 1200, 10, true, 1000);
        // a price so far to one side that a deposit of 1e18 raw token1 holds under 1,000 raw units of token0: MIN_HOLD
        vm.expectRevert(bytes("KitPool: the first deposit would hold under 1,000 raw units of a coin"));
        kit.plan(TickMath.getSqrtPriceAtTick(400_000), 1200, 10, true, 1e18);
    }

    // ------------------------------------------------------------------ one run: open AND the first deposit

    function test_kit_opensAndMakesTheFirstDeposit_inOneRun() public {
        (PoolKey memory k, Store.Settings memory s) = _curve(500);
        token0.mint(address(kit), 1e30);
        token1.mint(address(kit), 1e30);
        (PoolId pid, KitPool.Plan memory p) = kit.run(hook, k, s, 1200, PRICE_ONE, 2_500_000);
        assertEq(hook.totalSupply(uint256(PoolId.unwrap(pid))), p.shares, "the pool holds the first deposit");
        assertGe(p.hold0, 1000);
        assertGe(p.hold1, 1000);
        assertEq(p.max1, 2_500_000, "the given coin is the most the deposit may take of it");
        (, int24 tick,,) = StateLibrary.getSlot0(manager, pid);
        assertEq(tick, 0, "the pool opens at Chainlink's price");
    }

    /// MUST NEVER HAPPEN: the open goes through and the deposit does not, leaving the pool open and empty for a stranger.
    /// The deployer holds no token1: the deposit fails, so the whole run fails and the pool was never opened.
    function test_kit_aFailedFirstDeposit_revertsTheWholeRun_andNoPoolIsLeftOpen() public {
        (PoolKey memory k, Store.Settings memory s) = _curve(500);
        token0.mint(address(kit), 1e30);
        vm.expectRevert();
        kit.run(hook, k, s, 1200, PRICE_ONE, 2_500_000);
        assertEq(hook.settingsOf(k.toId()).curator, address(0), "the pool was left open");
        (uint160 p,,,) = StateLibrary.getSlot0(manager, k.toId());
        assertEq(p, 0, "the PoolManager holds the pool");
    }

    /// A run whose read-back would find the pool empty never gets that far: with a dust first deposit it stops at the plan.
    function test_kit_aDustFirstDeposit_revertsTheWholeRun_andNoPoolIsLeftOpen() public {
        (PoolKey memory k, Store.Settings memory s) = _curve(500);
        token0.mint(address(kit), 1e30);
        token1.mint(address(kit), 1e30);
        vm.expectRevert(bytes("KitPool: the first deposit is too small for the range"));
        kit.run(hook, k, s, 1200, PRICE_ONE, 1000);
        assertEq(hook.settingsOf(k.toId()).curator, address(0), "the pool was left open");
    }

    /// D9: a key another curator opened first is refused, and the next free spacing the kit's bounds allow is named.
    function test_kit_aKeyOpenUnderAnotherCurator_isRefused_andTheNextSpacingNamed() public {
        (PoolKey memory k, Store.Settings memory s) = _curve(500);
        Store.Settings memory theirs = s;
        theirs.curator = stranger;
        vm.prank(stranger);
        hook.open(k, theirs, 1200);
        int24[] memory spacings = new int24[](3);
        (spacings[0], spacings[1], spacings[2]) = (10, 20, 30);
        vm.expectRevert(
            bytes(
                string.concat(
                    "KitPool: the kit's key is already open under the curator ",
                    vm.toLowercase(vm.toString(stranger)),
                    "; the next free spacing is 20"
                )
            )
        );
        kit.checkFree(hook, k, s, 1200, spacings);
        kit.checkFree(hook, _withSpacing(k, 20), s, 1200, spacings); // a free key passes
    }
}
