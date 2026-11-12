// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {HookTestBase} from "test/utils/HookTestBase.sol";
import {SettableCredential} from "test/utils/SettableCredential.sol";
import {FakeWorldID} from "test/utils/FakeWorldID.sol";
import {WorldHumanRegistry} from "src/WorldHumanRegistry.sol";
import {IReferencePrice} from "src/interfaces/IReferencePrice.sol";
import {MockReference} from "test/utils/MockReference.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {CustomRevert} from "@uniswap/v4-core/src/libraries/CustomRevert.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {
    RecordingPlugin,
    RevertingPlugin,
    BurnerPlugin,
    BombPlugin,
    ThiefPlugin,
    ReentrantPlugin,
    RecursivePlugin,
    DeltaPlugin,
    UnlockComposer
} from "test/utils/Plugins.sol";
import {console} from "forge-std/console.sol";
import {Vm, VmSafe} from "forge-std/Vm.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {Access0x1Plugins} from "src/Access0x1Plugins.sol";
import {IAccess0x1Plugin} from "src/IAccess0x1Plugin.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {IERC6909, IERC6909Metadata, IERC6909TokenSupply} from "@openzeppelin/contracts/interfaces/IERC6909.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1Limits} from "src/Access0x1Limits.sol";
import {ProviderPoints} from "src/examples/ProviderPoints.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";
import {Access0x1Intents} from "src/Access0x1Intents.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {CuratorMath} from "src/CuratorMath.sol";
import {StrategyRegistry} from "src/StrategyRegistry.sol";
import {VolatilityStrategy} from "src/VolatilityStrategy.sol";
import {PoolId as PId} from "@uniswap/v4-core/src/types/PoolId.sol";

// ── test doubles ─────────────────────────────────────────────────────────────────────────────

contract RevertingStrategy {
    function range(PId, int24, int24, uint24, int24) external pure returns (uint24, int24) {
        revert("no");
    }
}

contract GasBurningStrategy {
    function range(PId, int24, int24, uint24, int24) external pure returns (uint24, int24) {
        uint256 i;
        while (true) {
            i++;
        }
        return (0, 0);
    }
}

contract GarbageStrategy {
    /// @dev A width far past uint24 and a short answer, by turns.
    fallback() external {
        assembly {
            mstore(0, not(0))
            return(0, 32)
        }
    }
}

contract HugeStrategy {
    function range(PId, int24, int24, uint24, int24) external pure returns (uint24, int24) {
        return (type(uint24).max, type(int24).max);
    }
}

/// @dev Answers with 150,000 bytes: the most its gas cap can pay for, so the caller would pay to copy them.
contract BlobStrategy {
    fallback() external {
        assembly {
            return(0, 150000)
        }
    }
}

/// @dev A credential registry that answers 32 bytes that are not a clean bool.
contract OddCredential {
    fallback() external {
        assembly {
            mstore(0, 2)
            return(0, 32)
        }
    }
}

/// @dev A one-owner smart wallet: ERC-1271 signatures by its owner key.
contract MockSafe {
    address public immutable owner;

    constructor(address owner_) {
        owner = owner_;
    }

    function isValidSignature(bytes32 hash, bytes calldata sig) external view returns (bytes4) {
        return ECDSA.recover(hash, sig) == owner ? bytes4(0x1626ba7e) : bytes4(0xffffffff);
    }
}

