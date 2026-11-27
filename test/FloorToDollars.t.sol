// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Fixture} from "./utils/Fixture.sol";
import {Mandate} from "../src/Mandate.sol";
import {FloorToDollars, IFlEth} from "../src/helpers/FloorToDollars.sol";

/// NFTX's flETH as FloorToDollars meets it: ETH in, flETH out, and back. `short` makes the unwrap pay a little less than
/// it burns, so a test can tell "counted what arrived" from "assumed one for one".
contract FlEthMock is MockERC20("flETH", "flETH", 18) {
    uint256 public short;

    function setShort(uint256 s) external {
        short = s;
    }

    function deposit() external payable {
        _mint(msg.sender, msg.value);
    }

    function withdraw(uint256 amount) external {
        _burn(msg.sender, amount);
        (bool ok,) = msg.sender.call{value: amount - short}("");
        require(ok, "send");
    }

    function withdrawTo(address to, uint256 amount) external {
        _burn(msg.sender, amount);
        (bool ok,) = to.call{value: amount}("");
        require(ok, "send");
    }
}

/// A floor token that keeps 1% of every transfer once switched on (off while its pool is seeded).
contract FloorKeepsAFee is MockERC20("Fee floor", "FFL", 18) {
    bool public on;

    function switchOn() external {
        on = true;
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        if (!on) return super.transferFrom(from, to, amount);
        uint256 kept = amount / 100;
        super.transferFrom(from, to, amount - kept);
        super.transferFrom(from, address(this), kept);
        return true;
    }
}

/// A floor token that, once switched on, tries to hand the helper 1 wei of ETH from inside its own transferFrom (that is,
/// in the middle of a sale) and carries on whether or not the helper takes it.
contract FloorPushesEth is MockERC20("Push floor", "PFL", 18) {
    bool public on;
    address public target;

    function switchOn(address target_) external {
        on = true;
        target = target_;
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        if (on) {
            (bool ok,) = payable(target).call{value: 1}("");
            ok; // refused or not, the transfer goes on
        }
        return super.transferFrom(from, to, amount);
    }

    receive() external payable {}
}

/// A floor token that, once armed, calls back into the helper from inside its own transferFrom (that is, in the
/// middle of a sale) and keeps the first four bytes of the answer; the transfer goes on either way.
contract FloorCallsBack is MockERC20("Back floor", "BFL", 18) {
    address public target;
    bytes public inner;
    bytes4 public answer;

    function arm(address target_, bytes calldata inner_) external {
        target = target_;
        inner = inner_;
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        if (target != address(0)) {
            (bool ok, bytes memory r) = target.call(inner);
            answer = ok ? bytes4(0) : bytes4(r);
        }
        return super.transferFrom(from, to, amount);
    }
}

