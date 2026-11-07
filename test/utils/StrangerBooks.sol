// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {TransientStateLibrary} from "@uniswap/v4-core/src/libraries/TransientStateLibrary.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {IAccess0x1Book} from "src/interfaces/IAccess0x1Book.sol";

import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {HookTestBase} from "test/utils/HookTestBase.sol";
import {MockReference} from "test/utils/MockReference.sol";
import {V4PoolManagerDeployer} from "hookmate/artifacts/V4PoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {CustomRevert} from "@uniswap/v4-core/src/libraries/CustomRevert.sol";
import {Position} from "@uniswap/v4-core/src/libraries/Position.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";
import {Access0x1Limits} from "src/Access0x1Limits.sol";
import {Access0x1CoW} from "src/Access0x1CoW.sol";
import {VolatilityStrategy} from "src/VolatilityStrategy.sol";

/// @notice A hostile order owner. It owns orders as a contract, and when it is paid native ETH (a refund, a payout) it
///         runs the calls it was armed with, once, from inside the PoolManager's lock, and records how each one ended.
///         `refuse` makes it reject every payment instead.
contract StrangerBooksOwner {
    using TransientStateLibrary for IPoolManager;

    struct Step {
        address target;
        bytes data;
    }

    struct Outcome {
        bool ok;
        bytes reason;
    }

    IPoolManager public immutable pm;
    bool public refuse;
    bool public armed;
    Step[] internal steps;
    Outcome[] internal outcomes;

    constructor(IPoolManager pm_) {
        pm = pm_;
    }

    function setRefuse(bool on) external {
        refuse = on;
    }

    function arm(Step[] calldata plan) external {
        delete steps;
        delete outcomes;
        for (uint256 i; i < plan.length; i++) {
            steps.push(plan[i]);
        }
        armed = true;
    }

    function seen() external view returns (Outcome[] memory) {
        return outcomes;
    }

    function approve(address token, address spender) external {
        MockERC20(token).approve(spender, type(uint256).max);
    }

    function call(address target, bytes calldata data, uint256 value) external returns (bytes memory ret) {
        bool ok;
        (ok, ret) = target.call{value: value}(data);
        if (!ok) {
            assembly ("memory-safe") {
                revert(add(ret, 0x20), mload(ret))
            }
        }
    }

    /// @notice A swap made directly on the PoolManager while it is unlocked by someone else, paid for from this
    ///         contract's own tokens and settled in full, so it can only ever cost this contract.
    function swapInside(PoolKey calldata key, bool zeroForOne, int256 amountSpecified, uint160 limit) external {
        pm.swap(key, SwapParams(zeroForOne, amountSpecified, limit), "");
        Currency owedIn = zeroForOne ? key.currency0 : key.currency1;
        Currency out = zeroForOne ? key.currency1 : key.currency0;
        int256 dIn = pm.currencyDelta(address(this), owedIn);
        int256 dOut = pm.currencyDelta(address(this), out);
        if (dIn < 0) {
            // A debt, so the negation is positive.
            // forge-lint: disable-next-line(unsafe-typecast)
            uint256 debt = uint256(-dIn);
            if (Currency.unwrap(owedIn) == address(0)) {
                pm.settle{value: debt}();
            } else {
                pm.sync(owedIn);
                MockERC20(Currency.unwrap(owedIn)).transfer(address(pm), debt);
                pm.settle();
            }
        }
        if (dOut > 0) {
            // A credit, so it is positive.
            // forge-lint: disable-next-line(unsafe-typecast)
            pm.take(out, address(this), uint256(dOut));
        }
    }

    receive() external payable {
        if (refuse) revert("refused");
        if (!armed) return;
        armed = false;
        for (uint256 i; i < steps.length; i++) {
            (bool ok, bytes memory ret) = steps[i].target.call(steps[i].data);
            outcomes.push(Outcome(ok, ret));
        }
    }
}

