// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Access0x1Share} from "src/Access0x1Share.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {BurnerPlugin, RevertingPlugin} from "./utils/Plugins.sol";
import {StrangerPeripheryBase, StrangerPeripheryReentrantPlugin} from "./utils/StrangerPeriphery.sol";

/// @title StrangerPeripheryShareTest
/// @notice What a stranger can make the ERC-20 face of a pool's shares do: take another holder's shares or tokens, mint
///         tokens the wrapper does not cover, lock the wrapper's own shares, replay or forge a permit, or gain by
///         re-entering from the pool's plug-in. Alice holds shares and approved the wrapper; Mallory has nothing.
contract StrangerPeripheryShareTest is StrangerPeripheryBase {
    using PoolIdLibrary for PoolKey;

    uint256 internal constant N = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141; // the curve order
    bytes32 internal constant PERMIT_TYPEHASH =
        keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)");

    PoolKey internal keyS; // a pool whose plug-in re-enters the wrapper
    uint256 internal sid;
    Access0x1Share internal share;
    StrangerPeripheryReentrantPlugin internal plugin;
    address internal alice;
    uint256 internal aliceKey;
    address internal bob = makeAddr("strangerBob");
    address internal mallory = makeAddr("strangerMallory");

    function setUp() public {
        _baseSetUp();
        (alice, aliceKey) = makeAddrAndKey("strangerAlice");
        plugin = new StrangerPeripheryReentrantPlugin();
        keyS = PoolKey(currency0, currency1, 2500, TICK_SPACING, IHooks(address(hook)));
        _open(keyS, curator, address(plugin));
        sid = _sid(keyS);
        share = new Access0x1Share(hook, keyS.toId(), "Stranger shares", "STR");
        _token(currency0).mint(alice, 1e24);
        _token(currency1).mint(alice, 1e24);
        vm.startPrank(alice);
        _token(currency0).approve(address(hook), type(uint256).max);
        _token(currency1).approve(address(hook), type(uint256).max);
        hook.deposit(keyS, 1e21, type(uint256).max, type(uint256).max);
        hook.approve(address(share), sid, type(uint256).max);
        vm.stopPrank();
    }

    function _covered() internal view {
        assertGe(hook.balanceOf(address(share), sid), share.totalSupply(), "the ERC-20 supply is not covered by shares");
    }

    function _signPermit(uint256 pk, address owner, address spender, uint256 value, uint256 nonce, uint256 deadline)
        internal
        view
        returns (uint8 v, bytes32 r, bytes32 s)
    {
        bytes32 structHash = keccak256(abi.encode(PERMIT_TYPEHASH, owner, spender, value, nonce, deadline));
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", share.DOMAIN_SEPARATOR(), structHash));
        (v, r, s) = vm.sign(pk, digest);
    }

    // ── wrap and unwrap move only the caller's own (S1, S5) ──────────────────────────────────

    /// @notice Alice approved the wrapper on the hook, as every wrapper needs. A stranger cannot use that approval:
    ///         `wrap` pulls from the caller, so with no shares of his own it reverts, and Alice's shares do not move.
    function test_stranger_S1_aStrangerCannotWrapAnotherHoldersSharesThroughHerApproval() public {
        uint256 held = hook.balanceOf(alice, sid);
        vm.prank(mallory);
        vm.expectRevert();
        share.wrap(held, mallory);
        vm.prank(mallory);
        vm.expectRevert();
        share.wrap(1, alice);
        assertEq(hook.balanceOf(alice, sid), held, "Alice's shares moved");
        assertEq(share.totalSupply(), 0, "tokens were minted");
        _covered();
    }

    /// @notice Unwrap burns the caller's tokens only: a stranger holds none, and holds no allowance over Bob's, so he
    ///         cannot unwrap Bob's tokens into his own hands, nor move them with `transferFrom`.
    function test_stranger_S1_aStrangerCannotUnwrapOrMoveAnotherHoldersTokens() public {
        vm.prank(alice);
        share.wrap(4e20, bob);
        vm.startPrank(mallory);
        vm.expectRevert();
        share.unwrap(4e20, mallory);
        vm.expectRevert();
        share.unwrap(1, bob);
        vm.expectRevert();
        share.transferFrom(bob, mallory, 4e20);
        vm.stopPrank();
        assertEq(share.balanceOf(bob), 4e20, "Bob's tokens moved");
        assertEq(hook.balanceOf(mallory, sid), 0, "the stranger got shares");
        _covered();
    }

    /// @notice Zero amounts move nothing, more than anyone holds reverts, and a zero recipient reverts without losing
    ///         the shares or the tokens (the whole call is undone).
    function test_stranger_S2_zeroMaxAndZeroRecipient() public {
        uint256 held = hook.balanceOf(alice, sid);
        vm.startPrank(alice);
        share.wrap(0, bob);
        assertEq(share.totalSupply(), 0, "a zero wrap minted");
        vm.expectRevert();
        share.wrap(type(uint256).max, alice);
        vm.expectRevert();
        share.wrap(1e20, address(0));
        share.wrap(1e20, alice);
        share.unwrap(0, alice);
        vm.expectRevert();
        share.unwrap(type(uint256).max, alice);
        vm.expectRevert();
        share.unwrap(1e20, address(0));
        vm.stopPrank();
        assertEq(share.balanceOf(alice), 1e20, "the refused unwrap burned tokens");
        assertEq(hook.balanceOf(alice, sid), held - 1e20, "the refused calls moved shares");
        _covered();
    }

    /// @notice Wrap then unwrap gives back exactly what went in whatever amount, with or without shares donated to the
    ///         wrapper first: there is no ratio to move, so no rounding to gain from and no first-depositor edge.
    function testFuzz_stranger_S10_wrapThenUnwrapReturnsExactlyWhatWentIn(uint256 amount, uint256 donated, bool first)
        public
    {
        uint256 held = hook.balanceOf(alice, sid);
        donated = bound(donated, 0, held / 2);
        amount = bound(amount, 0, held - donated);
        if (first && donated > 0) {
            vm.prank(alice);
            hook.transfer(address(share), sid, donated); // shares sent straight to the wrapper
        }
        vm.startPrank(alice);
        share.wrap(amount, bob);
        vm.stopPrank();
        assertEq(share.balanceOf(bob), amount, "not one for one in");
        vm.prank(bob);
        share.unwrap(amount, bob);
        assertEq(hook.balanceOf(bob, sid), amount, "not one for one out");
        assertEq(share.totalSupply(), 0);
        if (!first && donated > 0) {
            vm.prank(alice);
            hook.transfer(address(share), sid, donated); // donated after: still no effect on anyone's tokens
        }
        _covered();
    }

    /// @notice Over a fuzzed sequence of wraps, unwraps, token transfers and donations by three accounts, the wrapper
    ///         always holds at least as many shares as there are tokens, and the pool's share supply never moves.
    function testFuzz_stranger_S2_theWrapperAlwaysCoversTheSupply(uint256[8] memory ops, uint256[8] memory amounts)
        public
    {
        address[3] memory who = [alice, bob, mallory];
        vm.prank(alice);
        hook.transfer(bob, sid, 1e20);
        vm.prank(alice);
        hook.transfer(mallory, sid, 1e20);
        vm.prank(bob);
        hook.approve(address(share), sid, type(uint256).max);
        vm.prank(mallory);
        hook.approve(address(share), sid, type(uint256).max);
        uint256 supply = hook.totalSupply(sid);
        for (uint256 i; i < 8; i++) {
            address a = who[ops[i] % 3];
            address b = who[(ops[i] / 3) % 3];
            uint256 kind = (ops[i] / 9) % 4;
            vm.startPrank(a);
            if (kind == 0) {
                share.wrap(bound(amounts[i], 0, hook.balanceOf(a, sid)), b);
            } else if (kind == 1) {
                share.unwrap(bound(amounts[i], 0, share.balanceOf(a)), b);
            } else if (kind == 2) {
                share.transfer(b, bound(amounts[i], 0, share.balanceOf(a)));
            } else {
                hook.transfer(address(share), sid, bound(amounts[i], 0, hook.balanceOf(a, sid))); // a donation
            }
            vm.stopPrank();
            _covered();
            assertEq(hook.totalSupply(sid), supply, "the pool's share supply moved");
        }
    }

    // ── the wrapper's own shares cannot be moved by anyone else (S3, S1) ─────────────────────

    /// @notice The wrapper holds every wrapped share, and never approves anyone for them: a stranger cannot take them
    ///         from the hook, by `transferFrom` or by any allowance, so no holder can be locked out of unwrapping.
    function test_stranger_S3_noStrangerCanMoveTheWrappersOwnShares() public {
        vm.prank(alice);
        share.wrap(5e20, bob);
        vm.startPrank(mallory);
        vm.expectRevert();
        hook.transferFrom(address(share), mallory, sid, 5e20);
        vm.expectRevert();
        hook.transfer(mallory, sid, 1);
        vm.stopPrank();
        assertFalse(hook.isOperator(address(share), mallory), "the wrapper made a stranger its operator");
        assertEq(hook.allowance(address(share), mallory, sid), 0, "the wrapper gave a stranger an allowance");
        assertEq(hook.allowance(address(share), address(this), sid), 0, "the wrapper gave an allowance");
        assertEq(hook.balanceOf(address(share), sid), 5e20);
        vm.prank(bob);
        share.unwrap(5e20, bob);
        assertEq(hook.balanceOf(bob, sid), 5e20, "the holder could not unwrap");
    }

    /// @notice A pool whose plug-in burns every unit of gas it is given, or refuses everything, cannot stop a wrap or an
    ///         unwrap: both are told to the plug-in and both still complete.
    function test_stranger_S3_aBurnerOrRefusingPlugInCannotBlockAWrapOrAnUnwrap() public {
        address[2] memory plugins = [address(new BurnerPlugin()), address(new RevertingPlugin())];
        for (uint256 i; i < 2; i++) {
            PoolKey memory k = PoolKey(currency0, currency1, uint24(2200 + i), TICK_SPACING, IHooks(address(hook)));
            _open(k, curator, plugins[i]);
            Access0x1Share w = new Access0x1Share(hook, k.toId(), "n", "s");
            vm.startPrank(alice);
            hook.deposit(k, 1e21, type(uint256).max, type(uint256).max);
            hook.approve(address(w), _sid(k), type(uint256).max);
            w.wrap(3e20, bob);
            vm.stopPrank();
            vm.prank(bob);
            w.unwrap(3e20, bob);
            assertEq(hook.balanceOf(bob, _sid(k)), 3e20, "the holder could not get the shares back");
        }
    }

    // ── re-entry from the plug-in (S6, S10) ──────────────────────────────────────────────────

    /// @notice The plug-in is told of every wrap and unwrap (as a transfer to and from the wrapper), in the middle of
    ///         them. It tries to take Bob's shares and tokens and to wrap and unwrap itself: none of it goes through, and
    ///         from inside the callback the wrapper is always covered.
    function test_stranger_S6_aReentrantPlugInGainsNothingFromAWrapOrAnUnwrap() public {
        plugin.init(share, hook, bob, true);
        vm.prank(alice);
        share.wrap(6e20, bob);
        uint256 shares = hook.balanceOf(bob, sid);
        vm.prank(bob);
        share.unwrap(1e20, bob);
        vm.prank(alice);
        share.wrap(1e20, alice);
        assertEq(plugin.told(), 3, "the plug-in did not finish for every wrap and unwrap (the test proves nothing)");
        assertEq(plugin.hits(), 0, "the plug-in reached a bystander's shares or tokens");
        assertEq(plugin.uncovered(), 0, "the wrapper was not covered inside the callback");
        assertEq(share.balanceOf(bob), 5e20, "Bob's tokens moved");
        assertEq(hook.balanceOf(bob, sid), shares + 1e20, "Bob's shares moved");
        assertEq(share.balanceOf(address(plugin)), 0, "the plug-in holds tokens it never paid for");
        assertEq(hook.balanceOf(address(plugin), sid), 0, "the plug-in holds shares it never paid for");
        _covered();
    }

    // ── approve and transferFrom (S1, S5) ────────────────────────────────────────────────────

    /// @notice An infinite allowance is never spent down, a finite one is spent exactly, and nothing moves beyond it or
    ///         for a spender who was never approved.
    function test_stranger_S1_allowancesAreSpentExactlyAndInfiniteStaysInfinite() public {
        vm.prank(alice);
        share.wrap(3e20, alice);
        vm.startPrank(alice);
        share.approve(bob, type(uint256).max);
        share.approve(mallory, 1e20);
        vm.stopPrank();
        vm.prank(bob);
        share.transferFrom(alice, bob, 1e20);
        assertEq(share.allowance(alice, bob), type(uint256).max, "an infinite allowance was spent down");
        vm.startPrank(mallory);
        share.transferFrom(alice, mallory, 6e19);
        assertEq(share.allowance(alice, mallory), 4e19, "a finite allowance was not spent exactly");
        vm.expectRevert();
        share.transferFrom(alice, mallory, 4e19 + 1);
        vm.stopPrank();
        address nobody = makeAddr("strangerNobody");
        vm.prank(nobody);
        vm.expectRevert();
        share.transferFrom(alice, nobody, 1);
        vm.prank(alice);
        vm.expectRevert();
        share.transfer(address(0), 1);
        vm.prank(alice);
        share.transfer(alice, 1e20); // a transfer to oneself changes nothing
        assertEq(share.balanceOf(alice), 2e20 - 6e19);
        assertEq(share.totalSupply(), 3e20);
        _covered();
    }

    // ── permit: replay, forgery, expiry, malleability, other chains (S11) ────────────────────

    /// @notice A signed permit sets exactly the allowance it names and spends one nonce; submitted by a stranger, it
    ///         does only what the owner signed (a front-run gives the owner what she asked for, to the same spender).
    function test_stranger_S11_aPermitSetsExactlyWhatWasSignedEvenWhenAStrangerSubmitsIt() public {
        (uint8 v, bytes32 r, bytes32 s) =
            _signPermit(aliceKey, alice, bob, 7e20, share.nonces(alice), block.timestamp + 1 hours);
        vm.prank(mallory);
        share.permit(alice, bob, 7e20, block.timestamp + 1 hours, v, r, s);
        assertEq(share.allowance(alice, bob), 7e20, "the allowance is not what was signed");
        assertEq(share.allowance(alice, mallory), 0, "the submitter got an allowance");
        assertEq(share.nonces(alice), 1, "the nonce was not spent");
    }

    /// @notice A permit works once: the same signature again, a signature for the next nonce used now, and a signature by
    ///         anyone but the owner are all refused, and no allowance appears.
    function test_stranger_S11_replayWrongNonceAndForeignSignerAreRefused() public {
        uint256 deadline = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _signPermit(aliceKey, alice, bob, 1e20, 0, deadline);
        share.permit(alice, bob, 1e20, deadline, v, r, s);
        vm.expectPartialRevert(bytes4(keccak256("ERC2612InvalidSigner(address,address)")));
        share.permit(alice, bob, 1e20, deadline, v, r, s); // the replay
        (v, r, s) = _signPermit(aliceKey, alice, mallory, 9e20, 2, deadline); // the nonce after the next
        vm.expectPartialRevert(bytes4(keccak256("ERC2612InvalidSigner(address,address)")));
        share.permit(alice, mallory, 9e20, deadline, v, r, s);
        (, uint256 malloryKey) = makeAddrAndKey("strangerMallory");
        (v, r, s) = _signPermit(malloryKey, alice, mallory, 9e20, 1, deadline); // right nonce, wrong signer
        vm.expectPartialRevert(bytes4(keccak256("ERC2612InvalidSigner(address,address)")));
        share.permit(alice, mallory, 9e20, deadline, v, r, s);
        assertEq(share.allowance(alice, mallory), 0, "an allowance appeared for the stranger");
        assertEq(share.nonces(alice), 1);
    }

    /// @notice A permit past its deadline is refused, and a permit that is changed in any field (spender, value) after
    ///         signing is refused.
    function test_stranger_S11_anExpiredOrAlteredPermitIsRefused() public {
        uint256 deadline = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _signPermit(aliceKey, alice, bob, 1e20, 0, deadline);
        vm.expectPartialRevert(bytes4(keccak256("ERC2612InvalidSigner(address,address)")));
        share.permit(alice, mallory, 1e20, deadline, v, r, s); // another spender
        vm.expectPartialRevert(bytes4(keccak256("ERC2612InvalidSigner(address,address)")));
        share.permit(alice, bob, 1e21, deadline, v, r, s); // another value
        vm.warp(deadline + 1);
        vm.expectRevert(abi.encodeWithSelector(bytes4(keccak256("ERC2612ExpiredSignature(uint256)")), deadline));
        share.permit(alice, bob, 1e20, deadline, v, r, s);
        assertEq(share.allowance(alice, bob), 0);
        assertEq(share.nonces(alice), 0);
    }

    /// @notice A signature made for this chain does nothing on another chain id: the domain carries the chain.
    function test_stranger_S11_aPermitCannotBeReplayedOnAnotherChain() public {
        uint256 deadline = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _signPermit(aliceKey, alice, bob, 1e20, 0, deadline);
        vm.chainId(1);
        vm.expectPartialRevert(bytes4(keccak256("ERC2612InvalidSigner(address,address)")));
        share.permit(alice, bob, 1e20, deadline, v, r, s);
        vm.chainId(SEPOLIA);
        share.permit(alice, bob, 1e20, deadline, v, r, s); // on its own chain it is good
        assertEq(share.allowance(alice, bob), 1e20);
    }

    /// @notice The other form of the same signature (s flipped to the upper half, v flipped) is refused: a permit has
    ///         exactly one valid encoding, so a signature cannot be re-submitted in a changed shape.
    function test_stranger_S11_aMalleableSignatureIsRefused() public {
        uint256 deadline = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _signPermit(aliceKey, alice, bob, 1e20, 0, deadline);
        assertLe(uint256(s), N / 2, "the test signature is not in the lower half");
        bytes32 high = bytes32(N - uint256(s));
        uint8 flipped = v == 27 ? 28 : 27;
        vm.expectPartialRevert(bytes4(keccak256("ECDSAInvalidSignatureS(bytes32)")));
        share.permit(alice, bob, 1e20, deadline, flipped, r, high);
        assertEq(share.nonces(alice), 0, "the malleable form spent the nonce");
        share.permit(alice, bob, 1e20, deadline, v, r, s);
    }

    /// @notice An account that is a contract cannot be the owner of a permit: the signature check is for an externally
    ///         owned key only, so a contract (an ERC-1271 wallet) gets no allowance from a signature by someone else.
    function test_stranger_S11_aContractOwnerGetsNoAllowanceFromSomeoneElsesSignature() public {
        address wallet = address(new StrangerPeripheryWallet());
        uint256 deadline = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _signPermit(aliceKey, wallet, mallory, 1e20, 0, deadline);
        vm.expectPartialRevert(bytes4(keccak256("ERC2612InvalidSigner(address,address)")));
        share.permit(wallet, mallory, 1e20, deadline, v, r, s);
        assertEq(share.allowance(wallet, mallory), 0);
    }

    // ── construction (S4) ────────────────────────────────────────────────────────────────────

    /// @notice A wrapper cannot be born with no hook: every call would revert, and a bridge could be pointed at it.
    function test_stranger_S4_aWrapperWithNoHookCannotBeDeployed() public {
        vm.expectRevert(Access0x1Share.AddressZero.selector);
        new Access0x1Share(Access0x1V4Hook(payable(address(0))), keyS.toId(), "n", "s");
    }

    /// @notice The wrapper's three immutables are what it was built with, and the hook cannot be changed by anyone.
    function test_stranger_S4_theWrapperIsBoundToOnePoolForEver() public view {
        assertEq(address(share.hook()), address(hook));
        assertEq(PoolId.unwrap(share.id()), PoolId.unwrap(keyS.toId()));
        assertEq(share.shareId(), sid);
        assertEq(share.decimals(), 18);
    }
}

/// @dev A contract account with no way to sign: for the permit of an owner that is a contract.
contract StrangerPeripheryWallet {}
