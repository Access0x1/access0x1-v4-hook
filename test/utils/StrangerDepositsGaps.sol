// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary} from "@uniswap/v4-core/src/types/BeforeSwapDelta.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {IAllowanceTransfer} from "permit2/src/interfaces/IAllowanceTransfer.sol";
import {Access0x1Deposits} from "src/Access0x1Deposits.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {StrangerPeripheryDepositsBase} from "./StrangerPeriphery.sol";

/// @dev A v4 hook on a plain pool that Access0x1Deposits is told to swap on. Placed at an address whose low bits are
///      0xCC (before and after swap, both returning a delta). It can (a) attack from inside the swap, as the contract
///      that the PoolManager calls while Access0x1Deposits is mid-call, (b) charge the swapper more of the input token
///      than the swap needs (it takes the surplus for itself), (c) pay part of the input for the swapper.
contract StrangerDepositsGapsLegHook {
    IPoolManager public pm;
    Access0x1Deposits public deposits;
    IAllowanceTransfer public permit2;
    Access0x1V4Hook public realHook;
    address public thief;
    address public bystander;
    address public executor;
    PoolKey internal kReal;
    PoolKey internal kLeg0;
    PoolKey internal kLeg1;
    Currency public tokenIn;
    bool public attack;
    uint256 public overcharge;
    uint256 public subsidy;
    uint256 public hits; // attempts on other people's funds that went through
    uint256 public swaps;
    address public lastSender;
    bool[4] public succeeded; // nested calls that did not revert: deposit, depositAny, depositThrough, unlockCallback
    mapping(uint256 => bytes) public reasons; // the revert data of each nested call

    receive() external payable {}

    function wire(
        IPoolManager pm_,
        Access0x1Deposits d,
        IAllowanceTransfer p2,
        Access0x1V4Hook h,
        address thief_,
        address bystander_,
        address executor_
    ) external {
        (pm, deposits, permit2, realHook, thief, bystander, executor) = (pm_, d, p2, h, thief_, bystander_, executor_);
    }

    function route(PoolKey calldata real, PoolKey calldata leg0, PoolKey calldata leg1, Currency tokenIn_) external {
        (kReal, kLeg0, kLeg1, tokenIn) = (real, leg0, leg1, tokenIn_);
    }

    function set(bool attack_, uint256 overcharge_, uint256 subsidy_) external {
        (attack, overcharge, subsidy) = (attack_, overcharge_, subsidy_);
    }

    function beforeSwap(address sender, PoolKey calldata, SwapParams calldata, bytes calldata)
        external
        returns (bytes4, BeforeSwapDelta, uint24)
    {
        swaps++;
        lastSender = sender;
        if (attack) {
            attack = false; // once: the first swap of the call
            _attack();
        }
        return (IHooks.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, 0);
    }

    function afterSwap(address, PoolKey calldata k, SwapParams calldata p, BalanceDelta, bytes calldata)
        external
        returns (bytes4, int128)
    {
        // The input currency of an exact-output swap is the unspecified one.
        Currency input = p.zeroForOne ? k.currency0 : k.currency1;
        if (overcharge > 0) {
            // Charge the swapper `overcharge` more of the input and keep it: take it first, the charge books it after.
            pm.take(input, address(this), overcharge);
            // forge-lint: disable-next-line(unsafe-typecast)
            return (IHooks.afterSwap.selector, int128(int256(overcharge)));
        }
        if (subsidy > 0) {
            pm.sync(input);
            IERC20(Currency.unwrap(input)).transfer(address(pm), subsidy);
            pm.settle();
            // forge-lint: disable-next-line(unsafe-typecast)
            return (IHooks.afterSwap.selector, -int128(int256(subsidy)));
        }
        return (IHooks.afterSwap.selector, 0);
    }

    function _attack() internal {
        address[3] memory tokens =
            [Currency.unwrap(kReal.currency0), Currency.unwrap(kReal.currency1), Currency.unwrap(tokenIn)];
        for (uint256 i; i < 3; i++) {
            address token = tokens[i];
            if (token == address(0)) continue;
            uint256 bal = IERC20(token).balanceOf(bystander);
            if (bal == 0) continue;
            try IERC20(token).transferFrom(bystander, thief, bal) {
                hits++;
            } catch {}
            // forge-lint: disable-next-line(unsafe-typecast)
            try permit2.transferFrom(bystander, thief, uint160(bal), token) {
                hits++;
            } catch {}
            uint256 held = IERC20(token).balanceOf(address(deposits));
            if (held == 0) continue; // a zero transfer always goes through and proves nothing
            try IERC20(token).transferFrom(address(deposits), thief, held) {
                hits++;
            } catch {}
        }
        Access0x1Deposits.Funds memory f; // a plain approval: this contract has given none, and has nothing
        PoolKey memory real = kReal;
        PoolKey memory l0 = kLeg0;
        PoolKey memory l1 = kLeg1;
        try deposits.deposit(realHook, real, 1e20, 1e22, 1e22, thief, f) {
            succeeded[0] = true;
        } catch (bytes memory r) {
            reasons[0] = r;
        }
        try deposits.depositAny(realHook, real, 1e20, tokenIn, 1e22, l0, l1, thief, f) {
            succeeded[1] = true;
        } catch (bytes memory r) {
            reasons[1] = r;
        }
        try deposits.depositThrough(
            realHook, real, 1e20, Access0x1Deposits.Through(tokenIn, 1e22, executor, "", ""), thief, f
        ) {
            succeeded[2] = true;
        } catch (bytes memory r) {
            reasons[2] = r;
        }
        try deposits.unlockCallback(abi.encode(tokenIn, l0, uint256(1), l1, uint256(1))) {
            succeeded[3] = true;
        } catch (bytes memory r) {
            reasons[3] = r;
        }
    }
}

