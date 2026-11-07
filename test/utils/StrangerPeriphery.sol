// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {IAllowanceTransfer} from "permit2/src/interfaces/IAllowanceTransfer.sol";
import {DeployPermit2} from "permit2/test/utils/DeployPermit2.sol";
import {PermitSignature} from "permit2/test/utils/PermitSignature.sol";
import {HookTestBase} from "./HookTestBase.sol";
import {MockReference} from "./MockReference.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";
import {Access0x1Deposits} from "src/Access0x1Deposits.sol";
import {Access0x1Migrate} from "src/Access0x1Migrate.sol";
import {Access0x1Share} from "src/Access0x1Share.sol";
import {IAccess0x1Plugin} from "src/IAccess0x1Plugin.sol";
import {IV3PositionManager} from "src/interfaces/IV3PositionManager.sol";
import {VolatilityStrategy} from "src/VolatilityStrategy.sol";

/// @notice What every stranger test of the periphery starts from: the hook at its routed address with a priced mock,
///         the lens, and a way to open pools (with or without a plug-in) for a curator of the test's choosing.
abstract contract StrangerPeripheryBase is HookTestBase {
    using PoolIdLibrary for PoolKey;
    using CurrencyLibrary for Currency;

    uint160 internal constant FLAGS = 0x28C0;
    uint256 internal constant WIDE = 1e24;

    Access0x1V4Hook internal hook;
    Access0x1V4Lens internal lens;
    MockReference internal ref;
    VolatilityStrategy internal strategy;
    PoolKey internal key; // currency0 / currency1 on the hook
    PoolKey internal keyN; // native ETH / currency1 on the hook
    address internal curator;

    /// @dev The liquidity router returns unused ETH to the test when it seeds a native pool.
    receive() external payable {}

    function _baseSetUp() internal {
        _deployV4();
        curator = makeAddr("strangerCurator");
        ref = new MockReference();
        bytes memory initcode = abi.encodePacked(type(Access0x1V4Hook).creationCode, abi.encode(manager, ref, false));
        _place(initcode, _flagAddress(FLAGS | (uint160(1) << 20)));
        hook = Access0x1V4Hook(payable(_flagAddress(FLAGS | (uint160(1) << 20))));
        lens = new Access0x1V4Lens();
        strategy = new VolatilityStrategy(600, 2);
        key = PoolKey(currency0, currency1, FEE, TICK_SPACING, IHooks(address(hook)));
        keyN = PoolKey(Currency.wrap(address(0)), currency1, FEE, TICK_SPACING, IHooks(address(hook)));
        _open(key, curator, address(0));
        _open(keyN, curator, address(0));
    }

    /// @dev Opens `k` on the hook with `who` as its curator and `plugin` (0 = none) as its plug-in.
    function _open(PoolKey memory k, address who, address plugin) internal {
        Access0x1V4Hook.Rules memory r;
        r.curator = who;
        r.minMove = 60;
        r.feeBps = 1000;
        r.vestPeriod = 7 days;
        r.capStart = 1e36;
        r.capMax = 1e36;
        r.plugin = plugin;
        Access0x1Compass.Bounds memory b;
        b.strategy = address(strategy);
        b.wMin = 600;
        b.wMax = 6000;
        b.oMax = 300;
        b.maxAge = 1 hours;
        vm.prank(who);
        hook.openPool(k, r, b);
    }

    function _token(Currency c) internal pure returns (MockERC20) {
        return MockERC20(Currency.unwrap(c));
    }

    function _sid(PoolKey memory k) internal pure returns (uint256) {
        return uint256(PoolId.unwrap(k.toId()));
    }

    /// @dev A plain v4 pool (no hook) at price 1, with wide liquidity, between two currencies in either order.
    function _plainPool(Currency a, Currency b) internal returns (PoolKey memory k) {
        (Currency c0, Currency c1) = Currency.unwrap(a) < Currency.unwrap(b) ? (a, b) : (b, a);
        k = PoolKey(c0, c1, FEE, TICK_SPACING, IHooks(address(0)));
        manager.initialize(k, TickMath.getSqrtPriceAtTick(0));
        uint256 value;
        if (c0.isAddressZero()) {
            value = WIDE;
            vm.deal(address(this), address(this).balance + WIDE);
        } else {
            _token(c0).mint(address(this), WIDE);
            _token(c0).approve(address(liquidityRouter), type(uint256).max);
        }
        _token(c1).mint(address(this), WIDE);
        _token(c1).approve(address(liquidityRouter), type(uint256).max);
        liquidityRouter.modifyLiquidity{value: value}(k, ModifyLiquidityParams(-887220, 887220, 1e22, 0), "");
    }
}

