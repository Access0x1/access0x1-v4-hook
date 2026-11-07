// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IAllowanceTransfer} from "permit2/src/interfaces/IAllowanceTransfer.sol";
import {Access0x1Deposits} from "src/Access0x1Deposits.sol";
import {StrangerPeripheryExecutor} from "./utils/StrangerPeriphery.sol";
import {StrangerDepositsGapsBase} from "./utils/StrangerDepositsGaps.sol";

/// @title StrangerDepositsGapsBystanderTest
/// @notice depositAny and depositThrough name no payer: the funds come from the caller. A stranger cannot make either pull
///         from Alice, whose standing Permit2 allowance and plain approval to the contract are both in place, whether
///         Alice is named as the recipient, is the origin of the transaction, or has signed a permit the stranger carries.
///         The recipient receives only shares the caller paid for.
contract StrangerDepositsGapsBystanderTest is StrangerDepositsGapsBase {
    using PoolIdLibrary for PoolKey;

    Currency internal tIn;
    uint256 internal constant SHARES = 1e20;
    uint256 internal constant BUDGET = 5e22;

    function setUp() public {
        _depositsSetUp();
        tIn = Currency.wrap(address(t));
        _seedPool(key);
        _aliceLeavesEverythingStanding();
    }

    // ── what is encoded for each entry point ─────────────────────────────────────────────────

    function _any(address to, Access0x1Deposits.Funds memory f, uint256 maxIn, uint256 shares)
        internal
        view
        returns (bytes memory)
    {
        return abi.encodeCall(Access0x1Deposits.depositAny, (hook, key, shares, tIn, maxIn, legT0, legT1, to, f));
    }

    function _through(address to, Access0x1Deposits.Funds memory f, uint256 maxIn, uint256 shares)
        internal
        returns (bytes memory)
    {
        hook.checkpoint(key);
        (uint256 c0, uint256 c1) = lens.cost(hook, key.toId(), shares);
        bytes memory call0 = abi.encodeCall(StrangerPeripheryExecutor.buy, (tIn, legT0, c0));
        bytes memory call1 = abi.encodeCall(StrangerPeripheryExecutor.buy, (tIn, legT1, c1));
        return abi.encodeCall(
            Access0x1Deposits.depositThrough,
            (hook, key, shares, Access0x1Deposits.Through(tIn, maxIn, address(exec), call0, call1), to, f)
        );
    }

    function _entry(uint256 which, address to, Access0x1Deposits.Funds memory f, uint256 maxIn, uint256 shares)
        internal
        returns (bytes memory)
    {
        return which == 0 ? _any(to, f, maxIn, shares) : _through(to, f, maxIn, shares);
    }

    struct Snap {
        uint256 a0;
        uint256 a1;
        uint256 aT;
        uint160 allowance;
        uint48 nonce;
        uint256 aShares;
    }

    function _snap() internal view returns (Snap memory s) {
        (s.a0, s.a1, s.aT) = _aliceBalances();
        (s.allowance,, s.nonce) = permit2.allowance(alice, address(t), address(deposits));
        s.aShares = hook.balanceOf(alice, _sid(key));
    }

    function _aliceWhole(Snap memory s) internal view {
        (uint256 b0, uint256 b1, uint256 bt) = _aliceBalances();
        assertEq(b0, s.a0, "Alice lost token0");
        assertEq(b1, s.a1, "Alice lost token1");
        assertEq(bt, s.aT, "Alice lost the input token");
        (uint160 amount,, uint48 nonce) = permit2.allowance(alice, address(t), address(deposits));
        assertEq(amount, s.allowance, "Alice's Permit2 allowance moved");
        assertEq(nonce, s.nonce, "Alice's Permit2 nonce moved");
        assertEq(t.allowance(alice, address(deposits)), type(uint256).max, "Alice's approval moved");
    }

    // ── a stranger calls with nothing: nothing of Alice's is pulled (S1, S5) ──────────────────

    /// @notice Mallory holds nothing and approves nothing; Alice has a standing Permit2 allowance and a plain approval to
    ///         the contract. Mallory calls each entry point with each way of paying, naming Alice as the recipient and as
    ///         nobody's payer: every call is refused with the exact error of his own empty allowance, and Alice keeps every
    ///         token, allowance and nonce.
    function test_stranger_S1_aStrangerWithNothingCannotPullFromAlice() public {
        Snap memory s = _snap();
        for (uint256 which; which < 2; which++) {
            for (uint256 mode; mode < 2; mode++) {
                Access0x1Deposits.Funds memory f = mode == 0 ? _approval() : _allowance();
                bytes memory data = _entry(which, alice, f, BUDGET, SHARES);
                vm.prank(mallory);
                (bool ok, bytes memory ret) = address(deposits).call(data);
                assertFalse(ok, "a stranger with nothing bought shares");
                // Permit2: no allowance was ever given to this contract by Mallory, so it has expired at time zero.
                // Plain approval: the token's own arithmetic refuses a pull Mallory never allowed.
                bytes memory want = mode == 0
                    ? abi.encodeWithSignature("Panic(uint256)", 0x11)
                    : abi.encodeWithSelector(IAllowanceTransfer.AllowanceExpired.selector, uint256(0));
                assertEq(ret, want, "refused for another reason");
            }
        }
        _aliceWhole(s);
        assertEq(hook.balanceOf(alice, _sid(key)), s.aShares, "shares reached Alice");
        _nothingStays();
    }

    /// @notice Alice is the origin of the transaction (she called a contract of Mallory's, which called this one). The
    ///         funds are the caller's, never the origin's: the calls are refused and Alice loses nothing.
    function test_stranger_S1_theOriginOfTheTransactionIsNeverThePayer() public {
        Snap memory s = _snap();
        for (uint256 which; which < 2; which++) {
            for (uint256 mode; mode < 2; mode++) {
                Access0x1Deposits.Funds memory f = mode == 0 ? _approval() : _allowance();
                bytes memory data = _entry(which, mallory, f, BUDGET, SHARES);
                vm.prank(mallory, alice);
                (bool ok,) = address(deposits).call(data);
                assertFalse(ok, "the origin of the transaction paid for a stranger's shares");
            }
        }
        _aliceWhole(s);
        assertEq(hook.balanceOf(mallory, _sid(key)), 0, "shares came from the origin's funds");
        _nothingStays();
    }

    /// @notice Mallory carries a Permit2 permit that Alice signed for the contract (and has not yet submitted): in his own
    ///         call it is not hers to use. Permit2 is asked for Mallory's permit, the signer is Alice, the permit fails,
    ///         the pull then fails, and Alice's nonce and allowance are as they were.
    function test_stranger_S11_aStrangerCannotSpendAPermitAliceSigned() public {
        Snap memory s = _snap();
        Access0x1Deposits.Funds memory f = _signed(
            aliceKey, address(deposits), 1e30, uint48(block.timestamp + 1 days), s.nonce, block.timestamp + 1 days
        );
        for (uint256 which; which < 2; which++) {
            bytes memory data = _entry(which, mallory, f, BUDGET, SHARES);
            vm.prank(mallory);
            (bool ok, bytes memory ret) = address(deposits).call(data);
            assertFalse(ok, "a stranger spent a permit that Alice signed");
            assertEq(
                ret,
                abi.encodeWithSelector(IAllowanceTransfer.AllowanceExpired.selector, uint256(0)),
                "refused for another reason"
            );
            // The same call with Alice as origin, so that a pull or a permit taken from the origin would show.
            vm.prank(mallory, alice);
            (ok,) = address(deposits).call(data);
            assertFalse(ok, "the origin's permit was spent for a stranger");
        }
        _aliceWhole(s);
        _nothingStays();
    }

    // ── the recipient receives only what the caller paid for (S1, S2, S7) ─────────────────────

    function _fundMallory() internal {
        t.mint(mallory, 1e24);
        vm.prank(mallory);
        t.approve(address(deposits), type(uint256).max);
    }

    /// @notice Mallory pays and names Alice as the recipient of the shares. Alice receives exactly the shares, none of her
    ///         tokens or allowances move, the change goes to Mallory and not to her, and Mallory paid at least the cost and
    ///         at most his budget.
    function test_stranger_S1_aRecipientReceivesOnlySharesTheCallerPaidFor() public {
        _fundMallory();
        for (uint256 which; which < 2; which++) {
            Snap memory s = _snap();
            hook.checkpoint(key);
            (uint256 c0, uint256 c1) = lens.cost(hook, key.toId(), SHARES);
            uint256 had = t.balanceOf(mallory);
            bytes memory data = _entry(which, alice, _approval(), BUDGET, SHARES);
            vm.prank(mallory);
            (bool ok,) = address(deposits).call(data);
            assertTrue(ok, "the deposit failed");
            assertEq(
                hook.balanceOf(alice, _sid(key)) - s.aShares, SHARES, "the recipient did not get exactly the shares"
            );
            uint256 paid = had - t.balanceOf(mallory);
            assertGe(paid, c0 + c1, "the caller paid less than the shares cost");
            assertLe(paid, BUDGET, "the caller paid more than his budget");
            _aliceWhole(s);
            _nothingStays();
        }
    }

    /// @notice Over any share count, budget and recipient, through either entry point: the recipient gets exactly the
    ///         shares and no token, the payer is charged at least the cost and at most his budget (the change returns to
    ///         him), and nothing stays.
    function testFuzz_stranger_S7_aRecipientNeverReceivesTheChangeThroughAnyEntryPoint(
        uint256 which,
        uint256 shares,
        uint256 extra,
        address to
    ) public {
        which = bound(which, 0, 1);
        shares = bound(shares, 1e18, 1e21);
        extra = bound(extra, 0, 4e22);
        vm.assume(to != address(0) && to.code.length == 0 && uint160(to) > 0xffff && to != mallory);
        vm.assume(to != address(deposits) && to != address(hook) && to != address(manager));
        _fundMallory();
        hook.checkpoint(key);
        (uint256 c0, uint256 c1) = lens.cost(hook, key.toId(), shares);
        // At price one the swaps cost at most a percent over the shares' cost; the budget is that plus the fuzzed extra.
        uint256 had = t.balanceOf(mallory);
        uint256[4] memory before = [
            hook.balanceOf(to, _sid(key)),
            _token(currency0).balanceOf(to),
            _token(currency1).balanceOf(to),
            t.balanceOf(to)
        ];
        bytes memory data = _entry(which, to, _approval(), (c0 + c1) * 101 / 100 + extra, shares);
        vm.prank(mallory);
        (bool ok,) = address(deposits).call(data);
        assertTrue(ok, "the deposit failed");
        assertEq(hook.balanceOf(to, _sid(key)) - before[0], shares, "the recipient did not get exactly the shares");
        assertEq(_token(currency0).balanceOf(to), before[1], "the recipient received token0");
        assertEq(_token(currency1).balanceOf(to), before[2], "the recipient received token1");
        assertEq(t.balanceOf(to), before[3], "the recipient received the input token");
        uint256 paid = had - t.balanceOf(mallory);
        assertGe(paid, c0 + c1, "the payer paid less than the shares cost");
        assertLe(
            paid * 1000, (c0 + c1) * 1010, "the payer was charged more than the cost: the change did not come back"
        );
        _nothingStays();
    }
}
