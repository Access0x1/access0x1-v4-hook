// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Mandate} from "../src/Mandate.sol";
import {PrivateSwap, IEligibility} from "../src/helpers/PrivateSwap.sol";

/// An eligibility list a test sets by hand: which tokens are restricted, which accounts may hold them.
contract ListEligibility is IEligibility {
    mapping(address => bool) public restricted;
    mapping(address => bool) public eligible;

    function setRestricted(address token, bool yes) external {
        restricted[token] = yes;
    }

    function setEligible(address account, bool yes) external {
        eligible[account] = yes;
    }
}

/// An eligibility contract that reverts on every question.
contract BrokenEligibility {
    fallback() external {
        revert("down");
    }
}

/// Private swaps, from the outside: what must never happen, and what must always stay open (08 part S).
contract PrivateSwapTest is Fixture {
    using PoolIdLibrary for PoolKey;

    PrivateSwap desk;
    uint256 issuerKey = 0xA11CE;
    address issuer;
    address safe = makeAddr("safe");
    address relayer = makeAddr("relayer");
    address payee = makeAddr("payee");
    address wallet2 = makeAddr("wallet2");

    bytes32 constant TAG = keccak256("person-one");
    bytes32 constant TAG2 = keccak256("person-two");
    bytes32 constant SALT = keccak256("salt");

    function setUp() public override {
        super.setUp();
        _open();
        _fund(alice);
        _join(alice, 1e18);
        issuer = vm.addr(issuerKey);
        desk = new PrivateSwap(hook, issuer, safe, IEligibility(address(0)));
        _fundFor(bob);
        _fundFor(wallet2);
        vm.roll(100);
    }

    function _fundFor(address who) internal {
        token0.mint(who, 1e30);
        token1.mint(who, 1e30);
        vm.startPrank(who);
        token0.approve(address(desk), type(uint256).max);
        token1.approve(address(desk), type(uint256).max);
        vm.stopPrank();
    }

    // ---- helpers, written from the EIP-712 rules, not from the contract ----

    function _digest(address wallet, bytes32 tag, uint64 issuedAt, uint64 expiresAt) internal view returns (bytes32) {
        bytes32 domain = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256("PrivateSwap"),
                keccak256("1"),
                block.chainid,
                address(desk)
            )
        );
        bytes32 structHash = keccak256(
            abi.encode(
                keccak256("PrivateBinding(address wallet,bytes32 tag,uint64 issuedAt,uint64 expiresAt)"),
                wallet,
                tag,
                issuedAt,
                expiresAt
            )
        );
        return keccak256(abi.encodePacked("\x19\x01", domain, structHash));
    }

    function _sig(uint256 pk, address wallet, bytes32 tag, uint64 issuedAt, uint64 expiresAt)
        internal
        view
        returns (bytes memory)
    {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, _digest(wallet, tag, issuedAt, expiresAt));
        return abi.encodePacked(r, s, v);
    }

    function _bind(address wallet, bytes32 tag) internal {
        uint64 issuedAt = uint64(block.timestamp);
        uint64 expiresAt = uint64(block.timestamp + 30 days);
        bytes memory sig = _sig(issuerKey, wallet, tag, issuedAt, expiresAt);
        vm.prank(wallet);
        desk.bind(tag, issuedAt, expiresAt, sig);
    }

    function _order(bool zeroForOne, uint128 amountIn, uint128 minOut, address to)
        internal
        view
        returns (PrivateSwap.Order memory)
    {
        return PrivateSwap.Order(key, zeroForOne, amountIn, minOut, to, uint64(block.timestamp + 1 hours));
    }

    function _seal(address wallet, PrivateSwap.Order memory o) internal returns (bytes32 c) {
        c = keccak256(abi.encode(block.chainid, address(desk), o, SALT));
        vm.prank(wallet);
        desk.seal(c);
    }

    function _next() internal {
        vm.roll(block.number + 1);
        vm.warp(block.timestamp + 12);
    }

    /// The desk ends every money test holding nothing: neither of the pool's tokens, and no native ETH.
    function _deskHoldsNothing() internal view {
        assertEq(token0.balanceOf(address(desk)), 0, "token0 stayed in the desk");
        assertEq(token1.balanceOf(address(desk)), 0, "token1 stayed in the desk");
        assertEq(address(desk).balance, 0, "ETH stayed in the desk");
    }

    function _run(address sender, address wallet, PrivateSwap.Order memory o) internal returns (uint256) {
        vm.prank(sender);
        return desk.run(wallet, o, SALT);
    }

    // ---- an unverified wallet cannot swap privately ----

    function test_anUnboundWallet_cannotSeal() public {
        vm.prank(stranger);
        vm.expectRevert(PrivateSwap.NotBound.selector);
        desk.seal(keccak256("anything"));
        assertFalse(desk.canSeal(stranger));
    }

    function test_bind_refusesAnyoneButTheIssuer_andAWrongWallet() public {
        uint64 t = uint64(block.timestamp);
        uint64 e = uint64(block.timestamp + 1 days);
        bytes memory forged = _sig(0xBAD, bob, TAG, t, e);
        vm.prank(bob);
        vm.expectRevert(PrivateSwap.BadSignature.selector);
        desk.bind(TAG, t, e, forged);
        // the issuer's signature for bob does not bind the stranger who copies it
        bytes memory bobs = _sig(issuerKey, bob, TAG, t, e);
        vm.prank(stranger);
        vm.expectRevert(PrivateSwap.BadSignature.selector);
        desk.bind(TAG, t, e, bobs);
        assertFalse(desk.canSeal(stranger));
    }

    function test_bind_refusesAnExpiryInThePastOrPastAYear() public {
        uint64 t = uint64(block.timestamp);
        uint64[2] memory bad = [uint64(block.timestamp), uint64(block.timestamp + 365 days + 1)];
        for (uint256 i; i < 2; ++i) {
            bytes memory sig = _sig(issuerKey, bob, TAG, t, bad[i]);
            vm.prank(bob);
            vm.expectRevert(PrivateSwap.BadExpiry.selector);
            desk.bind(TAG, t, bad[i], sig);
        }
    }

    function test_anExpiredBinding_cannotSealOrRun() public {
        uint64 t = uint64(block.timestamp);
        bytes memory sig = _sig(issuerKey, bob, TAG, t, t + 1 hours);
        vm.prank(bob);
        desk.bind(TAG, t, t + 1 hours, sig);
        PrivateSwap.Order memory o = _order(true, 1e9, 0, payee);
        _seal(bob, o);
        vm.roll(block.number + 1);
        vm.warp(t + 1 hours); // the binding ends at this second; the seal and the order are still alive
        vm.expectRevert(PrivateSwap.BindingExpired.selector);
        _run(relayer, bob, o);
        vm.prank(bob);
        vm.expectRevert(PrivateSwap.BindingExpired.selector);
        desk.seal(keccak256("another"));
        assertFalse(desk.canSeal(bob));
    }

    // ---- a blocked person cannot swap privately from ANY wallet ----

    function test_aBlockedTag_cannotBindSealOrRun_fromAnyWallet() public {
        _bind(bob, TAG);
        PrivateSwap.Order memory o = _order(true, 1e9, 0, payee);
        _seal(bob, o);
        vm.prank(safe);
        desk.blockTag(TAG, keccak256("case-1"));
        _next();
        // the seal made before the block does not run
        vm.expectRevert(PrivateSwap.TagBlocked.selector);
        _run(relayer, bob, o);
        // the wallet seals nothing new
        vm.prank(bob);
        vm.expectRevert(PrivateSwap.TagBlocked.selector);
        desk.seal(keccak256("new"));
        // a fresh wallet with a fresh, valid signature for the same person binds nothing
        uint64 t = uint64(block.timestamp);
        bytes memory sig = _sig(issuerKey, wallet2, TAG, t, t + 1 days);
        vm.prank(wallet2);
        vm.expectRevert(PrivateSwap.TagBlocked.selector);
        desk.bind(TAG, t, t + 1 days, sig);
        assertFalse(desk.canSeal(bob));
        assertFalse(desk.canSeal(wallet2));
        // nothing moved
        assertEq(token1.balanceOf(payee), 0);
        // another person is not touched
        _bind(wallet2, TAG2);
        assertTrue(desk.canSeal(wallet2));
        _deskHoldsNothing();
    }

    function test_unblock_letsThePersonSealAgain() public {
        _bind(bob, TAG);
        vm.prank(safe);
        desk.blockTag(TAG, bytes32(0));
        vm.prank(safe);
        desk.unblockTag(TAG, bytes32(0));
        assertTrue(desk.canSeal(bob));
    }

    function test_onlyTheGuardian_blocksOrUnblocks() public {
        vm.prank(stranger);
        vm.expectRevert(PrivateSwap.NotGuardian.selector);
        desk.blockTag(TAG, bytes32(0));
        vm.prank(issuer);
        vm.expectRevert(PrivateSwap.NotGuardian.selector);
        desk.unblockTag(TAG, bytes32(0));
    }

    // ---- exits always stay open ----

    function test_aBlockedPerson_stillLeavesThePool_andCancelsTheirSeal() public {
        _bind(alice, TAG);
        PrivateSwap.Order memory o = _order(true, 1e9, 0, alice);
        bytes32 c = _seal(alice, o);
        vm.prank(safe);
        desk.blockTag(TAG, keccak256("case-2"));
        uint256 shares = _shares(alice);
        assertGt(shares, 0);
        vm.prank(alice);
        (uint256 out0, uint256 out1) = hook.exit(key, shares, 0, 0, alice, block.timestamp);
        assertGt(out0 + out1, 0);
        assertEq(_shares(alice), 0);
        vm.prank(alice);
        desk.cancel(c);
        (uint64 sealedAt,) = desk.seals(desk.sealIdOf(alice, c));
        assertEq(sealedAt, 0);
        // and a public swap through an ordinary router is never refused for them
        _fund(bob);
        _join(bob, 1e18);
        _fundSwapper(alice);
        _swap(alice, true, 1e9);
    }

    // ---- a seal runs once, later, and only for its own wallet ----

    function test_aSeal_neverRunsInItsOwnBlock_runsOnce_andNotAfterItsLife() public {
        _bind(bob, TAG);
        PrivateSwap.Order memory o = _order(true, 1e9, 0, payee);
        _seal(bob, o);
        vm.expectRevert(PrivateSwap.TooSoon.selector);
        _run(bob, bob, o);
        _next();
        _run(relayer, bob, o);
        vm.expectRevert(PrivateSwap.NoSeal.selector);
        _run(relayer, bob, o);
        // a second seal left past its life
        PrivateSwap.Order memory o2 = _order(true, 1e9, 0, payee);
        o2.deadline = uint64(block.timestamp + 3 days);
        _seal(bob, o2);
        vm.roll(block.number + 1);
        vm.warp(block.timestamp + 1 days + 1);
        vm.expectRevert(PrivateSwap.SealExpired.selector);
        _run(bob, bob, o2);
        _deskHoldsNothing();
    }

    function test_aCopiedSealHash_runsNothingOfTheOriginalWallet() public {
        _bind(bob, TAG);
        _bind(wallet2, TAG2);
        PrivateSwap.Order memory o = _order(true, 1e9, 0, payee);
        bytes32 c = _seal(bob, o);
        // wallet2 copies the hash from bob's transaction and seals it first in its own name
        vm.prank(wallet2);
        desk.seal(c);
        _next();
        uint256 bobBefore = token0.balanceOf(bob);
        uint256 w2Before = token0.balanceOf(wallet2);
        _run(relayer, wallet2, o); // runs wallet2's seal: wallet2 pays
        assertEq(token0.balanceOf(bob), bobBefore);
        assertEq(w2Before - token0.balanceOf(wallet2), 1e9);
        _run(relayer, bob, o); // bob's own seal is still bob's
        assertEq(bobBefore - token0.balanceOf(bob), 1e9);
        _deskHoldsNothing();
    }

    function test_run_withTheWrongSaltOrAChangedOrder_findsNoSeal() public {
        _bind(bob, TAG);
        PrivateSwap.Order memory o = _order(true, 1e9, 0, payee);
        _seal(bob, o);
        _next();
        o.to = relayer; // a runner who changes the recipient changes the hash
        vm.expectRevert(PrivateSwap.NoSeal.selector);
        _run(relayer, bob, o);
    }

    // ---- the money ----

    function test_run_paysTheRecipient_takesExactlyAmountIn_andKeepsNothing() public {
        _bind(bob, TAG);
        uint256 snap = vm.snapshotState();
        uint256 quoted = uint256(uint128(_swapQuote(1e9)));
        vm.revertToState(snap);
        PrivateSwap.Order memory o = _order(true, 1e9, uint128(quoted), payee);
        _seal(bob, o);
        _next();
        uint256 before0 = token0.balanceOf(bob);
        uint256 got = _run(relayer, bob, o);
        assertEq(got, quoted);
        assertEq(token1.balanceOf(payee), got);
        assertEq(before0 - token0.balanceOf(bob), 1e9);
        assertEq(token0.balanceOf(address(desk)) + token1.balanceOf(address(desk)), 0);
        assertEq(token0.balanceOf(relayer) + token1.balanceOf(relayer), 0); // the runner gains nothing
        _deskHoldsNothing();
    }

    function test_run_belowTheMinimum_revertsAndMovesNothing() public {
        _bind(bob, TAG);
        uint256 snap = vm.snapshotState();
        uint256 quoted = uint256(uint128(_swapQuote(1e9)));
        vm.revertToState(snap);
        PrivateSwap.Order memory o = _order(true, 1e9, uint128(quoted + 1), payee);
        _seal(bob, o);
        _next();
        uint256 before0 = token0.balanceOf(bob);
        vm.expectRevert(PrivateSwap.TooLittle.selector);
        _run(relayer, bob, o);
        assertEq(token0.balanceOf(bob), before0);
        assertEq(token1.balanceOf(payee), 0);
        _deskHoldsNothing();
    }

    function test_run_refusesAPoolOfAnotherHook() public {
        _bind(bob, TAG);
        PrivateSwap.Order memory o = _order(true, 1e9, 0, payee);
        o.key.hooks = IHooks(address(0));
        _seal(bob, o);
        _next();
        vm.expectRevert(PrivateSwap.NotMandatePool.selector);
        _run(bob, bob, o);
    }

    /// Any amount and any minimum: either the recipient gets at least the minimum and the desk is empty, or it reverts and
    /// nothing moved.
    function testFuzz_run_paysTheMinimumOrMovesNothing(uint128 amountIn, uint128 minOut, bool zeroForOne) public {
        amountIn = uint128(bound(amountIn, 1, 1e24));
        minOut = uint128(bound(minOut, 0, 1e24));
        _bind(bob, TAG);
        PrivateSwap.Order memory o = _order(zeroForOne, amountIn, minOut, payee);
        _seal(bob, o);
        _next();
        (MockERC20 tin, MockERC20 tout) = zeroForOne ? (token0, token1) : (token1, token0);
        uint256 inBefore = tin.balanceOf(bob);
        vm.prank(relayer);
        try desk.run(bob, o, SALT) returns (uint256 got) {
            assertGe(got, minOut);
            assertEq(tout.balanceOf(payee), got);
            assertLe(inBefore - tin.balanceOf(bob), amountIn);
        } catch {
            assertEq(tin.balanceOf(bob), inBefore);
            assertEq(tout.balanceOf(payee), 0);
        }
        assertEq(token0.balanceOf(address(desk)) + token1.balanceOf(address(desk)), 0);
        _deskHoldsNothing();
    }

    function _swapQuote(uint256 amountIn) internal returns (int128) {
        _fundSwapper(stranger);
        return _swap(stranger, true, amountIn).amount1();
    }

    // ---- a tag moves; a wallet never changes person; old signatures stay dead ----

    function test_aTagMovesToTheNewWallet_andTheOldWalletStops() public {
        _bind(bob, TAG);
        PrivateSwap.Order memory o = _order(true, 1e9, 0, payee);
        _seal(bob, o);
        vm.warp(block.timestamp + 1);
        _bind(wallet2, TAG);
        assertFalse(desk.canSeal(bob));
        assertTrue(desk.canSeal(wallet2));
        _next();
        vm.expectRevert(PrivateSwap.BindingExpired.selector);
        _run(relayer, bob, o);
    }

    function test_aWalletBoundToOnePerson_neverTakesAnother() public {
        _bind(bob, TAG);
        vm.warp(block.timestamp + 1);
        uint64 t = uint64(block.timestamp);
        bytes memory sig = _sig(issuerKey, bob, TAG2, t, t + 1 days);
        vm.prank(bob);
        vm.expectRevert(PrivateSwap.WalletTaken.selector);
        desk.bind(TAG2, t, t + 1 days, sig);
    }

    function test_anOlderSignature_cannotMoveTheTagBack() public {
        uint64 t0 = uint64(block.timestamp);
        bytes memory oldSig = _sig(issuerKey, bob, TAG, t0, t0 + 30 days);
        vm.prank(bob);
        desk.bind(TAG, t0, t0 + 30 days, oldSig);
        vm.warp(block.timestamp + 1);
        _bind(wallet2, TAG); // the person moved to a new wallet
        vm.prank(bob); // the old wallet replays its signature
        vm.expectRevert(PrivateSwap.OldBinding.selector);
        desk.bind(TAG, t0, t0 + 30 days, oldSig);
        assertTrue(desk.canSeal(wallet2));
        assertFalse(desk.canSeal(bob));
    }

    // ---- Stock Tokens: never a way around who may hold them ----

    function test_aRestrictedToken_needsAnEligibleWalletAndRecipient() public {
        ListEligibility list = new ListEligibility();
        PrivateSwap d = new PrivateSwap(hook, issuer, safe, list);
        desk = d;
        _fundFor(bob);
        list.setRestricted(address(token1), true);
        _bind(bob, TAG);
        PrivateSwap.Order memory o = _order(true, 1e9, 0, payee);
        _seal(bob, o);
        _next();
        vm.expectRevert(PrivateSwap.NotEligible.selector);
        _run(bob, bob, o);
        list.setEligible(bob, true); // the wallet alone is not enough: the recipient must be eligible too
        vm.expectRevert(PrivateSwap.NotEligible.selector);
        _run(bob, bob, o);
        list.setEligible(payee, true);
        _run(bob, bob, o);
        assertGt(token1.balanceOf(payee), 0);
        _deskHoldsNothing();
    }

    function test_anEligibilityThatReverts_isANo() public {
        BrokenEligibility broken = new BrokenEligibility();
        desk = new PrivateSwap(hook, issuer, safe, IEligibility(address(broken)));
        _fundFor(bob);
        _bind(bob, TAG);
        PrivateSwap.Order memory o = _order(true, 1e9, 0, payee);
        _seal(bob, o);
        _next();
        vm.expectRevert(PrivateSwap.NotEligible.selector);
        _run(bob, bob, o);
    }

    function test_onRobinhoodChain_aDeskWithoutEligibility_isRefused() public {
        vm.chainId(4663);
        vm.expectRevert(PrivateSwap.EligibilityNeeded.selector);
        new PrivateSwap(hook, issuer, safe, IEligibility(address(0)));
        vm.chainId(31337);
    }
}

