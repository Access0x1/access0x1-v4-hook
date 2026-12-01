// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

/// @dev UniswapX's own structs (Uniswap/UniswapX src/base/ReactorStructs.sol at eb7ce07), with `ERC20` and the interface
///      types written as `address`: the ABI is the same, so the reactor's calls decode here unchanged.
struct OrderInfo {
    address reactor;
    address swapper;
    uint256 nonce;
    uint256 deadline;
    address additionalValidationContract;
    bytes additionalValidationData;
}

struct InputToken {
    address token;
    uint256 amount;
    uint256 maxAmount;
}

struct OutputToken {
    address token;
    uint256 amount;
    address recipient;
}

struct ResolvedOrder {
    OrderInfo info;
    InputToken input;
    OutputToken[] outputs;
    bytes sig;
    bytes32 hash;
}

struct SignedOrder {
    bytes order;
    bytes sig;
}

/// @dev UniswapX src/interfaces/IReactor.sol (the two calls a fill contract makes).
interface IReactor {
    function executeWithCallback(SignedOrder calldata order, bytes calldata callbackData) external payable;
    function executeBatchWithCallback(SignedOrder[] calldata orders, bytes calldata callbackData) external payable;
}

/// @dev UniswapX src/interfaces/IReactorCallback.sol: the reactor calls its caller back after it has moved the inputs to
///      it, and before it pulls the outputs from it (an approval per output, or native ETH sent to the reactor).
interface IReactorCallback {
    function reactorCallback(ResolvedOrder[] calldata resolvedOrders, bytes calldata callbackData) external;
}

/// @dev Wrapped ether.
interface IWETH9 {
    function deposit() external payable;
    function withdraw(uint256 amount) external;
}
