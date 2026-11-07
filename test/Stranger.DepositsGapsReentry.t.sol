// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {CustomRevert} from "@uniswap/v4-core/src/libraries/CustomRevert.sol";
import {Access0x1Deposits} from "src/Access0x1Deposits.sol";
import {StrangerPeripheryExecutor} from "./utils/StrangerPeriphery.sol";
import {
    StrangerDepositsGapsBase,
    StrangerDepositsGapsPayer,
    StrangerDepositsGapsToken
} from "./utils/StrangerDepositsGaps.sol";

/// @title StrangerDepositsGapsReentryTest
/// @notice The three deposit calls cannot be entered again while one is running. The moments when this contract holds money
///         and hands control to code it does not own, other than a plug-in, are: the ETH refund to a payer that is a
///         contract, and the pull of a token that the pool's currency is. A payer whose receive() calls back in, and a
///         token that calls back in while the payer's other currency is already inside, are refused with the exact
///         error, and the sweep that a re-entry would have made (the whole balance, refunded to the new caller) does
///         not happen. Alice always has everything standing; the payer, the token and the thief are the attackers.
contract StrangerDepositsGapsReentryTest is StrangerDepositsGapsBase {
    using PoolIdLibrary for PoolKey;
    using CurrencyLibrary for Currency;

    Currency internal tIn;
    Currency internal native;
    StrangerDepositsGapsPayer internal payer;
    uint256 internal constant SHARES = 1e20;

    function setUp() public {
        _depositsSetUp();
        tIn = Currency.wrap(address(t));
        native = Currency.wrap(address(0));
        _seedPool(key);
        _seedNativePool();
        _aliceLeavesEverythingStanding();
        payer = new StrangerDepositsGapsPayer();
        payer.configure(deposits, hook, key, legT0, legT1, address(exec), tIn);
        address p = address(payer);
        _token(currency0).mint(p, WIDE);
        _token(currency1).mint(p, WIDE);
        t.mint(p, WIDE);
        vm.deal(p, 1e25);
        vm.startPrank(p);
        _token(currency0).approve(address(deposits), type(uint256).max);
        _token(currency1).approve(address(deposits), type(uint256).max);
        t.approve(address(deposits), type(uint256).max);
        vm.stopPrank();
    }

    // ── the three outer calls, each ending with an ETH refund to the payer ───────────────────

    /// @dev The outer call of kind `outer` by the payer, on the native pool, sending 1e22 wei of which the shares need little.
    function _outer(uint256 outer) internal returns (bool ok, bytes memory ret) {
        hook.checkpoint(keyN);
        (, uint256 n1) = lens.cost(hook, keyN.toId(), SHARES);
        address p = address(payer);
        Access0x1Deposits.Funds memory f = _approval();
        bytes memory data;
        if (outer == 0) {
            data = abi.encodeCall(Access0x1Deposits.deposit, (hook, keyN, SHARES, 1e22, 1e22, p, f));
        } else if (outer == 1) {
            data = abi.encodeCall(Access0x1Deposits.depositAny, (hook, keyN, SHARES, native, 1e22, legN1, legN1, p, f));
        } else {
            bytes memory buy = abi.encodeCall(StrangerPeripheryExecutor.buyWithEth, (legN1, n1));
            data = abi.encodeCall(
                Access0x1Deposits.depositThrough,
                (hook, keyN, SHARES, Access0x1Deposits.Through(native, 1e22, address(exec), "", buy), p, f)
            );
        }
        vm.prank(p);
        (ok, ret) = address(deposits).call{value: 1e22}(data);
    }

    function _guard() internal pure returns (bytes memory) {
        return abi.encodeWithSignature("ReentrancyGuardReentrantCall()");
    }

    function _expected(uint256 nested) internal pure returns (bytes memory) {
        return nested == 3 ? abi.encodeWithSelector(Access0x1Deposits.NotPoolManager.selector) : _guard();
    }

    struct Snap {
        uint256 a0;
        uint256 a1;
        uint256 aT;
        uint160 allowance;
        uint256 pEth;
        uint256 pShares;
        uint256 p0;
        uint256 p1;
        uint256 pT;
    }

    function _snap() internal view returns (Snap memory s) {
        (s.a0, s.a1, s.aT) = _aliceBalances();
        s.allowance = _permit2Amount(alice);
        address p = address(payer);
        s.pEth = p.balance;
        s.pShares = hook.balanceOf(p, _sid(keyN));
        s.p0 = _token(currency0).balanceOf(p);
        s.p1 = _token(currency1).balanceOf(p);
        s.pT = t.balanceOf(p);
    }

    function _aliceWhole(Snap memory s) internal view {
        (uint256 b0, uint256 b1, uint256 bt) = _aliceBalances();
        assertEq(b0, s.a0, "Alice lost token0");
        assertEq(b1, s.a1, "Alice lost token1");
        assertEq(bt, s.aT, "Alice lost the input token");
        assertEq(_permit2Amount(alice), s.allowance, "Alice's Permit2 allowance moved");
    }

    /// @notice While the payer's ETH change is being sent back to it, its receive() calls each entry point of the contract
    ///         once, and the callback directly. Every one is refused with its exact error (the callback with
    ///         NotPoolManager), and the outer deposit still completes: the payer ends with exactly the shares, within its
    ///         ETH budget, with nothing left in the contract. This holds for each of the three entry points as the outer
    ///         call.
    function test_stranger_S6_aPayerCannotEnterAgainWhileItsEthChangeIsSent() public {
        for (uint256 outer; outer < 3; outer++) {
            for (uint256 nested; nested < 4; nested++) {
                Snap memory s = _snap();
                payer.arm(uint8(nested), false);
                (bool ok,) = _outer(outer);
                assertTrue(ok, "the outer deposit failed");
                assertTrue(payer.fired(), "the change was not sent to the payer (the test proves nothing)");
                assertFalse(payer.nestedOk(), "a nested call ran inside the refund");
                assertEq(payer.reason(), _expected(nested), "the nested call was refused for another reason");
                address p = address(payer);
                assertEq(hook.balanceOf(p, _sid(keyN)) - s.pShares, SHARES, "not exactly the shares asked for");
                assertGt(p.balance, s.pEth - 1e22, "the payer was not refunded its change");
                assertLt(p.balance, s.pEth, "the payer paid nothing");
                _aliceWhole(s);
                _nothingStays();
            }
        }
    }

    /// @notice A payer whose receive() passes the refusal on makes the refund fail, and the whole call with it: the error
    ///         is the pool library's wrapper around the refusal, the payer is left with every token and every wei, and
    ///         it has no shares.
    function test_stranger_S6_aPayerThatPassesTheRefusalOnLeavesEverythingWhereItWas() public {
        for (uint256 outer; outer < 3; outer++) {
            for (uint256 nested; nested < 4; nested++) {
                Snap memory s = _snap();
                payer.arm(uint8(nested), true);
                (bool ok, bytes memory ret) = _outer(outer);
                assertFalse(ok, "the call went through with a refused nested call");
                bytes memory want = abi.encodeWithSelector(
                    CustomRevert.WrappedError.selector,
                    address(payer),
                    bytes4(0),
                    _expected(nested),
                    abi.encodeWithSelector(CurrencyLibrary.NativeTransferFailed.selector)
                );
                assertEq(ret, want, "refused for another reason");
                address p = address(payer);
                // (The wrapped refusal above carries the payer's own answer, so its receive() did run.)
                assertEq(p.balance, s.pEth, "the payer lost ETH in a refused call");
                assertEq(_token(currency1).balanceOf(p), s.p1, "the payer lost tokens in a refused call");
                assertEq(hook.balanceOf(p, _sid(keyN)), s.pShares, "shares came from a refused call");
                _aliceWhole(s);
                _nothingStays();
            }
        }
    }

    // ── a token that enters again while the payer's other currency is already inside ─────────

    /// @notice Anyone may open a pool on the hook with any token as a currency. Here the pool's currency1 is a token that,
    ///         the first time it is asked to move tokens, calls the contract as itself with a deposit of its own: at that
    ///         moment the contract holds the careless caller's whole currency0 budget, and the deposit's refund would hand
    ///         all of it to the token. The call is refused with the exact error, the token's balance of currency0 does not
    ///         move, the careless caller pays exactly the cost of the shares, and Alice loses nothing.
    function test_stranger_S6_aHostileTokenCannotSweepTheCallersOtherCurrencyByEnteringAgain() public {
        address where = address(uint160(Currency.unwrap(currency1)) + 0x1000); // above currency0: the key stays sorted
        deployCodeTo("StrangerDepositsGaps.sol:StrangerDepositsGapsToken", where);
        StrangerDepositsGapsToken ht = StrangerDepositsGapsToken(where);
        PoolKey memory k2 = PoolKey(currency0, Currency.wrap(where), 2500, TICK_SPACING, IHooks(address(hook)));
        _open(k2, mallory, address(0));
        _seedPool(k2);
        address carol = makeAddr("strangerGapsCarol");
        _token(currency0).mint(carol, WIDE);
        ht.mint(carol, WIDE);
        vm.startPrank(carol);
        _token(currency0).approve(address(deposits), type(uint256).max);
        ht.approve(address(deposits), type(uint256).max);
        vm.stopPrank();
        // The token's own stock, enough to make a deposit of its own, and its approvals as a payer.
        _token(currency0).mint(where, WIDE);
        ht.mint(where, WIDE);
        vm.startPrank(where);
        _token(currency0).approve(address(deposits), type(uint256).max);
        ht.approve(address(deposits), type(uint256).max);
        vm.stopPrank();
        hook.checkpoint(k2);
        (uint256 k0, uint256 k1) = lens.cost(hook, k2.toId(), SHARES);
        // If the entry were allowed, the token would then hand back what its interrupted caller's deposit needs.
        ht.arm(
            address(deposits),
            abi.encodeCall(Access0x1Deposits.deposit, (hook, k2, 1e20, 1e22, 1e22, where, _approval())),
            Currency.unwrap(currency0),
            address(deposits),
            k0
        );
        Snap memory s = _snap();
        uint256 tokenHad = _token(currency0).balanceOf(where);
        uint256 carolHad0 = _token(currency0).balanceOf(carol);
        uint256 carolHad1 = ht.balanceOf(carol);
        vm.prank(carol);
        deposits.deposit(hook, k2, SHARES, 1e22, 1e22, carol, _approval());
        assertEq(ht.fired(), 1, "the token never made its call (the test proves nothing)");
        assertFalse(ht.ok(), "the token entered the contract again");
        assertEq(ht.reason(), _guard(), "the token was refused for another reason");
        assertEq(_token(currency0).balanceOf(where), tokenHad, "the token took currency0 from the contract");
        assertEq(carolHad0 - _token(currency0).balanceOf(carol), k0, "the caller did not pay exactly the cost");
        assertEq(carolHad1 - ht.balanceOf(carol), k1, "the caller did not pay exactly the cost");
        assertEq(hook.balanceOf(carol, _sid(k2)), SHARES, "not exactly the shares asked for");
        _aliceWhole(s);
        assertEq(ht.balanceOf(address(deposits)), 0, "the hostile token stayed in the contract");
        _nothingStays();
    }

    // ── a key the hook never opened (S5) ──────────────────────────────────────────────────────

    /// @notice The key is the caller's. A key that is not an open pool of the real hook (another fee, another hook named in
    ///         it, the currencies the wrong way round, a pool never opened) is refused by the hook as unknown, before
    ///         any tokens move, whatever the caller had approved; nothing is called on the hook the key names.
    function test_stranger_S5_aKeyThatIsNotAnOpenPoolOfTheHookIsRefusedAndNothingMoves() public {
        address stranger = makeAddr("strangerGapsKey");
        _token(currency0).mint(stranger, WIDE);
        _token(currency1).mint(stranger, WIDE);
        vm.startPrank(stranger);
        _token(currency0).approve(address(deposits), type(uint256).max);
        _token(currency1).approve(address(deposits), type(uint256).max);
        vm.stopPrank();
        PoolKey[5] memory bad = [
            PoolKey(currency0, currency1, FEE + 1, TICK_SPACING, IHooks(address(hook))), // never opened
            PoolKey(currency0, currency1, FEE, TICK_SPACING, IHooks(makeAddr("strangerGapsHook"))), // names another hook
            PoolKey(currency0, currency1, FEE, TICK_SPACING, IHooks(address(_legHook(alice)))), // a contract as the hook
            PoolKey(currency1, currency0, FEE, TICK_SPACING, IHooks(address(hook))), // the wrong way round
            PoolKey(currency0, currency1, FEE, TICK_SPACING + 1, IHooks(address(hook))) // another tick spacing
        ];
        Snap memory s = _snap();
        uint256 h0 = _token(currency0).balanceOf(stranger);
        uint256 h1 = _token(currency1).balanceOf(stranger);
        // Each of the five is refused by the hook itself, not earlier: the hook is called five times.
        vm.expectCall(address(hook), abi.encodeWithSelector(hook.deposit.selector), 5);
        for (uint256 i; i < bad.length; i++) {
            vm.prank(stranger);
            (bool ok, bytes memory ret) = address(deposits)
                .call(
                    abi.encodeCall(Access0x1Deposits.deposit, (hook, bad[i], SHARES, 1e22, 1e22, stranger, _approval()))
                );
            assertFalse(ok, "a deposit into a pool the hook never opened went through");
            assertEq(ret, abi.encodeWithSignature("UnknownPool()"), "refused for another reason");
        }
        assertEq(_token(currency0).balanceOf(stranger), h0, "the caller lost token0 in a refused call");
        assertEq(_token(currency1).balanceOf(stranger), h1, "the caller lost token1 in a refused call");
        _aliceWhole(s);
        _nothingStays();
    }

    // ── no approval stays with the hook the key names (S7) ───────────────────────────────────

    /// @notice A caller who budgets more than the shares cost leaves the hook with an unspent approval during the call.
    ///         After it, the hook is approved for nothing, in either currency: the hook is a caller's choice in some
    ///         paths, and the contract holds other callers' balances in later calls.
    function test_stranger_S7_noApprovalToTheHookRemainsAfterADepositWithChange() public {
        address carol = makeAddr("strangerGapsChange");
        _token(currency0).mint(carol, WIDE);
        _token(currency1).mint(carol, WIDE);
        vm.startPrank(carol);
        _token(currency0).approve(address(deposits), type(uint256).max);
        _token(currency1).approve(address(deposits), type(uint256).max);
        hook.checkpoint(key);
        (uint256 c0, uint256 c1) = lens.cost(hook, key.toId(), SHARES);
        uint256 h0 = _token(currency0).balanceOf(carol);
        deposits.deposit(hook, key, SHARES, c0 + 5e20, c1 + 5e20, carol, _approval());
        vm.stopPrank();
        assertEq(h0 - _token(currency0).balanceOf(carol), c0, "the caller was not given the change back");
        assertEq(
            _token(currency0).allowance(address(deposits), address(hook)), 0, "the hook kept an approval of token0"
        );
        assertEq(
            _token(currency1).allowance(address(deposits), address(hook)), 0, "the hook kept an approval of token1"
        );
        _nothingStays();
    }
}