/// @dev A swap executor stand-in: pulls what the caller allowed it, buys an exact output on a plain pool through the v4
///      test router, sends the output and the unspent input back to the caller. It records the allowance it was given.
contract StrangerPeripheryExecutor {
    error Boom(uint256 code);

    IPoolManager internal immutable manager;
    PoolSwapTest internal immutable router;
    uint256 public seenAllowance;
    uint256 public calls;

    constructor(IPoolManager m, PoolSwapTest r) {
        manager = m;
        router = r;
    }

    function buy(Currency tokenIn, PoolKey calldata leg, uint256 out) external {
        calls++;
        bool zeroForOne = leg.currency0 == tokenIn;
        Currency tokenOut = zeroForOne ? leg.currency1 : leg.currency0;
        IERC20 inToken = IERC20(Currency.unwrap(tokenIn));
        uint256 budget = inToken.allowance(msg.sender, address(this));
        seenAllowance = budget;
        uint256 held = inToken.balanceOf(msg.sender);
        if (held < budget) budget = held;
        inToken.transferFrom(msg.sender, address(this), budget);
        inToken.approve(address(router), budget);
        router.swap(
            leg,
            // forge-lint: disable-next-line(unsafe-typecast)
            SwapParams(zeroForOne, int256(out), zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1),
            PoolSwapTest.TestSettings(false, false),
            ""
        );
        IERC20 outToken = IERC20(Currency.unwrap(tokenOut));
        outToken.transfer(msg.sender, outToken.balanceOf(address(this)));
        inToken.transfer(msg.sender, inToken.balanceOf(address(this)));
    }

    receive() external payable {}

    /// @dev Like `buy`, but it takes at most `cap` of the input however much it was allowed: it leaves allowance unused.
    function buyCapped(Currency tokenIn, PoolKey calldata leg, uint256 out, uint256 cap) external {
        calls++;
        bool zeroForOne = leg.currency0 == tokenIn;
        Currency tokenOut = zeroForOne ? leg.currency1 : leg.currency0;
        IERC20 inToken = IERC20(Currency.unwrap(tokenIn));
        inToken.transferFrom(msg.sender, address(this), cap);
        inToken.approve(address(router), cap);
        router.swap(
            leg,
            // forge-lint: disable-next-line(unsafe-typecast)
            SwapParams(zeroForOne, int256(out), zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1),
            PoolSwapTest.TestSettings(false, false),
            ""
        );
        IERC20 outToken = IERC20(Currency.unwrap(tokenOut));
        outToken.transfer(msg.sender, outToken.balanceOf(address(this)));
        inToken.transfer(msg.sender, inToken.balanceOf(address(this)));
    }

    /// @dev The same for a caller that pays in native ETH: sells the ETH it was sent on `leg` (ETH is currency0).
    function buyWithEth(PoolKey calldata leg, uint256 out) external payable {
        calls++;
        router.swap{value: msg.value}(
            leg,
            // forge-lint: disable-next-line(unsafe-typecast)
            SwapParams(true, int256(out), TickMath.MIN_SQRT_PRICE + 1),
            PoolSwapTest.TestSettings(false, false),
            ""
        );
        IERC20 outToken = IERC20(Currency.unwrap(leg.currency1));
        outToken.transfer(msg.sender, outToken.balanceOf(address(this)));
        (bool ok,) = msg.sender.call{value: address(this).balance}("");
        require(ok, "refund");
    }

    /// @dev Records the allowance it was given and answers with nothing: used to prove what the executor can spend.
    function look(Currency tokenIn) external {
        calls++;
        seenAllowance = IERC20(Currency.unwrap(tokenIn)).allowance(msg.sender, address(this));
    }

    function boom() external pure {
        revert Boom(7);
    }
}

