// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {StrangerHookLpBase, StrangerHookLpToken} from "test/utils/StrangerHookLp.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {ERC6909} from "@openzeppelin/contracts/token/ERC6909/ERC6909.sol";
import {PoolDonateTest} from "@uniswap/v4-core/src/test/PoolDonateTest.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";

/// @notice A stranger against the providers' money: deposit and withdraw. Mints, rounding, first-depositor inflation
///         and donations, dust loops, caller-chosen keys and recipients, the minimum amounts. Runs in both modes.
abstract contract StrangerHookLpEntrySuite is StrangerHookLpBase {
    using CurrencyLibrary for Currency;

    PoolDonateTest internal donor;

    function setUp() public virtual override {
        super.setUp();
        _dep(key, alice, SHARES);
        _dep(key, bob, SHARES);
        donor = new PoolDonateTest(manager);
        _t0().approve(address(donor), type(uint256).max);
        _t1().approve(address(donor), type(uint256).max);
        _t0().approve(address(hook), type(uint256).max);
        _t1().approve(address(hook), type(uint256).max);
    }

    // ── who pays and who is paid (S1, S5) ────────────────────────────────────────────────────

    /// @notice A deposit is paid by the caller and nobody else, even when the caller's origin is a victim who has
    ///         approved the hook: a stranger with no tokens cannot buy shares with a victim's approval, and one with
    ///         tokens that is called by a victim's transaction spends only its own.
    function test_stranger_S1_depositIsPaidByTheCallerNeverByAnApprovedVictim() public {
        // A stranger with nothing to pay with: the victim's standing approval to the hook buys her nothing.
        address broke = makeAddr("broke");
        (uint256 v0, uint256 v1) = _tok(alice);
        vm.prank(broke);
        vm.expectRevert();
        hook.deposit(key, SHARES, type(uint256).max, type(uint256).max);
        // The same, with the victim as the transaction's origin.
        vm.prank(broke, alice);
        vm.expectRevert();
        hook.deposit(key, SHARES, type(uint256).max, type(uint256).max);
        (uint256 w0, uint256 w1) = _tok(alice);
        assertEq(w0, v0, "a stranger spent alice's token0");
        assertEq(w1, v1, "a stranger spent alice's token1");

        // A funded stranger called through a victim's transaction pays from her own wallet and gets the shares.
        uint256 aliceShares = _shares(key, alice);
        (uint256 m0, uint256 m1) = _tok(mallory);
        vm.prank(mallory, alice);
        (uint256 a0, uint256 a1) = hook.deposit(key, SHARES, type(uint256).max, type(uint256).max);
        (uint256 n0, uint256 n1) = _tok(mallory);
        assertEq(m0 - n0, a0, "the stranger did not pay what the deposit took");
        assertEq(m1 - n1, a1);
        (w0, w1) = _tok(alice);
        assertEq(w0, v0, "alice paid for a stranger's deposit");
        assertEq(w1, v1);
        assertEq(_shares(key, alice), aliceShares, "alice's shares changed");
        assertEq(_shares(key, mallory), SHARES, "the shares did not go to the caller");
    }

    /// @notice A withdrawal burns the caller's shares and nobody else's: a stranger holding none cannot exit with
    ///         anyone's, not even when a victim's transaction is the origin, and one that has shares and names a
    ///         victim as the recipient only gives the victim a gift.
    function test_stranger_S1_withdrawBurnsTheCallersSharesOnly() public {
        uint256 held = _shares(key, alice);
        (uint256 a0, uint256 a1) = _tok(alice);
        vm.prank(mallory);
        vm.expectRevert(abi.encodeWithSelector(ERC6909.ERC6909InsufficientBalance.selector, mallory, 0, 1, _sid(key)));
        hook.withdraw(key, 1, 0, 0, mallory);
        vm.prank(mallory, alice);
        vm.expectRevert();
        hook.withdraw(key, held, 0, 0, mallory);
        assertEq(_shares(key, alice), held, "a stranger burned alice's shares");

        // With her own shares, naming alice as the recipient: alice is paid, mallory's shares go, alice's stay.
        _dep(key, mallory, SHARES);
        uint256 mine = _shares(key, mallory);
        vm.prank(mallory);
        (uint256 o0, uint256 o1) = hook.withdraw(key, mine, 0, 0, alice);
        (uint256 b0, uint256 b1) = _tok(alice);
        assertEq(b0 - a0, o0, "the recipient was not paid what the exit paid");
        assertEq(b1 - a1, o1);
        assertEq(_shares(key, mallory), 0);
        assertEq(_shares(key, alice), held, "alice's shares changed");
    }

    /// @notice A key the caller makes up (an unopened pool, another hook, a hostile token) is refused before any token
    ///         is touched: nothing is pulled, nothing is called, nothing moves.
    function test_stranger_S5_aMadeUpKeyIsRefusedBeforeAnyTokenIsTouched() public {
        StrangerHookLpToken evil = new StrangerHookLpToken("Evil", "EVIL");
        evil.mint(mallory, FUNDS);
        vm.prank(mallory);
        evil.approve(address(hook), type(uint256).max);
        (Currency lo, Currency hi) = address(evil) < Currency.unwrap(currency1)
            ? (Currency.wrap(address(evil)), currency1)
            : (currency1, Currency.wrap(address(evil)));
        PoolKey memory fake =
            PoolKey({currency0: lo, currency1: hi, fee: FEE, tickSpacing: TICK_SPACING, hooks: IHooks(address(hook))});
        PoolKey memory elsewhere = _keyOf(currency0, FEE);
        elsewhere.hooks = IHooks(address(manager));

        vm.startPrank(mallory);
        vm.expectRevert(Access0x1V4Hook.UnknownPool.selector);
        hook.deposit(fake, SHARES, type(uint256).max, type(uint256).max);
        vm.expectRevert(Access0x1V4Hook.UnknownPool.selector);
        hook.withdraw(fake, 1, 0, 0, mallory);
        vm.expectRevert(Access0x1V4Hook.UnknownPool.selector);
        hook.deposit(elsewhere, SHARES, type(uint256).max, type(uint256).max);
        // The same pair as an open pool but a fee no one opened.
        PoolKey memory unopened = _keyOf(currency0, 777);
        vm.expectRevert(Access0x1V4Hook.UnknownPool.selector);
        hook.deposit(unopened, SHARES, type(uint256).max, type(uint256).max);
        vm.stopPrank();
        assertEq(evil.calls(), 0, "a made-up pool reached the hostile token");
        assertEq(evil.balanceOf(mallory), FUNDS);
    }

    // ── the first deposit and the locked shares (S2, S10) ────────────────────────────────────

    /// @notice The first deposit of every pool locks MIN_SHARES for ever and cannot be 1,000 shares or fewer.
    function test_stranger_S10_firstDepositLocksAndRefusesTooFew() public {
        PoolKey memory fresh = _keyOf(currency0, 100);
        _open(fresh, mallory);
        uint256 locked = hook.MIN_SHARES();
        vm.startPrank(mallory);
        vm.expectRevert(Access0x1V4Hook.TooFewShares.selector);
        hook.deposit(fresh, 0, type(uint256).max, type(uint256).max);
        vm.expectRevert(Access0x1V4Hook.TooFewShares.selector);
        hook.deposit(fresh, locked, type(uint256).max, type(uint256).max);
        vm.expectRevert(); // an empty pool has nothing to leave with
        hook.withdraw(fresh, 1, 0, 0, mallory);
        hook.deposit(fresh, locked + 1, type(uint256).max, type(uint256).max);
        vm.stopPrank();
        assertEq(hook.balanceOf(DEAD, _sid(fresh)), locked);
        assertEq(_shares(fresh, mallory), 1);
        // Her one share is all she can take out; the locked ones answer to no one.
        vm.prank(mallory);
        vm.expectRevert();
        hook.withdraw(fresh, 2, 0, 0, mallory);
        vm.prank(mallory);
        vm.expectRevert();
        hook.transferFrom(DEAD, mallory, _sid(fresh), 1);
    }

    PoolKey internal _fresh;

    /// @dev The attacker is this contract. Four ways to push value into a pool that nobody asked for.
    function _donate(uint256 channel, uint256 d0, uint256 d1) internal {
        if (channel == 0) {
            // Tokens sent straight to the hook.
            _t0().transfer(address(hook), d0);
            _t1().transfer(address(hook), d1);
        } else if (channel == 1) {
            // Tokens sent straight to the PoolManager.
            _t0().transfer(address(manager), d0);
            _t1().transfer(address(manager), d1);
        } else if (channel == 2) {
            // v4's own donate to the pool's in-range liquidity.
            donor.donate(_fresh, d0, d1, "");
        } else {
            _claimsToTheHook(d0 % 1e12 + 1e6);
        }
    }

    /// @dev ERC-6909 claims on the PoolManager minted to the hook: a swap that takes claims, then a transfer.
    function _claimsToTheHook(uint256 amount) internal {
        PoolSwapTest.TestSettings memory st = PoolSwapTest.TestSettings({takeClaims: true, settleUsingBurn: false});
        swapRouter.swap(
            key,
            SwapParams({
                zeroForOne: true,
                // forge-lint: disable-next-line(unsafe-typecast)
                amountSpecified: -int256(amount),
                sqrtPriceLimitX96: MIN_PRICE_LIMIT
            }),
            st,
            ""
        );
        manager.transfer(address(hook), currency1.toId(), manager.balanceOf(address(this), currency1.toId()));
        manager.transfer(address(hook), currency0.toId(), manager.balanceOf(address(this), currency0.toId()));
    }

    /// @notice The first-depositor inflation attack: the attacker holds the pool's first shares (as few as the locked
    ///         amount allows), donates tokens by every route there is, and waits for a victim. The victim must get what
    ///         the deposit is worth (less rounding of a few units), and the attacker must end with no more than she
    ///         put in, donation included.
    function testFuzz_stranger_S10_firstDepositorDonationNeverProfitsAtALaterDepositorsCost(
        uint256 channel,
        uint256 d0,
        uint256 d1,
        uint256 victimShares
    ) public {
        channel = bound(channel, 0, 3);
        d0 = bound(d0, 1, 1e24);
        d1 = bound(d1, 1, 1e24);
        victimShares = bound(victimShares, 1, 1e24);
        _fresh = _keyOf(currency0, 100);
        // The pool charges no performance fee, so that this test measures the donation routes alone. What a tiny first
        // deposit does to the fee is a separate property, kept as test/findings/HookLp-01.t.sol.txt.
        Access0x1V4Hook.Rules memory r = _rules(mallory);
        r.feeBps = 0;
        vm.prank(mallory);
        hook.openPool(_fresh, r, _bounds());
        (uint256 s0, uint256 s1) = _tok(address(this));

        hook.deposit(_fresh, hook.MIN_SHARES() + 1, type(uint256).max, type(uint256).max);
        _donate(channel, d0, d1);

        // The inflated price per share may put a deposit beyond what the victim holds: then it simply reverts and the
        // victim loses nothing. If it lands, the victim must be able to take out what it paid, less rounding.
        (uint256 w0, uint256 w1) = _tok(bob);
        vm.prank(bob);
        try hook.deposit(_fresh, victimShares, type(uint256).max, type(uint256).max) returns (uint256 v0, uint256 v1) {
            (uint256 r0, uint256 r1) = _redeem(_fresh, bob);
            assertGe(r0 + 3, v0, "the victim lost token0 to the first depositor");
            assertGe(r1 + 3, v1, "the victim lost token1 to the first depositor");
        } catch {
            (uint256 x0, uint256 x1) = _tok(bob);
            assertEq(x0 + x1, w0 + w1, "a refused deposit still took the victim's tokens");
        }

        hook.withdraw(_fresh, _shares(_fresh, address(this)), 0, 0, address(this));
        (uint256 e0, uint256 e1) = _tok(address(this));
        assertLe(e0, s0, "the first depositor made token0");
        assertLe(e1, s1, "the first depositor made token1");
    }

    // ── what a deposit mints is what it paid for (S2, S10) ───────────────────────────────────

    /// @notice Buying shares and selling them back at once never returns more than was paid, in either token, for any
    ///         size from one unit upward and after the pool has earned fees; nobody else's redeemable amount falls by
    ///         more than rounding.
    function testFuzz_stranger_S10_roundTripNeverReturnsMore(uint256 shares, uint256 churn) public {
        shares = bound(shares, 1, 1e24);
        churn = bound(churn, 0, 4);
        for (uint256 i; i < churn; i++) {
            _swap(key, true, 1e17);
            _swap(key, false, 1e17);
        }
        (uint256 a0, uint256 a1) = _redeem(key, alice);
        (uint256 m0, uint256 m1) = _tok(mallory);
        vm.prank(mallory);
        (uint256 p0, uint256 p1) = hook.deposit(key, shares, type(uint256).max, type(uint256).max);
        vm.prank(mallory);
        (uint256 o0, uint256 o1) = hook.withdraw(key, shares, 0, 0, mallory);
        (uint256 n0, uint256 n1) = _tok(mallory);
        assertLe(o0, p0, "token0 out is more than in");
        assertLe(o1, p1, "token1 out is more than in");
        assertLe(n0, m0, "the stranger's token0 grew");
        assertLe(n1, m1, "the stranger's token1 grew");
        (uint256 b0, uint256 b1) = _redeem(key, alice);
        assertGe(b0 + 1, a0, "alice lost token0 to a round trip");
        assertGe(b1 + 1, a1, "alice lost token1 to a round trip");
    }

    /// @notice Dust loops: a pile of deposits of one to a million shares redeemed at once, and the same dust bought
    ///         and sold one at a time, gain nothing and cost the other providers nothing.
    function testFuzz_stranger_S10_dustLoopsGainNothing(uint256 seed) public {
        (uint256 a0, uint256 a1) = _redeem(key, alice);
        (uint256 m0, uint256 m1) = _tok(mallory);
        for (uint256 i; i < 3; i++) {
            seed = uint256(keccak256(abi.encode(seed, i)));
            _dep(key, mallory, (seed % 1e6) + 1);
        }
        _wd(key, mallory, _shares(key, mallory));
        for (uint256 i; i < 2; i++) {
            seed = uint256(keccak256(abi.encode(seed, i)));
            uint256 dust = (seed % 1e6) + 1;
            _dep(key, mallory, dust);
            _wd(key, mallory, dust);
        }
        (uint256 n0, uint256 n1) = _tok(mallory);
        assertLe(n0, m0, "dust loops made token0");
        assertLe(n1, m1, "dust loops made token1");
        (uint256 b0, uint256 b1) = _redeem(key, alice);
        assertGe(b0 + 1, a0, "dust loops cost alice token0");
        assertGe(b1 + 1, a1, "dust loops cost alice token1");
    }

    /// @notice Zero shares in or out change no balance, no supply and nobody's redeemable amount.
    function test_stranger_S2_zeroSharesMoveNothing() public {
        uint256 supply = hook.totalSupply(_sid(key));
        (uint256 m0, uint256 m1) = _tok(mallory);
        vm.startPrank(mallory);
        (uint256 p0, uint256 p1) = hook.deposit(key, 0, type(uint256).max, type(uint256).max);
        (uint256 o0, uint256 o1) = hook.withdraw(key, 0, 0, 0, mallory);
        vm.stopPrank();
        assertEq(p0 + p1 + o0 + o1, 0, "zero shares moved tokens");
        (uint256 n0, uint256 n1) = _tok(mallory);
        assertEq(n0, m0);
        assertEq(n1, m1);
        assertEq(hook.totalSupply(_sid(key)), supply);
        assertEq(_shares(key, mallory), 0);
    }

    /// @notice No order of deposits and exits by three accounts in a pool that has seen no trade can make any of them
    ///         end with more than it started with, in either token; the locked shares keep a remainder, and the
    ///         books stay whole after every call.
    function testFuzz_stranger_S2_noSequenceOfDepositsAndExitsMintsValue(uint256 seed) public {
        address[3] memory who = [alice, bob, mallory];
        for (uint256 i; i < 4; i++) {
            seed = uint256(keccak256(abi.encode(seed, i)));
            address a = who[seed % 3];
            uint256 amount = (seed >> 8) % 1e22 + 1;
            if ((seed >> 4) % 2 == 0) {
                vm.prank(a);
                // Capacity and pool depth can refuse a very large buy; that is not what is tested.
                try hook.deposit(key, amount, type(uint256).max, type(uint256).max) {} catch {}
            } else {
                uint256 held = _shares(key, a);
                if (held > 0) _wd(key, a, amount % held + 1);
            }
            _assertBooks(_noExtra());
        }
        for (uint256 i; i < 3; i++) {
            if (_shares(key, who[i]) > 0) _wd(key, who[i], _shares(key, who[i]));
            (uint256 b0, uint256 b1) = _tok(who[i]);
            assertLe(b0, FUNDS, "an account ended with more token0 than it began with");
            assertLe(b1, FUNDS, "an account ended with more token1 than it began with");
        }
        _assertBooks(_noExtra());
    }

    // ── minimum amounts and slippage (S2, S3) ────────────────────────────────────────────────

    /// @notice Both minimums of a withdrawal and both maximums of a deposit are honoured to the unit, and a refused
    ///         call leaves no trace.
    function test_stranger_S2_minimumsAndMaximumsAreHonoured() public {
        uint256 held = _shares(key, alice);
        (uint256 q0, uint256 q1) = _redeem(key, alice);
        uint256 supply = hook.totalSupply(_sid(key));
        vm.startPrank(alice);
        vm.expectRevert(Access0x1V4Hook.Slippage.selector);
        hook.withdraw(key, held, q0 + 1, 0, alice);
        vm.expectRevert(Access0x1V4Hook.Slippage.selector);
        hook.withdraw(key, held, 0, q1 + 1, alice);
        assertEq(hook.totalSupply(_sid(key)), supply, "a refused exit burned shares");
        assertEq(_shares(key, alice), held);
        (uint256 o0, uint256 o1) = hook.withdraw(key, held, q0, q1, alice);
        vm.stopPrank();
        assertEq(o0, q0, "the quote was not the payment");
        assertEq(o1, q1);

        (uint256 c0, uint256 c1) = lens.cost(hook, key.toId(), SHARES);
        vm.startPrank(mallory);
        vm.expectRevert(Access0x1V4Hook.Slippage.selector);
        hook.deposit(key, SHARES, c0 - 1, c1);
        vm.expectRevert(Access0x1V4Hook.Slippage.selector);
        hook.deposit(key, SHARES, c0, c1 - 1);
        assertEq(_shares(key, mallory), 0, "a refused buy minted shares");
        (uint256 p0, uint256 p1) = hook.deposit(key, SHARES, c0, c1);
        vm.stopPrank();
        assertEq(p0, c0, "the lens quote was not the price");
        assertEq(p1, c1);
    }

    /// @notice No state a stranger can set up beforehand (deposits, exits, shares pushed on the victim, tokens sent to
    ///         the hook or the manager) makes a victim's exit revert while the victim asks for what it was quoted,
    ///         less two units of rounding.
    function testFuzz_stranger_S3_noPriorMoveMakesAVictimsExitRevert(uint256 seed) public {
        (uint256 q0, uint256 q1) = _redeem(key, alice);
        for (uint256 i; i < 3; i++) {
            seed = uint256(keccak256(abi.encode(seed, i)));
            uint256 op = seed % 5;
            uint256 amount = (seed >> 8) % 1e22 + 2;
            if (op == 0) {
                vm.prank(mallory);
                try hook.deposit(key, amount, type(uint256).max, type(uint256).max) {} catch {}
            } else if (op == 1 && _shares(key, mallory) > 0) {
                _wd(key, mallory, amount % _shares(key, mallory) + 1);
            } else if (op == 2 && _shares(key, mallory) > 0) {
                uint256 push = amount % _shares(key, mallory) + 1;
                vm.prank(mallory);
                hook.transfer(alice, _sid(key), push);
            } else if (op == 3) {
                _t0().transfer(address(hook), amount);
                _t1().transfer(address(manager), amount);
            } else {
                vm.prank(mallory);
                hook.setOperator(alice, true);
            }
        }
        uint256 held = _shares(key, alice);
        vm.prank(alice);
        hook.withdraw(key, held, q0 - 2, q1 - 2, alice);
        assertEq(_shares(key, alice), 0, "the exit did not take all of alice's shares");
    }
}