abstract contract FloorFixture is Fixture {
    using PoolIdLibrary for PoolKey;

    FlEthMock flEth;
    FloorToDollars f2d;
    PoolModifyLiquidityTest liq;
    MockERC20 floor;
    PoolKey floorKey;

    address seller = makeAddr("seller");
    address carol = makeAddr("carol");
    address eve = makeAddr("eve");

    function setUp() public virtual override {
        super.setUp();
        // the dollar side: a Mandate pool of native ETH and token1 (6 decimals), seeded by alice
        key.currency0 = Currency.wrap(address(0));
        key.currency1 = Currency.wrap(address(token1));
        id = key.toId();
        _open();
        _fund(alice);
        vm.deal(alice, 1e30);
        vm.prank(alice);
        hook.join{value: 1e28}(key, 1e24, 1e28, type(uint256).max, alice, block.timestamp);

        // the floor side: flETH and a floor token in a plain v4 pool, one for one
        flEth = new FlEthMock();
        f2d = new FloorToDollars(hook, IFlEth(address(flEth)));
        liq = new PoolModifyLiquidityTest(manager);
        floor = new MockERC20("Floor", "FLOOR", 18);
        floorKey = _floorPool(floor, 1e24, 6000);

        floor.mint(seller, 1e30);
        vm.prank(seller);
        floor.approve(address(f2d), type(uint256).max);
    }

    /// A plain pool of `token` against flETH at one for one, `liquidity` over +-`ticks`, its flETH backed by real ETH.
    function _floorPool(MockERC20 token, uint128 liquidity, int24 ticks) internal returns (PoolKey memory k) {
        k = address(token) < address(flEth)
            ? PoolKey(Currency.wrap(address(token)), Currency.wrap(address(flEth)), 3000, 60, IHooks(address(0)))
            : PoolKey(Currency.wrap(address(flEth)), Currency.wrap(address(token)), 3000, 60, IHooks(address(0)));
        manager.initialize(k, PRICE_ONE);
        vm.deal(address(this), address(this).balance + 1e30);
        flEth.deposit{value: 1e30}();
        token.mint(address(this), 1e30);
        flEth.approve(address(liq), type(uint256).max);
        token.approve(address(liq), type(uint256).max);
        liq.modifyLiquidity(
            k, ModifyLiquidityParams({tickLower: -ticks, tickUpper: ticks, liquidityDelta: int256(uint256(liquidity)), salt: 0}), ""
        );
    }

    function _sell(PoolKey memory fk, uint256 amountIn, uint256 minOut, address to)
        internal
        returns (uint256 out, uint256 eth)
    {
        vm.prank(seller);
        return f2d.sell(fk, key, amountIn, minOut, to, block.timestamp);
    }

    function _quote(PoolKey memory fk, uint256 amountIn) internal returns (uint256 out, uint256 eth) {
        vm.prank(seller);
        return f2d.quote(fk, key, amountIn);
    }

    /// The helper holds nothing, of any coin, between calls.
    function _holdsNothing() internal view {
        assertEq(address(f2d).balance, 0, "eth");
        assertEq(flEth.balanceOf(address(f2d)), 0, "flETH");
        assertEq(floor.balanceOf(address(f2d)), 0, "floor");
        assertEq(token1.balanceOf(address(f2d)), 0, "dollars");
    }
}

