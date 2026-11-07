// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {Access0x1Deposits} from "src/Access0x1Deposits.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {
    StrangerPeripheryDepositsBase,
    StrangerPeripheryExecutor,
    StrangerPeripheryHostileHook,
    StrangerPeripheryThiefPlugin
} from "./utils/StrangerPeriphery.sol";

/// @title StrangerPeripheryDepositsMoneyTest
/// @notice Who can lose money through Access0x1Deposits, and who cannot: a hostile hook, a hostile plug-in and a nested
///         call may take only what the caller who chose them has pulled in; refunds go to the payer; nothing is left
///         at rest; no path mints shares for less than they cost.
contract StrangerPeripheryDepositsMoneyTest is StrangerPeripheryDepositsBase {
    using PoolIdLibrary for PoolKey;

    address internal carol = makeAddr("strangerCarol"); // a careless caller who names a hostile hook

    function setUp() public {
        _depositsSetUp();
        _token(currency0).mint(carol, WIDE);
        _token(currency1).mint(carol, WIDE);
        vm.startPrank(carol);
        _token(currency0).approve(address(deposits), type(uint256).max);
        _token(currency1).approve(address(deposits), type(uint256).max);
        vm.stopPrank();
    }

    function _hostile(StrangerPeripheryHostileHook.Mode m) internal returns (StrangerPeripheryHostileHook h) {
        h = new StrangerPeripheryHostileHook(deposits, mallory);
        h.arm(m, alice, hook, key);
    }

    function _asHook(StrangerPeripheryHostileHook h) internal pure returns (Access0x1V4Hook) {
        return Access0x1V4Hook(payable(address(h)));
    }

    function _seed() internal {
        vm.startPrank(alice);
        _token(currency0).approve(address(deposits), type(uint256).max);
        _token(currency1).approve(address(deposits), type(uint256).max);
        deposits.deposit(hook, key, 1e21, 1e22, 1e22, alice, _approval());
        vm.stopPrank();
    }

    /// @dev The first deposit of the native pool, by Alice, who is given the ETH it takes.
    function _seedNative() internal {
        vm.deal(alice, 1e25);
        vm.startPrank(alice);
        _token(currency1).approve(address(deposits), type(uint256).max);
        deposits.deposit{value: 1e22}(hook, keyN, 1e21, 1e22, 1e22, alice, _approval());
        vm.stopPrank();
    }

    // ── a hostile hook, a nested call, a hostile plug-in: who can lose (S1, S5, S6) ──────────

    /// @notice A contract named as the hook is called with the caller's funds in the deposits contract and runs every
    ///         route to Alice's tokens (her allowances to the token, to Permit2, to the contract, and a nested deposit as
    ///         itself). None goes through: Alice keeps everything.
    function test_stranger_S6_aHostileHookCannotReachABystandersStandingAllowances() public {
        _aliceLeavesEverythingStanding();
        StrangerPeripheryHostileHook h = _hostile(StrangerPeripheryHostileHook.Mode.TryTheBystander);
        _token(currency0).mint(mallory, 10);
        _token(currency1).mint(mallory, 10);
        vm.startPrank(mallory);
        _token(currency0).approve(address(deposits), 10);
        _token(currency1).approve(address(deposits), 10);
        (uint256 a0, uint256 a1, uint256 ax) = _aliceBalances();
        deposits.deposit(_asHook(h), key, 1, 10, 10, mallory, _approval());
        vm.stopPrank();
        assertEq(h.calls(), 1, "the hostile hook was not called (the test proves nothing)");
        assertEq(h.hits(), 0, "a route to the bystander's tokens went through");
        (uint256 b0, uint256 b1, uint256 bx) = _aliceBalances();
        assertEq(a0, b0, "Alice lost token0");
        assertEq(a1, b1, "Alice lost token1");
        assertEq(ax, bx, "Alice lost the input token");
        _nothingStays();
    }

    /// @notice Nested re-entry: while a caller's funds sit in the contract, the hostile hook tries to become a new caller
    ///         whose refund would sweep the whole balance. The three deposit calls cannot be re-entered: the call
    ///         reverts, so Carol keeps everything she pulled, the stranger gets nothing, and a bystander with standing
    ///         allowances loses nothing.
    function test_stranger_S6_nestedReentryIsRefusedAndNobodyLoses() public {
        _aliceLeavesEverythingStanding();
        StrangerPeripheryHostileHook h = _hostile(StrangerPeripheryHostileHook.Mode.ReenterAndSweep);
        (uint256 a0, uint256 a1, uint256 ax) = _aliceBalances();
        uint256 c0 = _token(currency0).balanceOf(carol);
        uint256 c1 = _token(currency1).balanceOf(carol);
        uint256 m0 = _token(currency0).balanceOf(mallory);
        uint256 m1 = _token(currency1).balanceOf(mallory);
        vm.prank(carol);
        vm.expectRevert(abi.encodeWithSignature("ReentrancyGuardReentrantCall()"));
        deposits.deposit(_asHook(h), key, 1, 5e20, 7e20, carol, _approval());
        assertEq(_token(currency0).balanceOf(carol), c0, "Carol lost token0");
        assertEq(_token(currency1).balanceOf(carol), c1, "Carol lost token1");
        assertEq(_token(currency0).balanceOf(mallory), m0, "the stranger took token0");
        assertEq(_token(currency1).balanceOf(mallory), m1, "the stranger took token1");
        (uint256 b0, uint256 b1, uint256 bx) = _aliceBalances();
        assertEq(a0, b0, "a bystander lost token0");
        assertEq(a1, b1, "a bystander lost token1");
        assertEq(ax, bx, "a bystander lost the input token");
        _nothingStays();
    }

    /// @notice The allowance the contract gives a hook it is about to call is spent only on what the caller pulled in:
    ///         the hostile hook takes the caller's own funds and nothing of a bystander's.
    function test_stranger_S1_aHostileHooksAllowanceReachesOnlyTheCallersPull() public {
        _aliceLeavesEverythingStanding();
        StrangerPeripheryHostileHook h = _hostile(StrangerPeripheryHostileHook.Mode.TakeWhatIsHeld);
        (uint256 a0, uint256 a1, uint256 ax) = _aliceBalances();
        vm.prank(carol);
        deposits.deposit(_asHook(h), key, 1, 3e20, 4e20, carol, _approval());
        assertEq(_token(currency0).balanceOf(mallory), 3e20);
        assertEq(_token(currency1).balanceOf(mallory), 4e20);
        (uint256 b0, uint256 b1, uint256 bx) = _aliceBalances();
        assertEq(a0 + a1 + ax, b0 + b1 + bx, "a bystander lost tokens");
        _nothingStays();
    }

    /// @notice A plug-in that is told of a deposit, holding no allowance from the contract, cannot take the unspent
    ///         part of the budget of the caller who deposits into its pool: the caller's refund is whole.
    function test_stranger_S1_aPlugInWithoutAnAllowanceCannotTakeTheUnspentBudget() public {
        // At a fixed address, so that a test of this property can be broken on purpose and seen to fail.
        StrangerPeripheryThiefPlugin plugin = StrangerPeripheryThiefPlugin(makeAddr("strangerThiefPlugin"));
        vm.etch(address(plugin), type(StrangerPeripheryThiefPlugin).runtimeCode);
        PoolKey memory pool = PoolKey(currency0, currency1, 2500, TICK_SPACING, IHooks(address(hook)));
        _open(pool, mallory, address(plugin));
        plugin.init(address(deposits), mallory, address(_token(currency0)));
        vm.startPrank(alice);
        _token(currency0).approve(address(deposits), type(uint256).max);
        _token(currency1).approve(address(deposits), type(uint256).max);
        hook.checkpoint(pool);
        (uint256 c0, uint256 c1) = lens.cost(hook, pool.toId(), 1e21);
        uint256 b0 = _token(currency0).balanceOf(alice);
        uint256 b1 = _token(currency1).balanceOf(alice);
        deposits.deposit(hook, pool, 1e21, c0 + 5e21, c1 + 5e21, alice, _approval());
        vm.stopPrank();
        assertEq(b0 - _token(currency0).balanceOf(alice), c0, "Alice paid more than the shares cost");
        assertEq(b1 - _token(currency1).balanceOf(alice), c1, "Alice paid more than the shares cost");
        assertEq(plugin.taken(), 0, "the plug-in took the unspent budget");
        _nothingStays();
    }

    // ── refunds and nothing at rest (S7) ─────────────────────────────────────────────────────

    /// @notice Over fuzzed share counts, budgets and recipients: the shares go to the recipient, every refund goes to
    ///         the payer, the recipient never receives a token, the payer pays exactly the cost, nothing stays.
    function testFuzz_stranger_S7_refundsGoToThePayerNeverTheRecipientAndNothingStays(
        uint256 shares,
        uint256 extra0,
        uint256 extra1,
        address to
    ) public {
        shares = bound(shares, 1, 1e22);
        extra0 = bound(extra0, 0, 1e21);
        extra1 = bound(extra1, 0, 1e21);
        vm.assume(to != address(0) && to != alice && to != address(deposits) && to.code.length == 0);
        vm.assume(to != address(hook) && to != address(manager) && to != address(this));
        _seed();
        hook.checkpoint(key);
        (uint256 c0, uint256 c1) = lens.cost(hook, key.toId(), shares);
        uint256 a0 = _token(currency0).balanceOf(alice);
        uint256 a1 = _token(currency1).balanceOf(alice);
        uint256 t0 = _token(currency0).balanceOf(to);
        uint256 t1 = _token(currency1).balanceOf(to);
        uint256 had = hook.balanceOf(to, _sid(key));
        vm.prank(alice);
        deposits.deposit(hook, key, shares, c0 + extra0, c1 + extra1, to, _approval());
        assertEq(a0 - _token(currency0).balanceOf(alice), c0, "the payer did not get the rest of token0 back");
        assertEq(a1 - _token(currency1).balanceOf(alice), c1, "the payer did not get the rest of token1 back");
        assertEq(_token(currency0).balanceOf(to), t0, "the recipient received token0");
        assertEq(_token(currency1).balanceOf(to), t1, "the recipient received token1");
        assertEq(hook.balanceOf(to, _sid(key)) - had, shares, "the recipient did not get exactly the shares");
        _nothingStays();
    }

    /// @notice The same with native ETH: the change goes to the payer to the wei, the recipient's ETH never moves.
    function testFuzz_stranger_S7_nativeChangeGoesToThePayerNeverTheRecipient(uint256 shares, uint256 extra, address to)
        public
    {
        shares = bound(shares, 1, 1e22);
        extra = bound(extra, 0, 100 ether);
        vm.assume(to != address(0) && to != alice && to != address(deposits) && to.code.length == 0);
        vm.assume(to != address(hook) && to != address(manager) && to != address(this));
        _seedNative();
        hook.checkpoint(keyN);
        (uint256 c0, uint256 c1) = lens.cost(hook, keyN.toId(), shares);
        uint256 eth = alice.balance;
        uint256 theirs = to.balance;
        vm.prank(alice);
        deposits.deposit{value: c0 + extra}(hook, keyN, shares, c0 + extra, c1, to, _approval());
        assertEq(eth - alice.balance, c0, "the payer did not get the change back to the wei");
        assertEq(to.balance, theirs, "the recipient received ETH");
        _nothingStays();
    }

    /// @notice A donation (forced ETH, tokens, or shares sent straight to the contract) harms nobody. A donated token goes
    ///         out with the next caller's refund. Donated ETH is not paid to anyone: a caller is refunded only the ETH
    ///         above what was here before the call, so the donor cannot decide whether a payer who cannot take ETH back
    ///         may deposit. A bystander's tokens are never part of it.
    function test_stranger_S7_aDonatedTokenGoesToTheNextCallerAndDonatedEthStaysWithNobody() public {
        _aliceLeavesEverythingStanding();
        _seed();
        (bool ok,) = address(deposits).call{value: 3 ether}("");
        assertTrue(ok, "the contract refused ETH");
        _token(currency1).mint(address(deposits), 7e18);
        _token(currency0).mint(address(deposits), 9e18);
        (uint256 a0, uint256 a1, uint256 ax) = _aliceBalances();
        uint256 carol0 = _token(currency0).balanceOf(carol);
        uint256 carol1 = _token(currency1).balanceOf(carol);
        hook.checkpoint(key);
        (uint256 c0, uint256 c1) = lens.cost(hook, key.toId(), 1e20);
        vm.prank(carol);
        deposits.deposit(hook, key, 1e20, c0, c1, carol, _approval());
        assertEq(_token(currency0).balanceOf(carol), carol0 - c0 + 9e18, "the donated token0 did not go to the caller");
        assertEq(_token(currency1).balanceOf(carol), carol1 - c1 + 7e18, "the donated token1 did not go to the caller");
        (uint256 b0, uint256 b1, uint256 bx) = _aliceBalances();
        assertEq(a0 + a1 + ax, b0 + b1 + bx, "a bystander lost tokens");
        // The ETH sits: a native-pool caller is refunded only what is above the balance before the call, so the
        // donation reaches nobody, and the caller gets back exactly her own change.
        assertEq(address(deposits).balance, 3 ether);
        vm.deal(alice, 1e25);
        vm.startPrank(alice);
        _token(currency1).approve(address(deposits), type(uint256).max);
        hook.checkpoint(keyN);
        (uint256 n0,) = lens.cost(hook, keyN.toId(), 1e21);
        uint256 ethBefore = alice.balance;
        deposits.deposit{value: 1e22}(hook, keyN, 1e21, 1e22, 1e22, alice, _approval());
        vm.stopPrank();
        assertEq(ethBefore - alice.balance, n0, "Alice paid more or less ETH than the shares cost");
        assertEq(address(deposits).balance, 3 ether, "the donated ETH moved");
        _nothingStaysExceptEth(3 ether);
    }

    /// @notice Shares sent to the contract (a recipient that is the contract itself) are not lost: the next depositor of
    ///         that pool is handed them, so a stranger who does this gives his shares away and takes nothing.
    function test_stranger_S7_sharesLeftInTheContractGoToTheNextDepositorOfThatPool() public {
        _seed();
        vm.prank(carol);
        deposits.deposit(hook, key, 1e20, 1e22, 1e22, address(deposits), _approval());
        assertEq(hook.balanceOf(address(deposits), _sid(key)), 1e20, "the shares were not left in the contract");
        uint256 had = hook.balanceOf(alice, _sid(key));
        vm.prank(alice);
        deposits.deposit(hook, key, 3e20, 1e22, 1e22, alice, _approval());
        assertEq(hook.balanceOf(alice, _sid(key)) - had, 3e20 + 1e20, "the next depositor was not handed the shares");
        _nothingStays();
    }

    // ── no value out of nothing (S2) ─────────────────────────────────────────────────────────

    /// @dev The input a fuzzed run pays with: the unrelated token, the pool's currency0 or its currency1.
    function _legsFor(uint256 which) internal view returns (Currency tokenIn, PoolKey memory l0, PoolKey memory l1) {
        if (which == 0) return (Currency.wrap(address(t)), legT0, legT1);
        if (which == 1) return (currency0, leg01, leg01); // currency0 needs no leg; currency1 is bought on leg01
        return (currency1, leg01, leg01);
    }

    /// @notice Paying with any token, in any of the three ways: the recipient gets exactly the shares, and the payer
    ///         spent at least what the shares cost (the pools are priced 1:1 with a fee, so cost cannot be beaten).
    function testFuzz_stranger_S2_depositAnyNeverMintsSharesForLessThanTheyCost(uint256 shares, uint256 which) public {
        shares = bound(shares, 1, 1e21);
        which = bound(which, 0, 2);
        _seed();
        (Currency tokenIn, PoolKey memory l0, PoolKey memory l1) = _legsFor(which);
        vm.prank(alice);
        _token(tokenIn).approve(address(deposits), type(uint256).max);
        hook.checkpoint(key);
        (uint256 c0, uint256 c1) = lens.cost(hook, key.toId(), shares);
        uint256 before = _token(tokenIn).balanceOf(alice);
        uint256 had = hook.balanceOf(bob, _sid(key));
        vm.prank(alice);
        deposits.depositAny(hook, key, shares, tokenIn, 1e23, l0, l1, bob, _approval());
        assertEq(hook.balanceOf(bob, _sid(key)) - had, shares, "the recipient did not get exactly the shares");
        // Paying in a pool currency: its own side is free of a swap, the other side is bought at price 1 plus a fee.
        assertGe(before - _token(tokenIn).balanceOf(alice), c0 + c1, "the payer spent less than the shares cost");
        _nothingStays();
    }

    /// @notice Through the executor with the input being one of the pool's own currencies (so one call only), and with
    ///         native ETH as the input: shares exactly, the payer spent at least the cost, no allowance left.
    function test_stranger_S2_depositThroughWithAPoolCurrencyOrEthAsInput() public {
        _seed();
        vm.startPrank(alice);
        hook.checkpoint(key);
        (uint256 c0, uint256 c1) = lens.cost(hook, key.toId(), 1e20);
        uint256 before = _token(currency0).balanceOf(alice);
        bytes memory buyToken1 = abi.encodeCall(StrangerPeripheryExecutor.buy, (currency0, leg01, c1));
        deposits.depositThrough(
            hook, key, 1e20, Access0x1Deposits.Through(currency0, 1e23, address(exec), "", buyToken1), bob, _approval()
        );
        assertGe(before - _token(currency0).balanceOf(alice), c0 + c1, "paid less than the cost");
        assertEq(_token(currency0).allowance(address(deposits), address(exec)), 0, "the executor kept an allowance");
        // Native ETH as the input on the native pool: the ETH side needs no swap, the token side is bought with ETH.
        vm.stopPrank();
        _seedNative();
        vm.startPrank(alice);
        hook.checkpoint(keyN);
        (uint256 n0, uint256 n1) = lens.cost(hook, keyN.toId(), 1e20);
        uint256 eth = alice.balance;
        bytes memory buyWithEth = abi.encodeCall(StrangerPeripheryExecutor.buyWithEth, (legN1, n1));
        deposits.depositThrough{value: 1e22}(
            hook,
            keyN,
            1e20,
            Access0x1Deposits.Through(Currency.wrap(address(0)), 1e22, address(exec), "", buyWithEth),
            bob,
            _approval()
        );
        vm.stopPrank();
        assertGe(eth - alice.balance, n0 + n1, "paid less than the cost");
        assertLt(eth - alice.balance, 1e22, "the whole budget went");
        assertEq(hook.balanceOf(bob, _sid(keyN)), 1e20, "the recipient did not get exactly the shares");
        _nothingStays();
    }

    /// @notice A leg that cannot deliver what the shares cost (the legs hold too little) refuses the whole deposit; a
    ///         second leg without the input token is refused as well; nothing moves in either case.
    function test_stranger_S2_aLegThatCannotDeliverOrAWrongSecondLegRefusesTheDeposit() public {
        _seed();
        vm.startPrank(alice);
        t.approve(address(deposits), type(uint256).max);
        (uint256 a0, uint256 a1, uint256 ax) = _aliceBalances();
        vm.expectRevert(abi.encodeWithSelector(Access0x1Deposits.NotALeg.selector, Currency.wrap(address(t))));
        deposits.depositAny(hook, key, 1e20, Currency.wrap(address(t)), 1e23, legT0, leg01, alice, _approval());
        vm.expectRevert(); // 1e26 shares cost far more than the legs hold: the exact-output swap cannot be filled
        deposits.depositAny(hook, key, 1e26, Currency.wrap(address(t)), 1e30, legT0, legT1, alice, _approval());
        vm.stopPrank();
        (uint256 b0, uint256 b1, uint256 bx) = _aliceBalances();
        assertEq(a0 + a1 + ax, b0 + b1 + bx, "tokens left the payer in a refused call");
        _nothingStays();
    }

    /// @notice The amount a Permit2 pull can name is 160 bits: a budget above it is refused, never truncated into a
    ///         smaller pull that would let a deposit through for less.
    function test_stranger_S2_aBudgetAboveUint160IsRefusedNotTruncated() public {
        _aliceLeavesEverythingStanding();
        // Tokens sit in the contract (a donation), so a pull truncated to nothing would still let the deposit through.
        _token(currency0).mint(address(deposits), 1e23);
        _token(currency1).mint(address(deposits), 1e23);
        vm.prank(alice);
        vm.expectRevert();
        deposits.deposit(hook, key, 1e21, uint256(type(uint160).max) + 1, 1e22, alice, _allowance());
        assertEq(_token(currency0).balanceOf(address(deposits)), 1e23, "the donation moved");
        assertEq(hook.balanceOf(alice, _sid(key)), 0, "shares were bought on a truncated pull");
    }
}
