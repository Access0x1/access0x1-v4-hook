// SPDX-License-Identifier: UNLICENSED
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

/// A feed that answers from constants: the cheapest a feed can be, so a test can leave a call almost no work after a
/// stock token's read (the guard against a caller's gas choosing the answer must not depend on feeds being costly).
contract CheapFeed {
    uint8 public constant decimals = 8;
    int256 public immutable answer;
    uint256 public immutable time;

    constructor(int256 answer_, uint256 time_) {
        answer = answer_;
        time = time_;
    }

    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        return (2, answer, time, time, 2);
    }

    function getRoundData(uint80 id) external view returns (uint80, int256, uint256, uint256, uint80) {
        return (id, answer, time, time, id);
    }
}

/// A Robinhood Chain stock token stand-in: an ERC-20 with the two ERC-8056 reads StockGate makes. Its reads can be
/// made to revert (mode 1), to burn all the gas they are given (mode 2), or to revert cheaply when given less than
/// `need` gas (mode 3: a read whose outcome depends on the gas the caller chose; the issuer can upgrade the real code).
contract MockStock is MockERC20 {
    bool private _paused;
    uint8 public mode;
    uint64 public need; // one slot with the two above, so a read costs one cold load
    uint256 private _effectiveAt;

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

    function setNeed(uint64 need_) external {
        need = need_;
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
        if (mode == 4) {
            // the call succeeds and answers no bytes at all
            assembly ("memory-safe") {
                return(0, 0)
            }
        }
        if (mode == 5) {
            // the call succeeds and answers 31 bytes, each 0x01: one byte short of a word
            assembly ("memory-safe") {
                mstore(0, 0x0101010101010101010101010101010101010101010101010101010101010101)
                return(0, 31)
            }
        }
        if (mode == 1) revert("broken");
        if (mode == 3 && gasleft() < need) revert("short");
        if (mode == 2) {
            uint256 x;
            // runs out of gas: the loop never ends while there is gas left
            while (gasleft() > 0) {
                x += 1;
            }
        }
    }
}

/// A stock token whose issuer can pause it: while paused, every transfer reverts (what a pausable token's `pause()`
/// does). The price reads keep answering.
contract PausingStock is MockStock {
    bool public paused;
    /// ERC-8056: underlying shares per token now, and from the last scheduled change on (18 decimals).
    uint256 public uiMultiplier = 1e18;
    uint256 public newUIMultiplier = 1e18;

    function setMultipliers(uint256 now_, uint256 next_) external {
        uiMultiplier = now_;
        newUIMultiplier = next_;
    }

    constructor(string memory name_, string memory symbol_) MockStock(name_, symbol_) {}

    function setTransfersPaused(bool paused_) external {
        paused = paused_;
    }

    function transfer(address to, uint256 amount) public override returns (bool) {
        require(!paused, "token paused");
        return super.transfer(to, amount);
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        require(!paused, "token paused");
        return super.transferFrom(from, to, amount);
    }
}
