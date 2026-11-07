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
import {IAccess0x1Plugin} from "src/IAccess0x1Plugin.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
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
        _openWith(k, address(0));
    }

    function _openWith(PoolKey memory k, address plugin) internal {
        Access0x1V4Hook.Rules memory r;
        r.curator = curator;
        r.plugin = plugin;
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

    // ── A pool's plug-in runs while this contract still holds the payer's change ─────────────────────────────────────
    // The pool's curator chooses the plug-in, and the hook runs it (exactly 100,000 gas, after the deposit) inside
    // `_buy`, while `deposit` has pulled the payer's whole budget and not yet refunded the part the shares did not cost.
    // Two ways a hostile plug-in takes that change: it re-enters this contract naming itself as the hook, and the refund
    // sweeps the whole balance to it; or it pulls with a standing approval that an earlier call left to an address the
    // caller named as the hook. Each is refused now, and each of these tests was red on the code before.

    /// @dev A pool of the same two tokens whose plug-in is `plugin`, and the plug-in aimed at it.
    function _poolWithPlugin(SweepingPlugin plugin, SweepingPlugin.Mode mode) internal returns (PoolKey memory kp) {
        kp = PoolKey(currency0, currency1, FEE + 1, TICK_SPACING, IHooks(address(hook)));
        _openWith(kp, address(plugin));
        // One wei of each token already there: its own balance slot is non-zero, so its attempt costs little gas.
        _token(currency0).mint(address(plugin), 1);
        _token(currency1).mint(address(plugin), 1);
        plugin.aim(kp, mode);
    }

    /// @dev Alice deposits through this contract into `kp` with a budget twice the cost, and must pay only the cost.
    function _aliceDepositsWithChange(PoolKey memory kp) internal {
        vm.startPrank(alice);
        _token(currency0).approve(address(deposits), type(uint256).max);
        _token(currency1).approve(address(deposits), type(uint256).max);
        vm.stopPrank();
        (uint256 c0, uint256 c1) = lens.cost(hook, kp.toId(), 1e21);
        uint256 b0 = _token(currency0).balanceOf(alice);
        uint256 b1 = _token(currency1).balanceOf(alice);
        vm.prank(alice);
        (uint256 a0, uint256 a1) = deposits.deposit(hook, kp, 1e21, 2 * c0, 2 * c1, alice, _approval());
        assertEq(
            b0 - _token(currency0).balanceOf(alice), a0, "alice paid more than the pool took: her change was swept"
        );
        assertEq(
            b1 - _token(currency1).balanceOf(alice), a1, "alice paid more than the pool took: her change was swept"
        );
    }

    /// @notice The plug-in re-enters `deposit` as itself, naming itself the hook, with nothing to buy: the refund must not
    ///         hand it the payer's change. Refused with the guard's own error.
    function test_attack_aPluginReentersDeposit_AndTheChangeIsStillTheirs() public {
        SweepingPlugin plugin = new SweepingPlugin(deposits);
        PoolKey memory kp = _poolWithPlugin(plugin, SweepingPlugin.Mode.ReenterDeposit);
        _aliceDepositsWithChange(kp);
        assertEq(
            uint8(plugin.mode()), uint8(SweepingPlugin.Mode.Idle), "the plug-in was never told: nothing was proved"
        );
        assertEq(
            plugin.failure(),
            ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector,
            "not refused as a re-entry"
        );
        assertEq(_token(currency0).balanceOf(address(plugin)), 1, "the plug-in took token0 that was not its own");
        assertEq(_token(currency1).balanceOf(address(plugin)), 1, "the plug-in took token1 that was not its own");
        _nothingStays();
    }

    /// @notice The same through `depositAny`: refused before anything else runs.
    function test_attack_aPluginReentersDepositAny_IsRefused() public {
        SweepingPlugin plugin = new SweepingPlugin(deposits);
        PoolKey memory kp = _poolWithPlugin(plugin, SweepingPlugin.Mode.ReenterDepositAny);
        _aliceDepositsWithChange(kp);
        assertEq(
            uint8(plugin.mode()), uint8(SweepingPlugin.Mode.Idle), "the plug-in was never told: nothing was proved"
        );
        assertEq(
            plugin.failure(),
            ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector,
            "not refused as a re-entry"
        );
        _nothingStays();
    }

    /// @notice The same through `depositThrough`: refused before anything else runs.
    function test_attack_aPluginReentersDepositThrough_IsRefused() public {
        SweepingPlugin plugin = new SweepingPlugin(deposits);
        PoolKey memory kp = _poolWithPlugin(plugin, SweepingPlugin.Mode.ReenterDepositThrough);
        _aliceDepositsWithChange(kp);
        assertEq(
            uint8(plugin.mode()), uint8(SweepingPlugin.Mode.Idle), "the plug-in was never told: nothing was proved"
        );
        assertEq(
            plugin.failure(),
            ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector,
            "not refused as a re-entry"
        );
        _nothingStays();
    }

    /// @notice Naming an address as the hook must leave it nothing: a standing approval to it would let it pull whatever
    ///         this contract holds in a later caller's call.
    function test_attack_namingAnAddressAsTheHook_LeavesItNoStandingApproval() public {
        SweepingPlugin plugin = new SweepingPlugin(deposits);
        PoolKey memory kp = _poolWithPlugin(plugin, SweepingPlugin.Mode.Idle);
        address mallory = makeAddr("mallory");
        _token(currency0).mint(mallory, 1);
        _token(currency1).mint(mallory, 1);
        vm.startPrank(mallory);
        _token(currency0).approve(address(deposits), type(uint256).max);
        _token(currency1).approve(address(deposits), type(uint256).max);
        deposits.deposit(Access0x1V4Hook(payable(address(plugin))), kp, 0, 1, 1, mallory, _approval());
        vm.stopPrank();
        assertEq(
            _token(currency0).allowance(address(deposits), address(plugin)), 0, "a standing approval of token0 was left"
        );
        assertEq(
            _token(currency1).allowance(address(deposits), address(plugin)), 0, "a standing approval of token1 was left"
        );
        _nothingStays();
    }

    /// @notice The whole attack on one that was named the hook earlier: the budget it was named with (a flash loan is
    ///         enough to name a large one, and is paid back in the same call) would stay approved, and the plug-in pulls
    ///         the payer's change with it from inside the hook's call. Nothing is there to pull with.
    function test_attack_aPluginPullsWithAnEarlierApproval_AndTheChangeIsStillTheirs() public {
        SweepingPlugin plugin = new SweepingPlugin(deposits);
        PoolKey memory kp = _poolWithPlugin(plugin, SweepingPlugin.Mode.Idle);
        address mallory = makeAddr("mallory");
        _token(currency0).mint(mallory, WIDE);
        _token(currency1).mint(mallory, WIDE);
        vm.startPrank(mallory);
        _token(currency0).approve(address(deposits), type(uint256).max);
        _token(currency1).approve(address(deposits), type(uint256).max);
        deposits.deposit(Access0x1V4Hook(payable(address(plugin))), kp, 0, WIDE, WIDE, mallory, _approval());
        vm.stopPrank();
        assertEq(_token(currency0).balanceOf(mallory), WIDE, "the named budget was not handed back");
        plugin.aim(kp, SweepingPlugin.Mode.PullWithApproval);
        _aliceDepositsWithChange(kp);
        assertEq(
            uint8(plugin.mode()), uint8(SweepingPlugin.Mode.Idle), "the plug-in was never told: nothing was proved"
        );
        assertEq(_token(currency0).balanceOf(address(plugin)), 1, "the plug-in pulled token0 that was not its own");
        assertEq(_token(currency1).balanceOf(address(plugin)), 1, "the plug-in pulled token1 that was not its own");
        _nothingStays();
    }

    // ── Two ways a stranger could make an honest deposit revert ────────────────────────────────────────────────────

    /// @notice A stranger who sees the signed permit and submits it to Permit2 first spends its nonce. The depositor's own
    ///         call must still go through: the allowance the permit sets is already there.
    function test_deposit_aStrangerWhoSubmitsThePermitFirst_DoesNotBlockTheDeposit() public {
        vm.startPrank(alice);
        _token(currency0).approve(address(permit2), type(uint256).max);
        _token(currency1).approve(address(permit2), type(uint256).max);
        vm.stopPrank();
        Access0x1Deposits.Funds memory f = _permitAll();
        vm.prank(bob);
        permit2.permit(alice, f.permit, f.signature);
        vm.prank(alice);
        deposits.deposit(hook, key, 1e21, 1e22, 1e22, alice, f);
        assertEq(hook.balanceOf(alice, _sid(key)), 1e21 - hook.MIN_SHARES(), "the deposit did not go through");
        _nothingStays();
    }

    /// @notice The other side of the same line: a permit that is not valid and an allowance that is not there still
    ///         cannot pay. The pull refuses, so nothing is deposited for free.
    function test_deposit_aPermitThatCannotPay_StillRefuses() public {
        vm.startPrank(alice);
        _token(currency0).approve(address(permit2), type(uint256).max);
        _token(currency1).approve(address(permit2), type(uint256).max);
        vm.stopPrank();
        Access0x1Deposits.Funds memory f = _permitAll();
        f.signature = hex"deadbeef";
        vm.expectRevert(abi.encodeWithSelector(IAllowanceTransfer.AllowanceExpired.selector, uint256(0)));
        vm.prank(alice);
        deposits.deposit(hook, key, 1e21, 1e22, 1e22, alice, f);
        assertEq(hook.balanceOf(alice, _sid(key)), 0, "shares were minted for nothing");
    }

    /// @notice One wei sent here by a stranger must not decide whether a contract that cannot take ETH back may deposit
    ///         into a native pool, paying exactly the cost: the refund is what the call itself brought, never a donation.
    function test_deposit_aStrayWeiNeverBlocksANativeDepositByAContractThatCannotTakeEthBack() public {
        (bool ok,) = address(deposits).call{value: 1}("");
        assertTrue(ok, "the contract refused a plain transfer");
        hook.checkpoint(keyN);
        (uint256 c0, uint256 c1) = lens.cost(hook, keyN.toId(), 1e21);
        PayerWithoutReceive payer = new PayerWithoutReceive();
        _token(currency1).mint(address(payer), c1);
        vm.deal(address(payer), c0);
        payer.pay(deposits, hook, keyN, 1e21, c0, c1);
        assertGt(hook.balanceOf(address(payer), _sid(keyN)), 0, "the deposit did not go through");
        assertEq(address(deposits).balance, 1, "the stray wei moved");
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

/// @dev A pool's plug-in written by the pool's curator, and a stand-in for the "hook" a caller may name. The hook tells the
///      plug-in what a provider did, after it, with 100,000 gas. Armed, it uses that call to go after the payer's change
///      that the deposits contract is holding at that moment.
contract SweepingPlugin is IAccess0x1Plugin {
    enum Mode {
        Idle,
        ReenterDeposit,
        ReenterDepositAny,
        ReenterDepositThrough,
        PullWithApproval
    }

    Access0x1Deposits internal immutable deposits;
    PoolKey internal key;
    Mode public mode;
    bytes4 public failure; // the first four bytes of what the attempt reverted with; zero when it went through

    constructor(Access0x1Deposits d) {
        deposits = d;
    }

    function aim(PoolKey calldata k, Mode m) external {
        key = k;
        mode = m;
        failure = bytes4(0);
    }

    function onDeposit(PoolId, address, uint256, uint256, uint256) external {
        Mode m = mode;
        if (m == Mode.Idle) return;
        mode = Mode.Idle;
        Access0x1Deposits.Funds memory funds; // a plain approval: nothing to pull, nothing to sign
        Access0x1V4Hook me = Access0x1V4Hook(payable(address(this)));
        if (m == Mode.ReenterDeposit) {
            try deposits.deposit(me, key, 0, 0, 0, address(this), funds) {}
            catch (bytes memory r) {
                failure = bytes4(r);
            }
        } else if (m == Mode.ReenterDepositAny) {
            try deposits.depositAny(me, key, 0, key.currency0, 0, key, key, address(this), funds) {}
            catch (bytes memory r) {
                failure = bytes4(r);
            }
        } else if (m == Mode.ReenterDepositThrough) {
            Access0x1Deposits.Through memory via = Access0x1Deposits.Through(key.currency0, 0, address(this), "", "");
            try deposits.depositThrough(me, key, 0, via, address(this), funds) {}
            catch (bytes memory r) {
                failure = bytes4(r);
            }
        } else {
            IERC20 t0 = IERC20(Currency.unwrap(key.currency0));
            IERC20 t1 = IERC20(Currency.unwrap(key.currency1));
            try t0.transferFrom(address(deposits), address(this), t0.balanceOf(address(deposits))) {}
            catch (bytes memory r) {
                failure = bytes4(r);
            }
            try t1.transferFrom(address(deposits), address(this), t1.balanceOf(address(deposits))) {}
            catch (bytes memory r) {
                failure = bytes4(r);
            }
        }
    }

    function onWithdraw(PoolId, address, uint256, uint256, uint256) external {}
    function onMigrate(PoolId, PoolId, address, uint256, uint256) external {}
    function onTransfer(PoolId, address, address, uint256) external {}

    // What the deposits contract calls on the address it is told is the hook.
    function deposit(PoolKey calldata, uint256, uint256, uint256) external payable returns (uint256, uint256) {
        return (0, 0);
    }

    function transfer(address, uint256, uint256) external pure returns (bool) {
        return true;
    }

    function balanceOf(address, uint256) external pure returns (uint256) {
        return 0;
    }
}

/// @dev A smart account that can pay ETH and has no way to take any back: it sends exactly the cost.
contract PayerWithoutReceive {
    function pay(Access0x1Deposits d, Access0x1V4Hook h, PoolKey calldata k, uint256 shares, uint256 eth, uint256 max1)
        external
    {
        MockERC20(Currency.unwrap(k.currency1)).approve(address(d), type(uint256).max);
        Access0x1Deposits.Funds memory f; // a plain approval
        d.deposit{value: eth}(h, k, shares, eth, max1, address(this), f);
    }
}
