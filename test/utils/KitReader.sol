// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";
import {BaseScript} from "script/base/BaseScript.sol";

/// @notice The scripts' settings reader, opened up so a test can call it.
contract KitReader is BaseScript {
    function read() external returns (Kit memory) {
        _readKit();
        return _kit();
    }

    function check(Kit memory k) external pure {
        _checkKit(k);
    }

    function setting(string memory key, uint256 max) external returns (uint256) {
        return _setting(key, max);
    }

    /// @dev The rules for `hook` from a given set of settings (as if config.toml had held them).
    function rulesFrom(Kit memory k, Access0x1V4Hook hook, address curator)
        external
        returns (Access0x1V4Hook.Rules memory)
    {
        kit = k;
        kitRead = true;
        return _kitRules(hook, curator);
    }

    function boundsFrom(Kit memory k, address strategy, uint32 maxAge)
        external
        returns (Access0x1Compass.Bounds memory)
    {
        kit = k;
        kitRead = true;
        Deployment memory d;
        d.strategy = strategy;
        return _kitBounds(d, maxAge);
    }

    /// @dev The curator split's private-file checks, on a file's text (as if it were deployments/split.private.json).
    function parseSplit(string memory json, string memory exampleJson, address deployer)
        external
        view
        returns (SplitEntry[] memory)
    {
        return _parseSplit(json, exampleJson, deployer);
    }

    function chainCurator(bool cow) external returns (address) {
        return _chainCurator(cow);
    }

    function splitFile() external returns (string memory) {
        return _splitFile();
    }
}
