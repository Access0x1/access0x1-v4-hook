// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

/// A stand-in for a Chainlink feed, for a LOCAL FORK only: script/robinhood.sh puts this code at a real feed's address on
/// its anvil fork, holding that feed's last real answer, decimals and round, when the rehearsal of the pools stage runs a
/// day ahead (the gate's wait) at a time the stock market is shut and the real feed has stopped printing. Every round
/// answers the same value at the fork's clock, so the gate's age and jump checks pass on the real answer. It never goes
/// to a live chain: the wrapper sets it with anvil_setCode and says so in its output.
contract FreshFeed {
    uint256 internal _answer; // slot 0: the real feed's last answer
    uint256 internal _decimals; // slot 1
    uint256 internal _round; // slot 2: the real feed's last round id

    function decimals() external view returns (uint8) {
        return uint8(_decimals);
    }

    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        return (uint80(_round), int256(_answer), block.timestamp, block.timestamp, uint80(_round));
    }

    function getRoundData(uint80 roundId) external view returns (uint80, int256, uint256, uint256, uint80) {
        return (roundId, int256(_answer), block.timestamp, block.timestamp, roundId);
    }
}
