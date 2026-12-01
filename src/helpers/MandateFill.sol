// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {SafeCast} from "@uniswap/v4-core/src/libraries/SafeCast.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {Mandate} from "../Mandate.sol";
import {IReactor, IReactorCallback, IWETH9, ResolvedOrder, SignedOrder, OutputToken} from "../interfaces/IUniswapX.sol";

/// @title MandateFill
/// @notice Fills UniswapX orders out of Mandate pools. A swapper signs one UniswapX order (no gas); anyone may call `fill`
///         with that order and a path of Mandate pools; the order's input is swapped through the path, every output of the
///         order is paid, and the caller keeps what is left (at least `minKeep`, or nothing happens). The swap pays the
///         pools' fee to their liquidity providers like any other swap.
/// @dev Beside the hook, never in it. No owner, no pause, no setting: the hook, the reactors and WETH are fixed at deploy.
///      It holds nothing between calls: whatever a fill leaves here is sent to that fill's caller before `fill` returns.
contract MandateFill is IReactorCallback, IUnlockCallback, ReentrancyGuardTransient {
    using SafeERC20 for IERC20;

    Mandate public immutable hook;
    IPoolManager public immutable manager;
    /// @notice The only reactors this contract fills for (UniswapX's own, per network). Unused ones are zero.
    address public immutable reactor0;
    address public immutable reactor1;
    address public immutable reactor2;
    /// @notice Wrapped ether on this network, or zero: lets an order in or out in WETH use a pool's native ETH.
    IWETH9 public immutable weth;

    /// @notice At most this many pools in one path.
    uint256 public constant MAX_HOPS = 4;

    /// @dev Transient: the reactor of the fill in progress (zero outside one). Only it may call `reactorCallback`.
    bytes32 private constant RUN_SLOT = keccak256("mandate.fill.run");

    event Filled(
        bytes32 indexed orderHash,
        address indexed caller,
        address indexed reactor,
        uint256 paid,
        uint256 owed,
        uint256 kept
    );

    error BadSetup();
    error NotReactor();
    error NotYourCall();
    error NotManager();
    error BadPath();
    error NotMandatePool();
    error OneOrderOnly();
    error NoOutputs();
    error MixedOutputs();
    error WrongOutput();
    error ShortArrival();
    error KeepTooSmall();
    error SendFailed();
    error NotExpected();

    /// @param reactors one to three UniswapX reactors; every one must have code and none may repeat
    constructor(Mandate hook_, address[] memory reactors, IWETH9 weth_) {
        if (address(hook_).code.length == 0) revert BadSetup();
        if (reactors.length == 0 || reactors.length > 3) revert BadSetup();
        for (uint256 i; i < reactors.length; ++i) {
            if (reactors[i].code.length == 0) revert BadSetup();
            for (uint256 j; j < i; ++j) {
                if (reactors[j] == reactors[i]) revert BadSetup();
            }
        }
        if (address(weth_) != address(0) && address(weth_).code.length == 0) revert BadSetup();
        hook = hook_;
        manager = hook_.poolManager();
        reactor0 = reactors[0];
        reactor1 = reactors.length > 1 ? reactors[1] : address(0);
        reactor2 = reactors.length > 2 ? reactors[2] : address(0);
        weth = weth_;
    }

    /// @notice True for a reactor this contract fills for.
    function isReactor(address reactor) public view returns (bool) {
        return reactor != address(0) && (reactor == reactor0 || reactor == reactor1 || reactor == reactor2);
    }

    /// @notice Fills `order` on `reactor` through `path`, a list of Mandate pools from the order's input to its output.
    ///         The caller keeps what the swap returns past the order's outputs, and nothing happens unless that is at
    ///         least `minKeep`.
    function fill(address reactor, SignedOrder calldata order, PoolKey[] calldata path, uint256 minKeep)
        external
        nonReentrant
    {
        if (!isReactor(reactor)) revert NotReactor();
        uint256 hops = path.length;
        if (hops == 0 || hops > MAX_HOPS) revert BadPath();
        for (uint256 i; i < hops; ++i) {
            if (address(path[i].hooks) != address(hook)) revert NotMandatePool();
        }
        _setRun(reactor);
        IReactor(reactor).executeWithCallback(order, abi.encode(path, minKeep, msg.sender));
        _setRun(address(0));
        // the reactor refunds to its caller any ETH it holds after a fill: it is the caller's, like the keep
        uint256 left = address(this).balance;
        if (left != 0) _sendNative(msg.sender, left);
    }

    /// @inheritdoc IReactorCallback
    function reactorCallback(ResolvedOrder[] calldata orders, bytes calldata data) external {
        address reactor = _run(); // zero outside a fill, and no caller is address zero
        if (msg.sender != reactor) revert NotYourCall();
        if (orders.length != 1) revert OneOrderOnly();
        (PoolKey[] memory path, uint256 minKeep, address caller) = abi.decode(data, (PoolKey[], uint256, address));
        ResolvedOrder calldata o = orders[0];
        (address outToken, uint256 owed) = _owed(o.outputs);

        // what came in: the reactor moved the order's input here before calling back
        uint256 amountIn = o.input.amount;
        if (IERC20(o.input.token).balanceOf(address(this)) < amountIn) revert ShortArrival();
        Currency sell = _sell(o.input.token, amountIn);
        (uint256 paid, uint256 got, Currency bought) =
            abi.decode(manager.unlock(abi.encode(path, sell, amountIn)), (uint256, uint256, Currency));
        if (got < owed + minKeep) revert KeepTooSmall();
        _payOutputs(reactor, outToken, owed, bought);

        // the caller keeps the rest, and any input the path did not use
        _pay(bought, caller, got - owed);
        _pay(sell, caller, amountIn - paid);
        emit Filled(o.hash, caller, reactor, paid, owed, got - owed);
    }

    /// @dev What the order owes: every output in one token (the path's last currency, or WETH where that is native ETH).
    function _owed(OutputToken[] calldata outputs) private pure returns (address outToken, uint256 owed) {
        uint256 n = outputs.length;
        if (n == 0) revert NoOutputs();
        outToken = outputs[0].token;
        for (uint256 i; i < n; ++i) {
            if (outputs[i].token != outToken) revert MixedOutputs();
            owed += outputs[i].amount;
        }
    }

    /// @dev The pool currency the input is sold as: the token itself, or native ETH for WETH (unwrapped here). Which pool
    ///      side it is, the path's first pool checks.
    function _sell(address token, uint256 amount) private returns (Currency) {
        // the input is never address zero (its balance was read above), so with no WETH set nothing unwraps
        if (token == address(weth)) {
            weth.withdraw(amount);
            return Currency.wrap(address(0));
        }
        return Currency.wrap(token);
    }

    /// @dev Pays the outputs in the bought currency: native ETH straight to the reactor; a token (or WETH wrapped from the
    ///      pool's native ETH) by an exact approval the reactor spends.
    function _payOutputs(address reactor, address outToken, uint256 owed, Currency bought) private {
        bool wrapOut = bought.isAddressZero() && outToken != address(0);
        if (wrapOut ? outToken != address(weth) : outToken != Currency.unwrap(bought)) revert WrongOutput();
        if (outToken == address(0)) {
            _sendNative(reactor, owed);
        } else {
            if (wrapOut) weth.deposit{value: owed}();
            IERC20(outToken).forceApprove(reactor, owed);
        }
    }

    /// @dev The path's swaps inside the PoolManager's unlock: exact input along the path, the first input paid from what
    ///      this contract holds, the last output taken here. The amounts in between net to zero inside the manager.
    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        if (msg.sender != address(manager)) revert NotManager();
        (PoolKey[] memory path, Currency sell, uint256 amountIn) = abi.decode(data, (PoolKey[], Currency, uint256));
        Currency current = sell;
        uint256 amount = amountIn;
        uint256 paid;
        for (uint256 i; i < path.length; ++i) {
            PoolKey memory key = path[i];
            bool zeroForOne;
            if (current == key.currency0) zeroForOne = true;
            else if (!(current == key.currency1)) revert BadPath();
            BalanceDelta delta = manager.swap(
                key,
                SwapParams({
                    zeroForOne: zeroForOne,
                    amountSpecified: -SafeCast.toInt256(amount),
                    sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
                }),
                ""
            );
            // exact input: the sold side is owed to the pool (negative), the bought side to us (positive). Read the other
            // way, a cast below wraps to a figure no settle or take can meet, and the whole fill reverts.
            if (i == 0) paid = uint256(uint128(-(zeroForOne ? delta.amount0() : delta.amount1())));
            amount = uint256(uint128(zeroForOne ? delta.amount1() : delta.amount0()));
            current = zeroForOne ? key.currency1 : key.currency0;
        }
        manager.sync(sell);
        if (sell.isAddressZero()) {
            manager.settle{value: paid}();
        } else {
            IERC20(Currency.unwrap(sell)).safeTransfer(address(manager), paid);
            manager.settle();
        }
        manager.take(current, address(this), amount);
        return abi.encode(paid, amount, current);
    }

    function _pay(Currency c, address to, uint256 amount) private {
        if (amount == 0) return;
        if (c.isAddressZero()) _sendNative(to, amount);
        else IERC20(Currency.unwrap(c)).safeTransfer(to, amount);
    }

    function _sendNative(address to, uint256 amount) private {
        (bool ok,) = to.call{value: amount}("");
        if (!ok) revert SendFailed();
    }

    function _setRun(address reactor) private {
        bytes32 slot = RUN_SLOT;
        assembly ("memory-safe") {
            tstore(slot, reactor)
        }
    }

    function _run() private view returns (address reactor) {
        bytes32 slot = RUN_SLOT;
        assembly ("memory-safe") {
            reactor := tload(slot)
        }
    }

    /// @dev ETH comes only from the PoolManager (a take), WETH (an unwrap) and a reactor (its refund), and only during a fill.
    receive() external payable {
        if (_run() == address(0)) revert NotExpected();
        if (msg.sender != address(manager) && msg.sender != address(weth) && !isReactor(msg.sender)) {
            revert NotExpected();
        }
    }
}
