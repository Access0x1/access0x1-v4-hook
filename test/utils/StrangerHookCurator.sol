// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {HookTestBase} from "test/utils/HookTestBase.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {IReferencePrice} from "src/interfaces/IReferencePrice.sol";
import {IAccess0x1Plugin} from "src/IAccess0x1Plugin.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";
import {VolatilityStrategy} from "src/VolatilityStrategy.sol";

// ── hostile counterparties ───────────────────────────────────────────────────────────────────

/// @dev A price source that answers per pair, so one pair can be stale, zero, future-dated, failing or malformed while
///      another pair stays live. Mode 0 answers, 1 reverts, 2 answers 32 bytes, 3 answers 96 bytes.
contract StrangerHookCuratorRef is IReferencePrice {
    struct Entry {
        bool set;
        uint8 mode;
        uint160 sqrtP;
        uint256 updatedAt; // 0 = now
    }

    uint160 public sqrtP = TickMath.getSqrtPriceAtTick(0);
    uint256 public updatedAt;
    uint8 public mode;
    mapping(bytes32 => Entry) internal _pair;

    function _k(Currency a, Currency b) internal pure returns (bytes32) {
        return keccak256(abi.encode(a, b));
    }

    /// @dev Every pair without its own entry.
    function setAll(uint160 p, uint256 t, uint8 m) external {
        sqrtP = p;
        updatedAt = t;
        mode = m;
    }

    function setAllTick(int24 tick) external {
        sqrtP = TickMath.getSqrtPriceAtTick(tick);
        updatedAt = 0;
        mode = 0;
    }

    function setPair(Currency a, Currency b, uint160 p, uint256 t, uint8 m) external {
        _pair[_k(a, b)] = Entry(true, m, p, t);
    }

    function setPairTick(Currency a, Currency b, int24 tick) external {
        _pair[_k(a, b)] = Entry(true, 0, TickMath.getSqrtPriceAtTick(tick), 0);
    }

    function referencePrice(Currency a, Currency b) external view returns (uint160, uint256) {
        Entry memory e = _pair[_k(a, b)];
        if (!e.set) e = Entry(true, mode, sqrtP, updatedAt);
        if (e.mode == 1) revert("no price");
        if (e.mode == 2) {
            assembly ("memory-safe") {
                mstore(0, 1)
                return(0, 32)
            }
        }
        if (e.mode == 3) {
            assembly ("memory-safe") {
                return(0, 96)
            }
        }
        return (e.sqrtP, e.updatedAt == 0 ? block.timestamp : e.updatedAt);
    }
}

/// @dev An ERC-20 that misbehaves on command: it calls a chosen target with chosen data in the middle of every
///      transfer (recording what happened), takes a cut of every transferFrom, or refuses chosen receivers.
contract StrangerHookCuratorToken is MockERC20 {
    address public probeTarget;
    bytes public probeData;
    uint256 public probes;
    uint256 public probesThatWorked;
    uint256 public cutBps; // taken from the receiver of a transferFrom and burned
    address public refuses;

    constructor(string memory n) MockERC20(n, n, 18) {}

    function setProbe(address target, bytes calldata data) external {
        probeTarget = target;
        probeData = data;
    }

    function setCut(uint256 bps) external {
        cutBps = bps;
    }

    function setRefuses(address who) external {
        refuses = who;
    }

    function _probe() internal {
        if (probeTarget == address(0)) return;
        probes++;
        (bool ok,) = probeTarget.call(probeData);
        if (ok) probesThatWorked++;
    }

    function transfer(address to, uint256 amount) public override returns (bool r) {
        if (to == refuses && to != address(0)) revert("refused");
        r = super.transfer(to, amount);
        _probe();
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool r) {
        if (to == refuses && to != address(0)) revert("refused");
        r = super.transferFrom(from, to, amount);
        uint256 cut = amount * cutBps / 10_000;
        if (cut > 0) _burn(to, cut);
        _probe();
    }
}

