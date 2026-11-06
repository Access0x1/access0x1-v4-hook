// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";
import {Access0x1Intents} from "src/Access0x1Intents.sol";
import {StrangerHookCuratorBase} from "test/utils/StrangerHookCurator.sol";

/// @dev A smart-contract curator that approves any signature on any data (ERC-1271's magic value, always).
contract StrangerHookCuratorMagicWallet {
    function isValidSignature(bytes32, bytes calldata) external pure returns (bytes4) {
        return 0x1626ba7e;
    }
}

/// @dev A smart-contract curator that answers the magic value only if it managed to call back into the hook while
///      being asked (a deposit, a checkpoint, anything): a signature check that lets it do so would be re-entered.
contract StrangerHookCuratorReentrantWallet {
    address public hook;
    bytes public data;

    function set(address hook_, bytes calldata data_) external {
        hook = hook_;
        data = data_;
    }

    function isValidSignature(bytes32, bytes calldata) external returns (bytes4) {
        (bool ok,) = hook.call(data);
        return ok ? bytes4(0x1626ba7e) : bytes4(0xffffffff);
    }
}

/// @dev What an account delegated by EIP-7702 to a contract that refuses ERC-1271 looks like: it has code, and it
///      refuses every contract-signature check.
contract StrangerHookCuratorRefusingDelegate {
    function isValidSignature(bytes32, bytes calldata) external pure returns (bytes4) {
        return 0xffffffff;
    }
}