contract StrangerHookLpEntryRouted is StrangerHookLpEntrySuite {
    function _cow() internal pure override returns (bool) {
        return false;
    }
}

contract StrangerHookLpEntryCoW is StrangerHookLpEntrySuite {
    function _cow() internal pure override returns (bool) {
        return true;
    }

    /// @notice CoW mode only: a stranger's waiting swap (an order the hook holds) never changes what a provider is
    ///         paid for its shares and never blocks the provider's exit, and the hook's claims still cover the pools'
    ///         idle tokens with the order's money held on top.
    function test_stranger_S3_aWaitingOrderNeverChangesOrBlocksAnLpExit() public {
        _swap(key, false, 1e16);
        vm.roll(block.number + 1);
        (uint256 q0, uint256 q1) = _redeem(key, alice);
        vm.prank(mallory);
        _t0().approve(address(swapRouter), type(uint256).max);
        uint256 orderId = lens.nextOrderId(hook);
        vm.prank(mallory);
        swapRouter.swap(
            key,
            SwapParams({zeroForOne: true, amountSpecified: -1e17, sqrtPriceLimitX96: MIN_PRICE_LIMIT}),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            lens.waitData(mallory, 10, 0)
        );
        assertEq(lens.order(hook, orderId).owner, mallory, "no order was recorded");

        (uint256 a0, uint256 a1) = _redeem(key, alice);
        assertEq(a0, q0, "a waiting order changed what alice is owed");
        assertEq(a1, q1);
        _assertBooks(_noExtra());
        uint256 held = _shares(key, alice);
        vm.prank(alice);
        hook.withdraw(key, held, q0, q1, alice);
        assertEq(_shares(key, alice), 0, "a waiting order blocked an exit");
    }
}