/// @dev A strategy that answers as told, or reverts, burns its gas, or answers garbage.
contract StrangerHookCuratorStrategy {
    uint8 public mode; // 0 answers, 1 reverts, 2 burns gas, 3 answers 96 bytes
    uint24 public width = 600;
    int24 public offset;
    uint256 public spent;

    function set(uint8 m, uint24 w, int24 o) external {
        mode = m;
        width = w;
        offset = o;
    }

    function range(PoolId, int24, int24, uint24, int24) external view returns (uint24, int24) {
        if (mode == 1) revert("no");
        if (mode == 2) {
            while (true) {}
        }
        if (mode == 3) {
            assembly ("memory-safe") {
                return(0, 96)
            }
        }
        return (width, offset);
    }
}

/// @dev A plug-in that, whenever the hook tells it anything, tries ONE call of a list as a stranger would (the next one
///      each time: a plug-in has 100,000 gas, so it cannot try them all at once). `fireAll` tries every call with a
///      whole transaction's gas. A call that came back with revert data was refused; one that came back with none ran
///      out of gas or reverted blind, which proves nothing, so the tests look at `refused`.
contract StrangerHookCuratorPlugin is IAccess0x1Plugin {
    address[] internal _targets;
    bytes[] internal _calls;
    uint256 public told;
    uint256 public worked;
    mapping(uint256 => bool) public didWork;
    mapping(uint256 => bool) public refused;

    function add(address target, bytes calldata data) external {
        _targets.push(target);
        _calls.push(data);
    }

    function count() external view returns (uint256) {
        return _targets.length;
    }

    function _try(uint256 i) internal {
        (bool ok, bytes memory ret) = _targets[i].call(_calls[i]);
        if (ok) {
            worked++;
            didWork[i] = true;
        } else if (ret.length > 0) {
            refused[i] = true;
        }
    }

    function fireAll() external {
        for (uint256 i; i < _targets.length; i++) {
            _try(i);
        }
    }

    function _fire() internal {
        if (_targets.length == 0) return;
        _try(told++ % _targets.length);
    }

    function onDeposit(PoolId, address, uint256, uint256, uint256) external {
        _fire();
    }

    function onWithdraw(PoolId, address, uint256, uint256, uint256) external {
        _fire();
    }

    function onMigrate(PoolId, PoolId, address, uint256, uint256) external {
        _fire();
    }

    function onTransfer(PoolId, address, address, uint256) external {
        _fire();
    }
}

// ── the shared fixture ───────────────────────────────────────────────────────────────────────

