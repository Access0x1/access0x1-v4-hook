// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {IAllowanceTransfer} from "permit2/src/interfaces/IAllowanceTransfer.sol";
import {DeployPermit2} from "permit2/test/utils/DeployPermit2.sol";
import {PermitSignature} from "permit2/test/utils/PermitSignature.sol";
import {HookTestBase} from "./utils/HookTestBase.sol";
import {MockReference} from "./utils/MockReference.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";
import {Access0x1Deposits} from "src/Access0x1Deposits.sol";
import {VolatilityStrategy} from "src/VolatilityStrategy.sol";

/// @title Access0x1DepositsTest
/// @notice The one-signature way in: a standing Permit2 allowance, a plain approval, native ETH, and any token swapped
///         through Uniswap pools for exactly what the shares cost. Every test ends with nothing left in the contract.
contract Access0x1DepositsTest is HookTestBase, DeployPermit2, PermitSignature {
    using PoolIdLibrary for PoolKey;

    uint160 internal constant FLAGS = 0x28C0;
    uint256 internal constant WIDE = 1e24;

    Access0x1V4Hook internal hook;
    Access0x1V4Lens internal lens;
    MockReference internal ref;
    VolatilityStrategy internal strategy;
    IAllowanceTransfer internal permit2;
    Access0x1Deposits internal deposits;
    StandInExecutor internal exec; // the executor the deposits contract is bound to
    MockERC20 internal t; // the token a person pays with that the pool does not hold
    PoolKey internal key; // currency0 / currency1 on the hook
    PoolKey internal keyN; // native ETH / currency1 on the hook
    PoolKey internal legT0; // t with currency0, no hook
    PoolKey internal legT1; // t with currency1, no hook
    PoolKey internal legN1; // native ETH with currency1, no hook
    address internal curator;
    address internal alice;
    uint256 internal aliceKey;
    address internal bob = makeAddr("bob");
    uint256 internal signatures;
    uint256 internal transactions;

    /// @dev The liquidity router returns unused ETH to the test when it seeds the native pool.
    receive() external payable {}

    function setUp() public {
        _deployV4();
        curator = makeAddr("curator");
        (alice, aliceKey) = makeAddrAndKey("alice");
        ref = new MockReference();
        bytes memory initcode = abi.encodePacked(type(Access0x1V4Hook).creationCode, abi.encode(manager, ref, false));
        _place(initcode, _flagAddress(FLAGS | (uint160(1) << 20)));
        hook = Access0x1V4Hook(payable(_flagAddress(FLAGS | (uint160(1) << 20))));
        lens = new Access0x1V4Lens();
        strategy = new VolatilityStrategy(600, 2);
        permit2 = IAllowanceTransfer(deployPermit2());
        exec = new StandInExecutor(manager, swapRouter);
        deposits = new Access0x1Deposits(manager, permit2, lens, address(exec));
        t = new MockERC20("Any", "ANY", 18);

        key = PoolKey(currency0, currency1, FEE, TICK_SPACING, IHooks(address(hook)));
        keyN = PoolKey(Currency.wrap(address(0)), currency1, FEE, TICK_SPACING, IHooks(address(hook)));
        _open(key);
        _open(keyN);
        legT0 = _plainPool(Currency.wrap(address(t)), currency0);
        legT1 = _plainPool(Currency.wrap(address(t)), currency1);
        legN1 = _plainPool(Currency.wrap(address(0)), currency1);

        _token(currency0).mint(alice, WIDE);
        _token(currency1).mint(alice, WIDE);
        t.mint(alice, WIDE);
        vm.deal(alice, 1000 ether);
    }

    // ── helpers ──────────────────────────────────────────────────────────────────────────────

    function _open(PoolKey memory k) internal {
        Access0x1V4Hook.Rules memory r;
        r.curator = curator;
        r.minMove = 60;
        r.feeBps = 1000;
        r.vestPeriod = 7 days;
        r.capStart = 1e36;
        r.capMax = 1e36;
        Access0x1Compass.Bounds memory b;
        b.strategy = address(strategy);
        b.wMin = 600;
        b.wMax = 6000;
        b.oMax = 300;
        b.maxAge = 1 hours;
        vm.prank(curator);
        hook.openPool(k, r, b);
    }

    function _token(Currency c) internal pure returns (MockERC20) {
        return MockERC20(Currency.unwrap(c));
    }

    /// @dev A plain v4 pool (no hook) at price 1, with wide liquidity, between two currencies in either order.
    function _plainPool(Currency a, Currency b) internal returns (PoolKey memory k) {
        (Currency c0, Currency c1) = Currency.unwrap(a) < Currency.unwrap(b) ? (a, b) : (b, a);
        k = PoolKey(c0, c1, FEE, TICK_SPACING, IHooks(address(0)));
        manager.initialize(k, TickMath.getSqrtPriceAtTick(0));
        uint256 value;
        if (c0.isAddressZero()) {
            value = WIDE;
            vm.deal(address(this), address(this).balance + WIDE);
        } else {
            _token(c0).mint(address(this), WIDE);
            _token(c0).approve(address(liquidityRouter), type(uint256).max);
        }
        _token(c1).mint(address(this), WIDE);
        _token(c1).approve(address(liquidityRouter), type(uint256).max);
        liquidityRouter.modifyLiquidity{value: value}(k, ModifyLiquidityParams(-887220, 887220, 1e22, 0), "");
    }

    function _sid(PoolKey memory k) internal pure returns (uint256) {
        return uint256(PoolId.unwrap(k.toId()));
    }

    function _approval() internal pure returns (Access0x1Deposits.Funds memory f) {
        f.pay = Access0x1Deposits.Pay.Approval;
    }

    function _allowance() internal pure returns (Access0x1Deposits.Funds memory f) {
        f.pay = Access0x1Deposits.Pay.Permit2;
    }

    /// @dev One Permit2 signature from alice: a standing allowance of both tokens (and `t`) for the deposits contract.
    function _permitAll() internal returns (Access0x1Deposits.Funds memory f) {
        IAllowanceTransfer.PermitDetails[] memory d = new IAllowanceTransfer.PermitDetails[](3);
        address[3] memory tokens = [Currency.unwrap(currency0), Currency.unwrap(currency1), address(t)];
        for (uint256 i; i < 3; i++) {
            d[i] = IAllowanceTransfer.PermitDetails(tokens[i], type(uint160).max, type(uint48).max, 0);
        }
        f.pay = Access0x1Deposits.Pay.Permit2;
        f.permit = IAllowanceTransfer.PermitBatch(d, address(deposits), block.timestamp + 1 hours);
        f.signature = getPermitBatchSignature(f.permit, aliceKey, permit2.DOMAIN_SEPARATOR());
        signatures++;
    }

    function _nothingStays() internal view {
        assertEq(_token(currency0).balanceOf(address(deposits)), 0, "token0 stayed in the contract");
        assertEq(_token(currency1).balanceOf(address(deposits)), 0, "token1 stayed in the contract");
        assertEq(t.balanceOf(address(deposits)), 0, "the input token stayed in the contract");
        assertEq(address(deposits).balance, 0, "ETH stayed in the contract");
        assertEq(hook.balanceOf(address(deposits), _sid(key)), 0, "shares stayed in the contract");
        assertEq(hook.balanceOf(address(deposits), _sid(keyN)), 0, "shares stayed in the contract");
    }

    // ── tests ────────────────────────────────────────────────────────────────────────────────

    /// @notice A contract or a batching wallet: approve this contract, one call, the shares land on `to`, the
    ///         amounts are exactly what the lens said, the rest comes back.
    function test_deposit_byApproval_sharesToTheRecipientAndTheRestBack() public {
        vm.startPrank(alice);
        _token(currency0).approve(address(deposits), type(uint256).max);
        _token(currency1).approve(address(deposits), type(uint256).max);
        (uint256 c0, uint256 c1) = lens.cost(hook, key.toId(), 1e21);
        uint256 b0 = _token(currency0).balanceOf(alice);
        uint256 b1 = _token(currency1).balanceOf(alice);
        (uint256 a0, uint256 a1) = deposits.deposit(hook, key, 1e21, c0 + 7, c1 + 9, bob, _approval());
        vm.stopPrank();
        assertEq(a0, c0, "amount0 is not the lens's cost");
        assertEq(a1, c1, "amount1 is not the lens's cost");
        assertEq(b0 - _token(currency0).balanceOf(alice), c0, "alice paid more than the amount");
        assertEq(b1 - _token(currency1).balanceOf(alice), c1, "alice paid more than the amount");
        assertEq(hook.balanceOf(bob, _sid(key)), 1e21 - hook.MIN_SHARES(), "bob did not get the shares");
        _nothingStays();
    }

    /// @notice The returning depositor: the first deposit carries one Permit2 signature plus the transaction (two), the
    ///         second is the transaction alone (one). The one-time approval of Permit2 itself is the one every Uniswap
    ///         user has already given.
    function test_deposit_permit2_twoSignaturesFirstThenOne() public {
        vm.startPrank(alice);
        _token(currency0).approve(address(permit2), type(uint256).max);
        _token(currency1).approve(address(permit2), type(uint256).max);
        vm.stopPrank();

        Access0x1Deposits.Funds memory first = _permitAll();
        vm.prank(alice);
        transactions++;
        deposits.deposit(hook, key, 1e21, 1e22, 1e22, alice, first);
        assertEq(signatures + transactions, 2, "the first deposit is more than two signatures");
        assertEq(hook.balanceOf(alice, _sid(key)), 1e21 - hook.MIN_SHARES());

        (signatures, transactions) = (0, 0);
        vm.prank(alice);
        transactions++;
        deposits.deposit(hook, key, 5e20, 1e22, 1e22, alice, _allowance());
        assertEq(signatures + transactions, 1, "the second deposit is more than one signature");
        assertEq(hook.balanceOf(alice, _sid(key)), 15e20 - hook.MIN_SHARES());
        _nothingStays();
    }

    /// @notice Native ETH in: the value is the budget, the ERC-20 side comes by the standing allowance, one transaction;
    ///         the ETH not needed comes back to the wei.
    function test_deposit_native_oneTransactionAndTheChangeBack() public {
        vm.startPrank(alice);
        _token(currency0).approve(address(permit2), type(uint256).max);
        _token(currency1).approve(address(permit2), type(uint256).max);
        vm.stopPrank();
        Access0x1Deposits.Funds memory first = _permitAll();
        vm.prank(alice);
        deposits.deposit(hook, key, 1e21, 1e22, 1e22, alice, first); // sets the allowance; a plain deposit

        (uint256 c0, uint256 c1) = lens.cost(hook, keyN.toId(), 1e21);
        uint256 eth = alice.balance;
        vm.prank(alice);
        transactions = 1;
        (uint256 a0, uint256 a1) =
            deposits.deposit{value: 2 * c0 + 1}(hook, keyN, 1e21, 2 * c0 + 1, c1, alice, _allowance());
        assertEq(transactions, 1);
        assertEq(a0, c0, "ETH amount is not the cost");
        assertEq(a1, c1);
        assertEq(eth - alice.balance, c0, "the change did not come back to the wei");
        assertEq(hook.balanceOf(alice, _sid(keyN)), 1e21 - hook.MIN_SHARES());
        _nothingStays();
    }

    /// @notice Pay with a token the pool does not hold: it is swapped on two Uniswap pools for exactly what the shares
    ///         cost, the shares land on alice, the unspent input comes back.
    function test_depositAny_paysWithAnotherTokenThroughUniswapPools() public {
        vm.startPrank(alice);
        t.approve(address(deposits), type(uint256).max);
        uint256 before = t.balanceOf(alice);
        (uint256 c0, uint256 c1) = lens.cost(hook, key.toId(), 1e21);
        (uint256 a0, uint256 a1) =
            deposits.depositAny(hook, key, 1e21, Currency.wrap(address(t)), 1e23, legT0, legT1, alice, _approval());
        vm.stopPrank();
        assertEq(a0, c0, "the deposit did not take what the shares cost");
        assertEq(a1, c1);
        uint256 spent = before - t.balanceOf(alice);
        assertGt(spent, c0 + c1, "the swaps cost less than the amounts bought (impossible at price 1 with a fee)");
        assertLt(spent, 1e23, "the whole budget went");
        assertEq(hook.balanceOf(alice, _sid(key)), 1e21 - hook.MIN_SHARES(), "alice did not get the shares");
        assertEq(_token(currency0).balanceOf(alice), WIDE, "alice's own token0 was touched");
        _nothingStays();
    }

    /// @notice Pay with ETH into the ETH/token pool: the ETH leg needs no swap, the other side is bought with ETH on a
    ///         plain pool; the unspent ETH comes back.
    function test_depositAny_withNativeEth() public {
        (uint256 c0, uint256 c1) = lens.cost(hook, keyN.toId(), 1e21);
        uint256 eth = alice.balance;
        vm.prank(alice);
        (uint256 a0, uint256 a1) = deposits.depositAny{value: 100 ether}(
            hook, keyN, 1e21, Currency.wrap(address(0)), 100 ether, keyN, legN1, alice, _approval()
        );
        assertEq(a0, c0);
        assertEq(a1, c1);
        uint256 spent = eth - alice.balance;
        assertGt(spent, c0, "the ETH leg plus the bought side cost no more than the ETH side alone");
        assertLt(spent, 100 ether, "the whole budget went");
        assertEq(hook.balanceOf(alice, _sid(keyN)), 1e21 - hook.MIN_SHARES());
        _nothingStays();
    }

    /// @notice Any token through Access0x1's own executor: a stand-in executor that swaps on the same plain pools is
    ///         handed the input token and two calls; the outputs are checked against the cost, the shares land, the
    ///         unspent input comes back, and the executor keeps no allowance.
    function test_depositThrough_anyTokenByOurOwnExecutor() public {
        StandInExecutor ex = exec;
        vm.startPrank(alice);
        t.approve(address(deposits), type(uint256).max);
        hook.checkpoint(key);
        (uint256 c0, uint256 c1) = lens.cost(hook, key.toId(), 1e21);
        bytes memory call0 = abi.encodeCall(StandInExecutor.buy, (Currency.wrap(address(t)), legT0, c0));
        bytes memory call1 = abi.encodeCall(StandInExecutor.buy, (Currency.wrap(address(t)), legT1, c1));
        uint256 before = t.balanceOf(alice);
        (uint256 a0, uint256 a1) = deposits.depositThrough(
            hook,
            key,
            1e21,
            Access0x1Deposits.Through(Currency.wrap(address(t)), 1e23, address(ex), call0, call1),
            alice,
            _approval()
        );
        vm.stopPrank();
        assertEq(a0, c0);
        assertEq(a1, c1);
        assertGt(before - t.balanceOf(alice), c0 + c1);
        assertLt(before - t.balanceOf(alice), 1e23);
        assertEq(hook.balanceOf(alice, _sid(key)), 1e21 - hook.MIN_SHARES());
        assertEq(t.allowance(address(deposits), address(ex)), 0, "the executor kept an allowance");
        _nothingStays();
    }

    /// @notice An executor that delivers less than the cost is refused, and nothing is deposited.
    function test_depositThrough_refusesAShortExecutor() public {
        StandInExecutor ex = exec;
        vm.startPrank(alice);
        t.approve(address(deposits), type(uint256).max);
        (uint256 c0, uint256 c1) = lens.cost(hook, key.toId(), 1e21);
        bytes memory call0 = abi.encodeCall(StandInExecutor.buy, (Currency.wrap(address(t)), legT0, c0 - 1));
        bytes memory call1 = abi.encodeCall(StandInExecutor.buy, (Currency.wrap(address(t)), legT1, c1));
        vm.expectRevert(abi.encodeWithSelector(Access0x1Deposits.ShortOutput.selector, currency0, c0 - 1, c0));
        deposits.depositThrough(
            hook,
            key,
            1e21,
            Access0x1Deposits.Through(Currency.wrap(address(t)), 1e23, address(ex), call0, call1),
            alice,
            _approval()
        );
        vm.stopPrank();
    }

    /// @notice A leg that does not hold the input token is refused before anything moves.
    function test_depositAny_refusesALegWithoutTheInputToken() public {
        vm.startPrank(alice);
        t.approve(address(deposits), type(uint256).max);
        vm.expectRevert(abi.encodeWithSelector(Access0x1Deposits.NotALeg.selector, Currency.wrap(address(t))));
        deposits.depositAny(hook, key, 1e21, Currency.wrap(address(t)), 1e23, legN1, legT1, alice, _approval());
        vm.stopPrank();
    }

    /// @notice Shares never go to nobody.
    function test_deposit_refusesNoRecipient() public {
        vm.startPrank(alice);
        _token(currency0).approve(address(deposits), type(uint256).max);
        _token(currency1).approve(address(deposits), type(uint256).max);
        vm.expectRevert(Access0x1Deposits.NoRecipient.selector);
        deposits.deposit(hook, key, 1e21, 1e22, 1e22, address(0), _approval());
        vm.stopPrank();
    }

    /// @notice Over fuzzed share counts and budgets, with fees and idle tokens in the pool: the deposit takes exactly the
    ///         lens's cost, the rest of each budget comes back, and nothing stays.
    function testFuzz_deposit_takesTheCostAndReturnsTheRest(uint256 shares, uint256 extra0, uint256 extra1) public {
        shares = bound(shares, 1, 1e22);
        extra0 = bound(extra0, 0, 1e21);
        extra1 = bound(extra1, 0, 1e21);
        vm.startPrank(alice);
        _token(currency0).approve(address(deposits), type(uint256).max);
        _token(currency1).approve(address(deposits), type(uint256).max);
        deposits.deposit(hook, key, 1e21, 1e22, 1e22, alice, _approval());
        vm.stopPrank();
        _swap(key, true, 1e18);
        _swap(key, false, 1e18);
        hook.checkpoint(key);
        (uint256 c0, uint256 c1) = lens.cost(hook, key.toId(), shares);
        uint256 b0 = _token(currency0).balanceOf(alice);
        uint256 b1 = _token(currency1).balanceOf(alice);
        vm.prank(alice);
        (uint256 a0, uint256 a1) = deposits.deposit(hook, key, shares, c0 + extra0, c1 + extra1, bob, _approval());
        assertEq(a0, c0);
        assertEq(a1, c1);
        assertEq(b0 - _token(currency0).balanceOf(alice), c0, "token0 budget not returned to the wei");
        assertEq(b1 - _token(currency1).balanceOf(alice), c1, "token1 budget not returned to the wei");
        assertEq(hook.balanceOf(bob, _sid(key)), shares);
        _nothingStays();
    }

    // ── The one way in that could take other people's tokens ─────────────────────────────────────────────────────────
    // `depositThrough` once let the caller name the contract it calls and the calldata, and the calls run as this contract,
    // which is the spender of every standing Permit2 allowance and plain approval given to it. Found by Slither's
    // arbitrary-send flag on `_call` (2026-11-06). The attack below passed on that code (Mallory, with no tokens and no
    // allowance, got 1,000 shares and 10,000 tokens of Alice's, and Alice lost 10,062); each now reverts, and each fails
    // again when the old check is put back.

    /// @dev Alice does what the contract is built for: her first deposit leaves a standing Permit2 allowance.
    function _aliceLeavesAStandingAllowance() internal {
        vm.startPrank(alice);
        _token(currency0).approve(address(permit2), type(uint256).max);
        _token(currency1).approve(address(permit2), type(uint256).max);
        vm.stopPrank();
        // Built before the prank: the helper makes calls of its own, and a prank covers only the next call.
        Access0x1Deposits.Funds memory first = _permitAll();
        vm.prank(alice);
        deposits.deposit(hook, key, 1e21, 1e22, 1e22, alice, first);
    }

    function _theft(address swapper, bytes memory call0, bytes memory call1, address mallory) internal {
        vm.prank(mallory);
        deposits.depositThrough(
            hook,
            key,
            1e21,
            Access0x1Deposits.Through(Currency.wrap(address(0)), 0, swapper, call0, call1),
            mallory,
            _approval()
        );
    }

    /// @notice The attack through Permit2: the "swapper" is Permit2 itself and the call moves Alice's tokens here.
    function test_attack_permit2AsTheSwapperIsRefused_AndAliceKeepsEverything() public {
        _aliceLeavesAStandingAllowance();
        address mallory = makeAddr("mallory");
        uint256 a0 = _token(currency0).balanceOf(alice);
        uint256 a1 = _token(currency1).balanceOf(alice);
        bytes memory call0 = abi.encodeWithSignature(
            "transferFrom(address,address,uint160,address)",
            alice,
            address(deposits),
            uint160(6e21),
            Currency.unwrap(currency0)
        );
        bytes memory call1 = abi.encodeWithSignature(
            "transferFrom(address,address,uint160,address)",
            alice,
            address(deposits),
            uint160(6e21),
            Currency.unwrap(currency1)
        );
        vm.expectRevert(abi.encodeWithSelector(Access0x1Deposits.NotTheExecutor.selector, address(permit2)));
        _theft(address(permit2), call0, call1, mallory);
        assertEq(_token(currency0).balanceOf(alice), a0, "Alice lost token0");
        assertEq(_token(currency1).balanceOf(alice), a1, "Alice lost token1");
        assertEq(hook.balanceOf(mallory, _sid(key)), 0, "Mallory got shares");
        _nothingStays();
    }

    /// @notice The same attack through a plain ERC-20 approval Alice left to the deposits contract.
    function test_attack_aTokenAsTheSwapperIsRefused_AndAliceKeepsEverything() public {
        vm.prank(alice);
        _token(currency0).approve(address(deposits), type(uint256).max);
        address mallory = makeAddr("mallory");
        uint256 a0 = _token(currency0).balanceOf(alice);
        bytes memory call0 =
            abi.encodeWithSignature("transferFrom(address,address,uint256)", alice, address(deposits), uint256(6e21));
        vm.expectRevert(abi.encodeWithSelector(Access0x1Deposits.NotTheExecutor.selector, Currency.unwrap(currency0)));
        _theft(Currency.unwrap(currency0), call0, "", mallory);
        assertEq(_token(currency0).balanceOf(alice), a0, "Alice lost token0");
        assertEq(hook.balanceOf(mallory, _sid(key)), 0, "Mallory got shares");
    }

    /// @notice Any address but the executor is refused, including an empty one and the caller's own contract.
    function testFuzz_attack_noAddressButTheExecutorIsAccepted(address swapper) public {
        vm.assume(swapper != address(exec));
        vm.expectRevert(abi.encodeWithSelector(Access0x1Deposits.NotTheExecutor.selector, swapper));
        _theft(swapper, hex"deadbeef", "", makeAddr("mallory"));
    }

    function test_theExecutorIsFixedAtDeployment_AndNeverZero() public {
        assertEq(deposits.executor(), address(exec));
        vm.expectRevert(Access0x1Deposits.AddressZero.selector);
        new Access0x1Deposits(manager, permit2, lens, address(0));
    }
}

