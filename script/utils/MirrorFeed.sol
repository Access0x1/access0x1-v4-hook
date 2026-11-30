// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

/// @title MirrorFeed
/// @notice TEST ONLY, for Robinhood Chain testnet (46630): Chainlink publishes no Data Feeds there (toolkit knowledge/chainlink,
///         verified 2026-09-11), so the testnet kit prices its coins with this stand-in. Its keeper copies the ANSWER that
///         Chainlink's feed on Robinhood Chain main network (4663) gives at the moment of the push; the time of a round is the
///         time of the push. Its description says so on the explorer. Nothing on a main network ever reads one: it refuses to be
///         deployed on any chain but 46630 (and a local anvil, 31337).
/// @dev The Chainlink interface the gate reads (latestRoundData, getRoundData, decimals, description), with every round kept,
///      so the gate's jump guard compares against real earlier rounds exactly as on 4663.
contract MirrorFeed {
    struct Round {
        int256 answer;
        uint64 time;
    }

    address public immutable keeper;
    uint8 public immutable decimals;
    string public description;
    uint80 public latestRound;
    mapping(uint80 => Round) private _rounds;

    event Pushed(uint80 indexed roundId, int256 answer, uint256 time);

    error TestnetOnly();
    error NotKeeper();
    error BadAnswer();
    error NoRound();

    constructor(address keeper_, uint8 decimals_, string memory description_, int256 first) {
        if (block.chainid != 46630 && block.chainid != 31337) revert TestnetOnly();
        keeper = keeper_;
        decimals = decimals_;
        description = description_;
        _push(first);
    }

    /// @notice The keeper copies the 4663 feed's latest answer here.
    function push(int256 answer) external {
        if (msg.sender != keeper) revert NotKeeper();
        _push(answer);
    }

    function _push(int256 answer) private {
        if (answer <= 0) revert BadAnswer();
        uint80 id = ++latestRound;
        _rounds[id] = Round(answer, uint64(block.timestamp));
        emit Pushed(id, answer, block.timestamp);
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