/// @notice Access0x1V4Hook end to end on the official PoolManager: permissions, LP shares, the rule re-centre, signed
///         intents, the performance fee, capacity, close-only, the credential gate, migration and native ETH.
contract Access0x1V4HookTest is HookTestBase {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    uint160 internal constant FLAGS = 0x28C8;
    uint256 internal constant SHARES = 1e18;
    uint256 internal constant FUNDS = 1e30;

    Access0x1V4Hook internal hook;
    Access0x1V4Lens internal lens;
    MockReference internal ref;
    VolatilityStrategy internal strategy;
    PoolKey internal key;
    PoolId internal id;

    address internal curator;
    uint256 internal curatorKey;
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    function setUp() public {
        _deployV4();
        (curator, curatorKey) = makeAddrAndKey("curator");
        ref = new MockReference();
        _place(_initcode(), _flagAddress(FLAGS | (uint160(1) << 20)));
        hook = Access0x1V4Hook(payable(_flagAddress(FLAGS | (uint160(1) << 20))));
        lens = new Access0x1V4Lens();
        strategy = new VolatilityStrategy(600, 2);

        key = _key(FEE);
        id = key.toId();
        _open(key, _rules(curator), _bounds(address(strategy), address(0)));
        _fund(alice);
        _fund(bob);
    }

    // ── helpers ──────────────────────────────────────────────────────────────────────────────

    function _initcode() internal view returns (bytes memory) {
        return abi.encodePacked(type(Access0x1V4Hook).creationCode, abi.encode(manager, ref));
    }

    function _key(uint24 fee) internal view returns (PoolKey memory) {
        return PoolKey({
            currency0: currency0,
            currency1: currency1,
            fee: fee,
            tickSpacing: TICK_SPACING,
            hooks: IHooks(address(hook))
        });
    }

    function _rules(address who) internal pure returns (Access0x1V4Hook.Rules memory r) {
        r.curator = who;
        r.minMove = 60;
        r.feeBps = 1000;
        r.vestPeriod = 7 days;
        r.capStart = 1e36;
        r.capMax = 1e36;
    }

    function _bounds(address strat, address registry) internal pure returns (Access0x1Compass.Bounds memory b) {
        b.strategy = strat;
        b.registry = registry;
        b.wMin = 600;
        b.wMax = 6000;
        b.oMax = 300;
        b.maxAge = 1 hours;
    }

    function _open(PoolKey memory k, Access0x1V4Hook.Rules memory r, Access0x1Compass.Bounds memory b) internal {
        vm.prank(r.curator);
        hook.openPool(k, r, b);
    }

    function _token(Currency c) internal pure returns (MockERC20) {
        return MockERC20(Currency.unwrap(c));
    }

    function _fund(address who) internal {
        _token(currency0).mint(who, FUNDS);
        _token(currency1).mint(who, FUNDS);
        vm.startPrank(who);
        _token(currency0).approve(address(hook), type(uint256).max);
        _token(currency1).approve(address(hook), type(uint256).max);
        vm.stopPrank();
    }

    function _deposit(PoolKey memory k, address who, uint256 shares) internal returns (uint256 a0, uint256 a1) {
        vm.prank(who);
        (a0, a1) = hook.deposit(k, shares, type(uint256).max, type(uint256).max);
    }

    function _withdraw(PoolKey memory k, address who, uint256 shares) internal returns (uint256 a0, uint256 a1) {
        vm.prank(who);
        (a0, a1) = hook.withdraw(k, shares, 0, 0, who);
    }

    function _sid(PoolKey memory k) internal pure returns (uint256) {
        return uint256(PoolId.unwrap(k.toId()));
    }

    function _state() internal view returns (Access0x1V4Hook.State memory) {
        return lens.state(hook, id);
    }

    function _nextBlock() internal {
        vm.roll(block.number + 1);
        vm.warp(block.timestamp + 12);
    }

    function _sign(uint256 pk, PoolId pid, int24 lower, int24 upper, uint256 nonce, uint256 deadline)
        internal
        view
        returns (bytes memory)
    {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, lens.digest(hook, pid, lower, upper, nonce, deadline));
        return abi.encodePacked(r, s, v);
    }

    function _wrapped(bytes4 callback, bytes memory reason) internal view returns (bytes memory) {
        return abi.encodeWithSelector(
            CustomRevert.WrappedError.selector,
            address(hook),
            callback,
            reason,
            abi.encodeWithSelector(Hooks.HookCallFailed.selector)
        );
    }

    /// @dev Round trips that leave the price where it was and the range's fees behind.
    function _churn(uint256 n, uint256 amount) internal {
        for (uint256 i; i < n; i++) {
            _swap(key, true, amount);
            _swap(key, false, amount);
        }
    }

    /// @dev The four pools' ids in increasing order, as the record takes them.
    function _increasing(PoolKey[4] memory ks) internal pure returns (PoolId[] memory ids) {
        ids = new PoolId[](4);
        for (uint256 i; i < 4; i++) {
            ids[i] = ks[i].toId();
        }
        for (uint256 i = 1; i < 4; i++) {
            for (uint256 j = i; j > 0 && PoolId.unwrap(ids[j - 1]) > PoolId.unwrap(ids[j]); j--) {
                (ids[j - 1], ids[j]) = (ids[j], ids[j - 1]);
            }
        }
    }

    // ── permissions ↔ address ────────────────────────────────────────────────────────────────

    function test_permissions_matchAddress() public view {
        assertEq(
            FLAGS,
            Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_SWAP_FLAG
                | Hooks.AFTER_SWAP_FLAG | Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG
        );
        assertEq(uint160(address(hook)) & Hooks.ALL_HOOK_MASK, FLAGS, "address bits");
        assertEq(_maskOf(hook.getHookPermissions()), FLAGS, "declared mask");
    }

    /// @dev Sabotage of the test above: the same code at an address with any other mask does not deploy.
    function test_sabotage_wrongMasksDoNotDeploy() public {
        uint160[7] memory wrong = [
            FLAGS & ~Hooks.BEFORE_SWAP_FLAG,
            FLAGS & ~Hooks.BEFORE_ADD_LIQUIDITY_FLAG,
            FLAGS & ~Hooks.BEFORE_INITIALIZE_FLAG,
            FLAGS & ~Hooks.AFTER_SWAP_FLAG, // 0x2888, the earlier CoW address: no afterSwap, no limit order would ever fill
            FLAGS | Hooks.AFTER_SWAP_RETURNS_DELTA_FLAG, // a delta the hook never returns
            FLAGS & ~Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG, // 0x28C0, the earlier routed address: no waiting order would ever match
            0x2848 // after-swap moved to before-swap-returns-delta: the CoW mask with the wrong bit
        ];
        for (uint256 i; i < wrong.length; i++) {
            (bool ok, bytes memory ret) = _tryPlace(_initcode(), _flagAddress(wrong[i] | (uint160(0x70 + i) << 20)));
            assertFalse(ok, "deployed at a wrong mask");
            assertEq(bytes4(ret), Hooks.HookAddressNotValid.selector, "refused, but not for the address");
        }
    }

    /// @notice Arrakis's UniV4 module refuses a hook with after-add, before-remove or after-remove; none is declared, and
    ///         no remove callback means nothing the hook does can stand between an LP and an exit.
    function test_noRemoveOrAfterAddCallbacks() public view {
        Hooks.Permissions memory p = hook.getHookPermissions();
        assertFalse(p.beforeRemoveLiquidity || p.afterRemoveLiquidity || p.afterAddLiquidity, "Arrakis refuses these");
        assertFalse(p.afterSwapReturnDelta, "no return delta from afterSwap");
        assertTrue(p.beforeSwapReturnDelta, "CoW pools return a delta from beforeSwap; routed pools never do"); 
        assertFalse(p.afterAddLiquidityReturnDelta || p.afterRemoveLiquidityReturnDelta, "no return delta");
        assertFalse(p.afterInitialize || p.beforeDonate || p.afterDonate);
        assertTrue(p.afterSwap, "routed pools fill their limit orders in afterSwap");
    }

    /// @notice The six undeclared callbacks answer nothing: the hook has no function for them, its fallback hands them
    ///         to the routed library, and the library refuses a call it does not know, even from the PoolManager.
    function test_undeclaredCallbacksDoNotExist() public {
        bytes4[6] memory missing = [
            IHooks.afterInitialize.selector,
            IHooks.afterAddLiquidity.selector,
            IHooks.beforeRemoveLiquidity.selector,
            IHooks.afterRemoveLiquidity.selector,
            IHooks.beforeDonate.selector,
            IHooks.afterDonate.selector
        ];
        for (uint256 i; i < missing.length; i++) {
            vm.prank(address(manager));
            (bool ok, bytes memory ret) = address(hook).call(abi.encodeWithSelector(missing[i]));
            assertFalse(ok, "undeclared callback answered");
            assertEq(bytes4(ret), Access0x1Limits.UnknownCall.selector, "refused, but not as an unknown call");
        }
    }

    function test_callbacksOnlyFromPoolManager() public {
        vm.expectRevert(Access0x1V4Hook.NotPoolManager.selector);
        hook.beforeInitialize(address(hook), key, 0);
    }

    // ── opening a pool ───────────────────────────────────────────────────────────────────────

    function test_onlyTheHookInitializes() public {
        PoolKey memory k = _key(500);
        vm.expectRevert(
            _wrapped(IHooks.beforeInitialize.selector, abi.encodeWithSelector(Access0x1V4Hook.NotInitializer.selector))
        );
        manager.initialize(k, TickMath.getSqrtPriceAtTick(0));
    }

    function test_openPool_refusesOthersAndBadRules() public {
        PoolKey memory k = _key(500);
        Access0x1Compass.Bounds memory b = _bounds(address(strategy), address(0));
        Access0x1V4Hook.Rules memory r = _rules(curator);

        vm.prank(bob);
        vm.expectRevert(Access0x1V4Hook.NotCurator.selector);
        hook.openPool(k, r, b);

        r.feeBps = 2001;
        vm.prank(curator);
        vm.expectRevert(Access0x1V4Hook.BadRules.selector);
        hook.openPool(k, r, b);

        r = _rules(curator);
        b.oMax = b.wMin; // the range could leave the centre
        vm.prank(curator);
        vm.expectRevert(Access0x1Compass.BadBounds.selector);
        hook.openPool(k, r, b);

        b = _bounds(address(strategy), address(0));
        b.wMin = 610; // off the tick grid
        vm.prank(curator);
        vm.expectRevert(Access0x1Compass.BadBounds.selector);
        hook.openPool(k, r, b);

        k.fee = LPFeeLibrary.DYNAMIC_FEE_FLAG;
        vm.prank(curator);
        vm.expectRevert(Access0x1V4Hook.DynamicFeeNotSupported.selector);
        hook.openPool(k, r, _bounds(address(strategy), address(0)));
    }

    function test_openPool_placesFirstRangeAroundCentre() public view {
        Access0x1V4Hook.State memory s = _state();
        // width 600 + 2 * vol 0 = 600 ticks each side, on the grid, around tick 0.
        assertEq(s.lower, -600);
        assertEq(s.upper, 660);
        assertEq(lens.rules(hook, id).curator, curator, "lens reads the curator");
        assertEq(lens.rules(hook, id).curator, curator);
    }

    // ── deposits and withdrawals ─────────────────────────────────────────────────────────────

    function test_firstDepositLocksMinShares() public {
        vm.expectRevert(Access0x1V4Hook.TooFewShares.selector);
        _deposit(key, alice, 1000);
        _deposit(key, alice, SHARES);
        assertEq(hook.balanceOf(address(0xdead), _sid(key)), 1000, "locked shares");
        assertEq(hook.balanceOf(alice, _sid(key)), SHARES - 1000);
        assertEq(lens.liquidity(hook, id), SHARES, "first deposit sets one share = one unit of liquidity");
    }

    function test_depositWithdraw_roundTripNeverPaysMore() public {
        _deposit(key, alice, SHARES);
        (uint256 p0, uint256 p1) = _deposit(key, bob, SHARES);
        (uint256 o0, uint256 o1) = _withdraw(key, bob, SHARES);
        assertLe(o0, p0, "got back more token0 than paid");
        assertLe(o1, p1, "got back more token1 than paid");
        assertApproxEqAbs(o0, p0, 2, "lost more than rounding");
        assertApproxEqAbs(o1, p1, 2, "lost more than rounding");
        assertEq(hook.balanceOf(bob, _sid(key)), 0);
    }

    function testFuzz_depositWithdraw(uint256 first, uint256 second) public {
        first = bound(first, 1001, 1e24);
        second = bound(second, 1, 1e24);
        _deposit(key, alice, first);
        (uint256 p0, uint256 p1) = _deposit(key, bob, second);
        (uint256 o0, uint256 o1) = _withdraw(key, bob, second);
        assertLe(o0, p0, "token0 out > in");
        assertLe(o1, p1, "token1 out > in");
    }

    /// @notice Bunni's loss: many tiny withdrawals must not take out more than one withdrawal of the same shares.
    function testFuzz_manyTinyWithdrawalsNoBetterThanOne(uint256 shares, uint8 parts) public {
        shares = bound(shares, 1e6, 1e22);
        parts = uint8(bound(parts, 2, 40));
        _deposit(key, alice, 1e20);
        _deposit(key, bob, shares);
        _churn(3, 1e17);

        uint256 snap = vm.snapshotState();
        (uint256 one0, uint256 one1) = _withdraw(key, bob, shares);
        vm.revertToState(snap);

        uint256 sum0;
        uint256 sum1;
        uint256 left = shares;
        for (uint256 i; i < parts; i++) {
            uint256 part = i == parts - 1 ? left : shares / parts;
            left -= part;
            (uint256 a0, uint256 a1) = _withdraw(key, bob, part);
            sum0 += a0;
            sum1 += a1;
        }
        assertLe(sum0, one0, "split withdrawal took more token0");
        assertLe(sum1, one1, "split withdrawal took more token1");
    }

    function test_withdrawSlippageAndOthersShares() public {
        _deposit(key, alice, SHARES);
        vm.prank(bob);
        vm.expectRevert(); // ERC6909InsufficientBalance
        hook.withdraw(key, 1, 0, 0, bob);
        vm.prank(alice);
        vm.expectRevert(Access0x1V4Hook.Slippage.selector);
        hook.withdraw(key, SHARES / 2, type(uint256).max, 0, alice);
    }

    function test_depositSlippage() public {
        _deposit(key, alice, SHARES);
        vm.prank(bob);
        vm.expectRevert(Access0x1V4Hook.Slippage.selector);
        hook.deposit(key, SHARES, 1, 1);
    }

    function test_unknownPoolRefused() public {
        PoolKey memory k = _key(500);
        vm.prank(alice);
        vm.expectRevert(Access0x1V4Hook.UnknownPool.selector);
        hook.deposit(k, SHARES, type(uint256).max, type(uint256).max);
    }

    // ── the rule re-centre ───────────────────────────────────────────────────────────────────

    /// @notice A swap never moves the range, however far it pushes the pool: only Chainlink does.
    function test_swapsNeverMoveTheRange() public {
        _deposit(key, alice, 1e21);
        // Outside full-range depth, so the push lands at a real tick past the hook's range.
        (int24 lo, int24 hi) = CuratorMath.usableTicks(TICK_SPACING);
        liquidityRouter.modifyLiquidity(
            key, ModifyLiquidityParams({tickLower: lo, tickUpper: hi, liquidityDelta: 1e20, salt: 0}), ""
        );
        Access0x1V4Hook.State memory before = _state();
        for (uint256 i; i < 5; i++) {
            _nextBlock();
            _swap(key, true, 5e19); // a large push down, block after block
        }
        (, int24 pushed,,) = manager.getSlot0(id);
        assertLt(pushed, -600, "the push left the range");
        Access0x1V4Hook.State memory s = _state();
        assertEq(s.lower, before.lower, "a swap moved the range");
        assertEq(s.upper, before.upper, "a swap moved the range");
        assertEq(s.moves, 0, "a swap moved the range");
    }

    /// @notice When Chainlink moves, the next block's first swap re-centres the range on it, whatever the pool says.
    function test_rangeFollowsChainlink() public {
        _deposit(key, alice, 1e21);
        ref.setTick(-1500);
        _nextBlock();
        _swap(key, false, 1); // a tiny swap the other way: the pool's price is not what moves the range
        Access0x1V4Hook.State memory s = _state();
        assertEq(lens.priceTick(hook, id), -1500);
        assertLe(s.lower, -1500, "the range is not around Chainlink's price");
        assertGt(s.upper, -1500, "the range is not around Chainlink's price");
        assertEq(s.moves, 1);
    }

    function test_recentreAtMostOncePerBlock() public {
        _deposit(key, alice, 1e21);
        ref.setTick(-1500);
        _nextBlock();
        _swap(key, false, 1);
        ref.setTick(1500);
        _swap(key, true, 3e19);
        _swap(key, false, 3e19);
        assertEq(_state().moves, 1, "more than one move in a block");
        assertEq(_state().lastMoved, block.number);
    }

    function test_smallChainlinkMoveDoesNotMove() public {
        _deposit(key, alice, 1e21);
        ref.setTick(30); // less than minMove (60)
        _nextBlock();
        _swap(key, true, 1e15);
        assertEq(_state().moves, 0, "moved for less than minMove");
    }

    /// @notice A strategy that reverts, burns all its gas, answers garbage or out of range never stops a swap.
    function test_hostileStrategiesNeverBlockSwaps() public {
        address[4] memory bad = [
            address(new RevertingStrategy()),
            address(new GasBurningStrategy()),
            address(new GarbageStrategy()),
            address(new HugeStrategy())
        ];
        for (uint256 i; i < bad.length; i++) {
            PoolKey memory k = _key(uint24(100 + i));
            _open(k, _rules(curator), _bounds(bad[i], address(0)));
            vm.prank(alice);
            hook.deposit(k, 1e21, type(uint256).max, type(uint256).max);
            for (uint256 b; b < 3; b++) {
                _nextBlock();
                _swap(k, b % 2 == 0, 1e19);
            }
            Access0x1V4Hook.State memory s = lens.state(hook, k.toId());
            int24 c = lens.priceTick(hook, k.toId());
            assertLe(s.lower, c, "range left the centre");
            assertGt(s.upper, c, "range left the centre");
        }
        // The huge answer is clamped to the bounds: width wMax, offset oMax.
        PoolKey memory huge = _key(103);
        Access0x1V4Hook.State memory h = lens.state(hook, huge.toId());
        assertLe(int256(h.upper) - h.lower, 2 * 6000 + TICK_SPACING, "clamp failed");
    }

    /// @notice A strategy that answers with a huge blob is ignored, and the swap that asks it pays no more than the swap
    ///         that asks one burning its whole gas cap: the hook copies only an answer of exactly the expected size.
    function test_blobStrategyCostsTheSwapNothing() public {
        uint256[2] memory used;
        address[2] memory s = [address(new GasBurningStrategy()), address(new BlobStrategy())];
        for (uint256 i; i < 2; i++) {
            PoolKey memory k = _key(uint24(200 + i));
            _open(k, _rules(curator), _bounds(s[i], address(0)));
            vm.prank(alice);
            hook.deposit(k, 1e21, type(uint256).max, type(uint256).max);
            _nextBlock();
            uint256 g = gasleft();
            _swap(k, true, 1e15);
            used[i] = g - gasleft();
        }
        assertLe(used[1], used[0], "the blob's copy was paid by the swapper");
    }

    /// @notice A credential registry that answers 32 bytes that are not 0 or 1 counts as "no credential": the deposit
    ///         is refused with NotCredentialed, not a decoding revert.
    function test_oddCredentialAnswerIsNo() public {
        PoolKey memory k = _key(501);
        Access0x1V4Hook.Rules memory r = _rules(curator);
        r.credential = address(new OddCredential());
        r.credentialId = keccak256("LP");
        _open(k, r, _bounds(address(strategy), address(0)));
        vm.prank(alice);
        vm.expectRevert(Access0x1V4Hook.NotCredentialed.selector);
        hook.deposit(k, 1e21, type(uint256).max, type(uint256).max);
    }

    /// @notice A strategy whose code changes after the pool opened is ignored: the pool keeps its last good answer.
    function test_strategyCodeChangeIgnored() public {
        _deposit(key, alice, 1e21);
        vm.etch(address(strategy), address(new HugeStrategy()).code);
        ref.setTick(-1500);
        _nextBlock();
        _swap(key, false, 1);
        Access0x1V4Hook.State memory s = _state();
        assertLe(int256(s.upper) - s.lower, 2 * 600 + TICK_SPACING, "the changed code was obeyed");
    }

    function test_recentreOnlyBySelf() public {
        vm.expectRevert(Access0x1V4Hook.NotSelf.selector);
        hook.recentre(key);
    }

    // ── the Chainlink price ──────────────────────────────────────────────────────────────────

    function test_hookNeedsAPriceSource() public {
        vm.expectRevert(Access0x1V4Hook.NoPrice.selector);
        new Access0x1V4Hook(manager, IReferencePrice(address(0)));
    }

    /// @notice A pool opens at Chainlink's price, never at one the curator picks.
    function test_poolOpensAtChainlinkPrice() public {
        PoolKey memory k = _key(500);
        ref.setTick(2400);
        _open(k, _rules(curator), _bounds(address(strategy), address(0)));
        (, int24 tick,,) = manager.getSlot0(k.toId());
        assertEq(tick, 2400, "the pool did not open at Chainlink's price");
        assertEq(lens.priceTick(hook, k.toId()), 2400);
    }

    /// @notice With no live price, no pool opens.
    function test_noPoolOpensWithoutAPrice() public {
        vm.warp(1_800_000_000);
        PoolKey memory k = _key(500);
        ref.set(TickMath.getSqrtPriceAtTick(0), block.timestamp - 1 hours - 1);
        vm.prank(curator);
        vm.expectRevert(Access0x1Compass.NoPrice.selector);
        hook.openPool(k, _rules(curator), _bounds(address(strategy), address(0)));
    }

    /// @notice A stale, future, zero or reverting price is no price: swaps and exits go on, the range stays put, and
    ///         everything that values money (deposit, signed move, checkpoint) waits for a live price.
    function test_withoutAPriceSwapsAndExitsGoOnAndNothingIsValued() public {
        vm.warp(1_800_000_000);
        _deposit(key, alice, 1e21);
        uint160[3] memory ps = [TickMath.getSqrtPriceAtTick(-3000), TickMath.getSqrtPriceAtTick(-3000), uint160(0)];
        for (uint256 i; i < 3; i++) {
            uint256 snap = vm.snapshotState();
            _nextBlock();
            // stale by one second past maxAge; one second in the future; a zero price made now
            uint256[3] memory ats = [block.timestamp - 1 hours - 1, block.timestamp + 1, block.timestamp];
            ref.set(ps[i], ats[i]);
            _swap(key, true, 1e19);
            assertEq(_state().moves, 0, "moved without a live price");

            uint256 deadline = block.timestamp + 1 hours;
            bytes memory sig = _sign(curatorKey, id, -1200, 1260, 0, deadline);
            vm.expectRevert(Access0x1V4Hook.NoPrice.selector);
            hook.execute(key, -1200, 1260, deadline, sig);
            vm.prank(bob);
            vm.expectRevert(Access0x1V4Hook.NoPrice.selector);
            hook.deposit(key, 1e18, type(uint256).max, type(uint256).max);
            vm.expectRevert(Access0x1V4Hook.NoPrice.selector);
            hook.checkpoint(key);

            (uint256 o0, uint256 o1) = _withdraw(key, alice, hook.balanceOf(alice, _sid(key)));
            assertGt(o0 + o1, 0, "an exit waited for the price");
            assertEq(hook.balanceOf(alice, _sid(key)), 0);
            vm.revertToState(snap);
        }
        // A source that reverts is no price too.
        vm.etch(address(ref), address(new RevertingStrategy()).code);
        _nextBlock();
        _swap(key, true, 1e19);
        (uint256 a0, uint256 a1) = _withdraw(key, alice, hook.balanceOf(alice, _sid(key)));
        assertGt(a0 + a1, 0, "an exit waited for a broken source");
    }

    /// @notice A signed range is held to the bounds around Chainlink's price, not the pool's.
    function test_intentBoundsAreAroundChainlink() public {
        _deposit(key, alice, 1e21);
        ref.setTick(-1800);
        uint256 deadline = block.timestamp + 1 hours;
        // Around the pool's price (tick 0): out of bounds now.
        bytes memory sig = _sign(curatorKey, id, -600, 660, 0, deadline);
        vm.expectRevert(Access0x1V4Hook.OutOfBounds.selector);
        hook.execute(key, -600, 660, deadline, sig);
        // Around Chainlink's price: in bounds.
        hook.execute(key, -2400, -1200, deadline, _sign(curatorKey, id, -2400, -1200, 0, deadline));
        assertEq(_state().lower, -2400);
    }

    // ── signed intents ───────────────────────────────────────────────────────────────────────

    function test_intentMovesRangeInsideBounds() public {
        _deposit(key, alice, 1e21);
        uint256 deadline = block.timestamp + 1 hours;
        hook.execute(key, -1200, 1260, deadline, _sign(curatorKey, id, -1200, 1260, 0, deadline));
        Access0x1V4Hook.State memory s = _state();
        assertEq(s.lower, -1200);
        assertEq(s.upper, 1260);
        assertEq(s.intentMoves, 1);
        assertGt(lens.liquidity(hook, id), 0, "liquidity re-placed");
        assertEq(lens.nonce(hook, id), 1);
    }

    function test_intentRefusals() public {
        _deposit(key, alice, 1e21);
        uint256 deadline = block.timestamp + 1 hours;
        (, uint256 otherKey) = makeAddrAndKey("other");
        // Signatures are made first: vm.expectRevert applies to the next call, and signing calls lens.digest.
        bytes memory byOther = _sign(otherKey, id, -1200, 1260, 0, deadline);
        bytes memory expired = _sign(curatorKey, id, -1200, 1260, 0, block.timestamp - 1);
        bytes memory tooWide = _sign(curatorKey, id, -6600, 6660, 0, deadline);
        bytes memory beside = _sign(curatorKey, id, 60, 1260, 0, deadline);
        bytes memory good = _sign(curatorKey, id, -1200, 1260, 0, deadline);
        bytes memory second = _sign(curatorKey, id, -1800, 1860, 1, deadline);

        vm.expectRevert(Access0x1Intents.BadSignature.selector);
        hook.execute(key, -1200, 1260, deadline, byOther);
        vm.expectRevert(Access0x1Intents.IntentExpired.selector);
        hook.execute(key, -1200, 1260, block.timestamp - 1, expired);
        vm.expectRevert(Access0x1V4Hook.OutOfBounds.selector);
        hook.execute(key, -6600, 6660, deadline, tooWide);
        vm.expectRevert(Access0x1V4Hook.OutOfBounds.selector);
        hook.execute(key, 60, 1260, deadline, beside);

        hook.execute(key, -1200, 1260, deadline, good);
        vm.expectRevert(Access0x1Intents.BadSignature.selector); // replay: the nonce moved on
        hook.execute(key, -1200, 1260, deadline, good);
        vm.expectRevert(Access0x1V4Hook.AlreadyMovedThisBlock.selector);
        hook.execute(key, -1800, 1860, deadline, second);
    }

    /// @notice A signature for one chain does not run on another (the EIP-712 domain carries the chain id).
    function test_intentWrongChainRefused() public {
        _deposit(key, alice, 1e21);
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sig = _sign(curatorKey, id, -1200, 1260, 0, deadline);
        vm.chainId(1301);
        vm.expectRevert(Access0x1Intents.BadSignature.selector);
        hook.execute(key, -1200, 1260, deadline, sig);
    }

    function test_intentFromSafeCurator() public {
        (address owner, uint256 ownerKey) = makeAddrAndKey("safeOwner");
        MockSafe safe = new MockSafe(owner);
        PoolKey memory k = _key(500);
        _open(k, _rules(address(safe)), _bounds(address(strategy), address(0)));
        _deposit(k, alice, 1e21);
        uint256 deadline = block.timestamp + 1 hours;
        hook.execute(k, -1200, 1260, deadline, _sign(ownerKey, k.toId(), -1200, 1260, 0, deadline));
        assertEq(lens.state(hook, k.toId()).lower, -1200, "ERC-1271 curator's intent ran");
    }

    /// @notice A curator whose own address carries code (an EIP-7702 delegation, as on the public testnets, where the
    ///         well-known development keys are delegated) still signs with its own key: a signature that recovers to the
    ///         curator is accepted even when its delegate does not answer ERC-1271.
    function test_intentFromDelegatedCurator() public {
        _deposit(key, alice, 1e21);
        vm.etch(curator, abi.encodePacked(hex"ef0100", address(new RevertingStrategy())));
        uint256 deadline = block.timestamp + 1 hours;
        hook.execute(key, -1200, 1260, deadline, _sign(curatorKey, id, -1200, 1260, 0, deadline));
        assertEq(_state().lower, -1200, "delegated curator's own signature refused");
    }

    // ── performance fee, vesting, capacity ───────────────────────────────────────────────────

    function test_noFeeWithoutGain() public {
        _deposit(key, alice, 1e21);
        hook.checkpoint(key);
        hook.checkpoint(key);
        assertEq(_state().unvested, 0, "fee with no gain");
        assertEq(hook.balanceOf(curator, _sid(key)), 0);
    }

    function test_feeOnGainVestsToCurator() public {
        _deposit(key, alice, 1e21);
        hook.checkpoint(key); // sets the high-water mark
        uint256 hwm = _state().hwm;
        _churn(20, 1e19);
        hook.checkpoint(key);
        Access0x1V4Hook.State memory s = _state();
        assertGt(s.fees0 + s.fees1, 0, "no fees earned");
        assertGt(s.hwm, hwm, "the mark did not rise");
        assertGt(s.unvested, 0, "no fee minted");
        assertEq(s.vestFrom, block.timestamp, "the lens misreads when the fee began vesting");
        assertEq(s.vestUntil, block.timestamp + 7 days, "the lens misreads when the fee finishes vesting");
        assertEq(hook.balanceOf(address(hook), _sid(key)), s.unvested, "unvested shares held by the hook");

        vm.warp(block.timestamp + 7 days);
        hook.checkpoint(key);
        assertEq(_state().unvested, 0, "not fully vested");
        assertEq(hook.balanceOf(curator, _sid(key)), s.unvested, "curator did not get the vested fee");
    }

    /// @notice In a live pool: a fee is earned, half of it vests, then the price runs away and the gain is lost. The
    ///         unvested half is burned back to the LPs; what already vested stays the curator's.
    function test_clawbackInLivePoolKeepsVested() public {
        _deposit(key, alice, 1e21);
        hook.checkpoint(key);
        _churn(20, 1e19);
        hook.checkpoint(key);
        uint256 fee = _state().unvested;
        uint256 level = _state().clawLevel;
        assertGt(fee, 0, "no fee minted");

        vm.warp(block.timestamp + 3.5 days);
        hook.checkpoint(key);
        uint256 vested = hook.balanceOf(curator, _sid(key));
        uint256 unvested = _state().unvested;
        assertGt(vested, 0, "nothing vested");
        assertGt(unvested, 0, "everything vested");

        // Chainlink's price runs away, and the pool follows it: the range is all token0 now and worth less than
        // holding, so the gain is gone.
        ref.setTick(-3000);
        assertLt(lens.ratio(hook, id), level, "the gain did not go away");

        uint256 supply = hook.totalSupply(_sid(key));
        hook.checkpoint(key);
        assertLt(_state().unvested, unvested, "nothing clawed back");
        assertEq(hook.balanceOf(curator, _sid(key)), vested, "vested shares were touched");
        assertLt(hook.totalSupply(_sid(key)), supply, "clawed shares were not burned");
    }

    function test_capacityGrowsOnlyWithFees() public {
        PoolKey memory k = _key(500);
        Access0x1V4Hook.Rules memory r = _rules(curator);
        r.capStart = 1e17;
        r.capMax = 1e30;
        _open(k, r, _bounds(address(strategy), address(0)));
        vm.prank(alice);
        vm.expectRevert(); // CapacityReached(value, cap)
        hook.deposit(k, 1e21, type(uint256).max, type(uint256).max);
        _deposit(k, alice, 1e18);
        (uint256 v, uint256 cap) = lens.valueAndCap(hook, k.toId());
        assertLe(v, cap);
        assertEq(cap, 1e17, "capacity grew without fees");
    }

    // ── close-only, registry, credential ─────────────────────────────────────────────────────

    function test_delistedStrategyClosesPoolButExitsStayOpen() public {
        address safe = makeAddr("registrySafe");
        StrategyRegistry registry = new StrategyRegistry(safe, new address[](0));
        vm.prank(safe);
        registry.queue(address(strategy), true);
        vm.expectRevert();
        registry.execute(address(strategy)); // TooEarly
        vm.warp(block.timestamp + 48 hours);
        registry.execute(address(strategy));

        PoolKey memory k = _key(500);
        _open(k, _rules(curator), _bounds(address(strategy), address(registry)));
        _deposit(k, alice, 1e21);

        vm.prank(safe);
        registry.queue(address(strategy), false);
        vm.warp(block.timestamp + 48 hours);
        registry.execute(address(strategy));

        assertTrue(lens.closeOnly(hook, k.toId()));
        vm.prank(bob);
        vm.expectRevert(Access0x1V4Hook.CloseOnly.selector);
        hook.deposit(k, 1e18, type(uint256).max, type(uint256).max);

        _nextBlock();
        _swap(k, true, 1e15); // the rule falls back to full range
        (int24 lo, int24 hi) = CuratorMath.usableTicks(TICK_SPACING);
        assertEq(lens.state(hook, k.toId()).lower, lo);
        assertEq(lens.state(hook, k.toId()).upper, hi);

        (uint256 o0, uint256 o1) = _withdraw(k, alice, hook.balanceOf(alice, _sid(k)));
        assertGt(o0 + o1, 0, "exit blocked in close-only");
    }

    function test_unlistedStrategyCannotOpen() public {
        StrategyRegistry registry = new StrategyRegistry(makeAddr("registrySafe"), new address[](0));
        vm.prank(curator);
        vm.expectRevert(Access0x1Compass.StrategyNotListed.selector);
        hook.openPool(_key(500), _rules(curator), _bounds(address(strategy), address(registry)));
    }

    /// @notice A registry with no Safe could never list or remove a strategy: it cannot be deployed.
    function test_registryRefusesZeroSafe() public {
        vm.expectRevert(StrategyRegistry.NotSafe.selector);
        new StrategyRegistry(address(0), new address[](0));
    }

    /// @notice A registry born with its list serves it from the first block: a pool opens on a listed strategy with no
    ///         48-hour wait, each listing is said by the same event a queued one is (replaying `Executed` rebuilds the
    ///         list), and removing one still waits 48 hours in public.
    function test_registry_bornWithItsList() public {
        address safe = makeAddr("listSafe");
        address other = makeAddr("otherStrategy");
        address[] memory list = new address[](2);
        (list[0], list[1]) = (address(strategy), other);
        vm.expectEmit(true, false, false, true);
        emit StrategyRegistry.Executed(address(strategy), true);
        vm.expectEmit(true, false, false, true);
        emit StrategyRegistry.Executed(other, true);
        StrategyRegistry registry = new StrategyRegistry(safe, list);
        assertTrue(registry.isListed(address(strategy)), "a strategy given at birth is not listed");
        assertTrue(registry.isListed(other), "the second strategy given at birth is not listed");
        assertFalse(registry.isListed(makeAddr("neverGiven")), "a strategy never given is listed");
        assertEq(registry.readyAt(address(strategy)), 0, "a listing at birth left a change queued");

        PoolKey memory k = _key(520);
        _open(k, _rules(curator), _bounds(address(strategy), address(registry)));
        _deposit(k, alice, 1e21);

        vm.prank(safe);
        registry.queue(address(strategy), false);
        uint256 ready = block.timestamp + 48 hours;
        vm.warp(ready - 1);
        vm.expectRevert(abi.encodeWithSelector(StrategyRegistry.TooEarly.selector, ready));
        registry.execute(address(strategy));
        assertFalse(lens.closeOnly(hook, k.toId()), "a removal took effect before 48 hours");
        vm.warp(ready);
        registry.execute(address(strategy));
        assertTrue(lens.closeOnly(hook, k.toId()), "a strategy listed at birth could not be removed");
    }

    /// @notice The zero address in the list at birth deploys nothing: no pool could ever run it.
    function test_registry_bornRefusesZero() public {
        address[] memory list = new address[](1);
        vm.expectRevert(StrategyRegistry.BadStrategy.selector);
        new StrategyRegistry(makeAddr("listSafe"), list);
    }

    function test_credentialGatesLpsNotSwaps() public {
        SettableCredential cred = new SettableCredential();
        PoolKey memory k = _key(500);
        Access0x1V4Hook.Rules memory r = _rules(curator);
        r.credential = address(cred);
        r.credentialId = keccak256("LP");
        _open(k, r, _bounds(address(strategy), address(0)));

        vm.prank(alice);
        vm.expectRevert(Access0x1V4Hook.NotCredentialed.selector);
        hook.deposit(k, 1e21, type(uint256).max, type(uint256).max);

        cred.set(alice, keccak256("LP"), true);
        _deposit(k, alice, 1e21);

        // Outside liquidity obeys the same gate.
        vm.expectRevert(
            _wrapped(
                IHooks.beforeAddLiquidity.selector, abi.encodeWithSelector(Access0x1V4Hook.NotCredentialed.selector)
            )
        );
        liquidityRouter.modifyLiquidity(
            k, ModifyLiquidityParams({tickLower: -600, tickUpper: 600, liquidityDelta: 1e18, salt: 0}), ""
        );

        _nextBlock();
        _swap(k, true, 1e15); // swappers are never gated
    }

    /// @notice A pool gated on World ID's Proof of Human: an LP with no proof is refused, an LP proven with an Orb
    ///         proof made for its own account deposits, and swappers are never asked.
    function test_worldHumanGatesLpsNotSwaps() public {
        FakeWorldID world = new FakeWorldID();
        WorldHumanRegistry humans = new WorldHumanRegistry(world, 7, "human");
        PoolKey memory k = _key(500);
        Access0x1V4Hook.Rules memory r = _rules(curator);
        r.credential = address(humans);
        r.credentialId = humans.HUMAN();
        _open(k, r, _bounds(address(strategy), address(0)));

        vm.prank(alice);
        vm.expectRevert(Access0x1V4Hook.NotCredentialed.selector);
        hook.deposit(k, 1e21, type(uint256).max, type(uint256).max);

        uint256[5] memory p = [uint256(1), 2, 3, 4, 5];
        uint64 exp = uint64(block.timestamp + 365 days);
        uint256 action = humans.actionOf(block.timestamp / humans.EPOCH());
        world.issue(42, action, 7, 9, humans.signalOf(alice), exp, 1, p);
        humans.prove(alice, 42, 9, exp, p);
        _deposit(k, alice, 1e21);

        _nextBlock();
        _swap(k, true, 1e15); // swappers are never gated
    }

    /// @notice The unlinkable owner: a person proves a FRESH account (the proof's signal binds it), a third party relays the proof,
    ///         and the fresh account deposits and exits. The person's main account is not admitted, and the only account the registry
    ///         ever names is the fresh one: the relaying transaction carries no address of the person's main account anywhere in its
    ///         logs. One person still gets one proven account a year, so the same person cannot also credential a second account.
    function test_freshOwnerIsAdmittedWithNoEdgeToTheMainAccount() public {
        FakeWorldID world = new FakeWorldID();
        WorldHumanRegistry humans = new WorldHumanRegistry(world, 7, "human");
        PoolKey memory k = _key(500);
        Access0x1V4Hook.Rules memory r = _rules(curator);
        r.credential = address(humans);
        r.credentialId = humans.HUMAN();
        _open(k, r, _bounds(address(strategy), address(0)));

        address main = alice; // the person's everyday account, never used here
        address fresh = makeAddr("fresh-one-time-owner");
        address relayer = makeAddr("relayer");
        _fund(fresh); // funded from nowhere the test can see: in practice a private withdrawal, never the main account
        uint256[5] memory p = [uint256(1), 2, 3, 4, 5];
        uint64 exp = uint64(block.timestamp + 365 days);
        uint256 action = humans.actionOf(block.timestamp / humans.EPOCH());
        world.issue(42, action, 7, 9, humans.signalOf(fresh), exp, 1, p);

        vm.recordLogs();
        vm.prank(relayer);
        humans.prove(fresh, 42, 9, exp, p);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i = 0; i < logs.length; i++) {
            for (uint256 j = 1; j < logs[i].topics.length; j++) {
                assertTrue(logs[i].topics[j] != bytes32(uint256(uint160(main))), "the main account appears in the relay's logs");
            }
        }

        vm.prank(main);
        vm.expectRevert(Access0x1V4Hook.NotCredentialed.selector);
        hook.deposit(k, 1e21, type(uint256).max, type(uint256).max);

        _deposit(k, fresh, 1e21);
        assertGt(hook.balanceOf(fresh, _sid(k)), 0, "the fresh account holds the shares");
        assertEq(hook.balanceOf(main, _sid(k)), 0, "the main account holds nothing");

        // The same person, the same year: no second account, whichever account it is for.
        world.issue(42, action, 7, 10, humans.signalOf(main), exp, 1, p);
        vm.expectRevert(WorldHumanRegistry.NullifierUsed.selector);
        humans.prove(main, 42, 10, exp, p);

        // The fresh account's exit is as open as anyone's.
        uint256 mine = hook.balanceOf(fresh, _sid(k));
        vm.prank(fresh);
        hook.withdraw(k, mine, 0, 0, fresh);
        assertEq(hook.balanceOf(fresh, _sid(k)), 0, "exit never blocked");
    }

    // ── migration ────────────────────────────────────────────────────────────────────────────

    function test_migrateMovesSharesInOneCall() public {
        PoolKey memory k = _key(500);
        _open(k, _rules(makeAddr("curator2")), _bounds(address(strategy), address(0)));
        _deposit(k, bob, 1e21);
        _deposit(key, alice, 1e21);

        uint256 mine = hook.balanceOf(alice, _sid(key));
        uint256 b0 = _token(currency0).balanceOf(alice);
        uint256 b1 = _token(currency1).balanceOf(alice);
        vm.prank(alice);
        uint256 out = hook.migrate(key, k, mine, 1);
        assertEq(hook.balanceOf(alice, _sid(key)), 0, "old shares left");
        assertEq(hook.balanceOf(alice, _sid(k)), out, "new shares");
        assertApproxEqRel(out, mine, 1e15, "lost value on the way");
        // Only rounding comes back to the wallet.
        assertLe(_token(currency0).balanceOf(alice) - b0, 1e16);
        assertLe(_token(currency1).balanceOf(alice) - b1, 1e16);
    }

    function test_migrateRefusesOtherPair() public {
        PoolKey memory k = _key(500);
        k.currency1 = Currency.wrap(address(0xbeef));
        vm.prank(alice);
        vm.expectRevert(Access0x1V4Hook.NotSamePair.selector);
        hook.migrate(key, k, 1, 1);
    }

    // ── native ETH ───────────────────────────────────────────────────────────────────────────

    function test_nativeDepositRefundsAndWithdraws() public {
        PoolKey memory k = PoolKey({
            currency0: Currency.wrap(address(0)),
            currency1: currency1,
            fee: FEE,
            tickSpacing: TICK_SPACING,
            hooks: IHooks(address(hook))
        });
        _open(k, _rules(curator), _bounds(address(strategy), address(0)));
        vm.deal(alice, 10 ether);
        vm.prank(alice);
        (uint256 a0,) = hook.deposit{value: 10 ether}(k, 1e20, type(uint256).max, type(uint256).max);
        assertEq(alice.balance, 10 ether - a0, "unused ETH not refunded");
        assertEq(address(hook).balance, 0, "ETH left in the hook");

        _nextBlock();
        _swapNative(k, true, -1e15, 1e15);

        (uint256 o0,) = _withdraw(k, alice, hook.balanceOf(alice, _sid(k)));
        assertGt(o0, 0);
        assertEq(address(hook).balance, 0);
    }

    // ── conservation ─────────────────────────────────────────────────────────────────────────

    /// @notice After swaps, moves and fees, the hook's claims on the PoolManager are exactly its idle tokens, and it
    ///         holds no loose tokens.
    function test_claimsMatchIdle() public {
        _deposit(key, alice, 1e21);
        _deposit(key, bob, 1e20);
        _churn(5, 1e19);
        _nextBlock();
        _swap(key, true, 3e19);
        _nextBlock();
        _swap(key, false, 1);
        hook.checkpoint(key);
        Access0x1V4Hook.State memory s = _state();
        assertEq(manager.balanceOf(address(hook), currency0.toId()), s.idle0, "claims0 != idle0");
        assertEq(manager.balanceOf(address(hook), currency1.toId()), s.idle1, "claims1 != idle1");
        assertEq(_token(currency0).balanceOf(address(hook)), 0);
        assertEq(_token(currency1).balanceOf(address(hook)), 0);
    }

    // ── must never happen (written test-first, from the outside, 2026-11-05) ────────────────────
    // Each test states something no caller may ever achieve. None was tuned to pass: a failure is a finding.

    /// @dev A grid-aligned range around the price, fuzzed wide on both sides (in, at and past the bounds).
    function _anyRange(int24 a, int24 b) internal pure returns (int24 lower, int24 upper) {
        lower = int24(bound(a, -200, 0)) * TICK_SPACING;
        upper = int24(bound(b, 0, 200)) * TICK_SPACING;
    }

    /// @notice A rebalance never changes how many shares any holder has: it moves the range, not the holders. This is
    ///         what lets a share be wrapped and carried across chains (it never rebases). The only new shares a
    ///         rebalance can make are the curator's performance fee on a gain (the move settles the fee first), minted
    ///         to the hook itself and held unvested, exactly as the vesting record says.
    /// @dev Written first as "the total never changes"; the fuzzer showed the fee settling inside the move
    ///      (29019760325400507 new shares after three round trips). The claim below is the true one.
    function testFuzz_rebalanceNeverChangesAHoldersBalance(int24 a, int24 b) public {
        _deposit(key, alice, 1e21);
        _deposit(key, bob, 3e20);
        _churn(3, 1e18);
        _nextBlock();
        uint256 sid = _sid(key);
        uint256 al = hook.balanceOf(alice, sid);
        uint256 bo = hook.balanceOf(bob, sid);
        uint256 cu = hook.balanceOf(curator, sid);
        uint256 hk = hook.balanceOf(address(hook), sid);
        uint256 total = hook.totalSupply(sid);
        uint256 unvested = _state().unvested;
        (int24 lower, int24 upper) = _anyRange(a, b);
        uint256 deadline = block.timestamp + 1 hours;
        try hook.execute(key, lower, upper, deadline, _sign(curatorKey, id, lower, upper, 0, deadline)) {} catch {}
        assertEq(hook.balanceOf(alice, sid), al, "alice's shares changed");
        assertEq(hook.balanceOf(bob, sid), bo, "bob's shares changed");
        assertEq(hook.balanceOf(curator, sid), cu, "the curator was paid outside the vesting");
        uint256 minted = hook.totalSupply(sid) - total;
        assertEq(hook.balanceOf(address(hook), sid) - hk, minted, "new shares went somewhere other than the hook");
        assertEq(_state().unvested - unvested, minted, "new shares are not the curator's unvested fee");
    }

    /// @notice With no gain to charge for, a rebalance makes no shares at all.
    function testFuzz_rebalanceWithoutGainMakesNoShares(int24 a, int24 b) public {
        _deposit(key, alice, 1e21);
        _nextBlock();
        uint256 sid = _sid(key);
        uint256 total = hook.totalSupply(sid);
        (int24 lower, int24 upper) = _anyRange(a, b);
        uint256 deadline = block.timestamp + 1 hours;
        try hook.execute(key, lower, upper, deadline, _sign(curatorKey, id, lower, upper, 0, deadline)) {} catch {}
        assertEq(hook.totalSupply(sid), total, "shares were made without a gain");
    }

    /// @notice A rogue curator, signing anything at all, never puts the range outside the pool's bounds.
    function testFuzz_rogueCuratorNeverLeavesTheBounds(int24 a, int24 b) public {
        _deposit(key, alice, 1e21);
        _nextBlock();
        (int24 lower, int24 upper) = _anyRange(a, b);
        uint256 deadline = block.timestamp + 1 hours;
        try hook.execute(key, lower, upper, deadline, _sign(curatorKey, id, lower, upper, 0, deadline)) {} catch {}
        Access0x1V4Hook.State memory s = _state();
        (,, int24 centre) = lens.price(hook, id);
        Access0x1Compass.Bounds memory bd = lens.bounds(hook, id);
        assertTrue(
            CuratorMath.inBounds(centre, s.lower, s.upper, TICK_SPACING, bd.wMin, bd.wMax, bd.oMax),
            "the range left the pool's bounds"
        );
    }

    /// @notice A rebalance never takes value from the LPs: valued at Chainlink's price, the pool holds what it held,
    ///         less at most rounding. Only ranges the bounds accept are drawn, and each one must really move: a move
    ///         that reverts is a failure here, never a silent pass.
    function testFuzz_rebalanceNeverTakesValue(uint24 w, int24 o) public {
        _deposit(key, alice, 1e21);
        _churn(3, 1e18);
        _nextBlock();
        (,, int24 centre) = lens.price(hook, id);
        Access0x1Compass.Bounds memory bd = lens.bounds(hook, id);
        int24 c = (centre / TICK_SPACING) * TICK_SPACING;
        int24 half = int24(int256(bound(w, bd.wMin / 60, bd.wMax / 60))) * TICK_SPACING;
        int24 off = int24(bound(o, -int24(bd.oMax / 60), int24(bd.oMax / 60))) * TICK_SPACING;
        int24 lower = c + off - half;
        int24 upper = c + off + half;
        vm.assume(lower <= centre && upper > centre);
        (uint256 before,) = lens.valueAndCap(hook, id);
        uint256 deadline = block.timestamp + 1 hours;
        hook.execute(key, lower, upper, deadline, _sign(curatorKey, id, lower, upper, 0, deadline));
        assertEq(_state().lower, lower, "the range did not move");
        (uint256 afterV,) = lens.valueAndCap(hook, id);
        assertGe(afterV + 4, before, "a rebalance took value from the LPs");
    }

    /// @notice One LP moving out never changes what another LP in the pool it moves into can take out.
    function test_migrateLeavesOtherLpsWhole() public {
        PoolKey memory k = _key(500);
        _open(k, _rules(makeAddr("curator2")), _bounds(address(strategy), address(0)));
        _deposit(k, bob, 1e21);
        _deposit(key, alice, 1e21);
        uint256 bobShares = hook.balanceOf(bob, _sid(k));

        uint256 snap = vm.snapshotState();
        (uint256 b0, uint256 b1) = _withdraw(k, bob, bobShares);
        vm.revertToState(snap);

        uint256 mine = hook.balanceOf(alice, _sid(key));
        vm.prank(alice);
        hook.migrate(key, k, mine, 1);
        assertEq(hook.balanceOf(bob, _sid(k)), bobShares, "bob's shares changed");
        (uint256 a0, uint256 a1) = _withdraw(k, bob, bobShares);
        assertGe(a0 + 1, b0, "bob lost token0 to alice's move");
        assertGe(a1 + 1, b1, "bob lost token1 to alice's move");
    }

    /// @notice A curator's allowlist never changes sooner than 48 hours after the change is queued in public, and only
    ///         its Safe can queue one.
    function test_strategyChangeNeverBefore48Hours() public {
        address safe = makeAddr("listSafe");
        StrategyRegistry registry = new StrategyRegistry(safe, new address[](0));
        address strat = makeAddr("strategy");

        vm.expectRevert(StrategyRegistry.NotSafe.selector);
        registry.queue(strat, true);

        vm.prank(safe);
        registry.queue(strat, true);
        uint256 ready = block.timestamp + 48 hours;
        vm.warp(ready - 1);
        vm.expectRevert(abi.encodeWithSelector(StrategyRegistry.TooEarly.selector, ready));
        registry.execute(strat);
        vm.warp(ready);
        registry.execute(strat);
    }

    // ── every entry point: before, during (the event), after ─────────────────────────────────────

    function test_method_openPool() public {
        PoolKey memory k = _key(500);
        (uint160 before,,,) = manager.getSlot0(k.toId());
        assertEq(before, 0, "before: the pool exists");
        vm.expectEmit(true, true, false, true, address(hook));
        emit Access0x1V4Hook.PoolOpened(k.toId(), curator, address(strategy));
        _open(k, _rules(curator), _bounds(address(strategy), address(0)));
        (uint160 sqrtP, int24 tick,,) = manager.getSlot0(k.toId());
        assertEq(sqrtP, TickMath.getSqrtPriceAtTick(0), "after: not opened at Chainlink's price");
        Access0x1V4Hook.State memory s = lens.state(hook, k.toId());
        assertTrue(s.lower <= tick && tick < s.upper, "after: first range is not around the price");
        assertEq(lens.rules(hook, k.toId()).curator, curator, "after: curator not stored");
    }

    function test_method_openPool_refusesAnotherHooksKey() public {
        PoolKey memory k = _key(500);
        k.hooks = IHooks(address(0xdead));
        vm.prank(curator);
        vm.expectRevert(Access0x1V4Hook.NotThisHook.selector);
        hook.openPool(k, _rules(curator), _bounds(address(strategy), address(0)));
    }

    function test_method_deposit() public {
        uint256 sid = _sid(key);
        uint256 t0 = _token(currency0).balanceOf(alice);
        uint256 t1 = _token(currency1).balanceOf(alice);
        assertEq(hook.balanceOf(alice, sid), 0, "before: alice holds shares");
        vm.expectEmit(true, true, false, false, address(hook));
        emit Access0x1V4Hook.Deposited(id, alice, 0, 0, 0);
        (uint256 a0, uint256 a1) = _deposit(key, alice, 1e21);
        assertEq(hook.balanceOf(alice, sid) + hook.MIN_SHARES(), 1e21, "after: shares not minted (less the locked)");
        assertEq(t0 - _token(currency0).balanceOf(alice), a0, "after: token0 paid is not what deposit said");
        assertEq(t1 - _token(currency1).balanceOf(alice), a1, "after: token1 paid is not what deposit said");
        assertGt(lens.liquidity(hook, id), 0, "after: nothing in the range");
    }

    function test_method_withdraw() public {
        _deposit(key, alice, 1e21);
        uint256 sid = _sid(key);
        uint256 mine = hook.balanceOf(alice, sid);
        uint256 t0 = _token(currency0).balanceOf(alice);
        vm.expectEmit(true, true, false, false, address(hook));
        emit Access0x1V4Hook.Withdrawn(id, alice, 0, 0, 0);
        (uint256 o0,) = _withdraw(key, alice, mine);
        assertEq(hook.balanceOf(alice, sid), 0, "after: shares not burned");
        assertEq(_token(currency0).balanceOf(alice) - t0, o0, "after: token0 out is not what withdraw said");
    }

    function test_method_migrate() public {
        PoolKey memory k = _key(500);
        _open(k, _rules(makeAddr("curator2")), _bounds(address(strategy), address(0)));
        _deposit(k, bob, 1e21);
        _deposit(key, alice, 1e21);
        uint256 mine = hook.balanceOf(alice, _sid(key));
        vm.expectEmit(true, true, true, false, address(hook));
        emit Access0x1V4Hook.Migrated(id, k.toId(), alice, 0, 0);
        vm.prank(alice);
        uint256 out = hook.migrate(key, k, mine, 1);
        assertEq(hook.balanceOf(alice, _sid(key)), 0, "after: old shares left");
        assertEq(hook.balanceOf(alice, _sid(k)), out, "after: new shares not minted");
    }

    function test_method_migrate_slippageRefused() public {
        PoolKey memory k = _key(500);
        _open(k, _rules(makeAddr("curator2")), _bounds(address(strategy), address(0)));
        _deposit(k, bob, 1e21);
        _deposit(key, alice, 1e21);
        uint256 mine = hook.balanceOf(alice, _sid(key));
        vm.prank(alice);
        vm.expectRevert(Access0x1V4Hook.Slippage.selector);
        hook.migrate(key, k, mine, type(uint256).max);
        assertEq(hook.balanceOf(alice, _sid(key)), mine, "after a refusal: shares moved");
    }

    function test_method_checkpoint() public {
        _deposit(key, alice, 1e21);
        hook.checkpoint(key); // the first checkpoint only sets the high-water mark: no gain yet, no fee
        assertEq(_state().unvested, 0, "before: a fee with no gain");
        uint256 hwm = _state().hwm;
        _churn(20, 1e19);
        vm.expectEmit(true, false, false, false, address(hook));
        emit Access0x1V4Hook.FeesCollected(id, 0, 0);
        vm.prank(makeAddr("anyone"));
        hook.checkpoint(key);
        assertGt(_state().unvested, 0, "after: a gain was not charged as unvested fee");
        assertGt(_state().hwm, hwm, "after: the high-water mark did not rise");
    }

    function test_method_execute() public {
        _deposit(key, alice, 1e21);
        Access0x1V4Hook.State memory b = _state();
        uint256 deadline = block.timestamp + 1 hours;
        vm.expectEmit(true, false, false, true, address(hook));
        emit Access0x1V4Hook.Moved(id, -1200, 1260, true);
        hook.execute(key, -1200, 1260, deadline, _sign(curatorKey, id, -1200, 1260, 0, deadline));
        Access0x1V4Hook.State memory a = _state();
        assertTrue(a.lower != b.lower || a.upper != b.upper, "after: the range did not change");
        assertEq(a.intentMoves, b.intentMoves + 1, "after: the move is not on the record");
        assertEq(lens.nonce(hook, id), 1, "after: the nonce was not used");
    }

    function test_method_execute_unknownPoolRefused() public {
        PoolKey memory k = _key(500);
        vm.expectRevert(Access0x1V4Hook.UnknownPool.selector);
        hook.execute(k, -1200, 1260, block.timestamp + 1, "");
    }

    /// @notice beforeSwap: when Chainlink has moved past minMove, the next swap re-centres the range by the rule.
    function test_method_beforeSwap_recentres() public {
        _deposit(key, alice, 1e21);
        Access0x1V4Hook.State memory b = _state();
        ref.setTick(900);
        _nextBlock();
        vm.expectEmit(true, false, false, false, address(hook));
        emit Access0x1V4Hook.Moved(id, 0, 0, false);
        _swap(key, true, 1e15);
        Access0x1V4Hook.State memory a = _state();
        assertGt(a.lower, b.lower, "after: the range did not follow Chainlink up");
        assertEq(a.lastMoved, block.number, "after: the move is not stamped with this block");
    }

    /// @notice beforeAddLiquidity: liquidity added from outside the hook is checked; beforeInitialize: only the hook
    ///         opens pools; unlockCallback: only the PoolManager calls back.
    function test_method_unlockCallback_onlyPoolManager() public {
        vm.expectRevert(Access0x1V4Hook.NotPoolManager.selector);
        hook.unlockCallback(abi.encode(uint8(0), key, ""));
    }

    function test_method_deposit_refundRefusedRevertsWholeDeposit() public {
        PoolKey memory k = PoolKey({
            currency0: Currency.wrap(address(0)),
            currency1: currency1,
            fee: FEE,
            tickSpacing: TICK_SPACING,
            hooks: IHooks(address(hook))
        });
        _open(k, _rules(curator), _bounds(address(strategy), address(0)));
        NoEth payer = new NoEth();
        _token(currency1).mint(address(payer), FUNDS);
        vm.deal(address(payer), 10 ether);
        vm.expectRevert(Access0x1V4Hook.EthRefundFailed.selector);
        payer.deposit(hook, k, 1e20);
        assertEq(address(payer).balance, 10 ether, "after a refusal: ETH was kept");
        assertEq(hook.balanceOf(address(payer), _sid(k)), 0, "after a refusal: shares were minted");
    }

    /// @notice One wei sent to the hook by a stranger (a plain transfer, or forced in) must not stop a deposit that sent
    ///         no ETH: a contract that cannot take ETH back deposits into an ERC-20 pool all the same, and the hook
    ///         refunds only a caller who sent ETH.
    function test_method_deposit_aStrayWeiNeverBlocksADepositThatSentNoEth() public {
        (bool sent,) = address(hook).call{value: 1}("");
        assertTrue(sent, "the hook refused a plain transfer");
        NoEthPlain payer = new NoEthPlain();
        _token(currency0).mint(address(payer), FUNDS);
        _token(currency1).mint(address(payer), FUNDS);
        payer.deposit(hook, key, 1e20);
        assertGt(hook.balanceOf(address(payer), _sid(key)), 0, "the deposit did not go through");
        assertEq(address(hook).balance, 1, "the stray wei moved");
    }

    function test_registry_cancelAndRefusals() public {
        address safe = makeAddr("listSafe");
        StrategyRegistry registry = new StrategyRegistry(safe, new address[](0));
        address strat = makeAddr("strategy");
        vm.expectRevert(StrategyRegistry.NothingQueued.selector);
        registry.execute(strat);
        vm.prank(safe);
        vm.expectRevert(StrategyRegistry.NothingQueued.selector);
        registry.cancel(strat);
        vm.prank(safe);
        registry.queue(strat, true);
        vm.expectRevert(StrategyRegistry.NotSafe.selector);
        registry.cancel(strat);
        vm.expectEmit(true, false, false, false, address(registry));
        emit StrategyRegistry.Cancelled(strat);
        vm.prank(safe);
        registry.cancel(strat);
        vm.warp(block.timestamp + 48 hours);
        vm.expectRevert(StrategyRegistry.NothingQueued.selector);
        registry.execute(strat);
    }

    /// @notice A clawback is set by how far the ratio fell, not by how many times anyone calls checkpoint: at one
    ///         ratio, the second and later checkpoints burn nothing more. (Found by invariant_noExitPaysMoreThanItsShare:
    ///         without this, anyone could call checkpoint again and again after a small dip and burn the curator's
    ///         whole unvested fee.)
    function test_clawbackIsByLevelNotByCalls() public {
        _deposit(key, alice, 1e21);
        hook.checkpoint(key);
        _churn(20, 1e19);
        hook.checkpoint(key);
        uint256 level = _state().clawLevel;
        assertGt(_state().unvested, 0, "no fee minted");
        ref.setTick(-240); // a dip: the ratio falls below the level, not all the way to the base
        assertLt(lens.ratio(hook, id), level, "no dip");
        hook.checkpoint(key);
        uint256 once = _state().unvested;
        assertGt(once, 0, "a small dip clawed back everything");
        for (uint256 k; k < 10; k++) {
            hook.checkpoint(key);
        }
        assertEq(_state().unvested, once, "repeated checkpoints at one ratio burned more of the curator's fee");
    }

    // ── plug-ins: another builder's contract on our pool, never able to block it ────────────────────────────────────

    /// @dev A fresh pool (fee 500) whose rules name `plugin`, funded for alice and bob.
    function _pluginPool(address plugin) internal returns (PoolKey memory k) {
        k = _key(500);
        Access0x1V4Hook.Rules memory r = _rules(curator);
        r.plugin = plugin;
        _open(k, r, _bounds(address(strategy), address(0)));
    }

    function test_plugin_isStoredAndReadByTheLens() public {
        RecordingPlugin p = new RecordingPlugin();
        PoolKey memory k = _pluginPool(address(p));
        assertEq(lens.rules(hook, k.toId()).plugin, address(p), "the lens does not read the plug-in");
        assertEq(lens.rules(hook, k.toId()).capMax, 1e36, "capMax no longer reads right beside the plug-in");
    }

    function test_plugin_mustBeAContract() public {
        Access0x1V4Hook.Rules memory r = _rules(curator);
        r.plugin = makeAddr("anEOA");
        vm.prank(curator);
        vm.expectRevert(Access0x1V4Hook.BadRules.selector);
        hook.openPool(_key(500), r, _bounds(address(strategy), address(0)));
    }

    function test_plugin_hearsDepositAndWithdraw() public {
        RecordingPlugin p = new RecordingPlugin();
        PoolKey memory k = _pluginPool(address(p));
        PoolId pid = k.toId();
        // The amounts are what deposit returns; read them from a dry run first, then expect exactly them.
        uint256 snap = vm.snapshotState();
        (uint256 a0, uint256 a1) = _deposit(k, alice, 1e21);
        vm.revertToState(snap);
        vm.expectEmit(address(p));
        emit RecordingPlugin.Told(
            IAccess0x1Plugin.onDeposit.selector, pid, PoolId.wrap(0), alice, 1e21, 0, a0, a1, address(hook)
        );
        _deposit(k, alice, 1e21);
        assertEq(p.calls(), 1, "the deposit was not told");
        // gasleft() is read inside the plug-in after its own dispatch and argument decoding (about 450 gas).
        assertGe(p.gasAtEntry(), Access0x1Plugins.PLUGIN_GAS - 1000, "the plug-in got less than its gas");

        uint256 mine = hook.balanceOf(alice, _sid(k));
        snap = vm.snapshotState();
        (uint256 o0, uint256 o1) = _withdraw(k, alice, mine);
        vm.revertToState(snap);
        vm.expectEmit(address(p));
        emit RecordingPlugin.Told(
            IAccess0x1Plugin.onWithdraw.selector, pid, PoolId.wrap(0), alice, mine, 0, o0, o1, address(hook)
        );
        _withdraw(k, alice, mine);
        assertEq(p.calls(), 2, "the withdrawal was not told");
    }

    function test_plugin_hearsMigrateOnBothPools() public {
        RecordingPlugin p = new RecordingPlugin();
        RecordingPlugin q = new RecordingPlugin();
        PoolKey memory from = _pluginPool(address(p));
        PoolKey memory to = _key(400);
        Access0x1V4Hook.Rules memory r = _rules(curator);
        r.plugin = address(q);
        _open(to, r, _bounds(address(strategy), address(0)));
        _deposit(to, bob, 1e21);
        _deposit(from, alice, 1e21);
        uint256 mine = hook.balanceOf(alice, _sid(from));
        uint256 snap = vm.snapshotState();
        vm.prank(alice);
        uint256 out = hook.migrate(from, to, mine, 1);
        vm.revertToState(snap);
        vm.expectEmit(address(p));
        emit RecordingPlugin.Told(
            IAccess0x1Plugin.onMigrate.selector, from.toId(), to.toId(), alice, mine, out, 0, 0, address(hook)
        );
        vm.expectEmit(address(q));
        emit RecordingPlugin.Told(
            IAccess0x1Plugin.onMigrate.selector, from.toId(), to.toId(), alice, mine, out, 0, 0, address(hook)
        );
        vm.prank(alice);
        hook.migrate(from, to, mine, 1);
        assertEq(p.calls(), 2, "the old pool's plug-in did not hear the move");
        assertEq(q.calls(), 2, "the new pool's plug-in did not hear the move");
    }

    function test_plugin_neverOnTheSwapPath() public {
        RecordingPlugin p = new RecordingPlugin();
        PoolKey memory k = _pluginPool(address(p));
        _deposit(k, alice, 1e21);
        uint256 before = p.calls();
        _swap(k, true, 1e18);
        _swap(k, false, 1e18);
        assertEq(p.calls(), before, "a swap called the plug-in");
    }

    /// @dev Gas a plug-in call may add to an exit beyond the plug-in's own PLUGIN_GAS: the cold delegate call into the
    ///      library, the calldata, the gas check, the cold call to the plug-in and PluginFailed. Measured 2026-11-05
    ///      against a plain exit: 9,059 for a plug-in that reverts at once, 108,574 for one that burns its whole 100,000
    ///      (8,574 above it), 85,488 for the 180,000-byte answer. The bound is the largest, 9,059, plus about one cold
    ///      account access (2,600).
    uint256 internal constant TELL_OVERHEAD = 12_000;

    /// @dev Everything an exit touches, made cold again, so two exits are measured from the same start.
    function _cool(address plugin) internal {
        vm.cool(address(hook));
        vm.cool(address(manager));
        vm.cool(Currency.unwrap(currency0));
        vm.cool(Currency.unwrap(currency1));
        vm.cool(address(ref));
        vm.cool(alice);
        if (plugin != address(0)) vm.cool(plugin);
    }

    /// @dev Alice's whole exit from `k`, from cold, and the gas it took.
    function _exitGas(PoolKey memory k, address plugin) internal returns (uint256 used) {
        uint256 mine = hook.balanceOf(alice, _sid(k));
        _cool(plugin);
        uint256 g = gasleft();
        _withdraw(k, alice, mine);
        used = g - gasleft();
        assertEq(hook.balanceOf(alice, _sid(k)), 0, "the exit did not complete");
    }

    /// @notice A plug-in that reverts, burns its whole gas, or answers with the most data its gas can buy never stops a
    ///         deposit or a withdrawal, its failure is said in an event, and it costs the exit no more than its
    ///         PLUGIN_GAS and the call itself: measured against the same exit from an identical pool with no plug-in.
    function test_plugin_hostileNeverBlocks() public {
        // The instrument first: the bomb really answers 180,000 bytes inside a plug-in's gas.
        BombPlugin bomb = new BombPlugin();
        (bool answered, bytes memory answer) = address(bomb).call{gas: Access0x1Plugins.PLUGIN_GAS}("");
        assertTrue(answered && answer.length == bomb.SIZE(), "the bomb cannot answer inside a plug-in's gas");

        address[3] memory bad = [address(new RevertingPlugin()), address(new BurnerPlugin()), address(bomb)];
        for (uint256 i; i < 3; i++) {
            PoolKey memory plain = _key(uint24(110 + i));
            _open(plain, _rules(curator), _bounds(address(strategy), address(0)));
            _deposit(plain, alice, 1e21);

            PoolKey memory k = _key(uint24(100 + i));
            Access0x1V4Hook.Rules memory r = _rules(curator);
            r.plugin = bad[i];
            _open(k, r, _bounds(address(strategy), address(0)));
            // The reverting and the burning plug-in fail, and the hook says so; the bomb's answer is a success.
            if (i < 2) {
                vm.expectEmit(true, true, false, true, address(hook));
                emit Access0x1Plugins.PluginFailed(k.toId(), bad[i], IAccess0x1Plugin.onDeposit.selector);
            }
            _deposit(k, alice, 1e21);

            uint256 base = _exitGas(plain, address(0));
            uint256 cost = _exitGas(k, bad[i]);
            console.log("plug-in", i, "exit gas above a plain exit", cost - base);
            assertLe(
                cost,
                base + Access0x1Plugins.PLUGIN_GAS + TELL_OVERHEAD,
                "a hostile plug-in made the exit cost more than its gas and the call"
            );
        }
    }

    /// @notice For any gas the caller sends, either the whole withdrawal reverts, or it lands and the plug-in was told
    ///         with its full gas: nobody can skip the plug-in by sending just too little.
    function testFuzz_plugin_fullGasOrNothing(uint256 g) public {
        RecordingPlugin p = new RecordingPlugin();
        PoolKey memory k = _pluginPool(address(p));
        _deposit(k, alice, 1e21);
        uint256 mine = hook.balanceOf(alice, _sid(k));
        g = bound(g, 150_000, 1_200_000);
        uint256 told = p.calls();
        // What the plug-in sees when the caller sends plenty: every landed call must give it exactly this.
        uint256 snap = vm.snapshotState();
        vm.prank(alice);
        hook.withdraw(k, mine, 0, 0, alice);
        uint256 full = p.gasAtEntry();
        vm.revertToState(snap);
        vm.prank(alice);
        (bool ok,) = address(hook).call{gas: g}(abi.encodeCall(Access0x1V4Hook.withdraw, (k, mine, 0, 0, alice)));
        if (ok) {
            assertEq(p.calls(), told + 1, "the exit landed without telling the plug-in");
            assertEq(p.gasAtEntry(), full, "the plug-in was told with less than its full gas");
        } else {
            assertEq(hook.balanceOf(alice, _sid(k)), mine, "a reverted exit moved shares");
        }
    }

    function test_plugin_cannotTakeAnything() public {
        ThiefPlugin t = new ThiefPlugin(hook);
        PoolKey memory k = _pluginPool(address(t));
        t.setKey(k);
        _deposit(k, alice, 1e21);
        uint256 mine = hook.balanceOf(alice, _sid(k));
        assertEq(mine + hook.MIN_SHARES(), 1e21, "the thief changed the deposit");
        _withdraw(k, alice, mine / 2);
        assertEq(t.stolen(), 0, "the plug-in took shares or tokens");
        assertEq(hook.balanceOf(address(t), _sid(k)), 0, "the plug-in holds shares");
        assertEq(hook.balanceOf(alice, _sid(k)), mine - mine / 2, "alice's shares moved");
    }

    function test_plugin_reentryKeepsTheBooks() public {
        ReentrantPlugin r = new ReentrantPlugin(hook);
        PoolKey memory k = _pluginPool(address(r));
        r.setKey(k);
        _deposit(k, alice, 1e21);
        _churn(3, 1e18);
        uint256 mine = hook.balanceOf(alice, _sid(k));
        _withdraw(k, alice, mine / 2);
        assertEq(r.reentered(), 1, "the plug-in did not get back in");
        Access0x1V4Hook.State memory s = lens.state(hook, k.toId());
        assertEq(manager.balanceOf(address(hook), currency0.toId()) >= s.idle0, true, "claims below idle0");
        _withdraw(k, alice, hook.balanceOf(alice, _sid(k)));
        assertEq(hook.balanceOf(alice, _sid(k)), 0, "the exit after a re-entry did not complete");
    }

    /// @notice Moving shares is a provider's action too: transfer and transferFrom (by an operator or an allowance) are
    ///         told with who sent, who received and how many, after the balances moved.
    function test_plugin_hearsTransfers() public {
        RecordingPlugin p = new RecordingPlugin();
        PoolKey memory k = _pluginPool(address(p));
        PoolId pid = k.toId();
        uint256 sid = _sid(k);
        _deposit(k, alice, 1e21);
        vm.expectEmit(address(p));
        emit RecordingPlugin.Moved(pid, alice, bob, 1e20, address(hook));
        vm.prank(alice);
        hook.transfer(bob, sid, 1e20);
        assertEq(p.calls(), 2, "the transfer was not told");

        address carol = makeAddr("carol");
        vm.prank(bob);
        hook.approve(carol, sid, 4e19);
        vm.expectEmit(address(p));
        emit RecordingPlugin.Moved(pid, bob, carol, 4e19, address(hook));
        vm.prank(carol);
        hook.transferFrom(bob, carol, sid, 4e19);

        vm.prank(alice);
        hook.setOperator(carol, true);
        vm.expectEmit(address(p));
        emit RecordingPlugin.Moved(pid, alice, bob, 1, address(hook));
        vm.prank(carol);
        hook.transferFrom(alice, bob, sid, 1);
        assertEq(p.calls(), 4, "every transfer is told once");
        assertEq(hook.balanceOf(bob, sid), 1e20 - 4e19 + 1, "the shares did not move as told");
    }

    /// @notice A plug-in that reverts or burns its gas never stops a transfer, and its failure is said.
    function test_plugin_hostileNeverBlocksATransfer() public {
        address[2] memory bad = [address(new RevertingPlugin()), address(new BurnerPlugin())];
        for (uint256 i; i < 2; i++) {
            PoolKey memory k = _key(uint24(120 + i));
            Access0x1V4Hook.Rules memory r = _rules(curator);
            r.plugin = bad[i];
            _open(k, r, _bounds(address(strategy), address(0)));
            _deposit(k, alice, 1e21);
            vm.expectEmit(true, true, false, true, address(hook));
            emit Access0x1Plugins.PluginFailed(k.toId(), bad[i], IAccess0x1Plugin.onTransfer.selector);
            vm.prank(alice);
            assertTrue(hook.transfer(bob, _sid(k), 1e20), "the transfer did not return true");
            assertEq(hook.balanceOf(bob, _sid(k)), 1e20, "a hostile plug-in stopped a transfer");
        }
    }

    /// @notice No plug-in can set off a told action from inside one: the nested action's own plug-in call needs more
    ///         than the 100,000 gas the plug-in has, so it reverts, and the outer action lands. The detector is proven
    ///         by calling the plug-in directly with plenty of gas, where the same nested transfer goes through.
    function test_plugin_cannotNestAToldAction() public {
        RecursivePlugin rp = new RecursivePlugin(hook);
        PoolKey memory k = _pluginPool(address(rp));
        uint256 sid = _sid(k);
        _deposit(k, alice, 1e21);
        vm.prank(alice);
        hook.transfer(address(rp), sid, 10);
        assertEq(rp.nested(), 0, "a plug-in made a told action from inside one");
        assertEq(hook.balanceOf(address(rp), sid), 10, "the outer transfer did not land whole");

        rp.onTransfer(k.toId(), alice, address(rp), 10);
        assertEq(rp.nested(), 1, "the detector cannot see a nested transfer");
        assertEq(hook.balanceOf(address(rp), sid), 9, "the direct call did not move a share");
    }

    /// @notice A known limit, proven. A share transfer has no lock of its own: made from inside another contract's
    ///         PoolManager unlock, its plug-in is told there, and a plug-in that opens a PoolManager delta of its own
    ///         fails that unlock at its end (CurrencyNotSettled). It takes nothing: the delta is the plug-in's own and
    ///         the whole call reverts. The same plug-in told outside an unlock is refused by the manager and ignored, so
    ///         the transfer lands; and an exit can never run inside another contract's unlock at all.
    function test_plugin_limitATransferInsideAnUnlock() public {
        DeltaPlugin dp = new DeltaPlugin(manager);
        PoolKey memory k = _pluginPool(address(dp));
        uint256 sid = _sid(k);
        UnlockComposer c = new UnlockComposer(manager, hook);
        _deposit(k, alice, 1e21);

        vm.expectEmit(true, true, false, true, address(hook));
        emit Access0x1Plugins.PluginFailed(k.toId(), address(dp), IAccess0x1Plugin.onTransfer.selector);
        vm.prank(alice);
        hook.transfer(address(c), sid, 1e20);
        assertEq(hook.balanceOf(address(c), sid), 1e20, "a transfer outside an unlock did not land");

        vm.expectRevert(IPoolManager.CurrencyNotSettled.selector);
        c.transferInside(k, bob, 1e19);
        assertEq(hook.balanceOf(bob, sid), 0, "a failed unlock still moved shares");
        assertEq(hook.balanceOf(address(c), sid), 1e20, "a failed unlock still took shares");

        vm.expectRevert(IPoolManager.AlreadyUnlocked.selector);
        c.withdrawInside(k, 1e19);

        vm.prank(address(c));
        hook.transfer(bob, sid, 1e19);
        assertEq(hook.balanceOf(bob, sid), 1e19, "the composer could not move its shares outside an unlock");
    }

    /// @dev Every account an action reached, as the state-diff recorder saw it.
    function _reached(PoolKey memory k, bool exit) internal returns (Vm.AccountAccess[] memory) {
        vm.startStateDiffRecording();
        if (exit) _withdraw(k, alice, hook.balanceOf(alice, _sid(k)));
        else _deposit(k, alice, 1e21);
        return vm.stopAndReturnStateDiff();
    }

    function _touches(Vm.AccountAccess[] memory acc, address a) internal pure returns (bool) {
        for (uint256 i; i < acc.length; i++) {
            if (acc[i].account == a) return true;
        }
        return false;
    }

    /// @notice A pool with no plug-in never reaches the plug-in library: the feature is not paid for by pools that do
    ///         not use it. The detector is proven on a pool that has one.
    function test_plugin_noneNeverReachesTheLibrary() public {
        // The linked library's address: the one delegate call a direct `tell` from here makes.
        RecordingPlugin p = new RecordingPlugin();
        vm.startStateDiffRecording();
        Access0x1Plugins.tell(address(p), id, abi.encodeCall(IAccess0x1Plugin.onDeposit, (id, alice, 0, 0, 0)));
        Vm.AccountAccess[] memory direct = vm.stopAndReturnStateDiff();
        address lib;
        for (uint256 i; i < direct.length; i++) {
            if (direct[i].kind == VmSafe.AccountAccessKind.DelegateCall) lib = direct[i].account;
        }
        assertTrue(lib != address(0) && lib.code.length > 0, "no library found");

        PoolKey memory withOne = _pluginPool(address(p));
        assertTrue(_touches(_reached(withOne, false), lib), "the detector missed a pool that has a plug-in");
        assertTrue(_touches(_reached(withOne, true), lib), "the detector missed an exit that tells a plug-in");

        assertEq(lens.rules(hook, id).plugin, address(0), "the default pool has a plug-in");
        assertFalse(_touches(_reached(key, false), lib), "a deposit on a pool with no plug-in reached the library");
        assertFalse(_touches(_reached(key, true), lib), "an exit on a pool with no plug-in reached the library");
    }

    // ── the example plug-in: points for providers (src/examples/ProviderPoints.sol) ──────────────────────────────────

    function _pointsPool(uint24 fee) internal returns (ProviderPoints pts, PoolKey memory k) {
        pts = new ProviderPoints(hook);
        k = _key(fee);
        Access0x1V4Hook.Rules memory r = _rules(curator);
        r.plugin = address(pts);
        _open(k, r, _bounds(address(strategy), address(0)));
    }

    /// @notice One point per share per second held.
    function test_points_onePerSharePerSecond() public {
        (ProviderPoints pts, PoolKey memory k) = _pointsPool(500);
        _deposit(k, alice, 1e21);
        uint256 mine = hook.balanceOf(alice, _sid(k));
        vm.warp(block.timestamp + 100);
        assertEq(pts.points(k.toId(), alice), mine * 100, "not one point per share per second");
        _withdraw(k, alice, mine / 2);
        vm.warp(block.timestamp + 50);
        assertEq(pts.points(k.toId(), alice), mine * 100 + (mine - mine / 2) * 50, "a withdrawal was not counted");
    }

    /// @notice Points follow the shares, not the depositor: moving shares away stops them, and the receiver earns from
    ///         the moment it holds them. Depositing, then moving the shares to a second address, earns nothing twice.
    function test_points_followTheShares() public {
        (ProviderPoints pts, PoolKey memory k) = _pointsPool(500);
        PoolId pid = k.toId();
        _deposit(k, alice, 1e21);
        uint256 mine = hook.balanceOf(alice, _sid(k));
        vm.warp(block.timestamp + 100);
        vm.prank(alice);
        hook.transfer(bob, _sid(k), mine);
        vm.warp(block.timestamp + 150);
        assertEq(pts.points(pid, alice), mine * 100, "the sender kept earning on shares it no longer holds");
        assertEq(pts.points(pid, bob), mine * 150, "the receiver did not earn from the moment it held the shares");
    }

    /// @notice A migration ends the points in the old pool and starts them in the new one, from the same moment.
    function test_points_carryOnAfterAMigration() public {
        (ProviderPoints pts, PoolKey memory from) = _pointsPool(500);
        PoolKey memory to = _key(400);
        Access0x1V4Hook.Rules memory r = _rules(curator);
        r.plugin = address(pts);
        _open(to, r, _bounds(address(strategy), address(0)));
        _deposit(to, bob, 1e21);
        _deposit(from, alice, 1e21);
        uint256 mine = hook.balanceOf(alice, _sid(from));
        vm.warp(block.timestamp + 100);
        vm.prank(alice);
        uint256 out = hook.migrate(from, to, mine, 1);
        vm.warp(block.timestamp + 40);
        assertEq(pts.points(from.toId(), alice), mine * 100, "points went on in the pool the shares left");
        assertEq(pts.points(to.toId(), alice), out * 40, "points did not start in the new pool");
    }

    /// @notice Only the hook is heard: anyone else calling the plug-in is refused.
    function test_points_onlyTheHookIsHeard() public {
        (ProviderPoints pts, PoolKey memory k) = _pointsPool(500);
        vm.expectRevert(ProviderPoints.NotTheHook.selector);
        pts.onDeposit(k.toId(), alice, 1e30, 0, 0);
        vm.expectRevert(ProviderPoints.NotTheHook.selector);
        pts.onTransfer(k.toId(), alice, bob, 1e30);
    }

    /// @dev Alice's transfer of 1e20 shares of `k` to `to`, from cold, and the gas it took.
    function _transferGas(PoolKey memory k, address plugin, address to) internal returns (uint256 used) {
        _cool(plugin);
        vm.cool(to);
        vm.prank(alice);
        uint256 g = gasleft();
        hook.transfer(to, _sid(k), 1e20);
        used = g - gasleft();
    }

    /// @notice The heaviest call, a transfer that settles two accounts for the first time after a day (two slots
    ///         written from zero), fits the plug-in's gas with a quarter to spare and never fails. Measured against the
    ///         same transfer in a pool whose plug-in does nothing.
    function test_points_fitTheirGas() public {
        (ProviderPoints pts, PoolKey memory k) = _pointsPool(500);
        ReentrantPlugin quiet = new ReentrantPlugin(hook);
        PoolKey memory kq = _key(510);
        Access0x1V4Hook.Rules memory r = _rules(curator);
        r.plugin = address(quiet);
        _open(kq, r, _bounds(address(strategy), address(0)));
        _deposit(k, alice, 1e21);
        _deposit(kq, alice, 1e21);
        vm.warp(block.timestamp + 1 days);

        uint256 base = _transferGas(kq, address(quiet), makeAddr("quietReceiver"));
        vm.recordLogs();
        uint256 cost = _transferGas(k, address(pts), makeAddr("freshReceiver"));
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; i++) {
            assertTrue(logs[i].topics[0] != Access0x1Plugins.PluginFailed.selector, "the example plug-in failed");
        }
        console.log("ProviderPoints: gas above a plug-in that does nothing", cost - base);
        assertLt(cost - base, Access0x1Plugins.PLUGIN_GAS * 3 / 4, "the example plug-in leaves no room to grow");
        assertGt(pts.points(k.toId(), alice), 0, "the transfer did not settle the sender");
    }

    /// @notice Whatever transfers among three holders, and however long between them, their points add up exactly to
    ///         the shares they hold together times the time elapsed: points are neither made nor lost by moving shares.
    function testFuzz_points_addUpExactly(uint256 seed) public {
        (ProviderPoints pts, PoolKey memory k) = _pointsPool(500);
        PoolId pid = k.toId();
        uint256 sid = _sid(k);
        _deposit(k, alice, 1e21);
        uint256 mine = hook.balanceOf(alice, sid);
        uint256 t0 = block.timestamp;
        address[3] memory who = [alice, bob, makeAddr("carol")];
        for (uint256 i; i < 8; i++) {
            uint256 r = uint256(keccak256(abi.encode(seed, i)));
            address a = who[r % 3];
            address b = who[(r >> 8) % 3];
            uint256 amount = (r >> 16) % (hook.balanceOf(a, sid) + 1);
            vm.warp(block.timestamp + ((r >> 128) % 1 days));
            vm.prank(a);
            hook.transfer(b, sid, amount);
        }
        vm.warp(block.timestamp + (seed % 1 days));
        uint256 sum = pts.points(pid, who[0]) + pts.points(pid, who[1]) + pts.points(pid, who[2]);
        assertEq(sum, mine * (block.timestamp - t0), "points were made or lost by moving shares");
    }

    // ── what the hook says it is: ERC-165, for a wallet, an indexer or another hook ─────────────────────────────────

    /// @notice A wallet or an indexer asks the hook which share standards it speaks before it reads one: ERC-165 itself,
    ///         ERC-6909 (the shares) and ERC-6909's token-supply extension (totalSupply per pool), and nothing it does not.
    function test_erc165_theHookNamesItsShareStandards() public view {
        assertTrue(hook.supportsInterface(type(IERC165).interfaceId), "ERC-165");
        assertTrue(hook.supportsInterface(type(IERC6909).interfaceId), "ERC-6909");
        assertTrue(hook.supportsInterface(type(IERC6909TokenSupply).interfaceId), "ERC-6909 token supply");
        assertFalse(hook.supportsInterface(0xffffffff), "0xffffffff is never an interface (ERC-165)");
        assertFalse(hook.supportsInterface(type(IERC6909Metadata).interfaceId), "names and decimals are not served");
    }

    // ── the lens: what a plug-in, a front end or a judge reads, checked against what the hook does ──────────────────

    /// @notice The curator's record is the sum of its own pools' moves, as the hook's public log tells them: every move
    ///         once, the signed ones apart, another curator's pool never; and over its pools holding money at a live
    ///         price, how many and their value/hold ratios, added up from the lens's own per-pool read.
    function testFuzz_recordEqualsSumOfMoves(uint256 seed) public {
        (address other, uint256 otherKey) = makeAddrAndKey("another curator");
        PoolKey[4] memory ks = [key, _key(500), _key(10_000), _key(100)];
        _open(ks[1], _rules(curator), _bounds(address(strategy), address(0)));
        _open(ks[2], _rules(curator), _bounds(address(strategy), address(0)));
        _open(ks[3], _rules(other), _bounds(address(strategy), address(0)));
        for (uint256 p; p < 4; p++) {
            _deposit(ks[p], alice, 1e21);
        }

        vm.recordLogs();
        for (uint256 r; r < 8; r++) {
            uint256 h = uint256(keccak256(abi.encode(seed, r)));
            // Chainlink anywhere in +-1800 on the 60 grid; the first round always away from where the pools opened.
            // forge-lint: disable-next-line(unsafe-typecast)
            int24 t = r == 0 ? int24(-1500) : int24(int256(h % 61)) * 60 - 1800;
            ref.setTick(t);
            _nextBlock();
            for (uint256 p; p < 4; p++) {
                // The first round moves every pool by the rule, the second by intent, then either, by the seed.
                if (r == 1 || (r > 1 && (h >> (16 + p)) & 1 == 1)) {
                    PoolId pid = ks[p].toId();
                    uint256 deadline = block.timestamp + 1 hours;
                    bytes memory sig =
                        _sign(p == 3 ? otherKey : curatorKey, pid, t - 1200, t + 1260, lens.nonce(hook, pid), deadline);
                    hook.execute(ks[p], t - 1200, t + 1260, deadline, sig);
                } else {
                    // A trade towards Chainlink's price, as an arbitrageur makes it; its beforeSwap re-centres by rule.
                    (uint160 sqrtNow,,,) = manager.getSlot0(ks[p].toId());
                    uint160 target = TickMath.getSqrtPriceAtTick(t);
                    if (sqrtNow == target) target = TickMath.getSqrtPriceAtTick(t + 60);
                    _swap(ks[p], sqrtNow > target, 1e15 + (h >> 128) % 1e18, target);
                }
            }
        }

        uint256[4] memory moved;
        uint256[4] memory signed;
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].emitter != address(hook) || logs[i].topics.length < 2) continue;
            if (logs[i].topics[0] != Access0x1V4Hook.Moved.selector) continue;
            (,, bool byIntent) = abi.decode(logs[i].data, (int24, int24, bool));
            for (uint256 p; p < 4; p++) {
                if (logs[i].topics[1] != PoolId.unwrap(ks[p].toId())) continue;
                moved[p]++;
                if (byIntent) signed[p]++;
            }
        }

        PoolId[] memory ids = _increasing(ks);
        Access0x1V4Lens.Record memory mine = lens.record(hook, curator, ids);
        Access0x1V4Lens.Record memory theirs = lens.record(hook, other, ids);
        assertEq(mine.pools, 3, "the curator's pools");
        assertEq(mine.moves, moved[0] + moved[1] + moved[2], "the record is not the sum of the curator's moves");
        assertEq(mine.intentMoves, signed[0] + signed[1] + signed[2], "the signed moves are not the sum");
        assertEq(theirs.pools, 1, "another curator's pools");
        assertEq(theirs.moves, moved[3], "another curator's record is not its own pool's moves");
        assertEq(theirs.intentMoves, signed[3], "another curator's signed moves");
        assertGt(mine.intentMoves, 0, "no signed move: the test proves nothing about them");
        assertGt(mine.moves, mine.intentMoves, "no rule move: the test proves nothing about them");

        uint256 sum;
        uint256 above;
        for (uint256 p; p < 3; p++) {
            uint256 x = lens.ratio(hook, ks[p].toId());
            sum += x;
            if (x > 1e18) above++;
        }
        assertEq(mine.priced, 3, "pools holding money at a live price");
        assertEq(mine.ratioSum, sum, "the ratios do not add up");
        assertEq(mine.aboveHold, above, "the pools above holding");
    }

    /// @notice The record takes each pool once, in order, and only for a real curator: a list out of order or naming a
    ///         pool twice is refused (one pool would count twice), and so is the zero address (every pool the hook never
    ///         opened has no curator, so it would count pools that are nobody's). An empty pool counts as the
    ///         curator's, with no ratio to judge until money is in it; without a live price nothing is judged.
    function test_record_refusesARepeatOrNoCurator() public {
        PoolKey memory k = _key(500);
        _open(k, _rules(curator), _bounds(address(strategy), address(0)));
        _deposit(key, alice, 1e21);
        PoolId[] memory ids = new PoolId[](2);
        (ids[0], ids[1]) = (id, id);
        vm.expectRevert(Access0x1V4Lens.NotIncreasing.selector);
        lens.record(hook, curator, ids);
        (ids[0], ids[1]) = PoolId.unwrap(id) < PoolId.unwrap(k.toId()) ? (k.toId(), id) : (id, k.toId());
        vm.expectRevert(Access0x1V4Lens.NotIncreasing.selector);
        lens.record(hook, curator, ids);
        (ids[0], ids[1]) = (ids[1], ids[0]);
        vm.expectRevert(Access0x1V4Lens.NoCurator.selector);
        lens.record(hook, address(0), ids);

        Access0x1V4Lens.Record memory r = lens.record(hook, curator, ids);
        assertEq(r.pools, 2, "in order, both pools are the curator's");
        assertEq(r.priced, 1, "the empty pool was judged");
        assertEq(r.ratioSum, lens.ratio(hook, id), "the ratio is not the one pool's");
        assertEq(lens.record(hook, makeAddr("nobody"), ids).pools, 0, "a stranger has a record");

        vm.warp(block.timestamp + 2 hours);
        ref.set(TickMath.getSqrtPriceAtTick(0), block.timestamp - 1 hours - 1);
        r = lens.record(hook, curator, ids);
        assertEq(r.pools, 2, "a stale price hid the pools");
        assertEq(r.priced, 0, "a stale price was judged");
    }

    /// @notice cost() is exactly what a deposit takes, to the wei, right after a checkpoint (which collects the fees
    ///         and mints the curator's fee shares, as the deposit itself would first): fuzzed over the share count, with
    ///         fees earned, idle tokens from a move, and the price moved.
    function testFuzz_lens_costIsWhatADepositTakes(uint256 shares, int24 t) public {
        shares = bound(shares, 1, 1e22);
        t = int24(bound(t, -900, 900)) / 60 * 60;
        _deposit(key, alice, 1e21);
        _churn(3, 1e18); // fees
        ref.setTick(t);
        _nextBlock();
        _swap(key, t < 0, 1e15); // a rule move may leave idle tokens
        hook.checkpoint(key);
        (uint256 c0, uint256 c1) = lens.cost(hook, id, shares);
        (uint256 a0, uint256 a1) = _deposit(key, bob, shares);
        assertEq(a0, c0, "cost0 is not what the deposit took");
        assertEq(a1, c1, "cost1 is not what the deposit took");
    }

    /// @notice sharesFor() is the most shares two amounts buy: the deposit of that many fits the amounts, one more does not.
    function testFuzz_lens_sharesForIsTheMost(uint256 a0, uint256 a1) public {
        a0 = bound(a0, 1, 1e24);
        a1 = bound(a1, 1, 1e24);
        _deposit(key, alice, 1e21);
        _churn(2, 1e18);
        hook.checkpoint(key);
        uint256 n = lens.sharesFor(hook, id, a0, a1);
        if (n == 0) {
            (uint256 c0, uint256 c1) = lens.cost(hook, id, 1);
            assertTrue(c0 > a0 || c1 > a1, "one share fits, yet sharesFor said none");
            return;
        }
        vm.prank(bob);
        (uint256 p0, uint256 p1) = hook.deposit(key, n, a0, a1);
        assertLe(p0, a0, "the deposit took more than the budget");
        assertLe(p1, a1, "the deposit took more than the budget");
        (uint256 m0, uint256 m1) = lens.cost(hook, id, n + 1);
        assertTrue(m0 > a0 || m1 > a1, "one more share would have fit");
    }

    /// @notice On an empty pool, sharesFor is the liquidity the amounts make at the opening price and cost is its price.
    function test_lens_costAndSharesForOnAnEmptyPool() public {
        uint256 n = lens.sharesFor(hook, id, 1e21, 1e21);
        assertGt(n, hook.MIN_SHARES(), "the first deposit would be refused");
        (uint256 c0, uint256 c1) = lens.cost(hook, id, n);
        (uint256 a0, uint256 a1) = _deposit(key, alice, n);
        assertEq(a0, c0);
        assertEq(a1, c1);
        assertLe(a0, 1e21);
        assertLe(a1, 1e21);
    }

    /// @notice holdings() is what the holders take out: after the fees are collected, the only LP's whole exit is its
    ///         share of holdings(), to the wei the PoolManager rounds down.
    function test_lens_holdingsAreWhatTheHoldersTakeOut() public {
        _deposit(key, alice, 1e21);
        _churn(3, 1e18);
        hook.checkpoint(key);
        (uint256 h0, uint256 h1) = lens.holdings(hook, id);
        uint256 mine = hook.balanceOf(alice, _sid(key));
        uint256 supply = hook.totalSupply(_sid(key));
        (uint256 o0, uint256 o1) = _withdraw(key, alice, mine);
        uint256 s0 = FullMath.mulDiv(h0, mine, supply);
        uint256 s1 = FullMath.mulDiv(h1, mine, supply);
        assertLe(o0, s0 + 1, "the exit took more token0 than holdings() says it owns");
        assertLe(o1, s1 + 1, "the exit took more token1 than holdings() says it owns");
        assertGe(o0 + 2, s0, "holdings() says more token0 than the exit gets");
        assertGe(o1 + 2, s1, "holdings() says more token1 than the exit gets");
    }

    /// @notice volatility() is the hook's average, moved 1/8 of the way to each re-centre's jump in Chainlink's tick.
    function test_lens_volatilityIsTheEighthAverage() public {
        _deposit(key, alice, 1e21);
        int24[3] memory ticks = [int24(-1500), int24(1500), int24(-300)];
        for (uint256 i; i < 3; i++) {
            uint256 v = lens.volatility(hook, id);
            int24 from = lens.priceTick(hook, id);
            ref.setTick(ticks[i]);
            _nextBlock();
            // A one-wei swap towards Chainlink's tick, so the pool's price never reaches an edge: any swap re-centres.
            (, int24 poolTick,,) = StateLibrary.getSlot0(manager, id);
            _swap(key, poolTick > ticks[i], 1);
            uint256 jump = uint256(int256(ticks[i] > from ? ticks[i] - from : from - ticks[i]));
            assertEq(lens.volatility(hook, id), (v * 7 + jump) / 8, "the volatility is not the 1/8 average");
            assertEq(lens.priceTick(hook, id), ticks[i], "the tick was not recorded");
        }
    }

    /// @notice A pool with no strategy registry is never close-only, whatever happens.
    function test_lens_noRegistryIsNeverCloseOnly() public {
        assertEq(lens.bounds(hook, id).registry, address(0), "the default pool has a registry");
        assertFalse(lens.closeOnly(hook, id), "a pool with no registry reads close-only");
        _deposit(key, alice, 1e21);
        vm.warp(block.timestamp + 2 hours);
        ref.set(TickMath.getSqrtPriceAtTick(0), block.timestamp - 1 hours - 1);
        assertFalse(lens.closeOnly(hook, id), "a stale price made a pool with no registry close-only");
    }

    /// @notice Before any deposit the ratio is 0 (nothing to compare); a fresh deposit never reads as a gain (its value
    ///         rounds down, at most one part in 1e18 under holding); and every read that values money refuses a stale
    ///         price instead of answering with it, as the hook does.
    function test_lens_valuesOnlyOnALivePrice() public {
        assertEq(lens.ratio(hook, id), 0, "a pool with no deposit has a ratio");
        _deposit(key, alice, 1e21);
        uint256 r = lens.ratio(hook, id);
        assertLe(r, CuratorMath.ONE, "a fresh deposit reads as a gain");
        assertGe(r, CuratorMath.ONE - 1, "a fresh deposit reads as a loss");
        vm.warp(block.timestamp + 2 hours);
        ref.set(TickMath.getSqrtPriceAtTick(0), block.timestamp - 1 hours - 1);
        vm.expectRevert(Access0x1Compass.NoPrice.selector);
        lens.ratio(hook, id);
        vm.expectRevert(Access0x1Compass.NoPrice.selector);
        lens.valueAndCap(hook, id);
    }

    /// @notice A migration into a pool that has no shares yet is refused whole: the first deposit sets a pool's share
    ///         unit, and a move never does.
    function test_migrateIntoAnEmptyPoolIsRefused() public {
        _deposit(key, alice, 1e21);
        PoolKey memory empty = _key(600);
        _open(empty, _rules(curator), _bounds(address(strategy), address(0)));
        uint256 mine = hook.balanceOf(alice, _sid(key));
        vm.prank(alice);
        vm.expectRevert(Access0x1V4Hook.Slippage.selector);
        hook.migrate(key, empty, mine, 0);
        assertEq(hook.balanceOf(alice, _sid(key)), mine, "a refused move took shares");
        assertEq(hook.totalSupply(_sid(empty)), 0, "a refused move minted shares");
    }
}

/// @dev A depositor that cannot take ETH back: the hook's refund must fail loudly, never keep the change.
contract NoEth {
    function deposit(Access0x1V4Hook hook, PoolKey calldata k, uint256 shares) external {
        MockERC20(Currency.unwrap(k.currency1)).approve(address(hook), type(uint256).max);
        hook.deposit{value: 10 ether}(k, shares, type(uint256).max, type(uint256).max);
    }
}

/// @dev A depositor that cannot take ETH back and sends none: an ERC-20 pool's deposit must not need a refund.
contract NoEthPlain {
    function deposit(Access0x1V4Hook hook, PoolKey calldata k, uint256 shares) external {
        MockERC20(Currency.unwrap(k.currency0)).approve(address(hook), type(uint256).max);
        MockERC20(Currency.unwrap(k.currency1)).approve(address(hook), type(uint256).max);
        hook.deposit(k, shares, type(uint256).max, type(uint256).max);
    }
}
