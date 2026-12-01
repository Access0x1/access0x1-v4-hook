// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {WETH} from "solmate/src/tokens/WETH.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {Mandate} from "../src/Mandate.sol";
import {MandateFill} from "../src/helpers/MandateFill.sol";
import {IWETH9, ResolvedOrder, SignedOrder, OrderInfo, InputToken, OutputToken} from "../src/interfaces/IUniswapX.sol";

/// Sends ETH to whoever it is told to: a stranger's ETH arriving in the middle of a fill.
contract Poker {
    function poke(address to) external payable {
        (bool ok, bytes memory why) = to.call{value: msg.value}("");
        if (!ok) {
            assembly ("memory-safe") {
                revert(add(why, 0x20), mload(why))
            }
        }
    }
}

/// A stand-in for a UniswapX reactor, written from UniswapX's BaseReactor (eb7ce07): it moves the input from the swapper to
/// its caller, calls its caller back, then pulls each output from its caller (a token) or pays it from its own balance (ETH),
/// and refunds to its caller whatever ETH it still holds. The order bytes are the resolved order itself; knobs bend one step.
contract StandInReactor {
    enum Mode {
        Faithful,
        TwoOrders,
        ShortInput,
        Reenter,
        Poke
    }

    Mode public mode;
    Poker public poker;
    bytes public reenterWith;

    error OutputNotPaid();

    function setMode(Mode m) external {
        mode = m;
    }

    function setPoker(Poker p) external {
        poker = p;
    }

    function setReenter(bytes calldata data) external {
        reenterWith = data;
    }

    function executeWithCallback(SignedOrder calldata order, bytes calldata callbackData) external payable {
        ResolvedOrder memory o = abi.decode(order.order, (ResolvedOrder));
        uint256 moved = mode == Mode.ShortInput ? o.input.amount - 1 : o.input.amount;
        MockERC20(o.input.token).transferFrom(o.info.swapper, msg.sender, moved);
        if (mode == Mode.Poke) poker.poke{value: 1}(msg.sender);
        if (mode == Mode.Reenter) {
            (bool ok, bytes memory why) = msg.sender.call(reenterWith);
            if (!ok) {
                assembly ("memory-safe") {
                    revert(add(why, 0x20), mload(why))
                }
            }
        }
        ResolvedOrder[] memory list = new ResolvedOrder[](mode == Mode.TwoOrders ? 2 : 1);
        list[0] = o;
        if (mode == Mode.TwoOrders) list[1] = o;
        MandateFill(payable(msg.sender)).reactorCallback(list, callbackData);
        for (uint256 i; i < o.outputs.length; ++i) {
            OutputToken memory out = o.outputs[i];
            if (out.token == address(0)) {
                (bool ok,) = out.recipient.call{value: out.amount}("");
                if (!ok) revert OutputNotPaid();
            } else {
                MockERC20(out.token).transferFrom(msg.sender, out.recipient, out.amount);
            }
        }
        if (address(this).balance > 0) {
            (bool ok,) = msg.sender.call{value: address(this).balance}("");
            if (!ok) revert OutputNotPaid();
        }
    }

    /// Calls back outside any fill, and gives back what the fill contract answered.
    function callBackNow(MandateFill f) external returns (bytes memory why) {
        try f.reactorCallback(new ResolvedOrder[](0), "") {} catch (bytes memory w) { why = w; }
    }

    /// Sends the fill contract what it is given, and says whether it was taken.
    function sendTo(address to) external payable returns (bool ok) {
        (ok,) = to.call{value: msg.value}("");
    }

    receive() external payable {}
}

/// Fills, then in the same call has the reactor call back and send ETH in: the fill must be closed by then.
contract FillThenPoke {
    function run(MandateFill f, StandInReactor r, SignedOrder calldata order, PoolKey[] calldata path)
        external
        payable
        returns (bytes memory why, bool ethTaken)
    {
        f.fill(address(r), order, path, 0);
        why = r.callBackNow(f);
        ethTaken = r.sendTo{value: msg.value}(address(f));
    }
}