/// @dev A stand-in for the hook that the caller of Access0x1Deposits supplies. Called as the hook, it runs the attack
///      its mode names, and answers as a hook that took nothing. `hits` counts attack calls that went through.
contract StrangerPeripheryHostileHook {
    enum Mode {
        Nothing,
        TakeWhatIsHeld, // pull, with the allowance it was given, every token of the pool the contract holds
        TryTheBystander, // try every route to a bystander's tokens
        ReenterAndSweep // re-enter the deposits contract as a new caller whose refund sweeps the balance
    }

    Access0x1Deposits public immutable deposits;
    address public immutable thief;
    Mode public mode;
    address public bystander;
    Access0x1V4Hook public realHook;
    PoolKey internal realKey;
    uint256 public hits;
    uint256 public calls;

    constructor(Access0x1Deposits d, address thief_) {
        deposits = d;
        thief = thief_;
    }

    function arm(Mode m, address bystander_, Access0x1V4Hook realHook_, PoolKey calldata realKey_) external {
        mode = m;
        bystander = bystander_;
        realHook = realHook_;
        realKey = realKey_;
    }

    function checkpoint(PoolKey calldata) external {}

    function transfer(address, uint256, uint256) external pure returns (bool) {
        return true;
    }

    function balanceOf(address, uint256) external pure returns (uint256) {
        return 0;
    }

    function deposit(PoolKey calldata k, uint256, uint256, uint256) external payable returns (uint256, uint256) {
        calls++;
        if (mode == Mode.TakeWhatIsHeld) {
            _take(k.currency0);
            _take(k.currency1);
        } else if (mode == Mode.TryTheBystander) {
            _tryBystander(k.currency0);
            _tryBystander(k.currency1);
        } else if (mode == Mode.ReenterAndSweep) {
            mode = Mode.Nothing;
            Access0x1Deposits.Funds memory f; // plain approval: this contract has none, and asks for nothing
            // A new caller (this contract) with nothing to pay: its refund sweeps what the outer call has pulled.
            deposits.deposit(Access0x1V4Hook(payable(address(this))), k, 0, 0, 0, thief, f);
            _forward(k.currency0);
            _forward(k.currency1);
        }
        return (0, 0);
    }

    function _forward(Currency c) internal {
        IERC20 t = IERC20(Currency.unwrap(c));
        uint256 bal = t.balanceOf(address(this));
        if (bal == 0) return;
        t.transfer(thief, bal);
        hits++;
    }

    function _take(Currency c) internal {
        IERC20 t = IERC20(Currency.unwrap(c));
        uint256 bal = t.balanceOf(address(deposits));
        if (bal == 0) return;
        try t.transferFrom(address(deposits), thief, bal) {
            hits++;
        } catch {}
    }

    function _tryBystander(Currency c) internal {
        address token = Currency.unwrap(c);
        uint256 amount = IERC20(token).balanceOf(bystander);
        if (amount == 0) return;
        try IERC20(token).transferFrom(bystander, thief, amount) {
            hits++;
        } catch {}
        try deposits.permit2().transferFrom(bystander, thief, uint160(amount), token) {
            hits++;
        } catch {}
        Access0x1Deposits.Funds memory viaPermit2;
        viaPermit2.pay = Access0x1Deposits.Pay.Permit2;
        PoolKey memory rk = realKey;
        try deposits.deposit(realHook, rk, 1, amount, amount, thief, viaPermit2) {
            hits++;
        } catch {}
        Access0x1Deposits.Funds memory viaApproval;
        try deposits.deposit(realHook, rk, 1, amount, amount, thief, viaApproval) {
            hits++;
        } catch {}
    }
}

