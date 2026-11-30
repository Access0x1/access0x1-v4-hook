// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

/// @title MirrorFeed
/// @notice TEST ONLY, for Robinhood Chain testnet (46630): Chainlink publishes no Data Feeds there (toolkit knowledge/chainlink,
///         verified 2026-09-11), so the testnet kit prices its coins with this stand-in. Its keeper (a testnet-only key, run every
///         minute on the estate's server: fleet scripts/mirror-keeper) copies each new round of Chainlink's feed on Robinhood Chain
///         main network (4663), `source`: the same answer and the same updatedAt, so a price here is exactly as fresh as Chainlink's
///         there, weekends and market closes included. Its description says so on the explorer. Nothing on a main network ever
///         reads one: it refuses to be deployed on any chain but 46630 (and a local anvil, 31337).
/// @dev The Chainlink interface the gate reads (latestRoundData, getRoundData, decimals, description), with every round kept,
///      so the gate's jump guard compares against real earlier rounds exactly as on 4663. A round's time is the source round's
///      updatedAt, never later than this chain's block (a quiet testnet's clock may trail 4663's by seconds), and each round is
///      strictly newer than the last: a copy of a round already copied is refused, so a price cannot look fresher than it is.
contract MirrorFeed {
    struct Round {
        int256 answer;
        uint64 time;
    }

    address public immutable keeper;
    /// @notice The Chainlink feed on Robinhood Chain main network (4663) this one copies.
    address public immutable source;
    uint8 public immutable decimals;
    string public description;
    uint80 public latestRound;
    mapping(uint80 => Round) private _rounds;

    event Pushed(uint80 indexed roundId, int256 answer, uint256 time);

    error TestnetOnly();
    error NotKeeper();
    error BadAnswer();
    error NotNewer();
    error NoRound();

    constructor(address keeper_, address source_, uint8 decimals_, string memory description_, int256 first, uint256 firstAt) {
        if (block.chainid != 46630 && block.chainid != 31337) revert TestnetOnly();
        keeper = keeper_;
        source = source_;
        decimals = decimals_;
        description = description_;
        _push(first, firstAt);
    }

    /// @notice The keeper copies the source's latest round here: its answer and its updatedAt.
    function push(int256 answer, uint256 updatedAt) external {
        if (msg.sender != keeper) revert NotKeeper();
        _push(answer, updatedAt);
    }

    function _push(int256 answer, uint256 updatedAt) private {
        if (answer <= 0) revert BadAnswer();
        uint256 t = updatedAt > block.timestamp ? block.timestamp : updatedAt;
        if (t == 0 || t <= _rounds[latestRound].time) revert NotNewer();
        uint80 id = ++latestRound;
        _rounds[id] = Round(answer, uint64(t));
        emit Pushed(id, answer, t);
    }

    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        uint80 id = latestRound;
        Round memory r = _rounds[id];
        return (id, r.answer, r.time, r.time, id);
    }

    function getRoundData(uint80 roundId) external view returns (uint80, int256, uint256, uint256, uint80) {
        Round memory r = _rounds[roundId];
        if (r.time == 0) revert NoRound();
        return (roundId, r.answer, r.time, r.time, roundId);
    }

    function version() external pure returns (uint256) {
        return 0;
    }
}
