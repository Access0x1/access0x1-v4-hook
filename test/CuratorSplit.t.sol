// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {HookTestBase} from "test/utils/HookTestBase.sol";
import {MockReference} from "test/utils/MockReference.sol";
import {Vm} from "forge-std/Vm.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC6909} from "@openzeppelin/contracts/token/ERC6909/ERC6909.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";
import {Access0x1Intents} from "src/Access0x1Intents.sol";
import {VolatilityStrategy} from "src/VolatilityStrategy.sol";
import {CuratorSplit} from "src/CuratorSplit.sol";

/// @dev A smart-wallet owner shaped like a Safe: it approves a hash only through its own message wrapper (the hash bound
///      to its own address, as a Safe's SafeMessage is), signed by its one owner key. So a split that forwarded anything
///      but the exact hash, or asked anyone but its owner, is refused.
contract WrappingSafe {
    address public immutable signer;

    constructor(address signer_) {
        signer = signer_;
    }

    function messageHash(bytes32 hash) public view returns (bytes32) {
        return keccak256(abi.encode(address(this), hash));
    }

    function isValidSignature(bytes32 hash, bytes calldata sig) external view returns (bytes4) {
        (address got, ECDSA.RecoverError err,) = ECDSA.tryRecover(messageHash(hash), sig);
        return err == ECDSA.RecoverError.NoError && got == signer ? bytes4(0x1626ba7e) : bytes4(0xffffffff);
    }
}

/// @dev Plain ERC-6909 shares standing in for the hook where the hook's own pool life is not the point (the fuzz of the
///      arithmetic, and a hostile token that calls back). It answers `transfer` and `balanceOf` exactly as the hook does.
contract PlainShares is ERC6909 {
    function mint(address to, uint256 id, uint256 amount) external {
        _mint(to, id, amount);
    }
}

/// @dev Shares whose transfer calls back into the split before returning, as a pool's plug-in could try with enough
///      gas: the split must refuse the nested release, and the outer one must still pay exactly.
contract ReenteringShares is ERC6909 {
    CuratorSplit public split;
    bytes public caught;
    uint256 public tries;

    function setSplit(CuratorSplit s) external {
        split = s;
    }

    function mint(address to, uint256 id, uint256 amount) external {
        _mint(to, id, amount);
    }

    function transfer(address receiver, uint256 id, uint256 amount) public override returns (bool) {
        super.transfer(receiver, id, amount);
        if (msg.sender == address(split) && tries == 0) {
            tries++;
            try split.release(PoolId.wrap(bytes32(id))) {
                caught = "";
            } catch (bytes memory reason) {
                caught = reason;
            }
        }
        return true;
    }
}