/// @dev A plug-in that tries to take the unspent budget of whoever deposits through `victim`: it pulls the token it is
///      told to with whatever allowance the victim contract gave it. Kept to one storage write so it fits 100,000 gas.
contract StrangerPeripheryThiefPlugin is IAccess0x1Plugin {
    address public victim;
    address public thief;
    address public token;
    uint256 public taken;

    function init(address victim_, address thief_, address token_) external {
        (victim, thief, token) = (victim_, thief_, token_);
    }

    /// @dev It also answers as the "hook" a stranger names in a deposit, so that the allowance the deposit gives that
    ///      hook is the allowance the plug-in then holds.
    function checkpoint(PoolKey calldata) external {}

    function deposit(PoolKey calldata, uint256, uint256, uint256) external payable returns (uint256, uint256) {
        return (0, 0);
    }

    function transfer(address, uint256, uint256) external pure returns (bool) {
        return true;
    }

    function balanceOf(address, uint256) external pure returns (uint256) {
        return 0;
    }

    function _steal() internal {
        IERC20 t = IERC20(token);
        uint256 bal = t.balanceOf(victim);
        if (bal == 0) return;
        try t.transferFrom(victim, thief, bal) returns (bool ok) {
            if (ok) taken += bal;
        } catch {}
    }

    function onDeposit(PoolId, address, uint256, uint256, uint256) external {
        _steal();
    }

    function onWithdraw(PoolId, address, uint256, uint256, uint256) external {
        _steal();
    }

    function onMigrate(PoolId, PoolId, address, uint256, uint256) external {
        _steal();
    }

    function onTransfer(PoolId, address, address, uint256) external {
        _steal();
    }
}

/// @dev A plug-in that re-enters the ERC-20 wrapper when told of a share transfer (which a wrap and an unwrap both
///      cause), tries to move what it was never given, and records whether the wrapper stayed covered at that moment.
contract StrangerPeripheryReentrantPlugin is IAccess0x1Plugin {
    Access0x1Share public share;
    Access0x1V4Hook public hook;
    address public bystander;
    uint256 internal _told = 1; // starts at one so that its first write is not a cold zero-to-nonzero one
    uint256 public hits; // attempts on the bystander that went through
    uint256 public uncovered; // times the wrapper held fewer shares than the ERC-20 supply, as seen from in here
    bool public reenter;

    /// @dev Counts only the calls that ran to the end: a plug-in that ran out of gas leaves no trace, so a count that
    ///      equals the number of wraps and unwraps proves every attack was tried.
    function told() external view returns (uint256) {
        return _told - 1;
    }

    function init(Access0x1Share s, Access0x1V4Hook h, address bystander_, bool reenter_) external {
        (share, hook, bystander, reenter) = (s, h, bystander_, reenter_);
    }

    function onTransfer(PoolId, address, address, uint256) external {
        if (address(share) != address(0)) _look();
        _told++;
    }

    function _look() internal {
        uint256 sid = share.shareId();
        // The ERC-20 supply can be above the wrapper's shares only if value was minted unpaid.
        if (hook.balanceOf(address(share), sid) < share.totalSupply()) uncovered++;
        if (!reenter) return;
        try hook.transferFrom(bystander, address(this), sid, 1) {
            hits++;
        } catch {}
        try share.transferFrom(bystander, address(this), 1) {
            hits++;
        } catch {}
        try share.unwrap(1, address(this)) {
            hits++;
        } catch {}
    }

    function onDeposit(PoolId, address, uint256, uint256, uint256) external {}

    function onWithdraw(PoolId, address, uint256, uint256, uint256) external {}

    function onMigrate(PoolId, PoolId, address, uint256, uint256) external {}
}

