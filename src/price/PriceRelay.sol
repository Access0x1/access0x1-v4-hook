// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IReceiver} from "@chainlink/contracts/cre/src/v1/interfaces/IReceiver.sol";
import {IAggregator} from "./ChainlinkSource.sol";

/// @title PriceRelay
/// @notice A Chainlink price for a chain that has no Data Feed of its own. It answers like a feed
///         (`decimals`, `latestRoundData`), so ChainlinkSource can point at a feed or at a relay.
///         Immutable, no owner. A price gets in by exactly three doors, all of them Chainlink:
///           1 `onReport`  a report of ONE Chainlink CRE workflow, delivered by the chain's forwarder
///           2 `write`     the CCIP mirror of a Data Feed on another chain (the fallback where CRE is absent)
///           3 `poke`      anyone: re-read a Data Feed on THIS chain, where one exists
/// @dev Every door ends in `_store`: a positive price, a time that only moves forward and is not in the
///      future, and a bound on how far one update may jump. The hook's own maxAge check then decides whether
///      the stored price is fresh enough to use; a relay that stops being written simply goes stale.
contract PriceRelay is IReceiver, IAggregator {
    /// @notice The CRE forwarder allowed to deliver reports (KeystoneForwarder on a live chain). Zero = door closed.
    address public immutable forwarder;
    /// @notice The one workflow whose reports count, and the account that owns it.
    bytes32 public immutable workflowId;
    address public immutable workflowOwner;
    /// @notice The CCIP receiver allowed to write. Zero = door closed.
    address public immutable mirror;
    /// @notice A Data Feed on this chain that `poke` re-reads. Zero = door closed.
    IAggregator public immutable sourceFeed;
    uint8 public immutable decimals;
    /// @notice The most one update may differ from the last price, in basis points...
    uint256 public immutable maxJumpBps;
    /// @notice ...unless the last price is older than this: a real move is then accepted, a single bad print is not.
    uint256 public immutable jumpWindow;

    int256 public price;
    uint64 public updatedAt;
    uint80 public round;

    event PriceStored(int256 price, uint256 updatedAt, uint80 round);

    error NotForwarder();
    error WrongWorkflow();
    error NotMirror();
    error NoSourceFeed();
    error BadPrice();
    error NotNewer();
    error FromTheFuture();
    error JumpTooLarge();

    constructor(
        address forwarder_,
        bytes32 workflowId_,
        address workflowOwner_,
        address mirror_,
        IAggregator sourceFeed_,
        uint8 decimals_,
        uint256 maxJumpBps_,
        uint256 jumpWindow_
    ) {
        forwarder = forwarder_;
        workflowId = workflowId_;
        workflowOwner = workflowOwner_;
        mirror = mirror_;
        sourceFeed = sourceFeed_;
        decimals = decimals_;
        maxJumpBps = maxJumpBps_;
        jumpWindow = jumpWindow_;
    }

    /// @notice Door 1: a CRE report, `abi.encode(int256 price, uint256 timestamp)`. Only from the forwarder, and
    ///         only for the one workflow id and owner fixed at deployment.
    function onReport(bytes calldata metadata, bytes calldata report) external override {
        if (msg.sender != forwarder) revert NotForwarder();
        // The metadata is what Chainlink's KeystoneForwarder passes on (read at chainlink-evm e640e1c,
        // cre/src/v1/KeystoneForwarder.sol: rawReport[45:109], 64 bytes): the workflow id (workflow_cid,
        // 32 bytes), the workflow name (10), the workflow owner (20), the report id (2).
        if (metadata.length != 64) revert WrongWorkflow();
        if (bytes32(metadata[0:32]) != workflowId || address(bytes20(metadata[42:62])) != workflowOwner) {
            revert WrongWorkflow();
        }
        (int256 newPrice, uint256 timestamp) = abi.decode(report, (int256, uint256));
        _store(newPrice, timestamp);
    }

    /// @notice Door 2: the CCIP mirror writes what it received from the Data Feed's chain.
    function write(int256 newPrice, uint256 timestamp) external {
        if (msg.sender != mirror) revert NotMirror();
        _store(newPrice, timestamp);
    }

    /// @notice Door 3: anyone re-reads the Data Feed on this chain. No keeper is needed and nobody is trusted:
    ///         the price and its time are the feed's own.
    function poke() external {
        if (address(sourceFeed) == address(0)) revert NoSourceFeed();
        (uint80 roundId, int256 answer,, uint256 timestamp,) = sourceFeed.latestRoundData();
        if (roundId == 0) revert BadPrice();
        _store(answer, timestamp);
    }

    /// @notice The same answer shape as a Chainlink Data Feed.
    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        return (round, price, updatedAt, updatedAt, round);
    }

    /// @notice ERC-165: the forwarder asks whether this contract takes reports.
    function supportsInterface(bytes4 interfaceId) external pure override returns (bool) {
        return interfaceId == type(IReceiver).interfaceId || interfaceId == 0x01ffc9a7;
    }

    function _store(int256 newPrice, uint256 timestamp) private {
        if (newPrice <= 0) revert BadPrice();
        if (timestamp <= updatedAt) revert NotNewer();
        if (timestamp > block.timestamp) revert FromTheFuture();
        int256 last = price;
        if (last != 0 && block.timestamp - updatedAt <= jumpWindow) {
            uint256 jump = uint256(newPrice > last ? newPrice - last : last - newPrice);
            if (jump * 10_000 > uint256(last) * maxJumpBps) revert JumpTooLarge();
        }
        price = newPrice;
        updatedAt = uint64(timestamp);
        round += 1;
        emit PriceStored(newPrice, timestamp, round);
    }
}