/// @notice CuratorSplit: a pool's curator that is a contract, paying what vests to it to up to eight recipients by basis
///         points. Unit tests of every function and refusal, a fuzz of the arithmetic, and the whole life on the real
///         hook and the official PoolManager: open, deposit, earn, vest, pay out, withdraw for tokens; the clawback; and
///         ranges signed by the owner through the split's ERC-1271.
contract CuratorSplitTest is HookTestBase {
    using PoolIdLibrary for PoolKey;

    uint160 internal constant FLAGS = 0x28C8;
    uint256 internal constant FUNDS = 1e30;

    Access0x1V4Hook internal hook;
    Access0x1V4Lens internal lens;
    MockReference internal ref;
    VolatilityStrategy internal strategy;
    CuratorSplit internal split;
    PoolKey internal key;
    PoolId internal id;
    uint256 internal sid;

    address internal owner;
    uint256 internal ownerKey;
    address internal alice = makeAddr("alice");
    address internal stranger = makeAddr("stranger");
    address[] internal who;
    uint16[] internal bps;

    function setUp() public {
        _deployV4();
        (owner, ownerKey) = makeAddrAndKey("split owner");
        ref = new MockReference();
        _place(
            abi.encodePacked(type(Access0x1V4Hook).creationCode, abi.encode(manager, ref)),
            _flagAddress(FLAGS | (uint160(1) << 20))
        );
        hook = Access0x1V4Hook(payable(_flagAddress(FLAGS | (uint160(1) << 20))));
        lens = new Access0x1V4Lens();
        strategy = new VolatilityStrategy(600, 2);

        // Five made-up recipients: 30%, 25%, 20%, 15%, 10%.
        uint16[5] memory w = [uint16(3000), 2500, 2000, 1500, 1000];
        for (uint256 i; i < 5; i++) {
            who.push(makeAddr(string.concat("recipient ", vm.toString(i + 1))));
            bps.push(w[i]);
        }
        split = new CuratorSplit(hook, owner, who, bps);

        key = PoolKey(currency0, currency1, FEE, TICK_SPACING, IHooks(address(hook)));
        id = key.toId();
        sid = uint256(PoolId.unwrap(id));
        vm.prank(owner);
        split.openPool(key, _rules(address(split)), _bounds());
        _fund(alice);
    }

    // ── helpers ──────────────────────────────────────────────────────────────────────────────

    function _rules(address curator) internal pure returns (Access0x1V4Hook.Rules memory r) {
        r.curator = curator;
        r.minMove = 60;
        r.feeBps = 1000;
        r.vestPeriod = 7 days;
        r.capStart = 1e36;
        r.capMax = 1e36;
    }

    function _bounds() internal view returns (Access0x1Compass.Bounds memory b) {
        b.strategy = address(strategy);
        b.wMin = 600;
        b.wMax = 6000;
        b.oMax = 300;
        b.maxAge = 1 hours;
    }

    function _fund(address a) internal {
        MockERC20(Currency.unwrap(currency0)).mint(a, FUNDS);
        MockERC20(Currency.unwrap(currency1)).mint(a, FUNDS);
        vm.startPrank(a);
        MockERC20(Currency.unwrap(currency0)).approve(address(hook), type(uint256).max);
        MockERC20(Currency.unwrap(currency1)).approve(address(hook), type(uint256).max);
        vm.stopPrank();
    }

    function _deposit(address a, uint256 shares) internal {
        vm.prank(a);
        hook.deposit(key, shares, type(uint256).max, type(uint256).max);
    }

    /// @dev Alice deposits and gives `amount` of her shares to the split, as a vested fee would arrive.
    function _giveShares(uint256 amount) internal {
        if (hook.balanceOf(alice, sid) < amount) _deposit(alice, amount + 1e21);
        vm.prank(alice);
        hook.transfer(address(split), sid, amount);
    }

    function _churn(uint256 n, uint256 amount) internal {
        for (uint256 i; i < n; i++) {
            _swap(key, true, amount);
            _swap(key, false, amount);
        }
    }

    function _balances() internal view returns (uint256[] memory b) {
        b = new uint256[](who.length);
        for (uint256 i; i < who.length; i++) {
            b[i] = hook.balanceOf(who[i], sid);
        }
    }

    function _sign(uint256 pk, bytes32 h) internal pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, h);
        return abi.encodePacked(r, s, v);
    }

    function _list(uint256 n) internal returns (address[] memory a, uint16[] memory b) {
        a = new address[](n);
        b = new uint16[](n);
        uint256 left = 10_000;
        for (uint256 i; i < n; i++) {
            a[i] = makeAddr(string.concat("r", vm.toString(i)));
            b[i] = uint16(i == n - 1 ? left : 10_000 / n);
            left -= b[i];
        }
    }

    // ── construction ─────────────────────────────────────────────────────────────────────────

    function test_constructor_setsEverything() public view {
        assertEq(address(split.hook()), address(hook));
        assertEq(split.owner(), owner);
        assertEq(split.version(), 1);
        (address[] memory a, uint16[] memory b) = split.split();
        assertEq(a.length, 5);
        for (uint256 i; i < 5; i++) {
            assertEq(a[i], who[i]);
            assertEq(b[i], bps[i]);
        }
        assertEq(lens.rules(hook, id).curator, address(split), "the split is not the pool's curator");
    }

    function test_RevertWhen_constructorGetsNoHook() public {
        vm.expectRevert(CuratorSplit.AddressZero.selector);
        new CuratorSplit(Access0x1V4Hook(payable(address(0))), owner, who, bps);
    }

    function test_RevertWhen_constructorGetsNoOwner() public {
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableInvalidOwner.selector, address(0)));
        new CuratorSplit(hook, address(0), who, bps);
    }

    function test_RevertWhen_constructorGetsABadSplit() public {
        bps[0] = 2999;
        vm.expectRevert(abi.encodeWithSelector(CuratorSplit.BadSum.selector, 9999));
        new CuratorSplit(hook, owner, who, bps);
    }

    // ── setSplit ─────────────────────────────────────────────────────────────────────────────

    function test_setSplit_replacesAndEmits() public {
        (address[] memory a, uint16[] memory b) = _list(8);
        vm.expectEmit(true, false, false, true, address(split));
        emit CuratorSplit.SplitSet(2, a, b);
        vm.prank(owner);
        split.setSplit(a, b);
        assertEq(split.version(), 2);
        (address[] memory ra, uint16[] memory rb) = split.split();
        assertEq(ra.length, 8);
        for (uint256 i; i < 8; i++) {
            assertEq(ra[i], a[i]);
            assertEq(rb[i], b[i]);
        }
    }

    function test_setSplit_oneRecipientTakesAll() public {
        (address[] memory a, uint16[] memory b) = _list(1);
        vm.prank(owner);
        split.setSplit(a, b);
        _giveShares(12_345);
        split.release(id);
        assertEq(hook.balanceOf(a[0], sid), 12_345);
    }

    function test_RevertWhen_setSplitByAnyoneButTheOwner() public {
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, stranger));
        split.setSplit(who, bps);
    }

    function test_RevertWhen_setSplitIsEmptyOrTooLong() public {
        vm.startPrank(owner);
        vm.expectRevert(CuratorSplit.BadLength.selector);
        split.setSplit(new address[](0), new uint16[](0));
        (address[] memory a, uint16[] memory b) = _list(9);
        vm.expectRevert(CuratorSplit.BadLength.selector);
        split.setSplit(a, b);
        vm.stopPrank();
    }

    function test_RevertWhen_setSplitLengthsDiffer() public {
        uint16[] memory b = new uint16[](4);
        vm.prank(owner);
        vm.expectRevert(CuratorSplit.LengthMismatch.selector);
        split.setSplit(who, b);
    }

    function test_RevertWhen_setSplitHasTheZeroAddress() public {
        who[2] = address(0);
        vm.prank(owner);
        vm.expectRevert(CuratorSplit.AddressZero.selector);
        split.setSplit(who, bps);
    }

    function test_RevertWhen_setSplitNamesTheSplitOrTheHook() public {
        vm.startPrank(owner);
        who[1] = address(split);
        vm.expectRevert(abi.encodeWithSelector(CuratorSplit.NotAllowedRecipient.selector, address(split)));
        split.setSplit(who, bps);
        who[1] = address(hook);
        vm.expectRevert(abi.encodeWithSelector(CuratorSplit.NotAllowedRecipient.selector, address(hook)));
        split.setSplit(who, bps);
        vm.stopPrank();
    }

    function test_RevertWhen_setSplitHasADuplicate() public {
        who[4] = who[0];
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(CuratorSplit.Duplicate.selector, who[0]));
        split.setSplit(who, bps);
    }

    function test_RevertWhen_setSplitHasAZeroShare() public {
        bps[3] = 0;
        bps[0] += 1500;
        vm.prank(owner);
        vm.expectRevert(CuratorSplit.ZeroBps.selector);
        split.setSplit(who, bps);
    }

    function test_RevertWhen_setSplitDoesNotSumToTheWhole() public {
        vm.startPrank(owner);
        bps[0] = 2999;
        vm.expectRevert(abi.encodeWithSelector(CuratorSplit.BadSum.selector, 9999));
        split.setSplit(who, bps);
        bps[0] = 3001;
        vm.expectRevert(abi.encodeWithSelector(CuratorSplit.BadSum.selector, 10_001));
        split.setSplit(who, bps);
        vm.stopPrank();
    }

    /// @notice A split set after shares arrived pays those shares by the new split: the split in force at release
    ///         applies (the documented rule); an owner who wants the old split paid releases first.
    function test_setSplit_actsOnSharesReleasedAfterIt() public {
        _giveShares(1e18);
        (address[] memory a, uint16[] memory b) = _list(2);
        vm.prank(owner);
        split.setSplit(a, b);
        split.release(id);
        assertEq(hook.balanceOf(a[0], sid), 5e17);
        assertEq(hook.balanceOf(a[1], sid), 5e17);
        assertEq(hook.balanceOf(who[0], sid), 0, "the old split was paid");
    }

    // ── release ──────────────────────────────────────────────────────────────────────────────

    function test_release_paysByBasisPointsAndEmits() public {
        _giveShares(1e18);
        uint256[] memory want = new uint256[](5);
        (want[0], want[1], want[2], want[3], want[4]) = (3e17, 2.5e17, 2e17, 1.5e17, 1e17);
        vm.expectEmit(true, false, false, true, address(split));
        emit CuratorSplit.Released(id, who, want);
        vm.prank(stranger);
        (address[] memory a, uint256[] memory got) = split.release(id);
        uint256[] memory b = _balances();
        for (uint256 i; i < 5; i++) {
            assertEq(a[i], who[i]);
            assertEq(got[i], want[i]);
            assertEq(b[i], want[i]);
        }
        assertEq(hook.balanceOf(address(split), sid), 0, "shares stayed in the split");
    }

    /// @notice 99 shares at 30/25/20/15/10: floors 29, 24, 19, 14, 9 sum to 95; the first recipient takes the 4 left.
    function test_release_remainderGoesToTheFirstRecipient() public {
        _giveShares(99);
        split.release(id);
        uint256[] memory b = _balances();
        assertEq(b[0], 29 + 4, "the first recipient did not take the remainder");
        assertEq(b[1], 24);
        assertEq(b[2], 19);
        assertEq(b[3], 14);
        assertEq(b[4], 9);
    }

    /// @notice One share in: every floor is zero, so the first recipient takes it; no other transfer is sent.
    function test_release_dustGoesToTheFirstRecipient() public {
        _giveShares(1);
        split.release(id);
        uint256[] memory b = _balances();
        assertEq(b[0], 1);
        for (uint256 i = 1; i < 5; i++) {
            assertEq(b[i], 0);
        }
    }

    /// @notice Nothing to pay is a no-op: no revert, no event, nothing moves.
    function test_release_zeroBalanceIsANoOp() public {
        vm.recordLogs();
        (, uint256[] memory got) = split.release(id);
        assertEq(vm.getRecordedLogs().length, 0, "a release of nothing emitted");
        for (uint256 i; i < 5; i++) {
            assertEq(got[i], 0);
        }
        // An id with no pool at all is the same.
        split.release(PoolId.wrap(bytes32(uint256(123))));
    }

    /// @notice A dust gift changes nothing but the recipients' balances, by the rule: the split, its owner and the
    ///         pool's curator stay, and a second release has nothing to pay.
    function test_release_aGiftIsPaidOutAndChangesNothingElse() public {
        _giveShares(3);
        vm.prank(stranger);
        split.release(id);
        assertEq(hook.balanceOf(who[0], sid), 3);
        assertEq(split.version(), 1);
        assertEq(split.owner(), owner);
        vm.recordLogs();
        split.release(id);
        assertEq(vm.getRecordedLogs().length, 0);
    }

    // ── checkpointAndRelease ─────────────────────────────────────────────────────────────────

    function test_RevertWhen_checkpointAndReleaseGetsAnotherHooksKey() public {
        PoolKey memory k = key;
        k.hooks = IHooks(address(0xBEEF));
        vm.expectRevert(CuratorSplit.WrongHook.selector);
        split.checkpointAndRelease(k);
    }

    function test_RevertWhen_checkpointAndReleaseHasNoPrice() public {
        _deposit(alice, 1e21);
        vm.warp(block.timestamp + 2 hours);
        ref.set(TickMath.getSqrtPriceAtTick(0), block.timestamp - 2 hours);
        vm.expectRevert(Access0x1V4Hook.NoPrice.selector);
        split.checkpointAndRelease(key);
    }

    function test_checkpointAndRelease_withNothingVestedKeepsTheCheckpoint() public {
        _deposit(alice, 1e21);
        assertEq(lens.state(hook, id).hwm, 0);
        split.checkpointAndRelease(key);
        assertGt(lens.state(hook, id).hwm, 0, "the checkpoint was undone");
    }

    // ── openPool ─────────────────────────────────────────────────────────────────────────────

    function test_RevertWhen_openPoolByAnyoneButTheOwner() public {
        PoolKey memory k = PoolKey(currency0, currency1, 500, TICK_SPACING, IHooks(address(hook)));
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, stranger));
        split.openPool(k, _rules(address(split)), _bounds());
    }

    function test_RevertWhen_openPoolOnAnotherHook() public {
        PoolKey memory k = PoolKey(currency0, currency1, 500, TICK_SPACING, IHooks(address(0xBEEF)));
        vm.prank(owner);
        vm.expectRevert(CuratorSplit.WrongHook.selector);
        split.openPool(k, _rules(address(split)), _bounds());
    }

    function test_RevertWhen_openPoolNamesAnotherCurator() public {
        PoolKey memory k = PoolKey(currency0, currency1, 500, TICK_SPACING, IHooks(address(hook)));
        vm.prank(owner);
        vm.expectRevert(CuratorSplit.NotThisCurator.selector);
        split.openPool(k, _rules(owner), _bounds());
    }

    /// @notice The owner opens a CoW pool through the split; anyone else, another hook's key or another curator reverts as
    ///         for a routed pool. The pool's mode reads CoW afterwards.
    function test_openPoolCow_OwnerOpensACoWPool_AndTheSameRefusalsHold() public {
        PoolKey memory k = PoolKey(currency0, currency1, 600, TICK_SPACING, IHooks(address(hook)));
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, stranger));
        split.openPoolCow(k, _rules(address(split)), _bounds());
        vm.prank(owner);
        vm.expectRevert(CuratorSplit.NotThisCurator.selector);
        split.openPoolCow(k, _rules(owner), _bounds());
        PoolKey memory other = PoolKey(currency0, currency1, 600, TICK_SPACING, IHooks(address(0xBEEF)));
        vm.prank(owner);
        vm.expectRevert(CuratorSplit.WrongHook.selector);
        split.openPoolCow(other, _rules(address(split)), _bounds());
        vm.prank(owner);
        split.openPoolCow(k, _rules(address(split)), _bounds());
        assertTrue(lens.cow(hook, k.toId()), "the pool is not a CoW pool");
    }

    // ── ERC-1271 ─────────────────────────────────────────────────────────────────────────────

    function test_isValidSignature_followsAPlainOwnersKey() public {
        bytes32 h = keccak256("a range");
        assertEq(split.isValidSignature(h, _sign(ownerKey, h)), bytes4(0x1626ba7e), "the owner's signature refused");
        (, uint256 k) = makeAddrAndKey("not the owner");
        assertEq(split.isValidSignature(h, _sign(k, h)), bytes4(0xffffffff), "a stranger's signature accepted");
        assertEq(split.isValidSignature(h, hex"1234"), bytes4(0xffffffff), "garbage accepted");
        assertEq(split.isValidSignature(h, ""), bytes4(0xffffffff), "an empty signature accepted");
    }

    function test_isValidSignature_followsTheOwnerAfterATransfer() public {
        (address next, uint256 nextKey) = makeAddrAndKey("next owner");
        bytes32 h = keccak256("a range");
        vm.prank(owner);
        split.transferOwnership(next);
        assertEq(split.isValidSignature(h, _sign(nextKey, h)), bytes4(0xffffffff), "pending owner already signs");
        vm.prank(next);
        split.acceptOwnership();
        assertEq(split.isValidSignature(h, _sign(nextKey, h)), bytes4(0x1626ba7e), "new owner refused");
        assertEq(split.isValidSignature(h, _sign(ownerKey, h)), bytes4(0xffffffff), "old owner still signs");
    }

    /// @notice A smart-wallet owner: its own ERC-1271 answer decides, for the exact hash the split was asked about.
    function test_isValidSignature_asksASmartWalletOwner() public {
        (address s, uint256 sk) = makeAddrAndKey("wallet signer");
        WrappingSafe safe = new WrappingSafe(s);
        CuratorSplit c = new CuratorSplit(hook, address(safe), who, bps);
        bytes32 h = keccak256("a range");
        assertEq(c.isValidSignature(h, _sign(sk, safe.messageHash(h))), bytes4(0x1626ba7e), "the wallet's approval");
        assertEq(c.isValidSignature(h, _sign(sk, h)), bytes4(0xffffffff), "a raw signature is not the wallet's");
        assertEq(c.isValidSignature(keccak256("other"), _sign(sk, safe.messageHash(h))), bytes4(0xffffffff));
    }

    // ── a signed range through the split ─────────────────────────────────────────────────────

    function test_execute_acceptsTheOwnersRangeThroughTheSplit() public {
        _deposit(alice, 1e21);
        uint256 deadline = block.timestamp + 1 hours;
        bytes32 d = lens.digest(hook, id, -1200, 1260, 0, deadline);
        vm.prank(stranger);
        hook.execute(key, -1200, 1260, deadline, _sign(ownerKey, d));
        assertEq(lens.state(hook, id).lower, -1200, "the owner's range did not run");
    }

    function test_RevertWhen_executeGetsAStrangersRangeThroughTheSplit() public {
        _deposit(alice, 1e21);
        (, uint256 k) = makeAddrAndKey("not the owner");
        uint256 deadline = block.timestamp + 1 hours;
        bytes32 d = lens.digest(hook, id, -1200, 1260, 0, deadline);
        vm.expectRevert(Access0x1Intents.BadSignature.selector);
        hook.execute(key, -1200, 1260, deadline, _sign(k, d));
    }

    /// @notice The production shape offline: a split owned by a smart wallet that approves through its own message
    ///         wrapper (as a Safe's SafeMessage does) opens the pool by the wallet's call, and the wallet's signed range
    ///         runs through the split. The fork suite repeats it with Safe's own deployed code.
    function test_execute_acceptsASmartWalletOwnersRangeThroughTheSplit() public {
        (address s, uint256 sk) = makeAddrAndKey("wallet signer");
        WrappingSafe safe = new WrappingSafe(s);
        CuratorSplit c = new CuratorSplit(hook, address(safe), who, bps);
        PoolKey memory k = PoolKey(currency0, currency1, 500, TICK_SPACING, IHooks(address(hook)));
        vm.prank(address(safe));
        c.openPool(k, _rules(address(c)), _bounds());
        vm.prank(alice);
        hook.deposit(k, 1e21, type(uint256).max, type(uint256).max);
        uint256 deadline = block.timestamp + 1 hours;
        bytes32 d = lens.digest(hook, k.toId(), -1200, 1260, 0, deadline);
        vm.expectRevert(Access0x1Intents.BadSignature.selector);
        hook.execute(k, -1200, 1260, deadline, _sign(sk, d));
        hook.execute(k, -1200, 1260, deadline, _sign(sk, safe.messageHash(d)));
        assertEq(lens.state(hook, k.toId()).lower, -1200, "the wallet's range did not run");
    }

    // ── rescue, ownership, no ETH ────────────────────────────────────────────────────────────

    function test_rescue_sendsAMistakenToken() public {
        MockERC20 t = MockERC20(Currency.unwrap(currency0));
        t.mint(address(split), 77);
        vm.expectEmit(true, true, false, true, address(split));
        emit CuratorSplit.Rescued(address(t), owner, 77);
        vm.prank(owner);
        split.rescue(IERC20(address(t)), owner, 77);
        assertEq(t.balanceOf(owner), 77);
    }

    function test_RevertWhen_rescueByAnyoneButTheOwner() public {
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, stranger));
        split.rescue(IERC20(Currency.unwrap(currency0)), stranger, 1);
    }

    function test_RevertWhen_rescueReachesForTheShares() public {
        _giveShares(1e18);
        vm.prank(owner);
        vm.expectRevert(CuratorSplit.CannotRescueShares.selector);
        split.rescue(IERC20(address(hook)), owner, 1);
        assertEq(hook.balanceOf(address(split), sid), 1e18);
    }

    function test_RevertWhen_rescueToTheZeroAddress() public {
        vm.prank(owner);
        vm.expectRevert(CuratorSplit.AddressZero.selector);
        split.rescue(IERC20(Currency.unwrap(currency0)), address(0), 1);
    }

    function test_RevertWhen_ownershipIsRenounced() public {
        vm.prank(owner);
        vm.expectRevert(CuratorSplit.NoRenounce.selector);
        split.renounceOwnership();
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, stranger));
        split.renounceOwnership();
    }

    function test_ownershipMovesInTwoSteps() public {
        address next = makeAddr("next owner");
        vm.prank(owner);
        split.transferOwnership(next);
        assertEq(split.owner(), owner, "moved in one step");
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, stranger));
        split.acceptOwnership();
        vm.prank(next);
        split.acceptOwnership();
        assertEq(split.owner(), next);
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, owner));
        split.setSplit(who, bps);
    }

    function test_RevertWhen_sentEth() public {
        vm.deal(stranger, 1 ether);
        vm.prank(stranger);
        (bool ok,) = address(split).call{value: 1}("");
        assertFalse(ok, "the split took ETH");
        vm.prank(stranger);
        (ok,) = address(split).call{value: 1}(abi.encodeCall(CuratorSplit.release, (id)));
        assertFalse(ok, "release took ETH");
    }

    // ── re-entry ─────────────────────────────────────────────────────────────────────────────

    /// @notice Shares that call back into the split mid-payout: the nested release is refused by the guard, and the
    ///         outer one pays every recipient exactly.
    function test_release_refusesReentry() public {
        ReenteringShares shares = new ReenteringShares();
        CuratorSplit c = new CuratorSplit(Access0x1V4Hook(payable(address(shares))), owner, who, bps);
        shares.setSplit(c);
        shares.mint(address(c), 7, 1000);
        c.release(PoolId.wrap(bytes32(uint256(7))));
        assertEq(shares.tries(), 1, "never tried");
        assertEq(
            shares.caught(),
            abi.encodeWithSelector(ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector),
            "the nested release was not refused"
        );
        uint16[5] memory w = [uint16(3000), 2500, 2000, 1500, 1000];
        for (uint256 i; i < 5; i++) {
            assertEq(shares.balanceOf(who[i], 7), uint256(w[i]) * 1000 / 10_000, "paid wrong");
        }
        assertEq(shares.balanceOf(address(c), 7), 0);
    }

    // ── fuzz ─────────────────────────────────────────────────────────────────────────────────

    /// @notice For any valid list of 1 to 8 recipients and any balance, the payouts sum to the balance to the share,
    ///         each other recipient gets exactly its floor, and the first gets its floor plus less than one share per
    ///         other recipient.
    function testFuzz_release_payoutsSumToTheBalance(uint256 balance, uint8 n, uint256 seed) public {
        n = uint8(bound(n, 1, 8));
        balance = bound(balance, 0, type(uint128).max);
        address[] memory a = new address[](n);
        uint16[] memory b = new uint16[](n);
        uint256 left = 10_000;
        for (uint256 i; i < n; i++) {
            a[i] = address(uint160(0x1000 + i));
            uint256 most = left - (n - 1 - i); // leave at least 1 for each still to come
            b[i] = uint16(i == n - 1 ? left : bound(uint256(keccak256(abi.encode(seed, i))), 1, most));
            left -= b[i];
        }
        PlainShares shares = new PlainShares();
        CuratorSplit c = new CuratorSplit(Access0x1V4Hook(payable(address(shares))), owner, a, b);
        shares.mint(address(c), 1, balance);
        (, uint256[] memory got) = c.release(PoolId.wrap(bytes32(uint256(1))));
        uint256 sum;
        for (uint256 i; i < n; i++) {
            assertEq(shares.balanceOf(a[i], 1), got[i], "paid other than reported");
            uint256 floor = balance * b[i] / 10_000;
            if (i == 0) assertLt(got[0] - floor, n, "the first took more than the remainder");
            else assertEq(got[i], floor, "not the floor");
            sum += got[i];
        }
        assertEq(sum, balance, "payouts do not sum to the balance");
        assertEq(shares.balanceOf(address(c), 1), 0, "shares stayed");
    }

    // ── the whole life on the real hook ──────────────────────────────────────────────────────

    /// @notice Open with the split as curator, deposit, earn (swap fees lift the pool above holding), crystallise, vest
    ///         past the period, then one `checkpointAndRelease` pays the five recipients the exact vested fee by basis
    ///         points, and each turns its shares into tokens with the hook's own withdraw.
    function test_endToEnd_feeVestsAndIsPaidToFiveRecipients() public {
        _deposit(alice, 1e21);
        split.checkpointAndRelease(key); // the high-water mark: the first checkpoint pays nothing
        uint256 hwm = lens.state(hook, id).hwm;
        assertGt(hwm, 0, "no high-water mark");
        _churn(20, 1e19); // swap fees, collected into the pool by the next checkpoint

        split.checkpointAndRelease(key); // the fee is minted to the hook, unvested; nothing to pay yet
        Access0x1V4Hook.State memory s = lens.state(hook, id);
        assertGt(s.hwm, hwm, "the pool did not rise above its mark");
        uint256 fee = s.unvested;
        assertGt(fee, 0, "no fee minted");
        assertEq(hook.balanceOf(address(split), sid), 0, "the split holds shares before any vested");
        assertEq(_balances()[0], 0, "paid before vesting");

        vm.warp(block.timestamp + 7 days + 1);
        vm.prank(stranger);
        (, uint256[] memory got) = split.checkpointAndRelease(key);
        assertEq(lens.state(hook, id).unvested, 0, "not fully vested");
        assertEq(hook.balanceOf(address(split), sid), 0, "the split kept shares");

        uint256 sum;
        uint256 paid;
        for (uint256 i = 1; i < 5; i++) {
            assertEq(got[i], fee * bps[i] / 10_000, "a recipient was paid other than its share");
            paid += got[i];
        }
        assertEq(got[0], fee - paid, "the first recipient's share is not the rest");
        for (uint256 i; i < 5; i++) {
            assertEq(hook.balanceOf(who[i], sid), got[i], "balance is not the payout");
            sum += got[i];
        }
        assertEq(sum, fee, "the payouts are not the fee");

        // Each recipient sells its shares for tokens.
        for (uint256 i; i < 5; i++) {
            vm.prank(who[i]);
            (uint256 a0, uint256 a1) = hook.withdraw(key, got[i], 0, 0, who[i]);
            assertGt(a0 + a1, 0, "a recipient got no tokens");
            assertEq(MockERC20(Currency.unwrap(currency0)).balanceOf(who[i]), a0, "token0 went elsewhere");
            assertEq(MockERC20(Currency.unwrap(currency1)).balanceOf(who[i]), a1, "token1 went elsewhere");
            assertEq(hook.balanceOf(who[i], sid), 0);
        }
    }

    /// @notice Half vests and is paid; the rest vests later and is paid; the two payouts are the whole fee.
    function test_endToEnd_partialVestingIsPaidAsItVests() public {
        _deposit(alice, 1e21);
        split.checkpointAndRelease(key);
        _churn(20, 1e19);
        split.checkpointAndRelease(key);
        uint256 fee = lens.state(hook, id).unvested;
        vm.warp(block.timestamp + 3.5 days);
        split.checkpointAndRelease(key);
        uint256 first = hook.balanceOf(who[0], sid);
        assertGt(first, 0, "nothing paid at half");
        assertGt(lens.state(hook, id).unvested, 0, "all vested at half");
        vm.warp(block.timestamp + 3.5 days);
        split.checkpointAndRelease(key);
        uint256 sum;
        uint256[] memory b = _balances();
        for (uint256 i; i < 5; i++) {
            sum += b[i];
        }
        assertEq(sum, fee, "the two payouts are not the fee");
    }

    /// @notice The gain reverses before anything vests: the unvested fee is burned back to the providers, and the
    ///         split has nothing to release.
    function test_endToEnd_clawbackBurnsAndNothingIsReleased() public {
        _deposit(alice, 1e21);
        split.checkpointAndRelease(key);
        _churn(20, 1e19);
        split.checkpointAndRelease(key);
        Access0x1V4Hook.State memory s = lens.state(hook, id);
        assertGt(s.unvested, 0, "no fee minted");
        uint256 supply = hook.totalSupply(sid);

        // Chainlink's price runs away and the pool is worth less than holding: the gain is gone.
        ref.setTick(-3000);
        assertLt(lens.ratio(hook, id), s.clawLevel, "the gain did not go away");
        vm.recordLogs();
        (, uint256[] memory got) = split.checkpointAndRelease(key);
        assertLt(lens.state(hook, id).unvested, s.unvested, "nothing clawed back");
        assertLt(hook.totalSupply(sid), supply, "clawed shares were not burned");
        assertEq(got[0], 0, "something was released");
        assertEq(hook.balanceOf(address(split), sid), 0);
        uint256[] memory b = _balances();
        for (uint256 i; i < 5; i++) {
            assertEq(b[i], 0, "a recipient was paid");
        }
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; i++) {
            assertTrue(logs[i].topics[0] != CuratorSplit.Released.selector, "Released emitted");
        }
    }
}
