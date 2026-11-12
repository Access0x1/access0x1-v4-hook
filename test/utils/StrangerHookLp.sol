// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {HookTestBase} from "test/utils/HookTestBase.sol";
import {MockReference} from "test/utils/MockReference.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {VolatilityStrategy} from "src/VolatilityStrategy.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

/// @notice A contract that provides liquidity, and that a stranger can make hostile: its ETH receiver can refuse, burn
///         its gas, or try to act on a victim's shares from inside the hook's own ETH payment.
contract StrangerHookLpWallet {
    Access0x1V4Hook public immutable HOOK;
    /// @dev 0 accepts ETH, 1 reverts, 2 burns all its gas, 3 accepts and attacks from inside the payment.
    uint8 public mode;
    PoolKey internal _k;
    PoolKey internal _k2;
    address public victim;
    bool internal _busy;
    /// @notice Times the wallet moved a victim's shares to itself from inside a payment (must stay 0).
    uint256 public stolen;
    /// @notice Calls on the wallet's own shares that went through from inside a payment.
    uint256 public ownCalls;
    /// @notice Calls the hook refused from inside a payment.
    uint256 public refused;
    uint256 public burned;

    constructor(Access0x1V4Hook hook_) {
        HOOK = hook_;
    }

    function setMode(uint8 m) external {
        mode = m;
    }

    function aim(PoolKey calldata k, PoolKey calldata k2, address who) external {
        _k = k;
        _k2 = k2;
        victim = who;
    }

    function approveHook(address token) external {
        MockERC20(token).approve(address(HOOK), type(uint256).max);
    }

    function deposit(PoolKey calldata k, uint256 shares) external payable returns (uint256, uint256) {
        return HOOK.deposit{value: msg.value}(k, shares, type(uint256).max, type(uint256).max);
    }

    function withdraw(PoolKey calldata k, uint256 shares, address to) external returns (uint256, uint256) {
        return HOOK.withdraw(k, shares, 0, 0, to);
    }

    function migrate(PoolKey calldata a, PoolKey calldata b, uint256 shares) external returns (uint256) {
        return HOOK.migrate(a, b, shares, 0);
    }

    receive() external payable {
        uint8 m = mode;
        if (m == 1) revert("no eth");
        if (m == 2) {
            while (true) {
                burned++;
            }
        }
        if (m == 3 && !_busy) {
            _busy = true;
            _attack();
            _busy = false;
        }
    }

    function _attack() internal {
        PoolKey memory k = _k;
        uint256 sid = uint256(PoolId.unwrap(PoolIdLibrary.toId(k)));
        uint256 vb = HOOK.balanceOf(victim, sid);
        try HOOK.transferFrom(victim, address(this), sid, vb) {
            stolen++;
        } catch {
            refused++;
        }
        try HOOK.transferFrom(victim, address(this), sid, 1) {
            stolen++;
        } catch {
            refused++;
        }
        uint256 mine = HOOK.balanceOf(address(this), sid);
        try HOOK.withdraw(_k, mine, 0, 0, address(this)) {
            ownCalls++;
        } catch {
            refused++;
        }
        try HOOK.deposit(_k, 1e18, type(uint256).max, type(uint256).max) {
            ownCalls++;
        } catch {
            refused++;
        }
        try HOOK.migrate(_k, _k2, HOOK.balanceOf(address(this), sid), 0) {
            ownCalls++;
        } catch {
            refused++;
        }
    }
}

/// @notice Sends its whole balance to a target by self-destruct, which no receive function can refuse.
contract StrangerHookLpForcer {
    constructor(address payable target) payable {
        selfdestruct(target);
    }
}

