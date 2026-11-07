// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";

/// @notice Holds a pool's bounds and what it has seen in storage, as the hook does, and calls the linked Compass library
///         on them. The fields are set the way `open` and `observe` set them (a symbolic check chooses the values).
contract HalmosCompassHarness {
    Access0x1Compass.Bounds internal b;
    Access0x1Compass.Seen internal s;

    function setBounds(uint24 wMin, uint24 wMax, uint24 oMax, uint24 maxAge) external {
        b.wMin = wMin;
        b.wMax = wMax;
        b.oMax = oMax;
        b.maxAge = maxAge;
    }

    function setSeen(int24 spacing, int24 priceTick, uint24 vol) external {
        s.spacing = spacing;
        s.priceTick = priceTick;
        s.vol = vol;
    }

    function allows(int24 centre, int24 lower, int24 upper) external view returns (bool) {
        return Access0x1Compass.allows(b, s, centre, lower, upper);
    }

    function observe(int24 tick) external {
        Access0x1Compass.observe(s, tick);
    }

    function vol() external view returns (uint24) {
        return s.vol;
    }

    function priceTick() external view returns (int24) {
        return s.priceTick;
    }
}