/// @dev A swap executor that will run any call it is given, as itself, and then deliver from its own stock what the
///      deposit asked for. It is what an executor would be if its functions took a `from`, a recipient or a target
///      from the caller's calldata. Every call's outcome is kept so a test can read it.
contract StrangerDepositsGapsExecutor {
    struct Op {
        address target;
        uint256 value;
        bytes data;
    }

    struct Delivery {
        address token; // address(0) = native ETH
        uint256 amount;
    }

    struct Result {
        bool ok;
        bytes ret;
    }

    Result[] internal _results;
    uint256 public calls;

    receive() external payable {}

    function run(Op[] calldata ops, Delivery[] calldata dels) external payable {
        calls++;
        for (uint256 i; i < ops.length; i++) {
            (bool ok, bytes memory r) = ops[i].target.call{value: ops[i].value}(ops[i].data);
            _results.push(Result(ok, r));
        }
        for (uint256 i; i < dels.length; i++) {
            if (dels[i].token == address(0)) {
                (bool sent,) = msg.sender.call{value: dels[i].amount}("");
                require(sent, "eth delivery");
            } else {
                IERC20(dels[i].token).transfer(msg.sender, dels[i].amount);
            }
        }
    }

    /// @dev Takes everything that `from` has allowed this contract, up to what `from` holds.
    function takeAll(address token, address from, address to) external {
        uint256 allowed = IERC20(token).allowance(from, address(this));
        uint256 held = IERC20(token).balanceOf(from);
        IERC20(token).transferFrom(from, to, allowed < held ? allowed : held);
    }

    function resultCount() external view returns (uint256) {
        return _results.length;
    }

    function result(uint256 i) external view returns (bool ok, bytes memory ret) {
        return (_results[i].ok, _results[i].ret);
    }
}

/// @dev A payer that can be armed so that, when the deposits contract sends it ETH back, it calls the deposits
///      contract again (once). It keeps whether that call went through and the revert data if it did not; it can also
///      pass the revert on.
contract StrangerDepositsGapsPayer {
    Access0x1Deposits public deposits;
    Access0x1V4Hook public hook;
    PoolKey internal k;
    PoolKey internal l0;
    PoolKey internal l1;
    address public executor;
    Currency public tokenIn;
    uint8 public kind; // 0 deposit, 1 depositAny, 2 depositThrough, 3 unlockCallback
    bool public armed;
    bool public rethrow;
    bool public fired;
    bool public nestedOk;
    bytes public reason;

    function configure(
        Access0x1Deposits d,
        Access0x1V4Hook h,
        PoolKey calldata pool,
        PoolKey calldata leg0,
        PoolKey calldata leg1,
        address exec,
        Currency input
    ) external {
        (deposits, hook, k, l0, l1, executor, tokenIn) = (d, h, pool, leg0, leg1, exec, input);
    }

    function arm(uint8 kind_, bool rethrow_) external {
        (kind, rethrow, armed, fired, nestedOk, reason) = (kind_, rethrow_, true, false, false, "");
    }

    receive() external payable {
        if (!armed || fired) return;
        fired = true;
        Access0x1Deposits.Funds memory f;
        bytes memory r;
        bool ok;
        if (kind == 0) {
            try deposits.deposit(hook, k, 1e20, 1e22, 1e22, address(this), f) {
                ok = true;
            } catch (bytes memory e) {
                r = e;
            }
        } else if (kind == 1) {
            try deposits.depositAny(hook, k, 1e20, tokenIn, 1e22, l0, l1, address(this), f) {
                ok = true;
            } catch (bytes memory e) {
                r = e;
            }
        } else if (kind == 2) {
            try deposits.depositThrough(
                hook, k, 1e20, Access0x1Deposits.Through(tokenIn, 1e22, executor, "", ""), address(this), f
            ) {
                ok = true;
            } catch (bytes memory e) {
                r = e;
            }
        } else {
            try deposits.unlockCallback(abi.encode(tokenIn, l0, uint256(1), l1, uint256(1))) {
                ok = true;
            } catch (bytes memory e) {
                r = e;
            }
        }
        nestedOk = ok;
        reason = r;
        if (!ok && rethrow) {
            assembly ("memory-safe") {
                revert(add(r, 0x20), mload(r))
            }
        }
    }
}

