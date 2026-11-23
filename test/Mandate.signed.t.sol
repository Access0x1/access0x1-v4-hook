// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {Store} from "../src/libraries/Store.sol";
import {Intents} from "../src/libraries/Intents.sol";

/// STEER by a signed range, and SWITCH: one focused test each, on what guards money.
contract MandateSignedAndSwitchTest is Fixture {
    using PoolIdLibrary for PoolKey;

    uint256 curatorKey = 0xC0FFEE;
    PoolKey other;

    function setUp() public override {
        super.setUp();
        curator = vm.addr(curatorKey);
        _open();
        other = _keyWith(500, 60);
        _openPool(other, _settings(), 1200);
        _fund(alice);
        _fund(bob);
        _join(alice, 1e18);
        vm.prank(alice);
        hook.join(other, 1e18, type(uint256).max, type(uint256).max, alice, block.timestamp);
        _join(bob, 1e18);
    }

    function _sign(uint256 pk, int24 lower, int24 upper, uint256 nonce, uint256 deadline)
        internal
        view
        returns (bytes memory)
    {
        return _signFor(pk, lower, upper, address(0), nonce, deadline);
    }

    /// The type string written out here, not read from the hook, so a change on one side shows.
    function _signFor(uint256 pk, int24 lower, int24 upper, address sender, uint256 nonce, uint256 deadline)
        internal
        view
        returns (bytes memory)
    {
        bytes32 domain = keccak256(
            abi.encode(Intents.DOMAIN_TYPEHASH, keccak256("Mandate"), keccak256("1"), block.chainid, address(hook))
        );
        bytes32 typehash =
            keccak256("Range(bytes32 pool,int24 lower,int24 upper,address sender,uint256 nonce,uint256 deadline)");
        bytes32 range = keccak256(abi.encode(typehash, PoolId.unwrap(id), lower, upper, sender, nonce, deadline));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, keccak256(abi.encodePacked("\x19\x01", domain, range)));
        return abi.encodePacked(r, s, v);
    }

    /// F2 A6: a range signed for one sender can be sent only by it; the signature cannot be moved to another sender.
    function test_steer_aRangeSignedForOneSender_isRefusedFromAnyoneElse() public {
        uint256 deadline = block.timestamp + 1 hours;
        address relay = makeAddr("relay");
        bytes memory sig = _signFor(curatorKey, -720, 600, relay, 0, deadline);
        vm.prank(stranger);
        vm.expectRevert(IMandate.NotSender.selector);
        hook.steer(key, -720, 600, relay, deadline, sig);
        vm.prank(stranger);
        vm.expectRevert(IMandate.BadSignature.selector); // naming no sender does not free it
        hook.steer(key, -720, 600, address(0), deadline, sig);
        vm.prank(relay);
        hook.steer(key, -720, 600, relay, deadline, sig);
        assertEq(hook.bookOf(id).lower, -720);
    }

    function test_steer_aRangeTheCuratorSigned_movesOnce_andNothingElseDoes() public {
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory good = _sign(curatorKey, -720, 600, 0, deadline);

        vm.expectRevert(IMandate.BadSignature.selector); // a stranger's signature
        hook.steer(key, -720, 600, address(0), deadline, _sign(0xBAD, -720, 600, 0, deadline));
        vm.expectRevert(IMandate.BadSignature.selector); // the curator's signature over another range
        hook.steer(key, -600, 720, address(0), deadline, good);
        vm.expectRevert(IMandate.BadSignature.selector); // the same signature on another pool
        hook.steer(other, -720, 600, address(0), deadline, good);
        vm.expectRevert(IMandate.OutOfBounds.selector); // signed, but outside the pool's bounds
        hook.steer(key, -6000, 6000, address(0), deadline, _sign(curatorKey, -6000, 6000, 0, deadline));

        vm.prank(stranger); // anyone may send it
        vm.expectEmit(address(hook));
        emit IMandate.Moved(id, -720, 600, true);
        hook.steer(key, -720, 600, address(0), deadline, good);
        Store.Book memory b = hook.bookOf(id);
        assertEq(b.lower, -720);
        assertEq(b.nonce, 1);
        assertGt(_rangeLiquidity(), 0);

        vm.roll(block.number + 1);
        vm.expectRevert(IMandate.BadSignature.selector); // used once
        hook.steer(key, -720, 600, address(0), deadline, good);
        bytes memory next = _sign(curatorKey, -600, 600, 1, deadline);
        hook.steer(key, -600, 600, address(0), deadline, next);
        vm.expectRevert(IMandate.AlreadyMoved.selector); // one move per block
        hook.steer(key, -720, 600, address(0), deadline, _sign(curatorKey, -720, 600, 2, deadline));
        vm.warp(deadline + 1);
        vm.expectRevert(IMandate.Expired.selector);
        hook.steer(key, -720, 600, address(0), deadline, good);
        // the holders can still leave with everything
        vm.warp(deadline);
        _exit(bob, 1e18);
    }

    function test_switch_movesTheSharesInOneCall_andOnlyTheRestComesBack() public {
        uint256 otherId = uint256(PoolId.unwrap(other.toId()));
        uint256 before0 = token0.balanceOf(bob);
        uint256 before1 = token1.balanceOf(bob);
        // what leaving alone would pay, for comparison
        uint256 snap = vm.snapshotState();
        (uint256 alone0, uint256 alone1) = _exit(bob, 1e18);
        vm.revertToState(snap);

        vm.prank(bob);
        (uint256 back0, uint256 back1) = hook.switchPool(key, other, 1e18, 9e17, 0, 0, block.timestamp);
        assertEq(_shares(bob), 0);
        assertEq(hook.balanceOf(bob, otherId), 9e17);
        assertEq(token0.balanceOf(bob) - before0, back0); // only the rest reached the wallet
        assertEq(token1.balanceOf(bob) - before1, back1);
        assertLt(back0, alone0);
        assertGt(back0, 0);
        // never less than leaving and joining separately: what came back plus what the join cost is the exit
        vm.prank(bob);
        (uint256 again0, uint256 again1) = hook.exit(other, 9e17, 0, 0, bob, block.timestamp);
        assertApproxEqAbs(back0 + again0, alone0, 3);
        assertApproxEqAbs(back1 + again1, alone1, 3);

        // the caller adds no money in a switch, and a stranger has no shares to switch
        vm.prank(alice);
        vm.expectRevert(IMandate.Slippage.selector);
        hook.switchPool(key, other, 1e17, 9e17, 0, 0, block.timestamp);
        vm.prank(stranger);
        vm.expectRevert(IMandate.InsufficientBalance.selector);
        hook.switchPool(key, other, 1, 1, 0, 0, block.timestamp);
    }
}