/// @dev Stands in for Access0x1's swap executor: pulls the input token from the caller, buys an exact output on a
///      plain pool through the v4 test router, and sends the output to the caller. Any token, any pool.
contract StandInExecutor {
    IPoolManager internal immutable manager;
    PoolSwapTest internal immutable router;

    constructor(IPoolManager m, PoolSwapTest r) {
        manager = m;
        router = r;
    }

    function buy(Currency tokenIn, PoolKey calldata leg, uint256 out) external {
        bool zeroForOne = leg.currency0 == tokenIn;
        Currency tokenOut = zeroForOne ? leg.currency1 : leg.currency0;
        uint256 budget = IERC20(Currency.unwrap(tokenIn)).allowance(msg.sender, address(this));
        uint256 held = IERC20(Currency.unwrap(tokenIn)).balanceOf(msg.sender);
        if (held < budget) budget = held;
        IERC20(Currency.unwrap(tokenIn)).transferFrom(msg.sender, address(this), budget);
        IERC20(Currency.unwrap(tokenIn)).approve(address(router), budget);
        router.swap(
            leg,
            SwapParams(zeroForOne, int256(out), zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1),
            PoolSwapTest.TestSettings(false, false),
            ""
        );
        IERC20(Currency.unwrap(tokenOut))
            .transfer(msg.sender, IERC20(Currency.unwrap(tokenOut)).balanceOf(address(this)));
        IERC20(Currency.unwrap(tokenIn)).transfer(msg.sender, IERC20(Currency.unwrap(tokenIn)).balanceOf(address(this)));
    }
}