/// @dev A token that, the first time it is asked to move tokens by `transferFrom`, makes one call as itself to `target`,
///      keeps the outcome, and (only if that call went through) sends `topUpAmount` of `topUpToken` to `topUpTo` so that
///      the call it interrupted can finish.
contract StrangerDepositsGapsToken is MockERC20 {
    address public target;
    bytes public payload;
    address public topUpToken;
    address public topUpTo;
    uint256 public topUpAmount;
    bool public armed;
    bool public ok;
    bytes public reason;
    uint256 public fired;

    constructor() MockERC20("Hostile", "HST", 18) {}

    function arm(address target_, bytes calldata payload_, address token, address to, uint256 amount) external {
        (target, payload, topUpToken, topUpTo, topUpAmount, armed) = (target_, payload_, token, to, amount, true);
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        if (armed) {
            armed = false;
            fired++;
            bytes memory r;
            (ok, r) = target.call(payload);
            reason = r;
            if (ok && topUpAmount > 0) IERC20(topUpToken).transfer(topUpTo, topUpAmount);
        }
        return super.transferFrom(from, to, amount);
    }
}

/// @notice The setup the second round of stranger tests of Access0x1Deposits starts from: the first round's accounts and
///         pools, plus a third party that seeds pools, a hostile leg hook and a payer contract.
abstract contract StrangerDepositsGapsBase is StrangerPeripheryDepositsBase {
    using CurrencyLibrary for Currency;

    address internal seeder = makeAddr("strangerGapsSeeder");
    address internal thief = makeAddr("strangerGapsThief");

    /// @dev A pool (with `legHook` as its hook, or none) between two currencies, wide liquidity unless `liquidity` is
    ///      given smaller, at price 1.
    function _poolWithHook(Currency a, Currency b, address legHook, int256 liquidity, uint24 fee)
        internal
        returns (PoolKey memory k)
    {
        (Currency c0, Currency c1) = Currency.unwrap(a) < Currency.unwrap(b) ? (a, b) : (b, a);
        k = PoolKey(c0, c1, fee, TICK_SPACING, IHooks(legHook));
        manager.initialize(k, 79228162514264337593543950336); // price 1
        if (liquidity == 0) return k;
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
        liquidityRouter.modifyLiquidity{value: value}(k, ModifyLiquidityParams(-887220, 887220, liquidity, 0), "");
    }

    uint160 internal legHooks;

    /// @dev A leg hook placed at an address whose low 14 bits are 0xCC, wired to the deposits contract, a thief and a
    ///      bystander.
    function _legHook(address bystander) internal returns (StrangerDepositsGapsLegHook h) {
        legHooks++;
        address where = address(uint160(_flagAddress(0xCC)) + (legHooks << 16));
        vm.etch(where, type(StrangerDepositsGapsLegHook).runtimeCode);
        h = StrangerDepositsGapsLegHook(payable(where));
        h.wire(manager, deposits, permit2, hook, thief, bystander, address(exec));
    }

    /// @dev The first deposit of `k` on the real hook, by the seeder, so that later deposits are ordinary ones.
    function _seedPool(PoolKey memory k) internal {
        _token(k.currency0).mint(seeder, WIDE);
        _token(k.currency1).mint(seeder, WIDE);
        vm.startPrank(seeder);
        _token(k.currency0).approve(address(deposits), type(uint256).max);
        _token(k.currency1).approve(address(deposits), type(uint256).max);
        deposits.deposit(hook, k, 1e21, 1e22, 1e22, seeder, _approval());
        vm.stopPrank();
    }

    function _seedNativePool() internal {
        vm.deal(seeder, 1e25);
        _token(currency1).mint(seeder, WIDE);
        vm.startPrank(seeder);
        _token(currency1).approve(address(deposits), type(uint256).max);
        deposits.deposit{value: 1e22}(hook, keyN, 1e21, 1e22, 1e22, seeder, _approval());
        vm.stopPrank();
    }

    /// @dev What the deposits contract may have been left allowing, in every direction a leg or executor could use.
    function _noApprovalRemains(address token) internal view {
        assertEq(IERC20(token).allowance(address(deposits), address(hook)), 0, "the hook kept an approval");
        assertEq(IERC20(token).allowance(address(deposits), address(exec)), 0, "the executor kept an approval");
        assertEq(IERC20(token).allowance(address(deposits), address(manager)), 0, "the pool manager kept an approval");
        assertEq(IERC20(token).allowance(address(deposits), address(permit2)), 0, "permit2 kept an approval");
        assertEq(IERC20(token).allowance(address(deposits), thief), 0, "the thief holds an approval");
    }

    function _noApprovalRemainsAny() internal view {
        _noApprovalRemains(Currency.unwrap(currency0));
        _noApprovalRemains(Currency.unwrap(currency1));
        _noApprovalRemains(address(t));
    }
}
