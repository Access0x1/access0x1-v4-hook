// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

/// @title FeeBook
/// @notice The maths of SETTLE UP (pseudocode/02-ARCHITECTURE.md, section 4): CLAWBACK, then VEST, then FEE.
///         Pure: it works on a copy of a pool's marks and says how many fee shares to burn, release and mint.
/// @dev Every rounding is for the providers: a fee and a release round down, a clawback rounds up.
library FeeBook {
    /// @notice The scale of a value ratio (1e18 is "exactly what doing nothing would hold").
    uint256 internal constant ONE = 1e18;
    uint256 internal constant BPS = 10_000;
    /// @notice The most a curator may ever take of a gain: 20%.
    uint256 internal constant MAX_FEE_BPS = 2_000;

    /// @param hwm the high-water mark: the best value ratio so far. A fee is paid only above it. It never falls.
    /// @param clawBase the bottom of the clawback window: the mark where the oldest unreleased fee started.
    /// @param clawTop the top of the window: the ratio at the last fee, lowered by each clawback.
    /// @param unvested the curator's fee shares that are not released yet.
    /// @param vestLast when vesting was last counted.
    /// @param vestEnd when everything unreleased is released.
    struct Marks {
        uint256 hwm;
        uint256 clawBase;
        uint256 clawTop;
        uint256 unvested;
        uint64 vestLast;
        uint64 vestEnd;
    }

    /// @notice The marks of a pool nobody has joined yet.
    function fresh() internal pure returns (Marks memory m) {}

    /// @notice CLAWBACK: the unreleased fee shares to burn because the ratio fell inside the window.
    function clawback(Marks memory m, uint256 ratio) internal pure returns (uint256 burned) {}

    /// @notice VEST: the unreleased fee shares that time has earned.
    function vest(Marks memory m, uint256 time) internal pure returns (uint256 released) {}

    /// @notice FEE: the new fee shares for a ratio above the mark, at most `capBps` of the gain.
    function fee(Marks memory m, uint256 ratio, uint256 supply, uint256 capBps, uint256 time, uint256 vestPeriod)
        internal
        pure
        returns (uint256 minted)
    {}

    /// @notice SETTLE UP, in the one order the design allows. `supply` is the share supply before it.
    function settle(Marks memory m, uint256 ratio, uint256 supply, uint256 capBps, uint256 time, uint256 vestPeriod)
        internal
        pure
        returns (uint256 burned, uint256 released, uint256 minted)
    {}
}
