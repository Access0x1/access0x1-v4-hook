// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

/// @title ForkFeed
/// @notice A fork-only stand-in for a Chainlink feed, for script/seed-and-earn.sh. Its runtime code is written over a
///         real feed's address on a local anvil fork (anvil_setCode), never deployed and never on a live chain.
/// @dev Why: the seed rehearsal moves Chainlink's ETH/USD answer (a market move) and then waits out the fee's vest
///      period (a week of simulated time). A real feed's last round would be a week old by then, and every priced
///      action would rightly stop on a stale price. So on the fork the feed answers what the rehearsal wrote and dates
///      it now. The answer and the decimals are read from two slots of their own (hashed names), so the proxy's own
///      storage at the same address is never read as either. The rehearsal first writes the real feed's own answer and
///      decimals here, so the run starts at Chainlink's real price at the fork's block.
contract ForkFeed {
    bytes32 internal constant ANSWER_SLOT = keccak256("access0x1-v4-hook fork feed: answer");
    bytes32 internal constant DECIMALS_SLOT = keccak256("access0x1-v4-hook fork feed: decimals");

    function decimals() external view returns (uint8 d) {
        bytes32 s = DECIMALS_SLOT;
        assembly ("memory-safe") {
            d := sload(s)
        }
    }

    function latestRoundData() external view returns (uint80, int256 answer, uint256, uint256, uint80) {
        bytes32 s = ANSWER_SLOT;
        assembly ("memory-safe") {
            answer := sload(s)
        }
        return (1, answer, block.timestamp, block.timestamp, 1);
    }
}