contract FloorToDollarsTest is FloorFixture {
    using PoolIdLibrary for PoolKey;

    // ---- the route ----

    function test_sell_takesAFloorTokenToDollars_inOneTransaction_atTheQuote() public {
        (uint256 qOut, uint256 qEth) = _quote(floorKey, 1e18);
        assertGt(qOut, 0);
        assertGt(qEth, 0);
        uint256 floorBefore = floor.balanceOf(seller);
        vm.expectEmit(true, true, true, true, address(f2d));
        emit FloorToDollars.Sold(floorKey.toId(), id, seller, carol, 1e18, qEth, qOut);
        (uint256 out, uint256 eth) = _sell(floorKey, 1e18, qOut, carol);
        assertEq(out, qOut, "quote is execution");
        assertEq(eth, qEth, "the same ETH between the pools");
        assertEq(token1.balanceOf(carol), out, "the dollars reach `to`");
        assertEq(floorBefore - floor.balanceOf(seller), 1e18, "exactly amountIn left the seller");
        _holdsNothing();
    }

    function test_sell_paysTheMandatePoolsProviders() public {
        (uint256 g0Before,) = StateLibrary.getFeeGrowthGlobals(manager, id);
        _sell(floorKey, 1e18, 0, seller);
        (uint256 g0After,) = StateLibrary.getFeeGrowthGlobals(manager, id);
        assertGt(g0After, g0Before, "the Mandate pool's providers earned the ETH leg's fee");
        _holdsNothing();
    }

    function test_sell_worksWithFlEthOnEitherSideOfTheFloorPool() public {
        // one floor token just below flETH's address (it is currency0) and one just above (currency1)
        bytes memory code = address(new MockERC20("Floor", "FLOOR", 18)).code;
        MockERC20 below = MockERC20(address(uint160(address(flEth)) - 1));
        MockERC20 above = MockERC20(address(uint160(address(flEth)) + 1));
        vm.etch(address(below), code);
        vm.etch(address(above), code);
        MockERC20[2] memory tokens = [below, above];
        for (uint256 i; i < 2; ++i) {
            PoolKey memory fk = _floorPool(tokens[i], 1e24, 6000);
            tokens[i].mint(seller, 1e20);
            vm.prank(seller);
            tokens[i].approve(address(f2d), type(uint256).max);
            (uint256 qOut,) = _quote(fk, 1e18);
            uint256 before = token1.balanceOf(carol);
            (uint256 out,) = _sell(fk, 1e18, qOut, carol);
            assertEq(out, qOut);
            assertEq(token1.balanceOf(carol) - before, out);
            assertEq(tokens[i].balanceOf(seller), 1e20 - 1e18);
            assertEq(tokens[i].balanceOf(address(f2d)), 0);
        }
        _holdsNothing();
    }

    function test_sell_countsTheEthTheUnwrapPays_notTheFlEthItBurns() public {
        (, uint256 full) = _quote(floorKey, 1e18);
        flEth.setShort(1);
        (uint256 qOut, uint256 short) = _quote(floorKey, 1e18);
        assertEq(short, full - 1, "the ETH sold is what arrived");
        (uint256 out, uint256 eth) = _sell(floorKey, 1e18, qOut, carol);
        assertEq(eth, short);
        assertEq(out, qOut);
        _holdsNothing();
    }

    // ---- the minimum, the deadline, the recipient ----

    function test_sell_minOut_isWhatTheRecipientGets() public {
        (uint256 qOut,) = _quote(floorKey, 1e18);
        vm.prank(seller);
        vm.expectRevert(FloorToDollars.Slippage.selector);
        f2d.sell(floorKey, key, 1e18, qOut + 1, carol, block.timestamp);
        (uint256 out,) = _sell(floorKey, 1e18, qOut, carol);
        assertEq(out, qOut);
        _holdsNothing();
    }

    function test_sell_refusesAPassedDeadline_noRecipient_andNothing() public {
        vm.startPrank(seller);
        vm.expectRevert(FloorToDollars.Expired.selector);
        f2d.sell(floorKey, key, 1e18, 0, carol, block.timestamp - 1);
        vm.expectRevert(FloorToDollars.NoRecipient.selector);
        f2d.sell(floorKey, key, 1e18, 0, address(0), block.timestamp);
        vm.expectRevert(FloorToDollars.Nothing.selector);
        f2d.sell(floorKey, key, 0, 0, carol, block.timestamp);
        vm.expectRevert(FloorToDollars.Nothing.selector);
        f2d.quote(floorKey, key, 0);
        vm.stopPrank();
    }

    function test_aSaleTooSmallToUnwrapAnyEth_isRefused() public {
        vm.prank(seller);
        vm.expectRevert(FloorToDollars.Nothing.selector);
        f2d.sell(floorKey, key, 1, 0, carol, block.timestamp);
    }

    // ---- whose coins move ----

    function test_sell_pullsOnlyFromTheCaller_neverFromTheRecipientOrAnyoneWhoApproved() public {
        floor.mint(eve, 1e20);
        vm.prank(eve);
        floor.approve(address(f2d), type(uint256).max);
        // someone with no floor tokens cannot sell eve's, even naming eve or himself as the recipient
        vm.prank(stranger);
        vm.expectRevert();
        f2d.sell(floorKey, key, 1e18, 0, eve, block.timestamp);
        vm.prank(stranger);
        vm.expectRevert();
        f2d.sell(floorKey, key, 1e18, 0, stranger, block.timestamp);
        // the seller pays even when eve is the recipient
        uint256 sellerBefore = floor.balanceOf(seller);
        (uint256 out,) = _sell(floorKey, 1e18, 0, eve);
        assertEq(floor.balanceOf(eve), 1e20, "eve's floor tokens never move");
        assertEq(sellerBefore - floor.balanceOf(seller), 1e18);
        assertEq(token1.balanceOf(eve), out);
        _holdsNothing();
    }

    function test_aFloorTokenThatArrivesShort_isRefused() public {
        FloorKeepsAFee fee = new FloorKeepsAFee();
        PoolKey memory fk = _floorPool(MockERC20(address(fee)), 1e24, 6000);
        fee.mint(seller, 1e20);
        vm.prank(seller);
        fee.approve(address(f2d), type(uint256).max);
        fee.switchOn();
        vm.prank(seller);
        vm.expectRevert(FloorToDollars.ShortArrival.selector);
        f2d.sell(fk, key, 1e18, 0, carol, block.timestamp);
    }

    // ---- every bit filled ----

    function test_aFloorPoolThatRunsOut_isRefused_notHalfSold() public {
        MockERC20 thin = new MockERC20("Thin", "THIN", 18);
        PoolKey memory fk = _floorPool(thin, 1e18, 60);
        thin.mint(seller, 1e24);
        vm.prank(seller);
        thin.approve(address(f2d), type(uint256).max);
        vm.prank(seller);
        vm.expectRevert(FloorToDollars.PartFilled.selector);
        f2d.sell(fk, key, 1e24, 0, carol, block.timestamp);
    }

    function test_aMandatePoolThatRunsOut_isRefused_notHalfSold() public {
        MockERC20 deep = new MockERC20("Deep", "DEEP", 18);
        PoolKey memory fk = _floorPool(deep, 1e30, 60_000);
        deep.mint(seller, 1e29);
        vm.prank(seller);
        deep.approve(address(f2d), type(uint256).max);
        // the floor pool alone fills every bit of this sale, so the refusal below is the Mandate pool's
        uint256 snap = vm.snapshotState();
        deep.mint(address(this), 1e28);
        deep.approve(address(router), 1e28);
        bool floorIsZero = Currency.unwrap(fk.currency0) == address(deep);
        BalanceDelta d = router.swap(fk, _params(floorIsZero, 1e28), _plain(), "");
        assertEq(-int256(floorIsZero ? d.amount0() : d.amount1()), 1e28, "the floor pool fills it");
        vm.revertToState(snap);
        vm.prank(seller);
        vm.expectRevert(FloorToDollars.PartFilled.selector);
        f2d.sell(fk, key, 1e28, 0, carol, block.timestamp);
    }

    // ---- the shapes of the two pools ----

    function test_theDollarPool_mustBeAMandateEthPool() public {
        PoolKey memory plain = key;
        plain.hooks = IHooks(address(0));
        vm.startPrank(seller);
        vm.expectRevert(FloorToDollars.NotMandate.selector);
        f2d.sell(floorKey, plain, 1e18, 0, carol, block.timestamp);
        PoolKey memory tokens = _keyWith(FEE, SPACING); // a Mandate pool of two tokens, no native ETH
        vm.expectRevert(FloorToDollars.NotEthPool.selector);
        f2d.sell(floorKey, tokens, 1e18, 0, carol, block.timestamp);
        vm.expectRevert(FloorToDollars.NotEthPool.selector);
        f2d.quote(floorKey, tokens, 1e18);
        vm.stopPrank();
    }

    function test_theFloorPool_mustHaveFlEthOnExactlyOneSide_andATokenOnTheOther() public {
        Currency w = Currency.wrap(address(flEth));
        PoolKey memory none = PoolKey(Currency.wrap(address(token0)), Currency.wrap(address(token1)), 3000, 60, IHooks(address(0)));
        PoolKey memory both = PoolKey(w, w, 3000, 60, IHooks(address(0)));
        PoolKey memory native = PoolKey(Currency.wrap(address(0)), w, 3000, 60, IHooks(address(0)));
        vm.startPrank(seller);
        vm.expectRevert(FloorToDollars.NotFloorPool.selector);
        f2d.sell(none, key, 1e18, 0, carol, block.timestamp);
        vm.expectRevert(FloorToDollars.NotFloorPool.selector);
        f2d.sell(both, key, 1e18, 0, carol, block.timestamp);
        vm.expectRevert(FloorToDollars.NotFloorPool.selector);
        f2d.sell(native, key, 1e18, 0, carol, block.timestamp);
        vm.expectRevert(FloorToDollars.NotFloorPool.selector);
        f2d.quote(native, key, 1e18);
        vm.stopPrank();
    }

    // ---- who may call in, who may pay in ----

    function test_unlockCallback_onlyFromTheManager_andOnlyInsideASellOrQuote() public {
        bytes memory data = abi.encode(false, floorKey, key, uint256(1e18), seller, carol);
        vm.prank(stranger);
        vm.expectRevert(FloorToDollars.NotManager.selector);
        f2d.unlockCallback(data);
        vm.prank(address(manager));
        vm.expectRevert(FloorToDollars.Locked.selector);
        f2d.unlockCallback(data);
    }

    function test_ethArrives_onlyFromFlEth_andOnlyInsideASellOrQuote() public {
        vm.deal(stranger, 1 ether);
        vm.prank(stranger);
        (bool ok,) = address(f2d).call{value: 1}("");
        assertFalse(ok, "a stranger's ETH is refused");
        // flETH itself, unwrapping to the helper outside a sale, is refused too
        vm.deal(stranger, 2 ether);
        vm.startPrank(stranger);
        flEth.deposit{value: 1 ether}();
        vm.expectRevert(bytes("send"));
        flEth.withdrawTo(address(f2d), 1 ether);
        vm.stopPrank();
        assertEq(address(f2d).balance, 0);
    }

    /// Inside a sale the door is open only to flETH: a token on the route that pushes ETH at the helper mid-sale is
    /// refused, the sale still completes at its quote, and the helper ends holding nothing.
    function test_ethArrivingMidSale_fromAnyoneButFlEth_isRefused() public {
        FloorPushesEth push = new FloorPushesEth();
        PoolKey memory fk = _floorPool(MockERC20(address(push)), 1e24, 6000);
        push.mint(seller, 1e20);
        vm.prank(seller);
        push.approve(address(f2d), type(uint256).max);
        vm.deal(address(push), 1 ether);
        (uint256 qOut,) = _quote(fk, 1e18);
        push.switchOn(address(f2d));
        (uint256 out,) = _sell(fk, 1e18, qOut, carol);
        assertEq(out, qOut, "the sale is the quote");
        assertEq(address(push).balance, 1 ether, "the token's wei was sent back, not kept");
        _holdsNothing();
    }

    function test_constructor_refusesAHookOrFlEthWithNoCode() public {
        vm.expectRevert(FloorToDollars.NoCode.selector);
        new FloorToDollars(hook, IFlEth(makeAddr("noCode")));
        vm.expectRevert(FloorToDollars.NoCode.selector);
        new FloorToDollars(Mandate(makeAddr("noHook")), IFlEth(address(flEth)));
    }

    // ---- fuzz ----

    /// Any size the two pools can fill: the quote is the execution, the seller pays exactly amountIn, the recipient gets
    /// exactly what was quoted, and the helper keeps nothing.
    function testFuzz_quoteIsTheSale_andTheHelperKeepsNothing(uint256 amountIn) public {
        amountIn = bound(amountIn, 1e9, 1e20);
        (uint256 qOut, uint256 qEth) = _quote(floorKey, amountIn);
        uint256 before = floor.balanceOf(seller);
        (uint256 out, uint256 eth) = _sell(floorKey, amountIn, qOut, carol);
        assertEq(out, qOut);
        assertEq(eth, qEth);
        assertEq(before - floor.balanceOf(seller), amountIn);
        assertEq(token1.balanceOf(carol), out);
        _holdsNothing();
    }

    receive() external payable {}

    // ---- what a quote and a re-entry are told ----

    function test_aFloorTokenThatCallsBackIn_meetsTheLock_onBothDoors() public {
        FloorCallsBack back = new FloorCallsBack();
        PoolKey memory fk = _floorPool(back, 1e24, 6000);
        back.mint(seller, 1e24);
        vm.prank(seller);
        back.approve(address(f2d), type(uint256).max);
        bytes[2] memory doors = [
            abi.encodeCall(FloorToDollars.quote, (fk, key, 1e18)),
            abi.encodeCall(FloorToDollars.sell, (fk, key, 1e18, 0, eve, block.timestamp))
        ];
        for (uint256 i; i < doors.length; ++i) {
            back.arm(address(f2d), doors[i]);
            _sell(fk, 1e18, 0, carol);
            assertEq(back.answer(), FloorToDollars.Locked.selector);
        }
        assertEq(token1.balanceOf(eve), 0);
        assertEq(back.balanceOf(address(f2d)), 0, "the floor token stayed");
        _holdsNothing();
    }

    function test_quote_ofARouteThatFails_saysWhyTheSaleWould() public {
        MockERC20 thin = new MockERC20("Thin", "THIN", 18);
        PoolKey memory fk = _floorPool(thin, 1e18, 60);
        vm.expectRevert(FloorToDollars.PartFilled.selector);
        f2d.quote(fk, key, 1e24);
    }

    function test_quote_fromAManagerThatNeverCallsBack_isNoQuote_neverZero() public {
        vm.mockCall(address(manager), abi.encodeWithSelector(IPoolManager.unlock.selector), abi.encode(bytes("")));
        vm.expectRevert(FloorToDollars.NoQuote.selector);
        f2d.quote(floorKey, key, 1e18);
    }
}