/// @notice A token that is hostile on every move once armed: it reverts, burns its gas, or tries to take a victim's
///         shares from the hook in the middle of the hook's own unlock.
contract StrangerHookLpToken is MockERC20 {
    Access0x1V4Hook public hook;
    /// @dev 0 behaves, 1 reverts, 2 burns all gas, 3 attacks a victim's shares and then behaves.
    uint8 public mode;
    uint256 public sid;
    address public victim;
    uint256 public stolen;
    uint256 public refused;
    /// @notice Every transfer or transferFrom the token was asked to make.
    uint256 public calls;
    bool internal _busy;
    uint256 internal _burned;

    constructor(string memory n, string memory s) MockERC20(n, s, 18) {}

    function arm(uint8 m, Access0x1V4Hook h, uint256 shareId, address who) external {
        (mode, hook, sid, victim) = (m, h, shareId, who);
    }

    function transfer(address to, uint256 amount) public override returns (bool) {
        _hostile();
        return super.transfer(to, amount);
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        _hostile();
        return super.transferFrom(from, to, amount);
    }

    function _hostile() internal {
        calls++;
        uint8 m = mode;
        if (m == 1) revert("hostile token");
        if (m == 2) {
            while (true) {
                _burned++;
            }
        }
        if (m == 3 && !_busy) {
            _busy = true;
            try hook.transferFrom(victim, address(this), sid, hook.balanceOf(victim, sid)) {
                stolen++;
            } catch {
                refused++;
            }
            _busy = false;
        }
    }
}