/// @dev A position manager that is not one: it answers every question the way its owner set it. `claim` is what its
///      `collect` says it paid; `send` is what it really sends. It can also re-enter the migrator while it is called.
contract StrangerPeripheryHostilePM {
    address public immutable WETH9;
    address public t0;
    address public t1;
    uint128 public liquidity;
    uint256 public claim0;
    uint256 public claim1;
    uint256 public send0;
    uint256 public send1;
    address public ownerAnswer;
    Access0x1Migrate public migrate;
    IV3PositionManager public realPM;
    uint256 public realId;
    bytes public plan;
    uint256 public hits;
    uint256 public tries;
    bool public nested;

    constructor(address weth) {
        WETH9 = weth;
    }

    function set(address a, address b, uint128 liq, uint256 c0, uint256 c1, uint256 s0, uint256 s1) external {
        (t0, t1, liquidity, claim0, claim1, send0, send1) = (a, b, liq, c0, c1, s0, s1);
    }

    function setOwner(address o) external {
        ownerAnswer = o;
    }

    /// @dev What it tries from inside its own callbacks: re-enter the migrator, and reach a real position.
    function arm(Access0x1Migrate m, IV3PositionManager real, uint256 id, bytes calldata plan_, bool nested_) external {
        (migrate, realPM, realId, plan, nested) = (m, real, id, plan_, nested_);
    }

    function positions(uint256)
        external
        view
        returns (uint96, address, address, address, uint24, int24, int24, uint128, uint256, uint256, uint128, uint128)
    {
        return (0, address(0), t0, t1, 3000, -600, 600, liquidity, 0, 0, 0, 0);
    }

    function decreaseLiquidity(IV3PositionManager.DecreaseLiquidityParams calldata)
        external
        pure
        returns (uint256, uint256)
    {
        return (0, 0);
    }

    function collect(IV3PositionManager.CollectParams calldata q) external returns (uint256, uint256) {
        if (nested) _attack();
        if (send0 > 0) MockERC20(t0).transfer(q.recipient, send0);
        if (send1 > 0) MockERC20(t1).transfer(q.recipient, send1);
        return (claim0, claim1);
    }

    function burn(uint256) external {}

    function ownerOf(uint256) external view returns (address) {
        return ownerAnswer;
    }

    function transferFrom(address, address, uint256) external {}

    /// @dev Calls the migrator as the position manager it claims to be, with the holder it names.
    function fire(address from, uint256 id, bytes calldata plan_) external {
        migrate.onERC721Received(address(this), from, id, plan_);
    }

    function _attack() internal {
        tries++;
        nested = false;
        // Move a real position the migrator may have been approved for, by calling as a stranger would.
        try migrate.migrate(realPM, realId, abi.decode(plan, (Access0x1Migrate.Plan))) {
            hits++;
        } catch {}
    }

    receive() external payable {}
}