/// @notice An ERC-20 that, when armed, calls a target once from inside its own `transfer` or `transferFrom` (the
///         PoolManager's settle and take reach a token through those), and records how the call ended.
contract StrangerBooksEvilToken is MockERC20 {
    address public trapTarget;
    bytes public trapData;
    bool public onTransfer;
    bool public onTransferFrom;
    bool public tripped;
    bool public trapOk;
    bytes public trapReason;

    constructor() MockERC20("Evil", "EVIL", 18) {}

    function arm(address target, bytes calldata data, bool atTransfer, bool atTransferFrom) external {
        trapTarget = target;
        trapData = data;
        onTransfer = atTransfer;
        onTransferFrom = atTransferFrom;
        tripped = false;
    }

    function _trip() internal {
        if (trapTarget == address(0) || tripped) return;
        tripped = true;
        (trapOk, trapReason) = trapTarget.call(trapData);
    }

    function transfer(address to, uint256 amount) public override returns (bool) {
        if (onTransfer) _trip();
        return super.transfer(to, amount);
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        if (onTransferFrom) _trip();
        return super.transferFrom(from, to, amount);
    }
}

/// @notice The order calls as a plain contract caller would encode them.
library StrangerBooksCalls {
    function place(PoolKey memory k, int24 lower, bool asks, uint256 amount) internal pure returns (bytes memory) {
        return abi.encodeCall(IAccess0x1Book.place, (k, lower, asks, amount));
    }

    function cancel(PoolKey memory k, int24 lower, bool asks) internal pure returns (bytes memory) {
        return abi.encodeCall(IAccess0x1Book.cancel, (k, lower, asks));
    }

    function take(PoolKey memory k, int24 lower, bool asks, uint64 epoch) internal pure returns (bytes memory) {
        return abi.encodeCall(IAccess0x1Book.take, (k, lower, asks, epoch));
    }

    function order(PoolKey memory k, uint256 id, bool sell) internal pure returns (bytes memory) {
        return abi.encodeCall(IAccess0x1Book.order, (k, id, sell));
    }
}

