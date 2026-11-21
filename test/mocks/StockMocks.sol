// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

/// A Chainlink feed stand-in with a history: every `set` is a new round, and the round before stays readable.
contract MockFeed {
    struct Round {
        int256 answer;
        uint256 updatedAt;
    }

    uint8 public decimals = 8;
    uint80 public latest;
    mapping(uint80 => Round) public rounds;

    function setDecimals(uint8 decimals_) external {
        decimals = decimals_;
    }

    function set(int256 answer, uint256 updatedAt) external {
        latest += 1;
        rounds[latest] = Round(answer, updatedAt);
    }

    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        Round memory r = rounds[latest];
        return (latest, r.answer, r.updatedAt, r.updatedAt, latest);
    }

    /// A round that was never written reverts, as a real proxy does for an unknown round.
    function getRoundData(uint80 id) external view returns (uint80, int256, uint256, uint256, uint80) {
        Round memory r = rounds[id];
        require(r.updatedAt != 0, "no round");
        return (id, r.answer, r.updatedAt, r.updatedAt, id);
    }
}

/// A Robinhood Chain stock token stand-in: an ERC-20 with the two ERC-8056 reads StockGate makes. Its reads can be
/// made to revert (mode 1) or to burn all the gas they are given (mode 2).
contract MockStock is MockERC20 {
    bool private _paused;
    uint256 private _effectiveAt;
    uint8 public mode;

    constructor(string memory name_, string memory symbol_) MockERC20(name_, symbol_, 18) {}

    function setPaused(bool paused_) external {
        _paused = paused_;
    }

    function setEffectiveAt(uint256 effectiveAt_) external {
        _effectiveAt = effectiveAt_;
    }

    function setMode(uint8 mode_) external {
        mode = mode_;
    }

    function oraclePaused() external view returns (bool) {
        _misbehave();
        return _paused;
    }

    function effectiveAt() external view returns (uint256) {
        _misbehave();
        return _effectiveAt;
    }

    function _misbehave() private view {
        if (mode == 1) revert("broken");
        if (mode == 2) {
            uint256 x;
            // runs out of gas: the loop never ends while there is gas left
            while (gasleft() > 0) {
                x += 1;
            }
        }
    }
}