/// Native ETH: only the sealing wallet runs a seal that pays in ETH, with exactly the amount; ETH out reaches the recipient.
contract PrivateSwapNativeTest is Fixture {
    using PoolIdLibrary for PoolKey;

    PrivateSwap desk;
    uint256 issuerKey = 0xA11CE;
    address safe = makeAddr("safe");
    address payee = makeAddr("payee");
    bytes32 constant TAG = keccak256("person-one");
    bytes32 constant SALT = keccak256("salt");

    function setUp() public override {
        super.setUp();
        key.currency0 = Currency.wrap(address(0));
        key.currency1 = Currency.wrap(address(token1));
        id = key.toId();
        _open();
        vm.deal(alice, 1e30);
        token1.mint(alice, 1e36);
        vm.prank(alice);
        token1.approve(address(hook), type(uint256).max);
        vm.prank(alice);
        hook.join{value: 1e24}(key, 1e18, 1e24, type(uint256).max, alice, block.timestamp);
        desk = new PrivateSwap(hook, vm.addr(issuerKey), safe, IEligibility(address(0)));
        vm.deal(bob, 1e30);
        token1.mint(bob, 1e30);
        vm.prank(bob);
        token1.approve(address(desk), type(uint256).max);
        uint64 t = uint64(block.timestamp);
        bytes32 digest = keccak256(
            abi.encodePacked(
                "\x19\x01",
                keccak256(
                    abi.encode(
                        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                        keccak256("PrivateSwap"),
                        keccak256("1"),
                        block.chainid,
                        address(desk)
                    )
                ),
                keccak256(
                    abi.encode(
                        keccak256("PrivateBinding(address wallet,bytes32 tag,uint64 issuedAt,uint64 expiresAt)"),
                        bob,
                        TAG,
                        t,
                        t + 1 days
                    )
                )
            )
        );
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(issuerKey, digest);
        vm.prank(bob);
        desk.bind(TAG, t, t + 1 days, abi.encodePacked(r, s, v));
        vm.roll(100);
    }

    /// The desk ends every money test holding nothing: not the pool's token, and no native ETH (the pool's other coin).
    function _deskHoldsNothing() internal view {
        assertEq(token1.balanceOf(address(desk)), 0, "the token stayed in the desk");
        assertEq(address(desk).balance, 0, "ETH stayed in the desk");
    }

    function _sealed(bool zeroForOne, uint128 amountIn) internal returns (PrivateSwap.Order memory o) {
        o = PrivateSwap.Order(key, zeroForOne, amountIn, 0, payee, uint64(block.timestamp + 1 hours));
        vm.prank(bob);
        desk.seal(keccak256(abi.encode(block.chainid, address(desk), o, SALT)));
        vm.roll(block.number + 1);
    }

    function test_ethIn_onlyTheWalletWithExactlyTheAmount() public {
        PrivateSwap.Order memory o = _sealed(true, 1e15);
        vm.deal(stranger, 1e18);
        vm.prank(stranger);
        vm.expectRevert(PrivateSwap.WrongValue.selector);
        desk.run{value: 1e15}(bob, o, SALT);
        vm.prank(bob);
        vm.expectRevert(PrivateSwap.WrongValue.selector);
        desk.run{value: 1e15 - 1}(bob, o, SALT);
        uint256 before = bob.balance;
        vm.prank(bob);
        uint256 got = desk.run{value: 1e15}(bob, o, SALT);
        assertGt(got, 0);
        assertEq(token1.balanceOf(payee), got);
        assertEq(before - bob.balance, 1e15);
        assertEq(address(desk).balance, 0);
        _deskHoldsNothing();
    }

    function test_ethOut_reachesTheRecipient_andTheDeskKeepsNothing() public {
        PrivateSwap.Order memory o = _sealed(false, 1e9);
        vm.prank(bob);
        uint256 got = desk.run(bob, o, SALT);
        assertGt(got, 0);
        assertEq(payee.balance, got);
        assertEq(address(desk).balance, 0);
        assertEq(token1.balanceOf(address(desk)), 0);
        _deskHoldsNothing();
    }

    /// Any amount, either way, on the native-ETH pool: the wallet pays exactly amountIn of the coin it spends (ETH as the
    /// call's value), the recipient gets what the run returns in the other coin, and the desk keeps neither coin.
    function testFuzz_eth_eitherWay_paysTheRecipient_takesExactlyAmountIn_andTheDeskKeepsNothing(uint128 amountIn, bool ethIn)
        public
    {
        amountIn = uint128(bound(amountIn, 1e6, 1e15));
        PrivateSwap.Order memory o = _sealed(ethIn, amountIn);
        uint256 eth = bob.balance;
        uint256 tok = token1.balanceOf(bob);
        uint256 got;
        vm.prank(bob);
        if (ethIn) got = desk.run{value: amountIn}(bob, o, SALT);
        else got = desk.run(bob, o, SALT);
        if (ethIn) {
            assertEq(eth - bob.balance, amountIn, "the wallet paid other than amountIn in ETH");
            assertEq(token1.balanceOf(bob), tok);
            assertEq(token1.balanceOf(payee), got, "the recipient was not paid what the run returned");
        } else {
            assertEq(tok - token1.balanceOf(bob), amountIn, "the wallet paid other than amountIn of the token");
            assertEq(bob.balance, eth);
            assertEq(payee.balance, got, "the recipient was not paid what the run returned");
        }
        _deskHoldsNothing();
    }
}