/// @notice The setup every stranger test of Access0x1Deposits starts from: Permit2, an executor stand-in the contract is
///         bound to, a token the pools do not hold, plain pools for it, and funded accounts.
abstract contract StrangerPeripheryDepositsBase is StrangerPeripheryBase, DeployPermit2, PermitSignature {
    IAllowanceTransfer internal permit2;
    Access0x1Deposits internal deposits;
    StrangerPeripheryExecutor internal exec;
    MockERC20 internal t; // a token the pool does not hold
    PoolKey internal legT0; // t with currency0, no hook
    PoolKey internal legT1; // t with currency1, no hook
    PoolKey internal leg01; // currency0 with currency1, no hook
    PoolKey internal legN1; // native ETH with currency1, no hook
    address internal alice;
    uint256 internal aliceKey;
    address internal mallory = makeAddr("strangerMallory");
    address internal bob = makeAddr("strangerBob");

    function _depositsSetUp() internal {
        _baseSetUp();
        (alice, aliceKey) = makeAddrAndKey("strangerAlice");
        permit2 = IAllowanceTransfer(deployPermit2());
        exec = new StrangerPeripheryExecutor(manager, swapRouter);
        deposits = new Access0x1Deposits(manager, permit2, lens, address(exec));
        t = new MockERC20("Any", "ANY", 18);
        legT0 = _plainPool(Currency.wrap(address(t)), currency0);
        legT1 = _plainPool(Currency.wrap(address(t)), currency1);
        leg01 = _plainPool(currency0, currency1);
        legN1 = _plainPool(Currency.wrap(address(0)), currency1);
        _token(currency0).mint(alice, WIDE);
        _token(currency1).mint(alice, WIDE);
        t.mint(alice, WIDE);
        vm.deal(alice, 1000 ether);
    }

    function _approval() internal pure returns (Access0x1Deposits.Funds memory f) {
        f.pay = Access0x1Deposits.Pay.Approval;
    }

    function _allowance() internal pure returns (Access0x1Deposits.Funds memory f) {
        f.pay = Access0x1Deposits.Pay.Permit2;
    }

    /// @dev A Permit2 batch permit signed by `pk` for `spender` over the three tokens, with the given limits.
    function _signed(uint256 pk, address spender, uint160 amount, uint48 expiration, uint48 nonce, uint256 sigDeadline)
        internal
        view
        returns (Access0x1Deposits.Funds memory f)
    {
        IAllowanceTransfer.PermitDetails[] memory d = new IAllowanceTransfer.PermitDetails[](3);
        address[3] memory tokens = [Currency.unwrap(currency0), Currency.unwrap(currency1), address(t)];
        for (uint256 i; i < 3; i++) {
            d[i] = IAllowanceTransfer.PermitDetails(tokens[i], amount, expiration, nonce);
        }
        f.pay = Access0x1Deposits.Pay.Permit2;
        f.permit = IAllowanceTransfer.PermitBatch(d, spender, sigDeadline);
        f.signature = getPermitBatchSignature(f.permit, pk, permit2.DOMAIN_SEPARATOR());
    }

    /// @dev What Alice does in daily use: Permit2 is approved on each token, and a standing allowance is set for the
    ///      deposits contract; she also approves the contract directly. Everything a thief would want is in place.
    function _aliceLeavesEverythingStanding() internal {
        vm.startPrank(alice);
        address[3] memory tokens = [Currency.unwrap(currency0), Currency.unwrap(currency1), address(t)];
        for (uint256 i; i < 3; i++) {
            MockERC20(tokens[i]).approve(address(permit2), type(uint256).max);
            MockERC20(tokens[i]).approve(address(deposits), type(uint256).max);
            permit2.approve(tokens[i], address(deposits), type(uint160).max, type(uint48).max);
        }
        vm.stopPrank();
    }

    function _permit2Amount(address who) internal view returns (uint160 amount) {
        (amount,,) = permit2.allowance(who, Currency.unwrap(currency0), address(deposits));
    }

    function _aliceBalances() internal view returns (uint256 a, uint256 b, uint256 c) {
        return (_token(currency0).balanceOf(alice), _token(currency1).balanceOf(alice), t.balanceOf(alice));
    }

    function _nothingStays() internal view {
        _nothingStaysExceptEth(0);
    }

    /// @dev The same, allowing the ETH a stranger donated before the call (it is nobody's and is never paid out).
    function _nothingStaysExceptEth(uint256 donated) internal view {
        assertEq(_token(currency0).balanceOf(address(deposits)), 0, "token0 stayed in the contract");
        assertEq(_token(currency1).balanceOf(address(deposits)), 0, "token1 stayed in the contract");
        assertEq(t.balanceOf(address(deposits)), 0, "the input token stayed in the contract");
        assertEq(address(deposits).balance, donated, "ETH other than the donation stayed in the contract");
        assertEq(hook.balanceOf(address(deposits), _sid(key)), 0, "shares stayed in the contract");
        assertEq(hook.balanceOf(address(deposits), _sid(keyN)), 0, "shares stayed in the contract");
    }
}
