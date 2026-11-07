// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IAllowanceTransfer} from "permit2/src/interfaces/IAllowanceTransfer.sol";
import {Access0x1Deposits} from "src/Access0x1Deposits.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {StrangerPeripheryDepositsBase, StrangerPeripheryExecutor} from "./utils/StrangerPeriphery.sol";

/// @dev The deposit entry with the `Pay` enum as a plain byte, so a test can send a value the enum does not have.
struct StrangerPeripheryRawFunds {
    uint8 pay;
    IAllowanceTransfer.PermitBatch permit;
    bytes signature;
}

interface IStrangerPeripheryRawDeposits {
    function deposit(
        address hook,
        PoolKey calldata key,
        uint256 shares,
        uint256 max0,
        uint256 max1,
        address to,
        StrangerPeripheryRawFunds calldata funds
    ) external payable returns (uint256, uint256);
}

/// @title StrangerPeripheryDepositsTest
/// @notice What a stranger can make Access0x1Deposits do with other people's funds, approvals and signatures, asked from
///         outside: the callback, the executor, the funds a caller names, and every way a signature can be misused.
///         Alice always leaves a standing Permit2 allowance and a plain approval to the contract, the position the
///         2026-11-06 bug abused; Mallory has nothing.
contract StrangerPeripheryDepositsTest is StrangerPeripheryDepositsBase {
    using PoolIdLibrary for PoolKey;

    function setUp() public {
        _depositsSetUp();
    }

    function _depositAs(address who, Access0x1Deposits.Funds memory f) internal {
        vm.prank(who);
        deposits.deposit(hook, key, 1e21, 1e22, 1e22, who, f);
    }

    /// @dev Mallory's call is refused with `err`, and Alice's tokens and shares are exactly where they were.
    function _refusedAndAliceKeepsEverything(address who, Access0x1Deposits.Funds memory f, bytes memory err) internal {
        (uint256 a0, uint256 a1, uint256 ax) = _aliceBalances();
        uint256 sharesBefore = hook.balanceOf(who, _sid(key));
        vm.expectRevert(err);
        _depositAs(who, f);
        (uint256 b0, uint256 b1, uint256 bt) = _aliceBalances();
        assertEq(a0, b0, "Alice lost token0");
        assertEq(a1, b1, "Alice lost token1");
        assertEq(ax, bt, "Alice lost the input token");
        assertEq(hook.balanceOf(who, _sid(key)), sharesBefore, "the caller got shares");
        _nothingStays();
    }

    // ── unlockCallback: the PoolManager only (S4) ────────────────────────────────────────────

    /// @notice The swap callback can be reached only by the PoolManager: no stranger, with any data, runs a leg.
    function testFuzz_stranger_S4_unlockCallbackRefusesEveryoneButThePoolManager(address who, bytes calldata data)
        public
    {
        vm.assume(who != address(manager));
        vm.prank(who);
        vm.expectRevert(Access0x1Deposits.NotPoolManager.selector);
        deposits.unlockCallback(data);
    }

    /// @notice The contracts around it (the hook, the executor, Permit2, the lens) are strangers to the callback too.
    function test_stranger_S4_unlockCallbackRefusesTheContractsAroundIt() public {
        address[5] memory around = [address(hook), address(exec), address(permit2), address(lens), address(this)];
        bytes memory legs = abi.encode(Currency.wrap(address(t)), legT0, uint256(1), legT1, uint256(1));
        for (uint256 i; i < around.length; i++) {
            vm.prank(around[i]);
            vm.expectRevert(Access0x1Deposits.NotPoolManager.selector);
            deposits.unlockCallback(legs);
        }
    }

    /// @notice A stranger who locks the PoolManager himself gets the callback on himself, never on the deposits contract.
    function test_stranger_S4_aStrangerWhoUnlocksThePoolManagerRunsNothingHere() public {
        StrangerUnlocker u = new StrangerUnlocker(manager);
        u.go();
        assertEq(u.calledBack(), 1, "the PoolManager did not call the locker back");
        _nothingStays();
    }

    /// @notice Every address the constructor takes is refused at zero: no contract is born unable to work.
    function test_stranger_S4_constructorRefusesEveryZero() public {
        IPoolManager m = manager;
        Access0x1V4Lens l = lens;
        vm.expectRevert(Access0x1Deposits.AddressZero.selector);
        new Access0x1Deposits(IPoolManager(address(0)), permit2, l, address(exec));
        vm.expectRevert(Access0x1Deposits.AddressZero.selector);
        new Access0x1Deposits(m, IAllowanceTransfer(address(0)), l, address(exec));
        vm.expectRevert(Access0x1Deposits.AddressZero.selector);
        new Access0x1Deposits(m, permit2, Access0x1V4Lens(address(0)), address(exec));
        vm.expectRevert(Access0x1Deposits.AddressZero.selector);
        new Access0x1Deposits(m, permit2, l, address(0));
    }

    // ── the executor: the only contract a call is made to (S5, S1) ───────────────────────────

    /// @notice Whatever a stranger names as the swapper, with calldata that would move Alice's tokens, is refused before
    ///         anything moves: Permit2, the tokens, the contract itself, the hook, the PoolManager, the lens, a stranger.
    function test_stranger_S5_depositThroughCallsNoContractButTheExecutor() public {
        _aliceLeavesEverythingStanding();
        address[8] memory targets = [
            address(permit2),
            Currency.unwrap(currency0),
            address(t),
            address(deposits),
            address(hook),
            address(manager),
            address(lens),
            mallory
        ];
        bytes memory steal = abi.encodeWithSignature(
            "transferFrom(address,address,uint160,address)", alice, mallory, uint160(1e21), Currency.unwrap(currency0)
        );
        (uint256 a0, uint256 a1, uint256 ax) = _aliceBalances();
        for (uint256 i; i < targets.length; i++) {
            vm.prank(mallory);
            vm.expectRevert(abi.encodeWithSelector(Access0x1Deposits.NotTheExecutor.selector, targets[i]));
            deposits.depositThrough(
                hook,
                key,
                1e21,
                Access0x1Deposits.Through(Currency.wrap(address(0)), 0, targets[i], steal, steal),
                mallory,
                _approval()
            );
        }
        (uint256 b0, uint256 b1, uint256 bt) = _aliceBalances();
        assertEq(a0 + a1 + ax, b0 + b1 + bt, "Alice lost tokens");
        assertEq(_permit2Amount(alice), type(uint160).max);
        _nothingStays();
    }

    /// @notice The executor is never handed more than the caller's own pulled budget: with Alice's tokens and standing
    ///         allowances all in place, the allowance the executor sees is what Mallory paid in, and nothing of Alice's
    ///         moves.
    function test_stranger_S1_theExecutorIsAllowedOnlyTheCallersOwnBudget() public {
        _aliceLeavesEverythingStanding();
        t.mint(mallory, 1e23);
        vm.startPrank(mallory);
        t.approve(address(deposits), type(uint256).max);
        hook.checkpoint(key);
        (uint256 c0, uint256 c1) = lens.cost(hook, key.toId(), 1e21);
        // The first deposit of a pool sets its price units; a first depositor pays for the shares that stay.
        bytes memory call0 = abi.encodeCall(StrangerPeripheryExecutor.buy, (Currency.wrap(address(t)), legT0, c0));
        bytes memory call1 = abi.encodeCall(StrangerPeripheryExecutor.buy, (Currency.wrap(address(t)), legT1, c1));
        uint256 budget = 5e22;
        (uint256 a0, uint256 a1, uint256 ax) = _aliceBalances();
        deposits.depositThrough(
            hook,
            key,
            1e21,
            Access0x1Deposits.Through(Currency.wrap(address(t)), budget, address(exec), call0, call1),
            mallory,
            _approval()
        );
        vm.stopPrank();
        assertLe(exec.seenAllowance(), budget, "the executor was allowed more than the caller paid in");
        assertEq(t.allowance(address(deposits), address(exec)), 0, "the executor kept an allowance");
        (uint256 b0, uint256 b1, uint256 bt) = _aliceBalances();
        assertEq(a0, b0, "Alice lost token0");
        assertEq(a1, b1, "Alice lost token1");
        assertEq(ax, bt, "Alice lost the input token");
        _nothingStays();
    }

    /// @notice The executor is allowed the whole balance before each call, and nothing after the last: when it spends
    ///         less than it was allowed, no allowance of the contract's tokens is left standing for it afterwards.
    function test_stranger_S7_noAllowanceToTheExecutorRemainsWhenItSpendsLessThanItWasGiven() public {
        t.mint(mallory, 1e23);
        vm.startPrank(mallory);
        t.approve(address(deposits), type(uint256).max);
        hook.checkpoint(key);
        (uint256 c0, uint256 c1) = lens.cost(hook, key.toId(), 1e21);
        Currency tIn = Currency.wrap(address(t));
        bytes memory call0 = abi.encodeCall(StrangerPeripheryExecutor.buyCapped, (tIn, legT0, c0, 2 * c0));
        bytes memory call1 = abi.encodeCall(StrangerPeripheryExecutor.buyCapped, (tIn, legT1, c1, 2 * c1));
        deposits.depositThrough(
            hook, key, 1e21, Access0x1Deposits.Through(tIn, 5e22, address(exec), call0, call1), mallory, _approval()
        );
        vm.stopPrank();
        assertEq(t.allowance(address(deposits), address(exec)), 0, "the executor kept an allowance it did not spend");
        _nothingStays();
    }

    /// @notice An executor call that reverts takes the whole deposit with it, and its own error reaches the caller:
    ///         nothing is half done, and the funds the caller had pulled in go back with the revert.
    function test_stranger_S7_aRevertingExecutorLeavesEverythingWhereItWas() public {
        t.mint(mallory, 1e23);
        vm.startPrank(mallory);
        t.approve(address(deposits), type(uint256).max);
        uint256 before = t.balanceOf(mallory);
        vm.expectRevert(abi.encodeWithSelector(StrangerPeripheryExecutor.Boom.selector, 7));
        deposits.depositThrough(
            hook,
            key,
            1e21,
            Access0x1Deposits.Through(
                Currency.wrap(address(t)), 1e23, address(exec), abi.encodeCall(StrangerPeripheryExecutor.boom, ()), ""
            ),
            mallory,
            _approval()
        );
        vm.stopPrank();
        assertEq(t.balanceOf(mallory), before, "tokens left the caller in a failed call");
        _nothingStays();
    }

    // ── the funds a caller names: signatures, spenders, amounts, expiry (S11, S5, S1) ────────

    /// @notice Alice signs a permit for the contract. A stranger who carries her signature into his own call cannot use
    ///         it: Permit2 is asked for the permit of the caller, and the signer is not the caller.
    function test_stranger_S11_aStrangerCannotCarryAnotherAccountsSignature() public {
        _aliceLeavesEverythingStanding();
        Access0x1Deposits.Funds memory hers =
            _signed(aliceKey, address(deposits), type(uint160).max, type(uint48).max, 1, block.timestamp + 1 hours);
        // The permit is tolerated if it fails (a stranger may have spent it first), so the pull is what refuses: the caller has no allowance.
        _refusedAndAliceKeepsEverything(
            mallory, hers, abi.encodeWithSelector(IAllowanceTransfer.AllowanceExpired.selector, 0)
        );
    }

    /// @notice A stranger with no allowance of his own, using Alice's standing allowance by naming the pay mode only,
    ///         is refused: the allowance is read for the caller, never for anyone else.
    function test_stranger_S1_aStandingAllowanceIsReadForTheCallerOnly() public {
        _aliceLeavesEverythingStanding();
        _refusedAndAliceKeepsEverything(
            mallory, _allowance(), abi.encodeWithSelector(IAllowanceTransfer.AllowanceExpired.selector, 0)
        );
        _refusedAndAliceKeepsEverything(
            mallory,
            _approval(),
            abi.encodeWithSignature("Panic(uint256)", 0x11) // the token's own allowance underflow
        );
    }

    /// @notice A signature by someone else, submitted under Alice's name (Alice is the caller), is refused.
    function test_stranger_S11_aSignatureByAnotherSignerIsRefused() public {
        (, uint256 malloryKey) = makeAddrAndKey("strangerMallory");
        Access0x1Deposits.Funds memory forged =
            _signed(malloryKey, address(deposits), type(uint160).max, type(uint48).max, 0, block.timestamp + 1 hours);
        // The forged permit sets nothing, so the pull finds no allowance for Alice and refuses.
        _refusedAndAliceKeepsEverything(
            alice, forged, abi.encodeWithSelector(IAllowanceTransfer.AllowanceExpired.selector, 0)
        );
    }

    /// @notice A signature past its deadline is refused.
    function test_stranger_S11_anExpiredSignatureIsRefused() public {
        uint256 deadline = block.timestamp + 1 hours;
        Access0x1Deposits.Funds memory f =
            _signed(aliceKey, address(deposits), type(uint160).max, type(uint48).max, 0, deadline);
        vm.warp(deadline + 1);
        // Permit2 refuses the expired signature (SignatureExpired); the deposit then finds no allowance and refuses.
        vm.expectRevert(abi.encodeWithSelector(bytes4(keccak256("SignatureExpired(uint256)")), deadline));
        permit2.permit(alice, f.permit, f.signature);
        _refusedAndAliceKeepsEverything(
            alice, f, abi.encodeWithSelector(IAllowanceTransfer.AllowanceExpired.selector, 0)
        );
    }

    /// @notice A signature works once. Replayed (by anyone who saw it on chain) it is refused by Permit2 itself, and it
    ///         adds nothing to the allowance already standing: a stranger who replays it into his own call has no
    ///         allowance and is refused, and Alice's tokens and shares do not move.
    function test_stranger_S11_aSignatureCannotBeReplayed() public {
        vm.startPrank(alice);
        _token(currency0).approve(address(permit2), type(uint256).max);
        _token(currency1).approve(address(permit2), type(uint256).max);
        vm.stopPrank();
        Access0x1Deposits.Funds memory f =
            _signed(aliceKey, address(deposits), type(uint160).max, type(uint48).max, 0, block.timestamp + 1 hours);
        _depositAs(alice, f);
        assertGt(hook.balanceOf(alice, _sid(key)), 0, "the honest first use did not work");
        // Permit2 spent the nonce: submitting the same signature again is refused there.
        vm.expectRevert(abi.encodePacked(bytes4(keccak256("InvalidNonce()"))));
        permit2.permit(alice, f.permit, f.signature);
        // A stranger who carries the replay into his own call has no allowance of his own.
        _refusedAndAliceKeepsEverything(
            mallory, f, abi.encodeWithSelector(IAllowanceTransfer.AllowanceExpired.selector, 0)
        );
    }

    /// @notice A permit for the wrong nonce is refused.
    function test_stranger_S11_aWrongNonceIsRefused() public {
        Access0x1Deposits.Funds memory f =
            _signed(aliceKey, address(deposits), type(uint160).max, type(uint48).max, 5, block.timestamp + 1 hours);
        // Permit2 refuses the nonce; the deposit tolerates that, finds no allowance, and refuses.
        vm.expectRevert(abi.encodePacked(bytes4(keccak256("InvalidNonce()"))));
        permit2.permit(alice, f.permit, f.signature);
        _refusedAndAliceKeepsEverything(
            alice, f, abi.encodeWithSelector(IAllowanceTransfer.AllowanceExpired.selector, 0)
        );
    }

    /// @notice A permit signed for another spender (a stranger's contract) gives this contract nothing to spend, and the
    ///         stranger's own allowance moves no one's tokens either.
    function test_stranger_S5_aPermitForAnotherSpenderGivesThisContractNothing() public {
        vm.startPrank(alice);
        _token(currency0).approve(address(permit2), type(uint256).max);
        _token(currency1).approve(address(permit2), type(uint256).max);
        vm.stopPrank();
        Access0x1Deposits.Funds memory f =
            _signed(aliceKey, mallory, type(uint160).max, type(uint48).max, 0, block.timestamp + 1 hours);
        _refusedAndAliceKeepsEverything(
            alice, f, abi.encodeWithSelector(IAllowanceTransfer.AllowanceExpired.selector, 0)
        );
    }

    /// @notice A permit for less than the budget named is refused: the amount signed is the ceiling.
    function test_stranger_S11_aPermitForLessThanTheBudgetIsRefused() public {
        vm.startPrank(alice);
        _token(currency0).approve(address(permit2), type(uint256).max);
        _token(currency1).approve(address(permit2), type(uint256).max);
        vm.stopPrank();
        Access0x1Deposits.Funds memory f =
            _signed(aliceKey, address(deposits), 1e21, type(uint48).max, 0, block.timestamp + 1 hours);
        _refusedAndAliceKeepsEverything(
            alice, f, abi.encodeWithSelector(IAllowanceTransfer.InsufficientAllowance.selector, 1e21)
        );
    }

    /// @notice An allowance that has itself expired is refused, even when its signature is fresh.
    function test_stranger_S11_anExpiredAllowanceIsRefused() public {
        vm.warp(10 days);
        vm.startPrank(alice);
        _token(currency0).approve(address(permit2), type(uint256).max);
        _token(currency1).approve(address(permit2), type(uint256).max);
        vm.stopPrank();
        uint48 past = uint48(block.timestamp - 1);
        Access0x1Deposits.Funds memory f =
            _signed(aliceKey, address(deposits), type(uint160).max, past, 0, block.timestamp + 1 hours);
        _refusedAndAliceKeepsEverything(
            alice, f, abi.encodeWithSelector(IAllowanceTransfer.AllowanceExpired.selector, past)
        );
    }

    /// @notice A signature attached to a plain-approval deposit is never executed: it is not consumed, so it cannot be
    ///         spent against the caller by being carried along.
    function test_stranger_S11_aSignatureOnAPlainApprovalCallIsNeverUsed() public {
        vm.startPrank(alice);
        _token(currency0).approve(address(deposits), type(uint256).max);
        _token(currency1).approve(address(deposits), type(uint256).max);
        vm.stopPrank();
        Access0x1Deposits.Funds memory f =
            _signed(aliceKey, address(deposits), type(uint160).max, type(uint48).max, 0, block.timestamp + 1 hours);
        f.pay = Access0x1Deposits.Pay.Approval;
        _depositAs(alice, f);
        (,, uint48 nonce) = permit2.allowance(alice, Currency.unwrap(currency0), address(deposits));
        assertEq(nonce, 0, "the carried signature was used");
        assertEq(_permit2Amount(alice), 0);
    }

    /// @notice The pay mode is a two-value enum: anything else is refused before any funds move, and the two real
    ///         values still work (so the refusal is the enum's, not a broken call).
    function test_stranger_S5_aPayModeBeyondTheEnumIsRefused() public {
        vm.startPrank(alice);
        _token(currency0).approve(address(deposits), type(uint256).max);
        _token(currency1).approve(address(deposits), type(uint256).max);
        vm.stopPrank();
        StrangerPeripheryRawFunds memory raw;
        for (uint8 pay = 0; pay < 4; pay++) {
            raw.pay = pay;
            vm.prank(alice);
            (bool ok, bytes memory ret) = address(deposits)
                .call(
                    abi.encodeCall(
                        IStrangerPeripheryRawDeposits.deposit, (address(hook), key, 1e21, 1e22, 1e22, alice, raw)
                    )
                );
            if (pay == 0) {
                assertTrue(ok, "the plain approval mode did not work");
            } else if (pay == 1) {
                assertFalse(ok, "Permit2 mode with no allowance must refuse");
                assertGt(ret.length, 3, "the Permit2 refusal carries its own error");
            } else {
                assertFalse(ok, "a mode outside the enum was accepted");
                assertEq(ret.length, 0, "a mode outside the enum is refused by the ABI decoder");
            }
        }
        _nothingStays();
    }
}

/// @dev Locks the PoolManager as a stranger would and records the callback it receives.
contract StrangerUnlocker {
    IPoolManager internal immutable manager;
    uint256 public calledBack;

    constructor(IPoolManager m) {
        manager = m;
    }

    function go() external {
        manager.unlock("");
    }

    function unlockCallback(bytes calldata) external returns (bytes memory) {
        calledBack++;
        return "";
    }
}