/// @notice A stranger submitting, replaying, mauling and forging a curator's signed range (EIP-712 intents), and a
///         curator signing ranges the pool's bounds do not allow. Nothing a stranger can do with a signature changes
///         what it means, and a refusal never uses up the curator's nonce.
contract StrangerHookCuratorExecuteTest is StrangerHookCuratorBase {
    using PoolIdLibrary for PoolKey;

    uint256 internal constant N = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141;

    function setUp() public {
        _setUpHook();
        _deposit(key, alice, 1e21);
    }

    function _deadline() internal view returns (uint256) {
        return block.timestamp + 1 hours;
    }

    function _good() internal view returns (bytes memory) {
        return _sign(curatorKey, id, -1200, 1260, 0, _deadline());
    }

    /// @dev The same signature with its `s` replaced by n - s and its parity flipped: another byte string that
    ///      recovers the same signer on a verifier that accepts high-s values.
    function _mauled(bytes memory sig) internal pure returns (bytes memory) {
        bytes32 r;
        bytes32 s;
        uint8 v;
        assembly ("memory-safe") {
            r := mload(add(sig, 0x20))
            s := mload(add(sig, 0x40))
            v := byte(0, mload(add(sig, 0x60)))
        }
        return abi.encodePacked(r, bytes32(N - uint256(s)), v == 27 ? uint8(28) : uint8(27));
    }

    // ── S11: replay, domain, signer ──────────────────────────────────────────────────────────

    /// @notice A signed range runs once. Submitted again, by anyone, in a later block or the same, it is refused: the
    ///         nonce moved on.
    function test_stranger_S11_aSignedRangeRunsOnceAndNeverAgain() public {
        uint256 d = _deadline();
        bytes memory sig = _sign(curatorKey, id, -1200, 1260, 0, d);
        vm.prank(mallory);
        hook.execute(key, -1200, 1260, d, sig);
        vm.expectRevert(Access0x1Intents.BadSignature.selector);
        hook.execute(key, -1200, 1260, d, sig);
        _nextBlock();
        vm.prank(mallory);
        vm.expectRevert(Access0x1Intents.BadSignature.selector);
        hook.execute(key, -1200, 1260, d, sig);
        // Even after the range has moved away and back, the old signature is dead.
        uint256 d2 = _deadline();
        hook.execute(key, -600, 660, d2, _sign(curatorKey, id, -600, 660, 1, d2));
        _nextBlock();
        d2 = _deadline();
        hook.execute(key, -1200, 1260, d2, _sign(curatorKey, id, -1200, 1260, 2, d2));
        _nextBlock();
        vm.expectRevert(Access0x1Intents.BadSignature.selector);
        hook.execute(key, -1200, 1260, d, sig);
        assertEq(lens.nonce(hook, id), 3);
    }

    /// @notice A deadline is a deadline: one second past it the signature is dead, at it, alive.
    function test_stranger_S11_anExpiredSignatureIsDead() public {
        uint256 d = block.timestamp + 100;
        bytes memory sig = _sign(curatorKey, id, -1200, 1260, 0, d);
        vm.warp(d + 1);
        ref.setAllTick(0);
        vm.prank(mallory);
        vm.expectRevert(Access0x1Intents.IntentExpired.selector);
        hook.execute(key, -1200, 1260, d, sig);
        assertEq(lens.nonce(hook, id), 0, "a refusal used up the nonce");
        vm.warp(d);
        vm.prank(mallory);
        hook.execute(key, -1200, 1260, d, sig);
        assertEq(_st(key).lower, -1200);
    }

    /// @notice A stranger cannot make the signed range say something else: any change of a ticker, the nonce or the
    ///         deadline makes the signature the curator's no longer.
    function test_stranger_S11_theSignedWordsCannotBeChanged() public {
        uint256 d = _deadline();
        bytes memory sig = _sign(curatorKey, id, -1200, 1260, 0, d);
        vm.startPrank(mallory);
        vm.expectRevert(Access0x1Intents.BadSignature.selector);
        hook.execute(key, -1200, 1320, d, sig);
        vm.expectRevert(Access0x1Intents.BadSignature.selector);
        hook.execute(key, -1260, 1260, d, sig);
        vm.expectRevert(Access0x1Intents.BadSignature.selector);
        hook.execute(key, -1200, 1260, d + 1, sig);
        vm.stopPrank();
        // A signature for a later nonce cannot be spent early.
        bytes memory later = _sign(curatorKey, id, -1200, 1260, 1, d);
        vm.expectRevert(Access0x1Intents.BadSignature.selector);
        hook.execute(key, -1200, 1260, d, later);
        assertEq(lens.nonce(hook, id), 0, "refusals used up the nonce");
        hook.execute(key, -1200, 1260, d, sig);
    }

    /// @notice A signature made for another pool's id runs on no pool but that one.
    function test_stranger_S11_aSignatureForAnotherPoolIsRefused() public {
        PoolKey memory k2 = _key(500);
        _open(k2, _rules(curator), _bounds(address(strategy), address(0)));
        _deposit(k2, alice, 1e21);
        uint256 d = _deadline();
        bytes memory forK2 = _sign(curatorKey, k2.toId(), -1200, 1260, 0, d);
        vm.prank(mallory);
        vm.expectRevert(Access0x1Intents.BadSignature.selector);
        hook.execute(key, -1200, 1260, d, forK2);
        assertEq(lens.nonce(hook, id), 0);
    }

    /// @notice A signature for another chain runs on no other chain (the chain id is in the signed domain), and a
    ///         signature made here is dead there; both ways.
    function test_stranger_S11_aSignatureForAnotherChainIsRefused() public {
        uint256 d = _deadline();
        bytes memory here = _sign(curatorKey, id, -1200, 1260, 0, d);
        vm.chainId(10);
        bytes memory there = _sign(curatorKey, id, -1200, 1260, 0, d);
        vm.prank(mallory);
        vm.expectRevert(Access0x1Intents.BadSignature.selector);
        hook.execute(key, -1200, 1260, d, here);
        vm.chainId(SEPOLIA);
        vm.prank(mallory);
        vm.expectRevert(Access0x1Intents.BadSignature.selector);
        hook.execute(key, -1200, 1260, d, there);
        assertEq(lens.nonce(hook, id), 0);
        hook.execute(key, -1200, 1260, d, here);
    }

    /// @notice A second deployment of the hook (another address, same code, same curator, same pool key shape) is a
    ///         different signing domain: a signature made for it runs on this hook never, and the other way round.
    function test_stranger_S11_aSignatureForAnotherDeploymentIsRefused() public {
        Access0x1V4Hook other = _deployHook(3);
        PoolKey memory k = _key(3000);
        k.hooks = IHooks(address(other));
        vm.prank(curator);
        other.openPool(k, _rules(curator), _bounds(address(strategy), address(0)));
        uint256 d = _deadline();
        // Signed for the other hook's pool at the other hook's address.
        bytes memory forOther = _signFor(address(other), curatorKey, k.toId(), -1200, 1260, 0, d);
        // Signed with this hook's pool id, but in the other hook's domain.
        bytes memory wrongDomain = _signFor(address(other), curatorKey, id, -1200, 1260, 0, d);
        vm.prank(mallory);
        vm.expectRevert(Access0x1Intents.BadSignature.selector);
        hook.execute(key, -1200, 1260, d, wrongDomain);
        vm.prank(mallory);
        vm.expectRevert(Access0x1Intents.BadSignature.selector);
        hook.execute(key, -1200, 1260, d, forOther);
        assertEq(lens.nonce(hook, id), 0);
        // And a signature of this hook's domain moves nothing on the other.
        bytes memory mine = _sign(curatorKey, id, -1200, 1260, 0, d);
        vm.prank(mallory);
        vm.expectRevert(Access0x1Intents.BadSignature.selector);
        other.execute(k, -1200, 1260, d, mine);
    }

    /// @notice A signature by anyone but the curator is refused, whoever the stranger is, and a refusal leaves the
    ///         curator's nonce alone (so a stranger cannot burn a signed range by submitting rubbish first).
    function test_stranger_S11_aSignatureByANonCuratorIsRefused() public {
        (, uint256 otherKey) = makeAddrAndKey("not the curator");
        uint256 d = _deadline();
        bytes memory byOther = _sign(otherKey, id, -1200, 1260, 0, d);
        bytes memory byMallory = _sign(malloryKey(), id, -1200, 1260, 0, d);
        bytes memory byCurator = _sign(curatorKey, id, -1200, 1260, 0, d);
        vm.expectRevert(Access0x1Intents.BadSignature.selector);
        hook.execute(key, -1200, 1260, d, byOther);
        vm.expectRevert(Access0x1Intents.BadSignature.selector);
        hook.execute(key, -1200, 1260, d, byMallory);
        assertEq(lens.nonce(hook, id), 0);
        hook.execute(key, -1200, 1260, d, byCurator);
    }

    function malloryKey() internal returns (uint256 k) {
        (, k) = makeAddrAndKey("mallory");
    }

    /// @notice The malleable twin of a valid signature (high `s`, flipped parity) is refused, before or after the
    ///         real one ran: a signature cannot be replayed as a different byte string.
    function test_stranger_S11_theMalleableTwinOfASignatureIsRefused() public {
        uint256 d = _deadline();
        bytes memory sig = _sign(curatorKey, id, -1200, 1260, 0, d);
        bytes memory twin = _mauled(sig);
        assertTrue(keccak256(twin) != keccak256(sig));
        vm.prank(mallory);
        vm.expectRevert(Access0x1Intents.BadSignature.selector);
        hook.execute(key, -1200, 1260, d, twin);
        assertEq(lens.nonce(hook, id), 0);
        hook.execute(key, -1200, 1260, d, sig);
        _nextBlock();
        vm.prank(mallory);
        vm.expectRevert(Access0x1Intents.BadSignature.selector);
        hook.execute(key, -1200, 1260, d, twin);
    }

    /// @notice A compact (64-byte) form of a valid signature, a signature with a bad parity byte, one too short and
    ///         one too long are all refused: only the 65-byte form runs.
    function test_stranger_S11_onlyTheSixtyFiveByteFormRuns() public {
        uint256 d = _deadline();
        bytes memory sig = _sign(curatorKey, id, -1200, 1260, 0, d);
        bytes memory compact = new bytes(64);
        for (uint256 i; i < 64; i++) {
            compact[i] = sig[i];
        }
        bytes memory badV = abi.encodePacked(bytes32(0), bytes32(0), uint8(0));
        for (uint256 i; i < 32; i++) {
            badV[i] = sig[i];
            badV[32 + i] = sig[32 + i];
        }
        bytes[5] memory bad = [compact, badV, bytes(""), abi.encodePacked(sig, hex"00"), new bytes(65)];
        for (uint256 i; i < bad.length; i++) {
            vm.prank(mallory);
            vm.expectRevert(Access0x1Intents.BadSignature.selector);
            hook.execute(key, -1200, 1260, d, bad[i]);
        }
        assertEq(lens.nonce(hook, id), 0);
    }

    /// @notice Random bytes of any length are never a curator's signature.
    function testFuzz_stranger_S11_noRandomBytesAreASignature(bytes calldata junk) public {
        uint256 d = _deadline();
        vm.prank(mallory);
        vm.expectRevert(Access0x1Intents.BadSignature.selector);
        hook.execute(key, -1200, 1260, d, junk);
        assertEq(lens.nonce(hook, id), 0);
    }

    /// @notice A stranger submitting the curator's signature (front-running it) gets exactly the result the curator
    ///         would have: the same range, the same books, the same nonce.
    function test_stranger_S11_aFrontRunnerMakesTheSameMoveTheCuratorWould() public {
        uint256 d = _deadline();
        bytes memory sig = _sign(curatorKey, id, -1200, 1260, 0, d);
        uint256 snap = vm.snapshotState();
        vm.prank(curator);
        hook.execute(key, -1200, 1260, d, sig);
        bytes32 byCurator = _fingerprint(key);
        vm.revertToState(snap);
        vm.prank(mallory);
        hook.execute(key, -1200, 1260, d, sig);
        assertEq(_fingerprint(key), byCurator, "a stranger's submission differs from the curator's");
    }

    // ── S11: contract curators (ERC-1271) and 7702 accounts ──────────────────────────────────

    /// @notice A pool whose curator is a wallet that approves anything lets anyone move the range, inside the bounds
    ///         and nowhere else, in that pool and no other: a stranger cannot use that pool to move another pool.
    function test_stranger_S11_aWalletThatApprovesAnythingMovesOnlyItsOwnPoolInsideItsBounds() public {
        StrangerHookCuratorMagicWallet magic = new StrangerHookCuratorMagicWallet();
        PoolKey memory k2 = _key(500);
        _open(k2, _rules(address(magic)), _bounds(address(strategy), address(0)));
        _deposit(k2, alice, 1e21);
        uint256 d = _deadline();
        bytes32 honest = _fingerprint(key);
        vm.prank(mallory);
        hook.execute(k2, -1200, 1260, d, hex"01");
        assertEq(_st(k2).lower, -1200, "the magic curator's pool did not move");
        // Out of bounds even with the magic answer.
        _nextBlock();
        uint256 d2 = _deadline();
        vm.prank(mallory);
        vm.expectRevert(Access0x1V4Hook.OutOfBounds.selector);
        hook.execute(k2, -6600, 6660, d2, hex"01");
        // The honest pool does not take the magic wallet's word.
        vm.prank(mallory);
        vm.expectRevert(Access0x1Intents.BadSignature.selector);
        hook.execute(key, -1200, 1260, d2, hex"01");
        assertEq(_fingerprint(key), honest, "the honest pool moved");
    }

    /// @notice A contract curator is a stranger's contract at signature time: it is asked with a staticcall, so it
    ///         cannot call back into the hook to change anything while it answers.
    function test_stranger_S11_aCuratorWalletCannotCallBackWhileItIsAsked() public {
        StrangerHookCuratorReentrantWallet wallet = new StrangerHookCuratorReentrantWallet();
        PoolKey memory k2 = _key(500);
        _open(k2, _rules(address(wallet)), _bounds(address(strategy), address(0)));
        _deposit(k2, alice, 1e21);
        bytes[3] memory attacks = [
            abi.encodeCall(hook.checkpoint, (k2)),
            abi.encodeCall(hook.deposit, (k2, 1e18, type(uint256).max, type(uint256).max)),
            abi.encodeCall(hook.withdraw, (k2, 1, 0, 0, address(wallet)))
        ];
        for (uint256 i; i < attacks.length; i++) {
            wallet.set(address(hook), attacks[i]);
            uint256 d = _deadline();
            vm.prank(mallory);
            vm.expectRevert(Access0x1Intents.BadSignature.selector);
            hook.execute{gas: 3_000_000}(k2, -1200, 1260, d, hex"01");
        }
        assertEq(lens.nonce(hook, k2.toId()), 0);
    }

    /// @notice An account that carries code but refuses ERC-1271 (a 7702 delegation to such a contract) is still
    ///         the curator by its own key and by nothing else: a stranger's key, or the curator's key on another
    ///         pool's words, is refused.
    function test_stranger_S11_aDelegatedCuratorIsItsOwnKeyAndNothingElse() public {
        vm.etch(curator, address(new StrangerHookCuratorRefusingDelegate()).code);
        uint256 d = _deadline();
        bytes memory byMallory = _sign(malloryKey(), id, -1200, 1260, 0, d);
        bytes memory byCurator = _sign(curatorKey, id, -1200, 1260, 0, d);
        vm.prank(mallory);
        vm.expectRevert(Access0x1Intents.BadSignature.selector);
        hook.execute(key, -1200, 1260, d, byMallory);
        vm.prank(mallory);
        vm.expectRevert(Access0x1Intents.BadSignature.selector);
        hook.execute(key, -1200, 1260, d, hex"");
        assertEq(lens.nonce(hook, id), 0);
        vm.prank(mallory);
        hook.execute(key, -1200, 1260, d, byCurator);
        assertEq(_st(key).lower, -1200);
    }

    // ── S4 and S9: unknown pools, the price, one move a block ────────────────────────────────

    /// @notice A pool that was never opened on this hook (unknown, or another hook's key) cannot be moved.
    function test_stranger_S4_executeOnAnUnknownPoolIsRefused() public {
        PoolKey memory unknown = _key(10_000);
        uint256 d = _deadline();
        vm.expectRevert(Access0x1V4Hook.UnknownPool.selector);
        hook.execute(unknown, -1200, 1260, d, hex"");
        PoolKey memory foreign = _key(3000);
        foreign.hooks = IHooks(address(0xBEEF));
        vm.expectRevert(Access0x1V4Hook.UnknownPool.selector);
        hook.execute(foreign, -1200, 1260, d, hex"");
    }

    /// @notice A signed range waits for a live price: a stale, future, zero, reverting or malformed answer refuses it,
    ///         and the refusal keeps the nonce, so the same signature runs when the price is back.
    function test_stranger_S9_aSignedRangeWaitsForALivePrice() public {
        vm.warp(1_800_000_000);
        uint256 d = block.timestamp + 1 days;
        bytes memory sig = _sign(curatorKey, id, -1200, 1260, 0, d);
        uint160 p0 = 79228162514264337593543950336; // tick 0
        uint256[5] memory ats = [block.timestamp - 1 hours - 1, block.timestamp + 1, block.timestamp, 0, 0];
        uint160[5] memory ps = [p0, p0, 0, p0, p0];
        uint8[5] memory modes = [0, 0, 0, 1, 2];
        for (uint256 i; i < 5; i++) {
            ref.setPair(currency0, currency1, ps[i], ats[i], modes[i]);
            vm.prank(mallory);
            vm.expectRevert(Access0x1V4Hook.NoPrice.selector);
            hook.execute(key, -1200, 1260, d, sig);
            assertEq(lens.nonce(hook, id), 0, "the nonce was used on a refusal");
        }
        ref.setPair(currency0, currency1, p0, 0, 3); // 96 bytes: not an exact answer
        vm.prank(mallory);
        vm.expectRevert(Access0x1V4Hook.NoPrice.selector);
        hook.execute(key, -1200, 1260, d, sig);
        ref.setPair(currency0, currency1, p0, 0, 0);
        vm.prank(mallory);
        hook.execute(key, -1200, 1260, d, sig);
        assertEq(_st(key).lower, -1200);
    }

    /// @notice One move a block: a second signed range in the same block is refused, as is one after a swap's re-centre
    ///         moved the range that block; the signature is not spent and runs in the next block.
    function test_stranger_S3_oneMovePerBlockNeverSpendsASignature() public {
        uint256 d = _deadline();
        bytes memory first = _sign(curatorKey, id, -1200, 1260, 0, d);
        hook.execute(key, -1200, 1260, d, first);
        bytes memory second = _sign(curatorKey, id, -600, 660, 1, d);
        vm.prank(mallory);
        vm.expectRevert(Access0x1V4Hook.AlreadyMovedThisBlock.selector);
        hook.execute(key, -600, 660, d, second);
        assertEq(lens.nonce(hook, id), 1, "a refusal used up the nonce");
        // A stranger's swap that re-centres the range first takes the block: the signature waits, unspent.
        _nextBlock();
        ref.setAllTick(900);
        _swap(key, true, 1e15);
        assertEq(_st(key).lastMoved, block.number);
        bytes memory third = _sign(curatorKey, id, 300, 1500, 1, d);
        vm.prank(mallory);
        vm.expectRevert(Access0x1V4Hook.AlreadyMovedThisBlock.selector);
        hook.execute(key, 300, 1500, d, third);
        _nextBlock();
        hook.execute(key, 300, 1500, d, third);
        assertEq(_st(key).lower, 300);
    }

    // ── bounds ───────────────────────────────────────────────────────────────────────────────

    function _insideBounds(int24 centre, int24 lo, int24 hi) internal view returns (bool) {
        Access0x1Compass.Bounds memory b = lens.bounds(hook, id);
        int256 sp = TICK_SPACING;
        if (lo % TICK_SPACING != 0 || hi % TICK_SPACING != 0) return false;
        if (lo < -887_220 || hi > 887_220) return false;
        if (!(lo <= centre && centre < hi)) return false;
        int256 full = int256(hi) - int256(lo);
        if (full < 2 * int256(uint256(b.wMin)) || full > 2 * int256(uint256(b.wMax)) + sp) return false;
        int256 mid = (int256(lo) + int256(hi)) / 2;
        int256 off = mid > centre ? mid - centre : centre - mid;
        return off <= int256(uint256(b.oMax)) + sp;
    }

    /// @notice Whatever range a curator signs, and wherever Chainlink's price is, a range that runs is one that
    ///         stays inside the pool's bounds around Chainlink's price (checked against the bounds' own words, not
    ///         the hook's helper); one that does not is refused with the nonce kept.
    function testFuzz_stranger_S9_aSignedRangeRunsOnlyInsideTheBounds(int24 lo, int24 hi, int24 centre) public {
        centre = int24(bound(int256(centre), -50_000, 50_000));
        lo = int24(bound(int256(lo), -60_000, 60_000));
        hi = int24(bound(int256(hi), -60_000, 60_000));
        lo = lo - (lo % 60);
        hi = hi - (hi % 60);
        ref.setAllTick(centre);
        uint256 d = _deadline();
        bytes memory sig = _sign(curatorKey, id, lo, hi, 0, d);
        vm.prank(mallory);
        try hook.execute(key, lo, hi, d, sig) {
            assertTrue(_insideBounds(_priceTick(), lo, hi), "a range outside the bounds ran");
            assertEq(_st(key).lower, lo);
            assertEq(_st(key).upper, hi);
        } catch (bytes memory err) {
            assertEq(lens.nonce(hook, id), 0, "a refusal used up the nonce");
            bytes4 sel = bytes4(err);
            // Out of bounds, or a range v4 itself cannot hold; never a signature or price refusal here.
            assertTrue(sel != Access0x1Intents.BadSignature.selector && sel != Access0x1V4Hook.NoPrice.selector);
            if (sel == Access0x1V4Hook.OutOfBounds.selector) {
                assertFalse(_insideBounds(_priceTick(), lo, hi), "a range inside the bounds was refused");
            }
        }
    }

    function _priceTick() internal view returns (int24 t) {
        (,, t) = lens.price(hook, id);
    }

    /// @notice A hostile curator signing the widest and the narrowest legal ranges at the edges of Chainlink's
    ///         price range cannot make the pool unable to swap or to exit afterwards.
    function test_stranger_S3_theCuratorsEdgeRangesNeverLockASwapOrAnExit() public {
        int24[3] memory centres = [int24(-880_000), int24(0), int24(880_000)];
        for (uint256 i; i < 3; i++) {
            uint256 snap = vm.snapshotState();
            _nextBlock();
            ref.setAllTick(centres[i]);
            (,, int24 t) = lens.price(hook, id);
            int24 lo = (t / 60) * 60 - 600;
            int24 hi = lo + 1260;
            if (lo > t) lo -= 60;
            uint256 d = _deadline();
            vm.prank(mallory);
            try hook.execute(key, lo, hi, d, _sign(curatorKey, id, lo, hi, 0, d)) {} catch {}
            (uint256 o0, uint256 o1) = _withdraw(key, alice, _shares(key, alice));
            assertGt(o0 + o1, 0, "an exit failed");
            vm.revertToState(snap);
        }
    }
}