/// @notice Deploys v4, one routed hook (a mined-style address), the lens, a per-pair price source, one honest pool and
///         two funded liquidity providers. Every test acts through the public ABI only.
abstract contract StrangerHookCuratorBase is HookTestBase {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;
    using CurrencyLibrary for Currency;

    uint160 internal constant FLAGS = 0x28C8;
    uint256 internal constant FUNDS = 1e30;

    Access0x1V4Hook internal hook;
    Access0x1V4Lens internal lens;
    StrangerHookCuratorRef internal ref;
    VolatilityStrategy internal strategy;
    PoolKey internal key;
    PoolId internal id;

    address internal curator;
    uint256 internal curatorKey;
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal mallory = makeAddr("mallory");

    function _setUpHook() internal {
        _deployV4();
        (curator, curatorKey) = makeAddrAndKey("curator");
        ref = new StrangerHookCuratorRef();
        hook = _deployHook(2);
        lens = new Access0x1V4Lens();
        strategy = new VolatilityStrategy(600, 2);
        key = _key(FEE);
        id = key.toId();
        _open(key, _rules(curator), _bounds(address(strategy), address(0)));
        _fund(alice);
        _fund(bob);
    }

    // ── building blocks ──────────────────────────────────────────────────────────────────────

    /// @dev A routed hook over the same PoolManager and price source, placed at its own flag address.
    function _deployHook(uint160 n) internal returns (Access0x1V4Hook h) {
        address where = _flagAddress(FLAGS | (n << 20));
        _place(abi.encodePacked(type(Access0x1V4Hook).creationCode, abi.encode(manager, ref)), where);
        h = Access0x1V4Hook(payable(where));
    }

    function _keyFor(Currency c0, Currency c1, uint24 fee) internal view returns (PoolKey memory) {
        return
            PoolKey({currency0: c0, currency1: c1, fee: fee, tickSpacing: TICK_SPACING, hooks: IHooks(address(hook))});
    }

    function _key(uint24 fee) internal view returns (PoolKey memory) {
        return _keyFor(currency0, currency1, fee);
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

    /// @dev The mode the pools of this fixture run in: routed unless a subclass says CoW. One hook address serves both.
    function _poolsAreCow() internal view virtual returns (bool) {
        return false;
    }

    function _openIn(Access0x1V4Hook h, PoolKey memory k, Access0x1V4Hook.Rules memory r, Access0x1Compass.Bounds memory b)
        internal
    {
        vm.prank(r.curator);
        if (_poolsAreCow()) h.openPoolCow(k, r, b);
        else h.openPool(k, r, b);
    }

    function _open(PoolKey memory k, Access0x1V4Hook.Rules memory r, Access0x1Compass.Bounds memory b) internal {
        _openIn(hook, k, r, b);
    }

    function _tok(Currency c) internal pure returns (MockERC20) {
        return MockERC20(Currency.unwrap(c));
    }

    function _fundWith(address who, MockERC20 t) internal {
        t.mint(who, FUNDS);
        vm.prank(who);
        t.approve(address(hook), type(uint256).max);
    }

    function _fund(address who) internal {
        _fundWith(who, _tok(currency0));
        _fundWith(who, _tok(currency1));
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

    function _shares(PoolKey memory k, address who) internal view returns (uint256) {
        return hook.balanceOf(who, _sid(k));
    }

    function _st(PoolKey memory k) internal view returns (Access0x1V4Hook.State memory) {
        return lens.state(hook, k.toId());
    }

    function _claims(Currency c) internal view returns (uint256) {
        return manager.balanceOf(address(hook), c.toId());
    }

    function _nextBlock() internal {
        vm.roll(block.number + 1);
        vm.warp(block.timestamp + 12);
    }

    /// @dev The curator's signature on a range, in the domain of `verifying` (the hook, or another deployment).
    function _signFor(address verifying, uint256 pk, PoolId pid, int24 lo, int24 hi, uint256 nonce, uint256 deadline)
        internal
        view
        returns (bytes memory)
    {
        (uint8 v, bytes32 r, bytes32 s) =
            vm.sign(pk, lens.digest(Access0x1V4Hook(payable(verifying)), pid, lo, hi, nonce, deadline));
        return abi.encodePacked(r, s, v);
    }

    function _sign(uint256 pk, PoolId pid, int24 lo, int24 hi, uint256 nonce, uint256 deadline)
        internal
        view
        returns (bytes memory)
    {
        return _signFor(address(hook), pk, pid, lo, hi, nonce, deadline);
    }

    /// @dev Round trips that leave the price where it was and the range's fees behind.
    function _churn(PoolKey memory k, uint256 n, uint256 amount) internal {
        for (uint256 i; i < n; i++) {
            _swap(k, true, amount);
            _swap(k, false, amount);
        }
    }

    /// @dev What a pool's accounting says, in one comparable value.
    function _fingerprint(PoolKey memory k) internal view returns (bytes32) {
        Access0x1V4Hook.State memory s = _st(k);
        return
            keccak256(abi.encode(s, hook.totalSupply(_sid(k)), lens.nonce(hook, k.toId()), lens.rules(hook, k.toId())));
    }
}

/// @dev A Chainlink feed (AggregatorV3 read side) whose answer and time the test sets; it can also revert.
contract StrangerHookCuratorFeed {
    uint8 public decimals = 8;
    int256 public answer = 1e8;
    uint256 public updatedAt;
    bool public broken;

    function set(int256 a, uint256 t) external {
        answer = a;
        updatedAt = t;
    }

    function setBroken(bool b) external {
        broken = b;
    }

    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        if (broken) revert("down");
        return (1, answer, updatedAt, updatedAt, 1);
    }
}
