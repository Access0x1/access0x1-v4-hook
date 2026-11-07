// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {StrangerHookLpBase, StrangerHookLpToken, StrangerHookLpWallet} from "test/utils/StrangerHookLp.sol";
import {SettableCredential} from "test/utils/SettableCredential.sol";
import {
    RevertingPlugin,
    BurnerPlugin,
    BombPlugin,
    ThiefPlugin,
    ReentrantPlugin,
    RecursivePlugin,
    MoodyPlugin,
    DeltaPlugin
} from "test/utils/Plugins.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {ERC6909} from "@openzeppelin/contracts/token/ERC6909/ERC6909.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";

/// @notice A stranger against `migrate` (shares of one pool into another pool of the same pair, in one call): whose
///         shares move, which keys are believed, what a migration can mint, the gates of the target, hostile plug-ins
///         and hostile payees. Runs in both modes.
abstract contract StrangerHookLpMigrateSuite is StrangerHookLpBase {
    using PoolIdLibrary for PoolKey;

    ThiefPlugin internal thief;
    ReentrantPlugin internal reent;

    function setUp() public virtual override {
        super.setUp();
        _dep(key, alice, SHARES);
        _dep(keyB, bob, SHARES);
        _dep(key, mallory, SHARES);
    }

    // ── whose shares move (S1, S5) ───────────────────────────────────────────────────────────

    /// @notice A migration moves the caller's own shares and nobody else's: a stranger without shares cannot migrate
    ///         anyone's, even one who was made an operator or given an allowance, or whose transaction origin is the
    ///         victim; a stranger with shares leaves every other holder in both pools untouched.
    function test_stranger_S1_migrateMovesOnlyTheCallersShares() public {
        address nobody = makeAddr("nobody");
        uint256 held = _shares(key, alice);
        vm.prank(alice);
        hook.setOperator(nobody, true);
        vm.prank(alice);
        hook.approve(nobody, _sid(key), type(uint256).max);

        vm.prank(nobody);
        vm.expectRevert(abi.encodeWithSelector(ERC6909.ERC6909InsufficientBalance.selector, nobody, 0, 1, _sid(key)));
        hook.migrate(key, keyB, 1, 0);
        vm.prank(nobody, alice);
        vm.expectRevert();
        hook.migrate(key, keyB, held, 0);
        assertEq(_shares(key, alice), held, "alice's shares were migrated by someone else");
        assertEq(_shares(keyB, nobody), 0);

        // A stranger who holds shares migrates hers only.
        uint256 bobB = _shares(keyB, bob);
        uint256 all = _shares(key, mallory);
        vm.prank(mallory);
        hook.migrate(key, keyB, all, 0);
        assertEq(_shares(key, alice), held, "alice's shares changed");
        assertEq(_shares(keyB, bob), bobB, "bob's shares changed");
        assertEq(_shares(key, mallory), 0);
        assertGt(_shares(keyB, mallory), 0);
        _assertBooks(_noExtra());
    }

    /// @notice Keys the caller makes up are refused and move nothing: a target that was never opened, a source that
    ///         was never opened, a pair that does not match, a hostile token that is never called.
    function test_stranger_S5_migrateKeysTheCallerMadeUpMoveNothing() public {
        uint256 held = _shares(key, mallory);
        (uint256 m0, uint256 m1) = _tok(mallory);
        PoolKey memory unopened = _keyOf(currency0, 777);
        PoolKey memory other = _keyOf(currency0, FEE);
        other.hooks = IHooks(address(manager));
        PoolKey memory wrongPair = _keyOf(currency0, FEE);
        wrongPair.currency1 = Currency.wrap(address(0xbeef));

        vm.startPrank(mallory);
        vm.expectRevert(Access0x1V4Hook.Slippage.selector); // an unopened target has no shares to buy
        hook.migrate(key, unopened, held, 0);
        vm.expectRevert(Access0x1V4Hook.Slippage.selector);
        hook.migrate(key, other, held, 0);
        vm.expectRevert(Access0x1V4Hook.UnknownPool.selector);
        hook.migrate(unopened, keyB, 1, 0);
        vm.expectRevert(Access0x1V4Hook.UnknownPool.selector);
        hook.migrate(other, keyB, 1, 0);
        vm.expectRevert(Access0x1V4Hook.NotSamePair.selector);
        hook.migrate(key, wrongPair, held, 0);
        vm.expectRevert(Access0x1V4Hook.NotSamePair.selector);
        hook.migrate(wrongPair, key, held, 0);
        vm.stopPrank();
        assertEq(_shares(key, mallory), held, "a refused migration burned shares");
        (uint256 n0, uint256 n1) = _tok(mallory);
        assertEq(n0, m0);
        assertEq(n1, m1);
    }

    /// @notice A pair made of a hostile token and a good one, opened by no one on this hook, is refused before the
    ///         hook calls the token even once.
    function test_stranger_S5_migrateBetweenMadeUpHostilePoolsNeverCallsTheirToken() public {
        StrangerHookLpToken evil = new StrangerHookLpToken("Evil", "EVIL");
        (Currency lo, Currency hi) = address(evil) < Currency.unwrap(currency1)
            ? (Currency.wrap(address(evil)), currency1)
            : (currency1, Currency.wrap(address(evil)));
        PoolKey memory a =
            PoolKey({currency0: lo, currency1: hi, fee: 100, tickSpacing: TICK_SPACING, hooks: IHooks(address(hook))});
        PoolKey memory b = a;
        b.fee = 200;
        vm.prank(mallory);
        vm.expectRevert(Access0x1V4Hook.UnknownPool.selector);
        hook.migrate(a, b, 1, 0);
        assertEq(evil.calls(), 0, "a made-up pool reached the hostile token");
    }

    // ── a migration mints nothing (S2, S10, S13) ─────────────────────────────────────────────

    /// @dev What the old shares would redeem for [0,1], what the wallet got back [2,3], the shares minted [4]. `landed`
    ///      is false when the migration reverted; then nothing may have moved.
    function _scenario(uint256 shares, bool sameKey, uint256 churn)
        internal
        returns (uint256[5] memory r, bool landed)
    {
        for (uint256 i; i < churn; i++) {
            _swap(key, true, 1e17);
            _swap(key, false, 1e17);
        }
        uint256 snap = vm.snapshotState();
        vm.prank(mallory);
        (r[0], r[1]) = hook.withdraw(key, shares, 0, 0, mallory);
        vm.revertToState(snap);

        (uint256 m0, uint256 m1) = _tok(mallory);
        uint256 held = _shares(key, mallory);
        vm.prank(mallory);
        try hook.migrate(key, sameKey ? key : keyB, shares, 1) returns (uint256 out) {
            landed = true;
            r[4] = out;
        } catch {
            // A migration that does not land moves nothing. (After trading in the pool it can revert with a Panic:
            // that is test/findings/HookLp-02.t.sol.txt, kept apart so that this test measures value, not liveness.)
            (uint256 n0, uint256 n1) = _tok(mallory);
            assertEq(_shares(key, mallory), held, "a reverted migration burned shares");
            assertEq(n0 + n1, m0 + m1, "a reverted migration moved tokens");
            return (r, false);
        }
        (uint256 n2, uint256 n3) = _tok(mallory);
        r[2] = n2 - m0;
        r[3] = n3 - m1;
    }

    /// @notice Whatever is migrated, wherever, after any trading: the wallet refund plus what the new shares redeem for
    ///         is never more than what the old shares redeemed for, and the target's other provider loses nothing.
    ///         With no trading in either pool the migration must land.
    function testFuzz_stranger_S2_migrationNeverMintsValue(uint256 shares, bool sameKey, uint256 churn) public {
        shares = bound(shares, 1e9, _shares(key, mallory));
        churn = bound(churn, 0, 1);
        uint256[2] memory before = _othersOwed(sameKey);
        (uint256[5] memory r, bool landed) = _scenario(shares, sameKey, churn);
        if (!landed) {
            assertGt(churn, 0, "a migration between pools that have not traded reverted");
            return;
        }
        (uint256 x0, uint256 x1) = _redeem(sameKey ? key : keyB, mallory);
        if (sameKey) {
            // Her holding in the same pool is the old remainder and the new shares: only the new ones are measured.
            uint256 total = _shares(key, mallory);
            x0 = x0 * r[4] / total;
            x1 = x1 * r[4] / total;
        }
        assertLe(r[2] + x0, r[0], "the migration paid out more token0 than the old shares were worth");
        assertLe(r[3] + x1, r[1], "the migration paid out more token1 than the old shares were worth");
        // Inside one pool a share is a share: a round trip through it never makes more shares than it burned.
        if (sameKey) assertLe(r[4], shares, "a migration into its own pool minted more shares than it burned");
        uint256[2] memory after1 = _othersOwed(sameKey);
        assertGe(after1[0] + 1, before[0], "another provider lost token0 to a migration");
        assertGe(after1[1] + 1, before[1], "another provider lost token1 to a migration");
    }

    /// @dev What the target pool's other provider would be paid now: bob in pool B, or alice in pool A.
    function _othersOwed(bool sameKey) internal returns (uint256[2] memory o) {
        (o[0], o[1]) = sameKey ? _redeem(key, alice) : _redeem(keyB, bob);
    }

    /// @notice A slippage floor above what the target can mint reverts the whole call and leaves every balance as it
    ///         was; a floor of zero cannot be used to take zero shares for something.
    function test_stranger_S2_migrateFloorsAreHonoured() public {
        uint256 held = _shares(key, mallory);
        (uint256 m0, uint256 m1) = _tok(mallory);
        vm.startPrank(mallory);
        vm.expectRevert(Access0x1V4Hook.Slippage.selector);
        hook.migrate(key, keyB, held, type(uint256).max);
        vm.expectRevert(Access0x1V4Hook.Slippage.selector);
        hook.migrate(key, keyB, held, held * 2);
        vm.expectRevert(Access0x1V4Hook.Slippage.selector);
        hook.migrate(key, keyB, 0, 0); // nothing in, no shares out: never a free call that mints
        vm.stopPrank();
        assertEq(_shares(key, mallory), held);
        assertEq(_shares(keyB, mallory), 0);
        (uint256 n0, uint256 n1) = _tok(mallory);
        assertEq(n0 + n1, m0 + m1);
    }

    // ── the gates of the target pool (S4) ────────────────────────────────────────────────────

    function _gated(uint24 fee, uint128 cap) internal returns (PoolKey memory k, SettableCredential cred) {
        cred = new SettableCredential();
        k = _keyOf(currency0, fee);
        Access0x1V4Hook.Rules memory r = _rules(curatorB);
        r.credential = address(cred);
        r.credentialId = keccak256("LP");
        r.capStart = cap;
        r.capMax = cap;
        vm.prank(curatorB);
        hook.openPool(k, r, _bounds());
        cred.set(bob, keccak256("LP"), true);
    }

    /// @notice A stranger without the credential cannot reach a gated pool by migrating into it, nor by buying shares;
    ///         with it she can. (Moving existing shares to her is not new money and is not gated.)
    function test_stranger_S4_migrationCannotEnterAPoolItsGateRefuses() public {
        (PoolKey memory k, SettableCredential cred) = _gated(150, type(uint128).max);
        _dep(k, bob, SHARES);
        uint256 held = _shares(key, mallory);
        vm.startPrank(mallory);
        vm.expectRevert(Access0x1V4Hook.NotCredentialed.selector);
        hook.migrate(key, k, held, 0);
        vm.expectRevert(Access0x1V4Hook.NotCredentialed.selector);
        hook.deposit(k, SHARES, type(uint256).max, type(uint256).max);
        vm.stopPrank();
        assertEq(_shares(key, mallory), held, "a refused migration burned shares");
        assertEq(_shares(k, mallory), 0);

        cred.set(mallory, keccak256("LP"), true);
        vm.prank(mallory);
        hook.migrate(key, k, held, 0);
        assertGt(_shares(k, mallory), 0);
    }

    /// @notice A pool's capacity is never passed by a stranger: neither a deposit nor a migration may leave its value
    ///         above the cap.
    function test_stranger_S4_capacityIsNeverPassedByADepositOrAMigration() public {
        (PoolKey memory k,) = _gated(160, 8e19);
        _dep(k, bob, 1e20);
        (uint256 v, uint256 cap) = lens.valueAndCap(hook, k.toId());
        assertLe(v, cap);
        vm.prank(mallory);
        vm.expectRevert();
        hook.deposit(k, 1e22, type(uint256).max, type(uint256).max);
        _dep(key, mallory, 1e22); // buy a lot of shares of the open pool, then try to move them all in
        uint256 all = _shares(key, mallory);
        vm.prank(mallory);
        vm.expectRevert();
        hook.migrate(key, k, all, 0);
        (v, cap) = lens.valueAndCap(hook, k.toId());
        assertLe(v, cap, "a pool passed its capacity");
    }

    // ── hostile plug-ins on every entry point (S6, S13) ──────────────────────────────────────

    function _openPlug(PoolKey memory k, address plugin) internal {
        Access0x1V4Hook.Rules memory r = _rules(curator);
        r.plugin = plugin;
        vm.prank(curator);
        hook.openPool(k, r, _bounds());
    }

    /// @dev The same five calls by the same stranger on pool `p`: buy, push shares to bob, pull them back with an
    ///      allowance, sell some, migrate the rest into pool B. Returns what was paid, received and held.
    function _script(PoolKey memory p) internal returns (uint256[7] memory r) {
        (uint256 m0, uint256 m1) = _tok(mallory);
        (r[0], r[1]) = _dep(p, mallory, SHARES);
        uint256 sid = _sid(p);
        vm.prank(mallory);
        hook.transfer(bob, sid, 1e20);
        vm.prank(bob);
        hook.approve(mallory, sid, 5e19);
        vm.prank(mallory);
        hook.transferFrom(bob, mallory, sid, 5e19);
        _wd(p, mallory, 1e20);
        uint256 rest = _shares(p, mallory);
        vm.prank(mallory);
        r[2] = hook.migrate(p, keyB, rest, 0);
        r[3] = _shares(p, bob);
        r[4] = _shares(keyB, mallory);
        (uint256 n0, uint256 n1) = _tok(mallory);
        r[5] = m0 - n0;
        r[6] = m1 - n1;
    }

    /// @notice A pool's plug-in, hostile in every way there is (reverts, burns its gas, answers with a blob, tries to
    ///         take shares, re-enters, recurses, changes mood, opens a delta), changes nothing: deposit, transfer,
    ///         transferFrom, withdraw and migrate on a plug-in pool leave exactly the balances the same calls leave on
    ///         a twin pool with none, and the thief takes nothing.
    function test_stranger_S6_hostilePluginsChangeNothingAndBlockNothing() public {
        thief = new ThiefPlugin(hook);
        reent = new ReentrantPlugin(hook);
        MoodyPlugin moody = new MoodyPlugin();
        address[8] memory plugs = [
            address(new RevertingPlugin()),
            address(new BurnerPlugin()),
            address(new BombPlugin()),
            address(thief),
            address(reent),
            address(new RecursivePlugin(hook)),
            address(moody),
            address(new DeltaPlugin(manager))
        ];
        for (uint256 i; i < plugs.length; i++) {
            for (uint8 mood = 1; mood <= (plugs[i] == address(moody) ? 3 : 1); mood++) {
                moody.setMood(mood);
                _twinRound(plugs[i], uint24(1000 + 2 * i + 20 * mood));
            }
        }
        assertEq(thief.stolen(), 0, "a plug-in took shares or tokens");
    }

    function _twinRound(address plugin, uint24 fee) internal {
        PoolKey memory withPlugin = _keyOf(currency0, fee);
        PoolKey memory twin = _keyOf(currency0, fee + 1);
        _openPlug(withPlugin, plugin);
        _open(twin, curator);
        _dep(withPlugin, alice, SHARES);
        _dep(twin, alice, SHARES);
        // The two plug-ins that act on a pool need to be told which one.
        if (plugin == address(thief)) thief.setKey(withPlugin);
        if (plugin == address(reent)) reent.setKey(withPlugin);
        uint256 snap = vm.snapshotState();
        uint256[7] memory a = _script(withPlugin);
        vm.revertToState(snap);
        uint256[7] memory b = _script(twin);
        for (uint256 j; j < 7; j++) {
            assertEq(a[j], b[j], "a plug-in changed what an entry point did");
        }
    }

    // ── hostile payees of a native migration (S3, S6) ────────────────────────────────────────

    /// @notice Native pools: a wallet that refuses the ETH a migration pays back blocks only its own migration; one that
    ///         re-enters from that payment cannot enter the hook (the lock is open), cannot pull a victim's shares, and
    ///         the call lands.
    function test_stranger_S6_aMigratingWalletReenteringFromTheRefundTakesNothing() public {
        PoolKey memory n2 = _keyOf(Currency.wrap(address(0)), 500);
        // The target opens a little above the source's price, so it needs less ETH per token than it is paid and
        // part of the ETH comes back to the owner: that payment is the call the wallet answers.
        ref.setTick(300);
        _open(n2, curatorB);
        _depN(n2, bob, SHARES, 100 ether);
        ref.setTick(0);
        _depN(keyN, alice, SHARES, 100 ether);
        StrangerHookLpWallet wallet = new StrangerHookLpWallet(hook);
        _t1().mint(address(wallet), FUNDS);
        wallet.approveHook(address(_t1()));
        vm.deal(address(wallet), 500 ether);
        wallet.aim(keyN, n2, alice);
        (uint256 c0,) = lens.cost(hook, keyN.toId(), SHARES);
        wallet.deposit{value: c0}(keyN, SHARES);
        uint256 mine = _shares(keyN, address(wallet));
        uint256 aliceHeld = _shares(keyN, alice);

        wallet.setMode(1);
        vm.expectRevert();
        wallet.migrate(keyN, n2, mine);
        assertEq(_shares(keyN, address(wallet)), mine, "a refused migration burned shares");

        wallet.setMode(3);
        wallet.migrate(keyN, n2, mine);
        assertEq(wallet.stolen(), 0, "a victim's shares moved from inside a migration");
        assertEq(wallet.ownCalls(), 0, "the hook let a call in while the lock was open");
        assertGt(wallet.refused(), 0, "the attack did not run");
        assertEq(_shares(keyN, alice), aliceHeld, "alice's shares changed");
        assertEq(address(hook).balance, 0, "ETH was left in the hook");
    }
}

contract StrangerHookLpMigrateRouted is StrangerHookLpMigrateSuite {
    function _cow() internal pure override returns (bool) {
        return false;
    }
}

contract StrangerHookLpMigrateCoW is StrangerHookLpMigrateSuite {
    function _cow() internal pure override returns (bool) {
        return true;
    }
}
