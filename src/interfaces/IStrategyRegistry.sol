// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

/// @notice What a pool's strategy registry answers: does it list `curator`.
interface IStrategyRegistry {
    function listed(address curator) external view returns (bool);
}
