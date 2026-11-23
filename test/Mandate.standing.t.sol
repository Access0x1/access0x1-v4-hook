// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {Store} from "../src/libraries/Store.sol";
import {Standing} from "../src/libraries/Standing.sol";

/// A contract that holds shares and signs by ERC-1271: it approves exactly the digests it was told to.
contract Wallet {
    mapping(bytes32 => bool) public ok;

    function allow(bytes32 digest) external {
        ok[digest] = true;
    }

    function isValidSignature(bytes32 digest, bytes calldata) external view returns (bytes4) {
        return ok[digest] ? bytes4(0x1626ba7e) : bytes4(0xffffffff);
    }
}

/// M14, standing orders, from the outside: a provider signs EXIT_BELOW / EXIT_ABOVE about their own shares,
/// anyone runs it once Chainlink's price crosses, the keeper is paid the signed tip, and nothing here can stop
/// the provider's own exit.
contract MandateStandingTest is Fixture {
    using PoolIdLibrary for PoolKey;

    address provider;
    uint256 providerKey;
    address keeper = makeAddr("keeper");
    uint160 constant BELOW = PRICE_ONE - PRICE_ONE / 100; // 1% under the opening price
    uint160 constant ABOVE = PRICE_ONE + PRICE_ONE / 100;

    function setUp() public override {
        super.setUp();
        (provider, providerKey) = makeAddrAndKey("provider");
        Store.Settings memory s = _settings();
        s.standing = 1;
        _openPool(key, s, 1200);
        _fund(alice);
        _join(alice, 1e18);
        _fund(provider);
        _join(provider, 1e18);
    }

    // ---- helpers: the order and its signature, computed here, not by the hook ----

    function _order(uint8 kind, uint160 trigger, uint256 shares, uint16 tipBps)
        internal
        view
        returns (Standing.Order memory)
    {
        return Standing.Order({
            key: key,
            owner: provider,
            kind: kind,
            trigger: trigger,
            shares: shares,
            min0: 0,
            min1: 0,
            tipBps: tipBps,
            epoch: hook.orderEpochOf(provider),
            deadline: block.timestamp + 1 days
        });
    }

    /// The EIP-712 digest written out independently of the library.
    function _digest(address verifying, Standing.Order memory o) internal view returns (bytes32) {
        bytes32 domain = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256("Mandate"),
                keccak256("1"),
                block.chainid,
                verifying
            )
        );
        bytes32 body = keccak256(
            abi.encode(
                keccak256(
                    "StandingOrder(bytes32 pool,address owner,uint8 kind,uint160 trigger,uint256 shares,uint256 min0,uint256 min1,uint16 tipBps,uint64 epoch,uint256 deadline)"
                ),
                PoolId.unwrap(o.key.toId()),
                o.owner,
                o.kind,
                o.trigger,
                o.shares,
                o.min0,
                o.min1,
                o.tipBps,
                o.epoch,
                o.deadline
            )
        );
        return keccak256(abi.encodePacked("\x19\x01", domain, body));
    }

    function _sign(Standing.Order memory o) internal view returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(providerKey, _digest(address(hook), o));
        return abi.encodePacked(r, s, v);
    }

    function _run(Standing.Order memory o, bytes memory sig) internal returns (uint256, uint256) {
        vm.prank(keeper);
        return hook.runOrder(o, sig);
    }

    // ---- the trigger ----

    function test_digest_isTheOneWrittenOutByHand() public view {
        Standing.Order memory o = _order(1, BELOW, 1e17, 10);
        assertEq(hook.orderDigest(o), _digest(address(hook), o));
    }

    function test_exitBelow_runsExactlyAtTheTrigger_andNotBefore() public {
        Standing.Order memory o = _order(Standing.EXIT_BELOW, BELOW, 5e17, 20);
        bytes memory sig = _sign(o);
        source.set(BELOW + 1, block.timestamp);
        vm.expectRevert(IMandate.NotTriggered.selector);
        _run(o, sig);

        source.set(BELOW, block.timestamp);
        uint256 p0 = token0.balanceOf(provider);
        uint256 p1 = token1.balanceOf(provider);
        (uint256 out0, uint256 out1) = _run(o, sig);
        assertEq(_shares(provider), 5e17);
        assertEq(token0.balanceOf(provider) - p0, out0);
        assertEq(token1.balanceOf(provider) - p1, out1);
        // the keeper got exactly the signed tip of the whole withdrawal: tip = total * 20 / 10,000, rounded down
        uint256 k0 = token0.balanceOf(keeper);
        uint256 k1 = token1.balanceOf(keeper);
        assertEq(k0, (out0 + k0) * 20 / 10_000);
        assertEq(k1, (out1 + k1) * 20 / 10_000);
        assertGt(out0 + out1, 0);
    }

    function test_exitAbove_runsExactlyAtTheTrigger_andNotBefore() public {
        Standing.Order memory o = _order(Standing.EXIT_ABOVE, ABOVE, 5e17, 0);
        bytes memory sig = _sign(o);
        source.set(ABOVE - 1, block.timestamp);
        vm.expectRevert(IMandate.NotTriggered.selector);
        _run(o, sig);
        source.set(ABOVE, block.timestamp);
        _run(o, sig);
        assertEq(_shares(provider), 5e17);
        assertEq(token0.balanceOf(keeper) + token1.balanceOf(keeper), 0); // a zero tip pays nothing
    }

    function test_anUnknownKind_neverTriggers() public {
        for (uint8 kind; kind < 5; ++kind) {
            if (kind == 1 || kind == 2) continue;
            Standing.Order memory o = _order(kind, PRICE_ONE, 1e17, 0);
            bytes memory sig = _sign(o);
            vm.expectRevert(IMandate.NotTriggered.selector);
            _run(o, sig);
        }
    }

    function test_thePoolsOwnPrice_isNeverTheTrigger() public {
        // the pool is pushed far below, Chainlink stays at one: an EXIT_BELOW at 1% under must not run
        _fundSwapper(bob);
        _swap(bob, true, 5e17);
        Standing.Order memory o = _order(Standing.EXIT_BELOW, BELOW, 1e17, 0);
        bytes memory sig = _sign(o);
        vm.expectRevert(IMandate.NotTriggered.selector);
        _run(o, sig);
    }

    // ---- the price ----

    function test_aStalePrice_neverRunsIt_butTheOwnersOwnExitStillWorks() public {
        Standing.Order memory o = _order(Standing.EXIT_BELOW, BELOW, 5e17, 0);
        bytes memory sig = _sign(o);
        source.set(BELOW, block.timestamp);
        vm.warp(block.timestamp + 3601);
        vm.expectRevert(IMandate.NoPrice.selector);
        _run(o, sig);
        _exit(provider, 5e17);
        assertEq(_shares(provider), 5e17);
    }

    // ---- the tip ----

    function testFuzz_tip_isExactlyTheSignedShare_andNeverAboveTheCap(uint16 tipBps, uint256 shares) public {
        tipBps = uint16(bound(tipBps, 0, 40));
        shares = bound(shares, 1, 1e18);
        Standing.Order memory o = _order(Standing.EXIT_BELOW, PRICE_ONE, shares, tipBps);
        bytes memory sig = _sign(o);
        if (tipBps > Standing.MAX_TIP_BPS) {
            vm.expectRevert(IMandate.TipTooHigh.selector);
            _run(o, sig);
            return;
        }
        (uint256 out0, uint256 out1) = _run(o, sig);
        uint256 k0 = token0.balanceOf(keeper);
        uint256 k1 = token1.balanceOf(keeper);
        assertEq(k0, (out0 + k0) * tipBps / 10_000);
        assertEq(k1, (out1 + k1) * tipBps / 10_000);
        assertLe(k0, (out0 + k0) * 20 / 10_000);
        assertLe(k1, (out1 + k1) * 20 / 10_000);
        assertEq(_shares(provider), 1e18 - shares);
    }

    function test_theLeastAccepted_bindsWhatTheOwnerGets_afterTheTip() public {
        Standing.Order memory probe = _order(Standing.EXIT_BELOW, PRICE_ONE, 5e17, 20);
        uint256 snap = vm.snapshotState();
        (uint256 out0, uint256 out1) = _run(probe, _sign(probe));
        vm.revertToState(snap);

        Standing.Order memory o = _order(Standing.EXIT_BELOW, PRICE_ONE, 5e17, 20);
        o.min0 = out0 + 1;
        o.min1 = out1;
        bytes memory sig = _sign(o);
        vm.expectRevert(IMandate.Slippage.selector);
        _run(o, sig);
        o.min0 = out0;
        _run(o, _sign(o));
        assertEq(_shares(provider), 5e17);
    }

    // ---- who may, and how often ----

    function test_runsOnce() public {
        Standing.Order memory o = _order(Standing.EXIT_BELOW, PRICE_ONE, 1e17, 0);
        bytes memory sig = _sign(o);
        _run(o, sig);
        vm.expectRevert(IMandate.StaleOrder.selector);
        _run(o, sig);
    }

    function test_anotherSigner_isRefused() public {
        Standing.Order memory o = _order(Standing.EXIT_BELOW, PRICE_ONE, 1e17, 0);
        (, uint256 otherKey) = makeAddrAndKey("other");
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(otherKey, _digest(address(hook), o));
        vm.expectRevert(IMandate.BadSignature.selector);
        _run(o, abi.encodePacked(r, s, v));
    }

    function test_anOrderSignedForAnotherHook_isRefused() public {
        Standing.Order memory o = _order(Standing.EXIT_BELOW, PRICE_ONE, 1e17, 0);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(providerKey, _digest(address(0xBEEF), o));
        vm.expectRevert(IMandate.BadSignature.selector);
        _run(o, abi.encodePacked(r, s, v));
    }

    function test_anOrderSignedForAnotherPool_isRefusedOnThisOne() public {
        Store.Settings memory s = _settings();
        s.standing = 1;
        PoolKey memory other = _keyWith(500, 10);
        _openPool(other, s, 1200);
        vm.prank(provider);
        hook.join(other, 1e18, type(uint256).max, type(uint256).max, provider, block.timestamp);

        Standing.Order memory signedFor = _order(Standing.EXIT_BELOW, PRICE_ONE, 1e17, 0);
        signedFor.key = other;
        bytes memory sig = _sign(signedFor);
        Standing.Order memory usedOn = signedFor;
        usedOn.key = key;
        vm.expectRevert(IMandate.BadSignature.selector);
        _run(usedOn, sig);
    }

    function test_anExpiredOrder_isRefused() public {
        Standing.Order memory o = _order(Standing.EXIT_BELOW, PRICE_ONE, 1e17, 0);
        bytes memory sig = _sign(o);
        vm.warp(o.deadline + 1);
        source.set(PRICE_ONE, block.timestamp);
        vm.expectRevert(IMandate.Expired.selector);
        _run(o, sig);
    }

    function test_aPoolWithoutStandingOrders_refusesThem_andOpenRefusesAnyOtherValue() public {
        PoolKey memory plain = _keyWith(500, 10);
        Store.Settings memory s = _settings();
        _openPool(plain, s, 1200);
        Standing.Order memory o = _order(Standing.EXIT_BELOW, PRICE_ONE, 1e17, 0);
        o.key = plain;
        bytes memory sig = _sign(o);
        vm.expectRevert(IMandate.StandingOff.selector);
        _run(o, sig);

        s.standing = 2;
        vm.prank(curator);
        vm.expectRevert(IMandate.StandingOff.selector);
        hook.open(_keyWith(100, 1), s, 1200);
    }

    // ---- cancel and transfers ----

    function test_cancel_killsEveryOlderOrder_andANewOneWorks() public {
        Standing.Order memory o = _order(Standing.EXIT_BELOW, PRICE_ONE, 1e17, 0);
        bytes memory sig = _sign(o);
        vm.prank(provider);
        hook.cancelOrders();
        vm.expectRevert(IMandate.StaleOrder.selector);
        _run(o, sig);
        Standing.Order memory fresh = _order(Standing.EXIT_BELOW, PRICE_ONE, 1e17, 0);
        assertEq(fresh.epoch, 1);
        _run(fresh, _sign(fresh));
    }

    function test_sharesLeavingTheOwner_killTheOrder_butAZeroMoveByAStrangerDoesNot() public {
        uint256 shareId = uint256(PoolId.unwrap(id));
        Standing.Order memory o = _order(Standing.EXIT_BELOW, PRICE_ONE, 1e17, 0);
        bytes memory sig = _sign(o);
        vm.prank(stranger);
        hook.transferFrom(provider, stranger, shareId, 0);
        assertEq(hook.orderEpochOf(provider), 0);

        vm.prank(provider);
        hook.transfer(bob, shareId, 1);
        vm.expectRevert(IMandate.StaleOrder.selector);
        _run(o, sig);
    }

    function test_soldShares_cannotBeExitedByTheOldOwnersOrder() public {
        uint256 shareId = uint256(PoolId.unwrap(id));
        Standing.Order memory o = _order(Standing.EXIT_BELOW, PRICE_ONE, 1e18, 0);
        bytes memory sig = _sign(o);
        vm.prank(provider);
        hook.transfer(bob, shareId, 1e18);
        vm.prank(bob);
        hook.transfer(provider, shareId, 1e18); // bought back: the old order is still dead
        vm.expectRevert(IMandate.StaleOrder.selector);
        _run(o, sig);
        assertEq(_shares(provider), 1e18);
    }

    function test_anOrderForMoreThanTheOwnerHolds_failsAndTakesNothing() public {
        Standing.Order memory o = _order(Standing.EXIT_BELOW, PRICE_ONE, 1e18 + 1, 0);
        bytes memory sig = _sign(o);
        vm.expectRevert(IMandate.InsufficientBalance.selector);
        _run(o, sig);
        assertEq(_shares(provider), 1e18);
        assertEq(_shares(alice), 1e18 - 1000);
    }

    // ---- a contract owner ----

    function test_aContractOwner_signsByErc1271() public {
        Wallet wallet = new Wallet();
        vm.prank(provider);
        hook.transfer(address(wallet), uint256(PoolId.unwrap(id)), 1e18);
        Standing.Order memory o = _order(Standing.EXIT_BELOW, PRICE_ONE, 4e17, 10);
        o.owner = address(wallet);
        o.epoch = hook.orderEpochOf(address(wallet));
        vm.expectRevert(IMandate.BadSignature.selector);
        _run(o, "");
        wallet.allow(_digest(address(hook), o));
        _run(o, "");
        assertEq(hook.balanceOf(address(wallet), uint256(PoolId.unwrap(id))), 6e17);
        assertGt(token0.balanceOf(address(wallet)) + token1.balanceOf(address(wallet)), 0);
    }

    function test_theEvent_namesTheOrderAndTheKeeper() public {
        Standing.Order memory o = _order(Standing.EXIT_BELOW, PRICE_ONE, 1e17, 0);
        bytes memory sig = _sign(o);
        vm.expectEmit(true, true, true, true, address(hook));
        emit IMandate.OrderRun(id, provider, _digest(address(hook), o), 1, 1e17, 0, 0, keeper);
        _run(o, sig);
    }
}
