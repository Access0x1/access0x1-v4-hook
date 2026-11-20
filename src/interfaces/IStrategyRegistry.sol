// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

/// @notice What a pool's strategy registry (M10) answers: does it list `curator`.
interface IStrategyRegistry {
    function listed(address curator) external view returns (bool);
}
