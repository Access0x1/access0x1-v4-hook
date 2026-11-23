// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

/// @title IHuman
/// @notice One question: is this address a verified human right now.
interface IHuman {
    function isHuman(address account) external view returns (bool);
}