/// @notice The routed mode on the official PoolManager, one pool, a funded fund and funded strangers: what the
///         stranger suites of the routed order book start from.
abstract contract StrangerBooksRoutedBase is HookTestBase {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    uint160 internal constant ROUTED = 0x28C0;
    uint160 internal constant COW = 0x2888;
    int24 internal constant S = TICK_SPACING;
    uint256 internal constant Q96 = 0x1000000000000000000000000;
    uint256 internal constant LIQ = 100e18;
    uint256 internal constant FUNDS = 1e30;
    // forge-lint: disable-next-line(unsafe-typecast)
    bytes32 internal constant ASK_SALT = bytes32("A0X1 ask");
    // forge-lint: disable-next-line(unsafe-typecast)
    bytes32 internal constant BID_SALT = bytes32("A0X1 bid");

    Access0x1V4Hook internal hook;
    IAccess0x1Book internal book;
    Access0x1V4Lens internal lens;
    MockReference internal ref;
    VolatilityStrategy internal strategy;
    PoolKey internal key;
    PoolId internal id;
    PoolKey[] internal pools;

    address internal curator = makeAddr("curator");
    address internal lp = makeAddr("lp");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal mallory = makeAddr("mallory");

    receive() external payable {}

    function setUp() public {
        _deployV4();
        ref = new MockReference();
        address where = _flagAddress(ROUTED | (uint160(4) << 20));
        _place(_initcode(false), where);
        hook = Access0x1V4Hook(payable(where));
        book = IAccess0x1Book(where);
        lens = new Access0x1V4Lens();
        strategy = new VolatilityStrategy(600, 2);
        key = PoolKey({
            currency0: currency0, currency1: currency1, fee: FEE, tickSpacing: S, hooks: IHooks(address(hook))
        });
        id = key.toId();
        _fund(lp);
        _fund(alice);
        _fund(bob);
        _fund(mallory);
        vm.roll(100);
        _openAndFill(key, 0);
        // Off tick 0, so the nearest buckets each side are [60, 120) and [-120, -60).
        _swap(key, false, 1e16);
        vm.roll(101);
        assertGt(_tick(), 0, "setup: the price did not move off tick 0");
    }

    // ── helpers ──────────────────────────────────────────────────────────────────────────────

    function _initcode(bool cow) internal view returns (bytes memory) {
        return abi.encodePacked(type(Access0x1V4Hook).creationCode, abi.encode(manager, ref, cow));
    }

    function _rules() internal view returns (Access0x1V4Hook.Rules memory r) {
        r.curator = curator;
        r.minMove = 60;
        r.feeBps = 1000;
        r.vestPeriod = 7 days;
        r.capStart = 1e36;
        r.capMax = 1e36;
    }

    function _bounds() internal view returns (Access0x1Compass.Bounds memory b) {
        b.strategy = address(strategy);
        b.wMin = 600;
        b.wMax = 6000;
        b.oMax = 300;
        b.maxAge = 1 hours;
    }

    function _fund(address who) internal {
        MockERC20(Currency.unwrap(currency0)).mint(who, FUNDS);
        MockERC20(Currency.unwrap(currency1)).mint(who, FUNDS);
        vm.deal(who, 1000 ether);
        vm.startPrank(who);
        MockERC20(Currency.unwrap(currency0)).approve(address(hook), type(uint256).max);
        MockERC20(Currency.unwrap(currency1)).approve(address(hook), type(uint256).max);
        MockERC20(Currency.unwrap(currency0)).approve(address(swapRouter), type(uint256).max);
        MockERC20(Currency.unwrap(currency1)).approve(address(swapRouter), type(uint256).max);
        vm.stopPrank();
    }

    function _openAndFill(PoolKey memory k, uint256 value) internal {
        vm.prank(curator);
        hook.openPool(k, _rules(), _bounds());
        vm.prank(lp);
        hook.deposit{value: value}(k, LIQ, type(uint256).max, type(uint256).max);
        pools.push(k);
    }

    function _tick() internal view returns (int24 t) {
        (, t,,) = manager.getSlot0(id);
    }

    function _sqrt(int24 t) internal pure returns (uint160) {
        return TickMath.getSqrtPriceAtTick(t);
    }

    function _inPool(PoolKey memory k, bool asks, int24 lower) internal view returns (uint128) {
        bytes32 pos = Position.calculatePositionKey(address(hook), lower, lower + S, asks ? ASK_SALT : BID_SALT);
        return manager.getPositionLiquidity(k.toId(), pos);
    }

    function _bal(Currency c, address who) internal view returns (uint256) {
        return c.balanceOf(who);
    }

    function _put(address who, int24 lower, bool asks, uint256 amount) internal returns (uint256 paid) {
        Currency sold = asks ? currency0 : currency1;
        uint256 before = _bal(sold, who);
        vm.prank(who);
        book.place(key, lower, asks, amount);
        paid = before - _bal(sold, who);
    }

    function _swapTo(bool zeroForOne, uint160 sqrtLimit) internal returns (BalanceDelta) {
        return _swap(key, zeroForOne, 1e27, sqrtLimit);
    }

    /// @dev The hook's claims in each currency are its pools' idle amounts plus what the limit book holds, the CoW book
    ///      holds nothing, and the hook holds no loose token or ETH.
    function _booksBalance() internal view {
        Currency[3] memory cs = [currency0, currency1, Currency.wrap(address(0))];
        for (uint256 c; c < 3; c++) {
            uint256 idle;
            for (uint256 i; i < pools.length; i++) {
                Access0x1V4Hook.State memory st = lens.state(hook, pools[i].toId());
                if (pools[i].currency0 == cs[c]) idle += st.idle0;
                if (pools[i].currency1 == cs[c]) idle += st.idle1;
            }
            assertEq(
                manager.balanceOf(address(hook), cs[c].toId()),
                idle + lens.limitHeld(hook, cs[c]),
                "claims != idle + held"
            );
        }
        assertEq(_bal(currency0, address(hook)), 0, "loose token0");
        assertEq(_bal(currency1, address(hook)), 0, "loose token1");
        assertEq(address(hook).balance, 0, "loose ETH");
    }

    /// @dev Everything the book says about the buckets from -4 to +4 spacings, both sides, the first three epochs, for
    ///      alice, bob and mallory, and what the pool and the hook hold: read only through the lens and the pool.
    function _digest(PoolKey memory k) internal view returns (bytes32 h) {
        PoolId pid = k.toId();
        h = keccak256(abi.encode(lens.limitSides(hook, pid), lens.limitHeld(hook, k.currency0)));
        h = keccak256(abi.encode(h, lens.limitHeld(hook, k.currency1), lens.liquidity(hook, pid)));
        for (int24 t = -4; t <= 4; t++) {
            h = _digestBucket(k, pid, true, t * S, h);
            h = _digestBucket(k, pid, false, t * S, h);
        }
    }

    function _digestBucket(PoolKey memory k, PoolId pid, bool asks, int24 lower, bytes32 h)
        internal
        view
        returns (bytes32)
    {
        (uint64 open, bool used) = lens.limitOpenEpoch(hook, pid, asks, lower);
        h = keccak256(abi.encode(h, open, used, _inPool(k, asks, lower)));
        for (uint64 e; e < 3; e++) {
            h = keccak256(abi.encode(h, lens.limitEpoch(hook, pid, asks, lower, e)));
            h = keccak256(abi.encode(h, lens.limitSize(hook, pid, asks, lower, e, alice)));
            h = keccak256(abi.encode(h, lens.limitSize(hook, pid, asks, lower, e, bob)));
            h = keccak256(abi.encode(h, lens.limitSize(hook, pid, asks, lower, e, mallory)));
        }
        return h;
    }

    /// @dev The cheap part of the digest, for fuzz tests: the sides, what the book and the hook hold.
    function _light() internal view returns (bytes32) {
        return keccak256(
            abi.encode(
                lens.limitSides(hook, id),
                lens.limitHeld(hook, currency0),
                lens.limitHeld(hook, currency1),
                manager.balanceOf(address(hook), currency0.toId()),
                manager.balanceOf(address(hook), currency1.toId())
            )
        );
    }

    function _wrapped(bytes4 callback, bytes memory reason) internal view returns (bytes memory) {
        return abi.encodeWithSelector(
            CustomRevert.WrappedError.selector,
            address(hook),
            callback,
            reason,
            abi.encodeWithSelector(Hooks.HookCallFailed.selector)
        );
    }
}