/// A caller that takes no ETH: its keep in ETH cannot be paid.
contract NoEthCaller {
    function fill(MandateFill f, address reactor, SignedOrder calldata order, PoolKey[] calldata path) external {
        f.fill(reactor, order, path, 0);
    }
}

/// UniswapX orders filled out of Mandate pools, from the outside: the swapper gets every output, the caller keeps the rest,
/// nothing stays in the fill contract, and nothing but a named reactor, in a fill it started, can make it move money.
contract MandateFillTest is Fixture {
    MandateFill f;
    StandInReactor reactor;
    WETH weth;
    PoolKey ethKey; // native ETH / token1

    address swapper = makeAddr("swapper");
    address feeTo = makeAddr("feeTo");
    address caller = makeAddr("caller");

    function setUp() public override {
        super.setUp();
        _open();
        _fund(alice);
        _join(alice, 1e18);

        ethKey = key;
        ethKey.currency0 = Currency.wrap(address(0));
        _openPool(ethKey, _settings(), 1200);
        vm.deal(alice, 1e30);
        vm.prank(alice);
        hook.join{value: 1e24}(ethKey, 1e18, type(uint256).max, type(uint256).max, alice, block.timestamp);

        reactor = new StandInReactor();
        weth = new WETH();
        address[] memory rs = new address[](1);
        rs[0] = address(reactor);
        f = new MandateFill(hook, rs, IWETH9(address(weth)));

        token0.mint(swapper, 1e30);
        token1.mint(swapper, 1e30);
        vm.deal(swapper, 1e30);
        vm.startPrank(swapper);
        token0.approve(address(reactor), type(uint256).max);
        token1.approve(address(reactor), type(uint256).max);
        weth.deposit{value: 1e24}();
        weth.approve(address(reactor), type(uint256).max);
        vm.stopPrank();
    }

    // ---- helpers ----

    function _order(address tokenIn, uint256 amountIn, OutputToken[] memory outs)
        internal
        view
        returns (SignedOrder memory)
    {
        ResolvedOrder memory o = ResolvedOrder({
            info: OrderInfo({
                reactor: address(reactor),
                swapper: swapper,
                nonce: 1,
                deadline: block.timestamp + 60,
                additionalValidationContract: address(0),
                additionalValidationData: ""
            }),
            input: InputToken({token: tokenIn, amount: amountIn, maxAmount: amountIn}),
            outputs: outs,
            sig: "",
            hash: keccak256(abi.encode(tokenIn, amountIn, outs.length))
        });
        return SignedOrder({order: abi.encode(o), sig: ""});
    }

    function _one(address token, uint256 amount, address to) internal pure returns (OutputToken[] memory outs) {
        outs = new OutputToken[](1);
        outs[0] = OutputToken({token: token, amount: amount, recipient: to});
    }

    function _two(address token, uint256 a, uint256 b) internal view returns (OutputToken[] memory outs) {
        outs = new OutputToken[](2);
        outs[0] = OutputToken({token: token, amount: a, recipient: swapper});
        outs[1] = OutputToken({token: token, amount: b, recipient: feeTo});
    }

    function _path(PoolKey memory k) internal pure returns (PoolKey[] memory p) {
        p = new PoolKey[](1);
        p[0] = k;
    }

    function _path2(PoolKey memory a, PoolKey memory b) internal pure returns (PoolKey[] memory p) {
        p = new PoolKey[](2);
        p[0] = a;
        p[1] = b;
    }

    /// What the pool gives for `amountIn` sold along `p`, read by doing it and undoing it.
    function _quote(PoolKey[] memory p, bool firstZeroForOne, uint256 amountIn) internal returns (uint256 out) {
        uint256 snap = vm.snapshotState();
        address q = makeAddr("quoter");
        token0.mint(q, 1e30);
        token1.mint(q, 1e30);
        vm.deal(q, 1e30);
        vm.startPrank(q);
        token0.approve(address(router), type(uint256).max);
        token1.approve(address(router), type(uint256).max);
        bool zf = firstZeroForOne;
        uint256 amount = amountIn;
        for (uint256 i; i < p.length; ++i) {
            BalanceDelta d = router.swap{
                value: Currency.unwrap(zf ? p[i].currency0 : p[i].currency1) == address(0) ? amount : 0
            }(
                p[i], _params(zf, amount), _plain(), ""
            );
            amount = uint256(int256(zf ? d.amount1() : d.amount0()));
            if (i + 1 < p.length) {
                Currency got = zf ? p[i].currency1 : p[i].currency0;
                zf = got == p[i + 1].currency0;
            }
        }
        vm.stopPrank();
        vm.revertToState(snap);
        return amount;
    }

    function _empty() internal view {
        assertEq(token0.balanceOf(address(f)), 0, "no token0 left in the fill contract");
        assertEq(token1.balanceOf(address(f)), 0, "no token1 left in the fill contract");
        assertEq(weth.balanceOf(address(f)), 0, "no WETH left in the fill contract");
        assertEq(address(f).balance, 0, "no ETH left in the fill contract");
        assertEq(token0.allowance(address(f), address(reactor)), 0, "no standing approval");
        assertEq(token1.allowance(address(f), address(reactor)), 0, "no standing approval");
        assertEq(weth.allowance(address(f), address(reactor)), 0, "no standing approval");
    }

    // ---- set up once, for good ----

    function test_constructor_refusesEachBadInput_andKeepsWhatItWasGiven() public {
        address[] memory none = new address[](0);
        address[] memory four = new address[](4);
        address[] memory one = new address[](1);
        one[0] = address(reactor);
        address[] memory noCode = new address[](1);
        noCode[0] = makeAddr("nothing");
        address[] memory twice = new address[](2);
        twice[0] = address(reactor);
        twice[1] = address(reactor);
        address[] memory spaced = new address[](3);
        spaced[0] = address(reactor);
        spaced[1] = address(weth);
        spaced[2] = address(reactor);

        vm.expectRevert(MandateFill.BadSetup.selector);
        new MandateFill(Mandate(payable(makeAddr("noHook"))), one, IWETH9(address(weth)));
        vm.expectRevert(MandateFill.BadSetup.selector);
        new MandateFill(hook, none, IWETH9(address(weth)));
        for (uint256 i; i < 4; ++i) {
            four[i] = address(uint160(address(reactor)) + uint160(i));
        }
        vm.expectRevert(MandateFill.BadSetup.selector);
        new MandateFill(hook, four, IWETH9(address(weth)));
        vm.expectRevert(MandateFill.BadSetup.selector);
        new MandateFill(hook, noCode, IWETH9(address(weth)));
        vm.expectRevert(MandateFill.BadSetup.selector);
        new MandateFill(hook, twice, IWETH9(address(weth)));
        vm.expectRevert(MandateFill.BadSetup.selector);
        new MandateFill(hook, spaced, IWETH9(address(weth)));
        vm.expectRevert(MandateFill.BadSetup.selector);
        new MandateFill(hook, one, IWETH9(makeAddr("noWeth")));

        address[] memory three = new address[](3);
        three[0] = address(reactor);
        three[1] = address(weth);
        three[2] = address(router);
        MandateFill g = new MandateFill(hook, three, IWETH9(address(0)));
        assertEq(address(g.hook()), address(hook));
        assertEq(address(g.manager()), address(manager));
        assertEq(g.reactor0(), address(reactor));
        assertEq(g.reactor1(), address(weth));
        assertEq(g.reactor2(), address(router));
        assertEq(address(g.weth()), address(0));
        assertTrue(g.isReactor(address(reactor)) && g.isReactor(address(weth)) && g.isReactor(address(router)));
        assertFalse(g.isReactor(address(0)));
        assertFalse(g.isReactor(stranger));

        assertEq(f.reactor1(), address(0));
        assertEq(f.reactor2(), address(0));
        assertFalse(f.isReactor(address(0)), "an unused slot names no reactor");
        assertEq(address(f.weth()), address(weth));
        assertEq(f.MAX_HOPS(), 4);
    }

    // ---- a fill: every output paid, the caller keeps the rest, nothing stays ----

    function test_fill_paysEveryOutput_andTheCallerKeepsTheRest() public {
        uint256 amountIn = 1e15;
        uint256 out = _quote(_path(key), true, amountIn);
        uint256 toSwapper = out * 90 / 100;
        uint256 toFee = out * 2 / 100;
        uint256 keep = out - toSwapper - toFee;
        SignedOrder memory o = _order(address(token0), amountIn, _two(address(token1), toSwapper, toFee));
        uint256 swapperIn = token0.balanceOf(swapper);
        uint256 swapperOut = token1.balanceOf(swapper);

        vm.expectEmit(true, true, true, true, address(f));
        emit MandateFill.Filled(
            keccak256(abi.encode(address(token0), amountIn, uint256(2))),
            caller,
            address(reactor),
            amountIn,
            toSwapper + toFee,
            keep
        );
        vm.prank(caller);
        f.fill(address(reactor), o, _path(key), keep);

        assertEq(swapperIn - token0.balanceOf(swapper), amountIn, "the swapper paid the input");
        assertEq(token1.balanceOf(swapper) - swapperOut, toSwapper, "the swapper got its output");
        assertEq(token1.balanceOf(feeTo), toFee, "the fee leg got its output");
        assertEq(token1.balanceOf(caller), keep, "the caller kept exactly the rest");
        _empty();
    }

    function test_fill_refusesAKeepOneShortOfTheLeast_andAnOrderThePoolCannotPay() public {
        uint256 amountIn = 1e15;
        uint256 out = _quote(_path(key), true, amountIn);
        SignedOrder memory o = _order(address(token0), amountIn, _one(address(token1), out - 10, swapper));
        vm.prank(caller);
        vm.expectRevert(MandateFill.KeepTooSmall.selector);
        f.fill(address(reactor), o, _path(key), 11);

        SignedOrder memory tooMuch = _order(address(token0), amountIn, _one(address(token1), out + 1, swapper));
        vm.prank(caller);
        vm.expectRevert(MandateFill.KeepTooSmall.selector);
        f.fill(address(reactor), tooMuch, _path(key), 0);

        vm.prank(caller);
        f.fill(address(reactor), o, _path(key), 10);
        assertEq(token1.balanceOf(caller), 10);
        _empty();
    }

    function test_fill_inTheOtherDirection() public {
        uint256 amountIn = 1e15;
        uint256 out = _quote(_path(key), false, amountIn);
        SignedOrder memory o = _order(address(token1), amountIn, _one(address(token0), out, swapper));
        uint256 before = token0.balanceOf(swapper);
        vm.prank(caller);
        f.fill(address(reactor), o, _path(key), 0);
        assertEq(token0.balanceOf(swapper) - before, out);
        _empty();
    }

    // ---- native ETH and WETH ----

    function test_fill_paysANativeOutput_throughTheReactor() public {
        uint256 amountIn = 1e15;
        uint256 out = _quote(_path(ethKey), false, amountIn);
        SignedOrder memory o = _order(address(token1), amountIn, _one(address(0), out - 7, swapper));
        uint256 before = swapper.balance;
        vm.prank(caller);
        f.fill(address(reactor), o, _path(ethKey), 7);
        assertEq(swapper.balance - before, out - 7, "the swapper got native ETH");
        assertEq(caller.balance, 7, "the caller kept the rest in ETH");
        _empty();
    }

    function test_fill_sellsWeth_asThePoolsNativeEth() public {
        uint256 amountIn = 1e15;
        uint256 out = _quote(_path(ethKey), true, amountIn);
        SignedOrder memory o = _order(address(weth), amountIn, _one(address(token1), out, swapper));
        uint256 before = token1.balanceOf(swapper);
        vm.prank(caller);
        f.fill(address(reactor), o, _path(ethKey), 0);
        assertEq(token1.balanceOf(swapper) - before, out);
        _empty();
    }

    function test_fill_paysAWethOutput_fromThePoolsNativeEth() public {
        uint256 amountIn = 1e15;
        uint256 out = _quote(_path(ethKey), false, amountIn);
        SignedOrder memory o = _order(address(token1), amountIn, _one(address(weth), out - 3, swapper));
        uint256 before = weth.balanceOf(swapper);
        vm.prank(caller);
        f.fill(address(reactor), o, _path(ethKey), 3);
        assertEq(weth.balanceOf(swapper) - before, out - 3, "the swapper got WETH");
        assertEq(caller.balance, 3, "the caller kept the rest in ETH");
        _empty();
    }

    function test_fill_twoPools_tokenToEthThroughToken1() public {
        uint256 amountIn = 1e15;
        PoolKey[] memory p = _path2(key, ethKey);
        uint256 out = _quote(p, true, amountIn);
        SignedOrder memory o = _order(address(token0), amountIn, _one(address(0), out, swapper));
        uint256 before = swapper.balance;
        vm.prank(caller);
        f.fill(address(reactor), o, p, 0);
        assertEq(swapper.balance - before, out);
        _empty();
    }

    function test_fill_givesTheCallerTheInputThePoolCouldNotTake() public {
        // far past the range: the price runs to the limit and the rest of the input is not taken
        uint256 amountIn = 1e30;
        SignedOrder memory o = _order(address(token0), amountIn, _one(address(token1), 1, swapper));
        vm.prank(caller);
        f.fill(address(reactor), o, _path(key), 0);
        uint256 unused = token0.balanceOf(caller);
        assertGt(unused, 0, "some input came back");
        assertLt(unused, amountIn, "and some was swapped");
        assertGt(token1.balanceOf(caller), 0, "the keep");
        _empty();
    }

    function test_fill_refundsTheReactorsLeftoverEth_toTheCaller() public {
        vm.deal(address(reactor), 5);
        uint256 amountIn = 1e15;
        uint256 out = _quote(_path(key), true, amountIn);
        SignedOrder memory o = _order(address(token0), amountIn, _one(address(token1), out, swapper));
        vm.prank(caller);
        f.fill(address(reactor), o, _path(key), 0);
        assertEq(caller.balance, 5, "the reactor's refund went on to the caller");
        _empty();
    }

    // ---- what is refused ----

    function test_fill_refusesAnUnnamedReactor_aBadPath_andAPoolOfAnotherHook() public {
        SignedOrder memory o = _order(address(token0), 1e15, _one(address(token1), 1, swapper));
        vm.expectRevert(MandateFill.NotReactor.selector);
        f.fill(stranger, o, _path(key), 0);
        vm.expectRevert(MandateFill.NotReactor.selector);
        f.fill(address(0), o, _path(key), 0);

        vm.expectRevert(MandateFill.BadPath.selector);
        f.fill(address(reactor), o, new PoolKey[](0), 0);
        PoolKey[] memory five = new PoolKey[](5);
        for (uint256 i; i < 5; ++i) {
            five[i] = key;
        }
        vm.expectRevert(MandateFill.BadPath.selector);
        f.fill(address(reactor), o, five, 0);

        PoolKey memory other = key;
        other.hooks = IHooks(address(0));
        vm.expectRevert(MandateFill.NotMandatePool.selector);
        f.fill(address(reactor), o, _path(other), 0);
        vm.expectRevert(MandateFill.NotMandatePool.selector);
        f.fill(address(reactor), o, _path2(key, other), 0);

        // a path that does not start from the order's input
        SignedOrder memory weird = _order(address(token0), 1e15, _one(address(token1), 1, swapper));
        vm.expectRevert(MandateFill.BadPath.selector);
        f.fill(address(reactor), weird, _path(ethKey), 0);
    }

    function test_fill_fourPools_isTheMost() public {
        uint256 amountIn = 1e15;
        PoolKey[] memory p = new PoolKey[](4);
        p[0] = key;
        p[1] = key;
        p[2] = key;
        p[3] = key;
        uint256 out = _quote(p, true, amountIn);
        SignedOrder memory o = _order(address(token0), amountIn, _one(address(token0), out, swapper));
        vm.prank(caller);
        f.fill(address(reactor), o, p, 0);
        _empty();
    }

    function test_callback_refusesWhatTheOrderCannotBe() public {
        uint256 amountIn = 1e15;
        vm.expectRevert(MandateFill.NoOutputs.selector);
        f.fill(address(reactor), _order(address(token0), amountIn, new OutputToken[](0)), _path(key), 0);

        OutputToken[] memory mixed = _two(address(token1), 1, 1);
        mixed[1].token = address(token0);
        vm.expectRevert(MandateFill.MixedOutputs.selector);
        f.fill(address(reactor), _order(address(token0), amountIn, mixed), _path(key), 0);

        vm.expectRevert(MandateFill.WrongOutput.selector);
        f.fill(address(reactor), _order(address(token0), amountIn, _one(address(token0), 1, swapper)), _path(key), 0);
        vm.expectRevert(MandateFill.WrongOutput.selector);
        f.fill(address(reactor), _order(address(token0), amountIn, _one(address(0), 1, swapper)), _path(key), 0);
        vm.expectRevert(MandateFill.WrongOutput.selector);
        f.fill(address(reactor), _order(address(token1), amountIn, _one(address(token1), 1, swapper)), _path(ethKey), 0);

        reactor.setMode(StandInReactor.Mode.TwoOrders);
        vm.expectRevert(MandateFill.OneOrderOnly.selector);
        f.fill(address(reactor), _order(address(token0), amountIn, _one(address(token1), 1, swapper)), _path(key), 0);

        reactor.setMode(StandInReactor.Mode.ShortInput);
        vm.expectRevert(MandateFill.ShortArrival.selector);
        f.fill(address(reactor), _order(address(token0), amountIn, _one(address(token1), 1, swapper)), _path(key), 0);
    }

    function test_withoutWeth_aWethOrderIsRefused() public {
        address[] memory rs = new address[](1);
        rs[0] = address(reactor);
        MandateFill g = new MandateFill(hook, rs, IWETH9(address(0)));
        uint256 amountIn = 1e15;
        vm.expectRevert(MandateFill.WrongOutput.selector);
        g.fill(address(reactor), _order(address(token1), amountIn, _one(address(weth), 1, swapper)), _path(ethKey), 0);
        // WETH in is not a pool currency without WETH: the path refuses it
        vm.expectRevert(MandateFill.BadPath.selector);
        g.fill(address(reactor), _order(address(weth), amountIn, _one(address(token1), 1, swapper)), _path(ethKey), 0);
    }

    function test_onlyTheReactorOfTheFillInProgress_canCallBack_andOnlyTheManagerUnlocks() public {
        ResolvedOrder[] memory none = new ResolvedOrder[](0);
        vm.prank(stranger);
        vm.expectRevert(MandateFill.NotYourCall.selector);
        f.reactorCallback(none, "");
        vm.prank(address(reactor));
        vm.expectRevert(MandateFill.NotYourCall.selector);
        f.reactorCallback(none, "");
        vm.prank(stranger);
        vm.expectRevert(MandateFill.NotManager.selector);
        f.unlockCallback("");
    }

    function test_reentry_isRefused() public {
        SignedOrder memory o = _order(address(token0), 1e15, _one(address(token1), 1, swapper));
        reactor.setReenter(abi.encodeCall(MandateFill.fill, (address(reactor), o, _path(key), 0)));
        reactor.setMode(StandInReactor.Mode.Reenter);
        vm.expectRevert(ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector);
        f.fill(address(reactor), o, _path(key), 0);
    }

    function test_eth_comesOnlyFromTheManagerWethOrAReactor_andOnlyDuringAFill() public {
        vm.deal(address(manager), 1);
        vm.prank(address(manager));
        (bool ok,) = address(f).call{value: 1}("");
        assertFalse(ok, "not outside a fill, even from the manager");
        vm.deal(address(reactor), 1);
        vm.prank(address(reactor));
        (ok,) = address(f).call{value: 1}("");
        assertFalse(ok, "not outside a fill, even from a reactor");

        Poker poker = new Poker();
        vm.deal(address(reactor), 1);
        reactor.setPoker(poker);
        reactor.setMode(StandInReactor.Mode.Poke);
        SignedOrder memory o = _order(address(token0), 1e15, _one(address(token1), 1, swapper));
        vm.expectRevert(MandateFill.NotExpected.selector);
        f.fill(address(reactor), o, _path(key), 0);
    }

    function test_aCallerThatTakesNoEth_cannotBePaidItsKeep() public {
        NoEthCaller c = new NoEthCaller();
        uint256 amountIn = 1e15;
        uint256 out = _quote(_path(ethKey), false, amountIn);
        SignedOrder memory o = _order(address(token1), amountIn, _one(address(0), out - 1, swapper));
        vm.expectRevert(MandateFill.SendFailed.selector);
        c.fill(f, address(reactor), o, _path(ethKey));
    }

    /// The event names the keep exactly, also when it is many times what the order owes.
    function test_fill_namesTheKeep_whenItIsManyTimesWhatTheOrderOwes() public {
        uint256 amountIn = 1e15;
        uint256 out = _quote(_path(key), true, amountIn);
        SignedOrder memory o = _order(address(token0), amountIn, _one(address(token1), 1, swapper));
        vm.expectEmit(true, true, true, true, address(f));
        emit MandateFill.Filled(
            keccak256(abi.encode(address(token0), amountIn, uint256(1))), caller, address(reactor), amountIn, 1, out - 1
        );
        vm.prank(caller);
        f.fill(address(reactor), o, _path(key), out - 1);
        assertEq(token1.balanceOf(caller), out - 1, "the caller kept all but the one unit owed");
        _empty();
    }

    /// A caller that takes no ETH fills a token order: nothing is sent to it in ETH when no ETH is left.
    function test_aCallerThatTakesNoEth_fillsATokenOrder() public {
        NoEthCaller c = new NoEthCaller();
        uint256 amountIn = 1e15;
        uint256 out = _quote(_path(key), true, amountIn);
        SignedOrder memory o = _order(address(token0), amountIn, _one(address(token1), out - 3, swapper));
        c.fill(f, address(reactor), o, _path(key));
        assertEq(token1.balanceOf(address(c)), 3, "the contract caller kept its three units");
        _empty();
    }

    /// A caller that takes no ETH sells WETH: the pool takes every unit of the input, so nothing of it is sent back in ETH.
    function test_aCallerThatTakesNoEth_sellsWeth_andIsSentNoEth() public {
        NoEthCaller c = new NoEthCaller();
        uint256 amountIn = 1e15;
        uint256 out = _quote(_path(ethKey), true, amountIn);
        SignedOrder memory o = _order(address(weth), amountIn, _one(address(token1), out - 3, swapper));
        c.fill(f, address(reactor), o, _path(ethKey));
        assertEq(token1.balanceOf(address(c)), 3, "the contract caller kept its three units");
        assertEq(address(c).balance, 0);
        _empty();
    }

    /// The fill is over when `fill` returns: in the same transaction (one call here, so the transient run is the same), the
    /// reactor can neither call back nor send ETH in any more.
    function test_afterAFill_theRunIsClosed_inTheSameTransaction() public {
        uint256 amountIn = 1e15;
        uint256 out = _quote(_path(key), true, amountIn);
        SignedOrder memory o = _order(address(token0), amountIn, _one(address(token1), out, swapper));
        FillThenPoke p = new FillThenPoke();
        vm.deal(address(this), 1);
        (bytes memory why, bool ethTaken) = p.run{value: 1}(f, reactor, o, _path(key));
        assertEq(why, abi.encodeWithSelector(MandateFill.NotYourCall.selector), "no call back once the fill is over");
        assertFalse(ethTaken, "no ETH in once the fill is over");
        _empty();
    }

    function testFuzz_fill_alwaysPaysTheOrder_andLeavesNothing(uint256 amountIn, uint16 keepBps) public {
        amountIn = bound(amountIn, 1e6, 1e17);
        keepBps = uint16(bound(keepBps, 0, 10_000));
        uint256 out = _quote(_path(key), true, amountIn);
        vm.assume(out > 1);
        uint256 keep = out * keepBps / 10_000;
        uint256 owed = out - keep;
        vm.assume(owed > 0);
        SignedOrder memory o = _order(address(token0), amountIn, _one(address(token1), owed, swapper));
        uint256 before = token1.balanceOf(swapper);
        vm.prank(caller);
        f.fill(address(reactor), o, _path(key), keep);
        assertEq(token1.balanceOf(swapper) - before, owed);
        assertEq(token1.balanceOf(caller), keep);
        _empty();
    }
}