/// @notice What every liquidity-provider test starts from: the official PoolManager, one hook in the mode the
///         subclass names (routed 0x28C8 or CoW 0x28C8), a lens, three pools on one pair (two ERC-20 pools with
///         different curators and fees, one native-ETH pool), and funded strangers and holders.
abstract contract StrangerHookLpBase is HookTestBase {
    using PoolIdLibrary for PoolKey;
    using CurrencyLibrary for Currency;

    /// @dev The one address both modes share.
    uint160 internal constant FLAGS = 0x28C8;
    uint256 internal constant SHARES = 1e21;
    uint256 internal constant FUNDS = 1e30;
    address internal constant DEAD = address(0xdead);

    Access0x1V4Hook internal hook;
    Access0x1V4Lens internal lens;
    MockReference internal ref;
    VolatilityStrategy internal strategy;

    PoolKey internal key; // ERC-20 pool, fee 0.30%
    PoolKey internal keyB; // the same pair, fee 0.05%, another curator
    PoolKey internal keyN; // native ETH / token1

    address internal curator = makeAddr("curator");
    address internal curatorB = makeAddr("curatorB");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal mallory = makeAddr("mallory");

    /// @dev The mode under test; the same tests run against both.
    function _cow() internal view virtual returns (bool);

    receive() external payable {}

    function setUp() public virtual {
        _deployV4();
        ref = new MockReference();
        address where = _flagAddress(FLAGS | (uint160(3) << 20));
        _place(abi.encodePacked(type(Access0x1V4Hook).creationCode, abi.encode(manager, ref)), where);
        hook = Access0x1V4Hook(payable(where));
        lens = new Access0x1V4Lens();
        strategy = new VolatilityStrategy(600, 2);

        key = _keyOf(currency0, FEE);
        keyB = _keyOf(currency0, 500);
        keyN = _keyOf(Currency.wrap(address(0)), FEE);
        _open(key, curator);
        _open(keyB, curatorB);
        _open(keyN, curator);

        _fund(alice);
        _fund(bob);
        _fund(mallory);
    }

    // ── helpers ──────────────────────────────────────────────────────────────────────────────

    function _keyOf(Currency c0, uint24 fee) internal view returns (PoolKey memory) {
        return PoolKey({
            currency0: c0, currency1: currency1, fee: fee, tickSpacing: TICK_SPACING, hooks: IHooks(address(hook))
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

    function _bounds() internal view returns (Access0x1Compass.Bounds memory b) {
        b.strategy = address(strategy);
        b.wMin = 600;
        b.wMax = 6000;
        b.oMax = 300;
        b.maxAge = 1 hours;
    }

    function _open(PoolKey memory k, address who) internal {
        vm.prank(who);
        if (_cow()) hook.openPoolCow(k, _rules(who), _bounds());
        else hook.openPool(k, _rules(who), _bounds());
    }

    function _t0() internal view returns (MockERC20) {
        return MockERC20(Currency.unwrap(currency0));
    }

    function _t1() internal view returns (MockERC20) {
        return MockERC20(Currency.unwrap(currency1));
    }

    function _fund(address who) internal {
        _t0().mint(who, FUNDS);
        _t1().mint(who, FUNDS);
        vm.deal(who, 1000 ether);
        vm.startPrank(who);
        _t0().approve(address(hook), type(uint256).max);
        _t1().approve(address(hook), type(uint256).max);
        vm.stopPrank();
    }

    function _sid(PoolKey memory k) internal pure returns (uint256) {
        return uint256(PoolId.unwrap(k.toId()));
    }

    function _dep(PoolKey memory k, address who, uint256 shares) internal returns (uint256 a0, uint256 a1) {
        vm.prank(who);
        (a0, a1) = hook.deposit(k, shares, type(uint256).max, type(uint256).max);
    }

    function _depN(PoolKey memory k, address who, uint256 shares, uint256 value)
        internal
        returns (uint256 a0, uint256 a1)
    {
        vm.prank(who);
        (a0, a1) = hook.deposit{value: value}(k, shares, type(uint256).max, type(uint256).max);
    }

    function _wd(PoolKey memory k, address who, uint256 shares) internal returns (uint256 o0, uint256 o1) {
        vm.prank(who);
        (o0, o1) = hook.withdraw(k, shares, 0, 0, who);
    }

    function _shares(PoolKey memory k, address who) internal view returns (uint256) {
        return hook.balanceOf(who, _sid(k));
    }

    /// @dev What `who` would be paid for all its shares right now; the call is measured and undone.
    function _redeem(PoolKey memory k, address who) internal returns (uint256 o0, uint256 o1) {
        uint256 held = _shares(k, who);
        uint256 snap = vm.snapshotState();
        vm.prank(who);
        (o0, o1) = hook.withdraw(k, held, 0, 0, who);
        vm.revertToState(snap);
    }

    function _tok(address who) internal view returns (uint256 b0, uint256 b1) {
        return (_t0().balanceOf(who), _t1().balanceOf(who));
    }

    /// @dev The accounts a test can hand shares to; their balances plus the locked ones add up to the supply.
    function _sumOfHolders(PoolKey memory k, address[] memory extra) internal view returns (uint256 sum) {
        uint256 sid = _sid(k);
        address[8] memory fixedHolders = [alice, bob, mallory, DEAD, address(hook), address(manager), curator, curatorB];
        for (uint256 i; i < fixedHolders.length; i++) {
            sum += hook.balanceOf(fixedHolders[i], sid);
        }
        for (uint256 i; i < extra.length; i++) {
            sum += hook.balanceOf(extra[i], sid);
        }
    }

    function _noExtra() internal pure returns (address[] memory e) {
        e = new address[](0);
    }

    /// @dev The books after any call: shares add up, the hook's claims cover every pool's idle tokens, and no ETH or
    ///      loose ERC-20 sits in the hook beyond what the test put there on purpose.
    function _assertBooks(address[] memory extra) internal view {
        assertEq(_sumOfHolders(key, extra), hook.totalSupply(_sid(key)), "shares of key do not add up");
        assertEq(_sumOfHolders(keyB, extra), hook.totalSupply(_sid(keyB)), "shares of keyB do not add up");
        assertEq(_sumOfHolders(keyN, extra), hook.totalSupply(_sid(keyN)), "shares of keyN do not add up");
        Access0x1V4Hook.State memory a = lens.state(hook, key.toId());
        Access0x1V4Hook.State memory b = lens.state(hook, keyB.toId());
        Access0x1V4Hook.State memory n = lens.state(hook, keyN.toId());
        assertGe(manager.balanceOf(address(hook), currency1.toId()), uint256(a.idle1) + b.idle1 + n.idle1, "claims1");
        assertGe(manager.balanceOf(address(hook), currency0.toId()), uint256(a.idle0) + b.idle0, "claims0");
        assertGe(manager.balanceOf(address(hook), 0), uint256(n.idle0), "claims of ETH");
    }
}