/// @notice The CoW mode on the official PoolManager, one pool, a funded fund and funded strangers: what the stranger
///         suites of the waiting orders start from.
abstract contract StrangerBooksCowBase is HookTestBase {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    uint160 internal constant FLAGS = 0x2888;
    uint256 internal constant Q96 = 0x1000000000000000000000000;
    uint24 internal constant HALF_FEE = FEE / 2;
    uint256 internal constant LIQ = 100e18;
    uint256 internal constant FUNDS = 1e30;
    int24 internal constant S = TICK_SPACING;

    Access0x1V4Hook internal hook;
    Access0x1V4Lens internal lens;
    MockReference internal ref;
    VolatilityStrategy internal strategy;
    PoolKey internal key;
    PoolId internal id;
    PoolKey[] internal pools;

    address internal curator = makeAddr("curator");
    address internal lp = makeAddr("lp");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal mallory = makeAddr("mallory");

    receive() external payable {}

    function setUp() public virtual {
        _deployV4();
        ref = new MockReference();
        address where = _flagAddress(FLAGS | (uint160(2) << 20));
        _place(_initcode(true), where);
        hook = Access0x1V4Hook(payable(where));
        lens = new Access0x1V4Lens();
        strategy = new VolatilityStrategy(600, 2);
        MockERC20(Currency.unwrap(currency0)).mint(lp, FUNDS);
        MockERC20(Currency.unwrap(currency1)).mint(lp, FUNDS);
        vm.deal(lp, 1000 ether);
        vm.startPrank(lp);
        MockERC20(Currency.unwrap(currency0)).approve(address(hook), type(uint256).max);
        MockERC20(Currency.unwrap(currency1)).approve(address(hook), type(uint256).max);
        vm.stopPrank();
        vm.roll(100);
        key = PoolKey({
            currency0: currency0, currency1: currency1, fee: FEE, tickSpacing: S, hooks: IHooks(address(hook))
        });
        id = key.toId();
        _openAndFill(key, 0);
        // Off the edge of the interval at tick 0, so waits below the price can be matched downwards.
        _swap(key, false, 1e16);
        vm.roll(101);
        address[3] memory people = [alice, bob, mallory];
        for (uint256 i; i < 3; i++) {
            MockERC20(Currency.unwrap(currency0)).mint(people[i], 100e18);
            MockERC20(Currency.unwrap(currency1)).mint(people[i], 100e18);
            vm.deal(people[i], 100 ether);
            vm.startPrank(people[i]);
            MockERC20(Currency.unwrap(currency0)).approve(address(swapRouter), type(uint256).max);
            MockERC20(Currency.unwrap(currency1)).approve(address(swapRouter), type(uint256).max);
            vm.stopPrank();
        }
    }

    function _initcode(bool cow) internal view returns (bytes memory) {
        return abi.encodePacked(type(Access0x1V4Hook).creationCode, abi.encode(manager, ref, cow));
    }

    function _rules() internal view returns (Access0x1V4Hook.Rules memory r) {
        r.curator = curator;
        r.minMove = 60;
        r.feeBps = 1000;
        r.vestPeriod = 7 days;
        r.capStart = 1e36;
        r.capMax = 1e36;
    }

    function _bounds() internal view returns (Access0x1Compass.Bounds memory b) {
        b.strategy = address(strategy);
        b.wMin = 600;
        b.wMax = 6000;
        b.oMax = 300;
        b.maxAge = 1 hours;
    }

    function _openAndFill(PoolKey memory k, uint256 value) internal {
        vm.prank(curator);
        hook.openPool(k, _rules(), _bounds());
        vm.prank(lp);
        hook.deposit{value: value}(k, LIQ, type(uint256).max, type(uint256).max);
        pools.push(k);
    }

    function _settings() internal pure returns (PoolSwapTest.TestSettings memory) {
        return PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false});
    }

    function _swapAs(address who, PoolKey memory k, bool zeroForOne, int256 amountSpecified, bytes memory hookData)
        internal
        returns (BalanceDelta d)
    {
        vm.prank(who);
        d = swapRouter.swap(
            k,
            SwapParams(zeroForOne, amountSpecified, zeroForOne ? MIN_PRICE_LIMIT : MAX_PRICE_LIMIT),
            _settings(),
            hookData
        );
    }

    /// @notice `who` swaps `amount` in and asks it to wait `blocks` blocks, never filled past `limitTick`.
    function _wait(address who, bool sells0, uint256 amount, uint256 blocks, int24 limitTick)
        internal
        returns (uint256 orderId)
    {
        orderId = lens.nextOrderId(hook);
        bytes memory data = lens.waitData(who, blocks, limitTick);
        // amount is a test amount far below 2^255.
        // forge-lint: disable-next-line(unsafe-typecast)
        BalanceDelta d = _swapAs(who, key, sells0, -int256(amount), data);
        // forge-lint: disable-next-line(unsafe-typecast)
        assertEq(int256(sells0 ? d.amount0() : d.amount1()), -int256(amount), "the wait did not pay its whole input");
        assertEq(lens.order(hook, orderId).owner, who, "no order was recorded");
    }

    function _take(address who, bool zeroForOne, uint256 amountIn) internal returns (BalanceDelta) {
        // forge-lint: disable-next-line(unsafe-typecast)
        return _swapAs(who, key, zeroForOne, -int256(amountIn), "");
    }

    function _out(BalanceDelta d, bool zeroForOne) internal pure returns (uint256) {
        // An exact-input swap's output is positive.
        // forge-lint: disable-next-line(unsafe-typecast)
        return uint256(int256(zeroForOne ? d.amount1() : d.amount0()));
    }

    function _exit(address who, PoolKey memory k, uint256 orderId, bool sell) internal {
        vm.prank(who);
        IAccess0x1Book(address(hook)).order(k, orderId, sell);
    }

    function _bal(Currency c, address who) internal view returns (uint256) {
        return c.balanceOf(who);
    }

    function _sqrtPrice() internal view returns (uint160 p) {
        (p,,,) = manager.getSlot0(id);
    }

    function _claims(Currency c) internal view returns (uint256) {
        return manager.balanceOf(address(hook), c.toId());
    }

    function _idle(Currency c) internal view returns (uint256 sum) {
        for (uint256 i; i < pools.length; i++) {
            Access0x1V4Hook.State memory s = lens.state(hook, pools[i].toId());
            if (pools[i].currency0 == c) sum += s.idle0;
            if (pools[i].currency1 == c) sum += s.idle1;
        }
    }

    /// @notice The hook's claims in `c` are the fund's idle claims plus what the orders hold, exactly, and the hook
    ///         holds no loose token or ETH.
    function _assertClaims(Currency c) internal view {
        assertEq(_claims(c), _idle(c) + lens.held(hook, c), "claims != the fund's idle + what the orders hold");
        assertEq(lens.limitHeld(hook, c), 0, "the limit book holds something in CoW mode");
        assertEq(address(hook).balance, 0, "loose ETH");
    }

    /// @notice Every order recorded so far, the buckets from -4 to +4 spacings on both sides, what the book holds and
    ///         the hook's claims: read only through the lens and the PoolManager.
    function _digest() internal view returns (bytes32 h) {
        uint256 next = lens.nextOrderId(hook);
        h = keccak256(abi.encode(next, lens.held(hook, currency0), lens.held(hook, currency1)));
        h = keccak256(abi.encode(h, _claims(currency0), _claims(currency1), _sqrtPrice()));
        for (uint256 i = 1; i < next; i++) {
            h = keccak256(abi.encode(h, lens.order(hook, i)));
        }
        for (int24 t = -4; t <= 4; t++) {
            h = keccak256(abi.encode(h, lens.bucket(hook, id, true, t * S), lens.bucket(hook, id, false, t * S)));
            h = keccak256(abi.encode(h, lens.epoch(hook, id, true, t * S, 0), lens.epoch(hook, id, false, t * S, 0)));
        }
    }

    /// @notice `got` for `sold` is at least the limit price (currency1 per currency0 for a seller of currency0, the
    ///         inverse for a seller of currency1), rounded down on the bound.
    function _assertAtLeastLimit(uint256 sold, uint256 got, bool sells0, int24 limitTick, string memory why)
        internal
        pure
    {
        uint160 l = TickMath.getSqrtPriceAtTick(limitTick);
        uint256 least = sells0
            ? FullMath.mulDiv(FullMath.mulDiv(sold, l, Q96), l, Q96)
            : FullMath.mulDiv(FullMath.mulDiv(sold, Q96, l), Q96, l);
        assertGe(got, least, why);
    }
}
