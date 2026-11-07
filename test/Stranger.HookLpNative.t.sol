// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {
    StrangerHookLpBase,
    StrangerHookLpWallet,
    StrangerHookLpForcer,
    StrangerHookLpToken
} from "test/utils/StrangerHookLp.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";

/// @notice A stranger against native-ETH pools, the hook's ETH receiver, hostile recipients of a withdrawal, hostile
///         depositors, and a hostile pool's token. Runs in both modes.
abstract contract StrangerHookLpNativeSuite is StrangerHookLpBase {
    using PoolIdLibrary for PoolKey;
    using CurrencyLibrary for Currency;

    StrangerHookLpWallet internal wallet;

    function setUp() public virtual override {
        super.setUp();
        _dep(key, alice, SHARES);
        _dep(key, mallory, SHARES);
        _depN(keyN, alice, SHARES, 100 ether);
        wallet = new StrangerHookLpWallet(hook);
        _t1().mint(address(wallet), FUNDS);
        wallet.approveHook(address(_t1()));
        vm.deal(address(wallet), 500 ether);
        wallet.aim(keyN, keyN, alice);
    }

    function _extra() internal view returns (address[] memory e) {
        e = new address[](1);
        e[0] = address(wallet);
    }

    // ── ETH in: what a deposit takes and what comes back (S7, S1) ────────────────────────────

    /// @notice Sending too much ETH with a deposit costs the payer only what the deposit took: the rest goes back to
    ///         the payer and to no one else, and nothing stays in the hook.
    function test_stranger_S7_overpaidEthGoesBackToThePayerOnly() public {
        uint256 aliceEth = alice.balance;
        uint256 pmBefore = address(manager).balance;
        uint256 before = mallory.balance;
        (uint256 a0,) = _depN(keyN, mallory, SHARES, 100 ether);
        assertEq(before - mallory.balance, a0, "the payer did not get everything back but the price");
        assertEq(alice.balance, aliceEth, "someone else's ETH moved");
        assertEq(address(hook).balance, 0, "ETH was left in the hook");
        assertEq(address(manager).balance - pmBefore, a0, "the PoolManager took more than the price");
        _assertBooks(_extra());
    }

    /// @notice Sending too little ETH reverts and changes nothing: the hook never covers a shortfall from anyone's
    ///         ETH, and an ERC-20 pool's deposit sends every wei it was given back.
    function test_stranger_S2_underpaidEthRevertsAndAnErc20PoolRefundsAllOfIt() public {
        (uint256 c0, uint256 c1) = lens.cost(hook, keyN.toId(), SHARES);
        vm.prank(mallory);
        vm.expectRevert();
        hook.deposit{value: c0 - 1}(keyN, SHARES, type(uint256).max, type(uint256).max);
        vm.prank(mallory);
        vm.expectRevert();
        hook.deposit(keyN, SHARES, type(uint256).max, type(uint256).max);
        assertEq(_shares(keyN, mallory), 0, "an underpaid deposit minted shares");
        assertEq(address(hook).balance, 0);
        // An exact payment works, to the wei.
        uint256 before = mallory.balance;
        (uint256 a0, uint256 a1) = _depN(keyN, mallory, SHARES, c0);
        assertEq(a0, c0);
        assertEq(a1, c1);
        assertEq(before - mallory.balance, c0);

        // ETH sent with a deposit into a pool that takes none comes back whole.
        before = mallory.balance;
        _depN(key, mallory, SHARES, 7 ether);
        assertEq(mallory.balance, before, "ETH sent to an ERC-20 pool was kept");
        assertEq(address(hook).balance, 0);
    }

    // ── ETH forced in or sent in: a donation and nothing more (S1, S7) ───────────────────────

    /// @notice ETH that reaches the hook without a deposit (sent to its receiver, or pushed in by self-destruct) is
    ///         credited to no one: no shares, no idle record, no change in anyone's redeemable amounts. The next
    ///         native depositor is refunded it with its change, so a stranger can gain what was donated and never more, and never
    ///         a provider's money.
    function test_stranger_S1_ethPushedIntoTheHookIsAtMostADonation() public {
        uint256[4] memory owed = _owedNow();
        uint256 idleBefore = lens.state(hook, keyN.toId()).idle0;
        uint256 supplyBefore = hook.totalSupply(_sid(keyN));

        (bool sent,) = address(hook).call{value: 1 ether}("");
        assertTrue(sent, "the receiver refused a plain ETH send");
        new StrangerHookLpForcer{value: 2 ether}(payable(address(hook)));
        assertEq(address(hook).balance, 3 ether);

        assertEq(lens.state(hook, keyN.toId()).idle0, idleBefore, "pushed ETH was recorded as a pool's");
        assertEq(hook.totalSupply(_sid(keyN)), supplyBefore, "pushed ETH minted shares");
        uint256[4] memory after1 = _owedNow();
        for (uint256 i; i < 4; i++) {
            assertEq(after1[i], owed[i], "pushed ETH changed what a provider is owed");
        }

        // A deposit that sends no ETH (an ERC-20 pool) neither pays out nor is made to revert by it.
        _dep(key, mallory, SHARES);
        assertEq(address(hook).balance, 3 ether, "a deposit that sent no ETH moved the donation");

        // The first native depositor after it takes the donation back with its own change; no more than that.
        uint256 aliceEth = alice.balance;
        uint256 pay = mallory.balance;
        (uint256 spent,) = _depN(keyN, mallory, SHARES, 100 ether);
        assertEq(mallory.balance + spent - pay, 3 ether, "the donation was not what the next depositor collected");
        assertEq(address(hook).balance, 0);
        assertEq(alice.balance, aliceEth, "a provider's ETH moved");
        uint256[4] memory after2 = _owedNow();
        for (uint256 i; i < 4; i++) {
            assertEq(after2[i], owed[i], "the sweep changed what a provider is owed");
        }
        _assertBooks(_extra());
    }

    /// @dev What alice (native pool) and bob (ERC-20 pool) would each be paid for all their shares now.
    function _owedNow() internal returns (uint256[4] memory o) {
        (o[0], o[1]) = _redeem(keyN, alice);
        (o[2], o[3]) = _redeem(key, bob);
    }

    /// @notice A native deposit works the same whatever ETH was pushed in beforehand, and a depositor who sends too
    ///         little ETH is never covered by more than what was donated.
    function test_stranger_S2_pushedEthCoversNoMoreThanItself() public {
        (uint256 c0,) = lens.cost(hook, keyN.toId(), SHARES);
        new StrangerHookLpForcer{value: 1 ether}(payable(address(hook)));
        uint256 before = mallory.balance;
        vm.prank(mallory);
        hook.deposit{value: c0 - 0.5 ether}(keyN, SHARES, type(uint256).max, type(uint256).max);
        // The donation covered the shortfall and the rest of it came back: the stranger's total cost is never below
        // the price less what was donated.
        assertGe(before - mallory.balance + 1 ether, c0, "the stranger paid less than the price less the donation");
        assertEq(address(hook).balance, 0);
        // With nothing donated, the same shortfall reverts.
        vm.prank(bob);
        vm.expectRevert();
        hook.deposit{value: c0 - 0.5 ether}(keyN, SHARES, type(uint256).max, type(uint256).max);
    }

    // ── a hostile depositor (S3, S6) ─────────────────────────────────────────────────────────

    /// @notice A depositor that refuses its refund, or burns its gas in it, can fail only its own deposit; nobody
    ///         else's deposit or exit is touched, and nothing is minted.
    function test_stranger_S3_aDepositorThatRefusesItsRefundOnlyBlocksItself() public {
        uint256 supply = hook.totalSupply(_sid(keyN));
        wallet.setMode(1);
        vm.expectRevert(Access0x1V4Hook.EthRefundFailed.selector);
        wallet.deposit{value: 100 ether}(keyN, SHARES);
        wallet.setMode(2);
        vm.expectRevert(Access0x1V4Hook.EthRefundFailed.selector);
        wallet.deposit{gas: 6_000_000, value: 100 ether}(keyN, SHARES);
        assertEq(hook.totalSupply(_sid(keyN)), supply, "a failed deposit minted shares");
        assertEq(_shares(keyN, address(wallet)), 0);
        assertEq(address(hook).balance, 0);

        // Everyone else goes on: a deposit and a full exit.
        _depN(keyN, bob, SHARES, 100 ether);
        _wd(keyN, bob, _shares(keyN, bob));
        _wd(keyN, alice, _shares(keyN, alice));
        assertEq(_shares(keyN, alice), 0);
        _assertBooks(_extra());
    }

    /// @notice A depositor that acts from inside its refund (after the lock closed) can move only its own shares:
    ///         every pull from a victim is refused, and the books are whole after.
    function test_stranger_S6_aDepositorReenteringFromItsRefundTakesNothing() public {
        wallet.setMode(3);
        uint256 aliceShares = _shares(keyN, alice);
        (uint256 a0, uint256 a1) = _redeem(keyN, alice);
        wallet.deposit{value: 100 ether}(keyN, SHARES);
        assertEq(wallet.stolen(), 0, "a victim's shares moved");
        assertGt(wallet.refused(), 0, "the attack did not run");
        assertEq(_shares(keyN, alice), aliceShares, "alice's shares changed");
        (uint256 b0, uint256 b1) = _redeem(keyN, alice);
        assertGe(b0 + 1, a0, "alice lost ETH to a re-entering depositor");
        assertGe(b1 + 1, a1);
        assertEq(address(hook).balance, 0, "ETH was left in the hook");
        _assertBooks(_extra());
    }

    // ── hostile recipients of a withdrawal (S3, S6, S7) ──────────────────────────────────────

    function _walletHolds() internal returns (uint256 mine) {
        (uint256 c0,) = lens.cost(hook, keyN.toId(), SHARES);
        wallet.deposit{value: c0}(keyN, SHARES);
        mine = _shares(keyN, address(wallet));
        assertGt(mine, 0);
    }

    /// @notice A recipient that refuses ETH, or burns its gas, blocks only the withdrawal that names it: its shares
    ///         stay, nothing is lost, and every other exit goes on. The owner can always exit to another address.
    function test_stranger_S3_aRecipientThatRefusesOrBurnsOnlyBlocksItsOwnExit() public {
        uint256 mine = _walletHolds();
        wallet.setMode(1);
        vm.expectRevert();
        wallet.withdraw(keyN, mine, address(wallet));
        wallet.setMode(2);
        vm.expectRevert();
        wallet.withdraw{gas: 6_000_000}(keyN, mine, address(wallet));
        assertEq(_shares(keyN, address(wallet)), mine, "a refused exit burned shares");

        // Others are untouched, and the wallet itself leaves by naming a plain address.
        _wd(keyN, alice, _shares(keyN, alice));
        wallet.withdraw(keyN, mine, mallory);
        assertEq(_shares(keyN, address(wallet)), 0);
        _assertBooks(_extra());
    }

    /// @notice A recipient that acts from inside the payment (while the lock is open) cannot enter the hook again,
    ///         cannot pull a victim's shares, and cannot change what anyone else is owed.
    function test_stranger_S6_aRecipientReenteringFromTheExitTakesNothing() public {
        uint256 mine = _walletHolds();
        (uint256 a0, uint256 a1) = _redeem(keyN, alice);
        wallet.setMode(3);
        wallet.withdraw(keyN, mine, address(wallet));
        assertEq(wallet.stolen(), 0, "a victim's shares moved from inside an exit");
        assertEq(wallet.ownCalls(), 0, "the hook let a call in while the lock was open");
        assertGt(wallet.refused(), 0, "the attack did not run");
        (uint256 b0, uint256 b1) = _redeem(keyN, alice);
        assertGe(b0 + 1, a0, "alice lost ETH to a re-entering recipient");
        assertGe(b1 + 1, a1);
        assertEq(address(hook).balance, 0);
        _assertBooks(_extra());
    }

    /// @notice A recipient that is the hook, the PoolManager, the token itself or the zero address loses the caller's
    ///         own tokens and nothing else: no one else's redeemable amount, no price and no book changes, and the
    ///         tokens that land loose are no one's claim.
    function test_stranger_S7_oddRecipientsCostOnlyTheCaller() public {
        address[4] memory odd = [address(hook), address(manager), address(0), address(_t0())];
        (uint256 a0, uint256 a1) = _redeem(key, alice);
        (uint256 c0, uint256 c1) = lens.cost(hook, key.toId(), SHARES);
        for (uint256 i; i < odd.length; i++) {
            _exitTo(odd[i]);
        }
        (uint256 b0, uint256 b1) = _redeem(key, alice);
        assertGe(b0 + 1, a0, "someone's token0 was lost to an odd recipient");
        assertGe(b1 + 1, a1);
        (uint256 d0, uint256 d1) = lens.cost(hook, key.toId(), SHARES);
        assertApproxEqAbs(d0, c0, 8, "loose tokens changed the price of shares");
        assertApproxEqAbs(d1, c1, 8);
        _assertBooks(_noExtra());
    }

    /// @dev The stranger buys shares and sells them to `to`; the stranger gets nothing, `to` gets all of it.
    function _exitTo(address to) internal {
        _dep(key, mallory, SHARES);
        (uint256 m0, uint256 m1) = _tok(mallory);
        uint256 held = _t0().balanceOf(to);
        uint256 mine = _shares(key, mallory);
        vm.prank(mallory);
        (uint256 o0,) = hook.withdraw(key, mine, 0, 0, to);
        (uint256 n0, uint256 n1) = _tok(mallory);
        assertEq(n0, m0, "the caller was paid though it named another recipient");
        assertEq(n1, m1);
        // The PoolManager paying itself changes no balance: the tokens stay where they were and are no one's.
        uint256 expected = to == address(manager) ? 0 : o0;
        assertEq(_t0().balanceOf(to) - held, expected, "the named recipient did not get the token0");
        assertEq(_shares(key, mallory), 0);
    }

    // ── a hostile pool on the same hook (S13) ────────────────────────────────────────────────

    /// @notice A pool whose token reverts, burns its gas or reaches for a victim's shares in the middle of the hook's
    ///         own unlock, run by a stranger who is also its curator, changes nothing in another pool on the same
    ///         hook: swaps and exits go on, the books and claims stay whole, and no victim's shares move.
    function test_stranger_S13_aHostilePoolsTokenNeverTouchesAnotherPool() public {
        for (uint8 mode = 1; mode <= 3; mode++) {
            uint256 snap = vm.snapshotState();
            _hostilePool(mode);
            vm.revertToState(snap);
        }
    }

    function _hostilePool(uint8 mode) internal {
        StrangerHookLpToken evil = new StrangerHookLpToken("Evil", "EVIL");
        evil.mint(mallory, FUNDS);
        vm.prank(mallory);
        evil.approve(address(hook), type(uint256).max);
        bool evilFirst = address(evil) < Currency.unwrap(currency0);
        PoolKey memory xp = _keyOf(evilFirst ? Currency.wrap(address(evil)) : currency0, 321);
        if (!evilFirst) xp.currency1 = Currency.wrap(address(evil));
        _open(xp, mallory);
        _dep(xp, mallory, SHARES);
        // Trade in both pools so each holds earned fees as idle tokens, the claims the hook keeps for every pool.
        evil.mint(address(this), FUNDS);
        evil.approve(address(swapRouter), type(uint256).max);
        _swap(key, true, 1e17);
        _swap(key, false, 1e17);
        _swap(xp, true, 1e17);
        _swap(xp, false, 1e17);
        _dep(key, bob, 1e18);
        _dep(xp, mallory, 1e18);
        _dep(keyB, alice, SHARES);
        _swap(key, true, 1e16); // a trade that leaves the pool off its first mix: the baseline is taken after it
        (uint256 a0, uint256 a1) = _redeem(key, alice);
        (uint256 b0, uint256 b1) = _redeem(keyB, alice);

        evil.arm(mode, hook, _sid(key), alice);
        // The hostile pool's own exit and deposit, with the gas a caller would give them.
        vm.prank(mallory);
        (bool ok,) =
            address(hook).call{gas: 4_000_000}(abi.encodeCall(Access0x1V4Hook.withdraw, (xp, 1e18, 0, 0, mallory)));
        vm.prank(mallory);
        (bool ok2,) = address(hook).call{gas: 4_000_000}(
            abi.encodeCall(Access0x1V4Hook.deposit, (xp, 1e18, type(uint256).max, type(uint256).max))
        );
        assertEq(ok || ok2, mode == 3, "a hostile token's modes 1 and 2 must stop only its own pool's calls");
        assertEq(evil.stolen(), 0, "the hostile token took a victim's shares");

        // The other pools are as they were, and go on as usual: a swap, an exit, a deposit.
        (uint256 c0, uint256 c1) = _redeem(key, alice);
        assertGe(c0 + 1, a0, "alice's pool lost token0 to the hostile pool");
        assertGe(c1 + 1, a1, "alice's pool lost token1 to the hostile pool");
        (uint256 d0, uint256 d1) = _redeem(keyB, alice);
        assertEq(d0, b0, "pool B was changed by the hostile pool");
        assertEq(d1, b1);
        _swap(key, false, 1e16);
        _wd(key, alice, _shares(key, alice));
        _dep(key, mallory, SHARES);
        assertEq(_shares(key, alice), 0);
        _assertSharedClaims(xp);
    }

    /// @dev The hook's claims on token0 cover what every pool that holds token0 says it keeps idle.
    function _assertSharedClaims(PoolKey memory xp) internal view {
        Access0x1V4Hook.State memory s = lens.state(hook, xp.toId());
        uint256 shared = xp.currency0.toId() == currency0.toId() ? s.idle0 : s.idle1;
        shared += lens.state(hook, key.toId()).idle0 + lens.state(hook, keyB.toId()).idle0;
        assertGe(manager.balanceOf(address(hook), currency0.toId()), shared, "the hostile pool ate shared claims");
    }
}

contract StrangerHookLpNativeRouted is StrangerHookLpNativeSuite {
    function _cow() internal pure override returns (bool) {
        return false;
    }
}

contract StrangerHookLpNativeCoW is StrangerHookLpNativeSuite {
    function _cow() internal pure override returns (bool) {
        return true;
    }
}
