// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IAggregator} from "./ChainlinkSource.sol";
import {PriceRelay} from "./PriceRelay.sol";

// The CCIP shapes this file needs, declared here because @chainlink/contracts-ccip is not installed in this
// repository. They follow Chainlink's Client library and IRouterClient; before any deployment, install the
// package, import the originals instead, and compile against them.
library Client {
    struct EVMTokenAmount {
        address token;
        uint256 amount;
    }

    struct EVM2AnyMessage {
        bytes receiver;
        bytes data;
        EVMTokenAmount[] tokenAmounts;
        address feeToken;
        bytes extraArgs;
    }

    struct Any2EVMMessage {
        bytes32 messageId;
        uint64 sourceChainSelector;
        bytes sender;
        bytes data;
        EVMTokenAmount[] destTokenAmounts;
    }
}

interface IRouterClient {
    function isChainSupported(uint64 destChainSelector) external view returns (bool);
    function getFee(uint64 destChainSelector, Client.EVM2AnyMessage memory message) external view returns (uint256);
    function ccipSend(uint64 destChainSelector, Client.EVM2AnyMessage calldata message)
        external
        payable
        returns (bytes32);
}

/// @title PriceMirrorSender
/// @notice Lives on the chain that HAS the Chainlink Data Feed. Anyone may call `mirror`: it reads the feed
///         and sends the answer and its time, data only, over Chainlink CCIP to the receiver on the other
///         chain. The caller pays the CCIP fee in the native coin; what is not needed is refunded.
///         Immutable, no owner, holds nothing between calls.
contract PriceMirrorSender {
    IRouterClient public immutable router;
    IAggregator public immutable feed;
    uint64 public immutable destinationSelector;
    address public immutable receiver;
    /// @dev CCIP extraArgs for this lane, built off chain for the lane's CCIP version and fixed at deployment.
    bytes public extraArgs;

    event Mirrored(bytes32 indexed messageId, int256 price, uint256 updatedAt);

    error ZeroAddress();
    error ChainNotSupported();
    error BadPrice();
    error FeeTooLow();
    error RefundFailed();

    constructor(IRouterClient router_, IAggregator feed_, uint64 destinationSelector_, address receiver_, bytes memory extraArgs_) {
        if (address(router_) == address(0) || address(feed_) == address(0) || receiver_ == address(0)) {
            revert ZeroAddress();
        }
        router = router_;
        feed = feed_;
        destinationSelector = destinationSelector_;
        receiver = receiver_;
        extraArgs = extraArgs_;
    }

    function mirror() external payable returns (bytes32 messageId) {
        if (!router.isChainSupported(destinationSelector)) revert ChainNotSupported();
        (uint80 roundId, int256 answer,, uint256 updatedAt,) = feed.latestRoundData();
        if (roundId == 0 || answer <= 0 || updatedAt == 0 || updatedAt > block.timestamp) revert BadPrice();
        Client.EVM2AnyMessage memory message = Client.EVM2AnyMessage({
            receiver: abi.encode(receiver),
            data: abi.encode(answer, updatedAt),
            tokenAmounts: new Client.EVMTokenAmount[](0),
            feeToken: address(0), // the native coin
            extraArgs: extraArgs
        });
        uint256 fee = router.getFee(destinationSelector, message);
        if (msg.value < fee) revert FeeTooLow();
        messageId = router.ccipSend{value: fee}(destinationSelector, message);
        emit Mirrored(messageId, answer, updatedAt);
        if (msg.value > fee) {
            (bool ok,) = msg.sender.call{value: msg.value - fee}("");
            if (!ok) revert RefundFailed();
        }
    }
}

/// @title PriceMirrorReceiver
/// @notice Lives on the chain WITHOUT a feed. It accepts a CCIP message only from this chain's router, and
///         only from the one source chain and sender fixed at deployment (checked as a pair), and writes the
///         price into the PriceRelay. Immutable, no owner.
contract PriceMirrorReceiver {
    address public immutable router;
    uint64 public immutable sourceSelector;
    address public immutable sourceSender;
    PriceRelay public immutable relay;

    /// @notice The relay refused the price (older than what it has, from the future, or too large a jump).
    ///         The message is not failed for it: a late or out-of-order price is simply dropped.
    event Rejected(bytes32 indexed messageId, bytes reason);

    error ZeroAddress();
    error NotRouter();
    error WrongSource();

    constructor(address router_, uint64 sourceSelector_, address sourceSender_, PriceRelay relay_) {
        if (router_ == address(0) || sourceSender_ == address(0) || address(relay_) == address(0)) revert ZeroAddress();
        router = router_;
        sourceSelector = sourceSelector_;
        sourceSender = sourceSender_;
        relay = relay_;
    }

    function ccipReceive(Client.Any2EVMMessage calldata message) external {
        if (msg.sender != router) revert NotRouter();
        if (
            message.sourceChainSelector != sourceSelector || message.sender.length != 32
                || abi.decode(message.sender, (address)) != sourceSender
        ) revert WrongSource();
        (int256 price, uint256 updatedAt) = abi.decode(message.data, (int256, uint256));
        try relay.write(price, updatedAt) {}
        catch (bytes memory reason) {
            emit Rejected(message.messageId, reason);
        }
    }

    /// @notice ERC-165: IAny2EVMMessageReceiver (the ccipReceive selector) and ERC-165 itself.
    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId == this.ccipReceive.selector || interfaceId == 0x01ffc9a7;
    }
}
