// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

/// @notice A stand-in Chainlink feed for local runs only (anvil): 8 decimals, the answer and its time set by whoever deployed it.
contract DemoFeed {
    address internal immutable setter = msg.sender;
    int256 internal answer;
    uint256 internal updatedAt;

    function decimals() external pure returns (uint8) {
        return 8;
    }

    function set(int256 a) external {
        require(msg.sender == setter, "not the setter");
        answer = a;
        updatedAt = block.timestamp;
    }

    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        return (1, answer, updatedAt, updatedAt, 1);
    }
}
