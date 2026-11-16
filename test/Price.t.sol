// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {Price} from "../src/libraries/Price.sol";
import {SettablePrice, RevertingPrice, GasBurningPrice, MalformedPrice} from "./mocks/PriceSources.sol";

contract PriceTest is Test {
    uint160 constant P = 2 ** 96;
    uint256 constant MAX_AGE = 3600;
    uint256 constant NOW = 1_800_000_000;
    Currency constant C0 = Currency.wrap(address(0x1111));
    Currency constant C1 = Currency.wrap(address(0x2222));

    SettablePrice source;

    function setUp() public {
        vm.warp(NOW);
        source = new SettablePrice();
        source.set(P, NOW);
    }

    function _read(address from) internal view returns (bool live, uint160 sqrtP) {
        return Price.read(from, C0, C1, MAX_AGE);
    }

    function test_aFreshPrice_isLive() public view {
        (bool live, uint160 sqrtP) = _read(address(source));
        assertTrue(live);
        assertEq(sqrtP, P);
    }

    function test_aZeroPrice_isNoPrice() public {
        source.set(0, NOW);
        (bool live, uint160 sqrtP) = _read(address(source));
        assertFalse(live);
        assertEq(sqrtP, 0);
    }

    function test_aPriceFromTheFuture_isNoPrice() public {
        source.set(P, NOW + 1);
        (bool live,) = _read(address(source));
        assertFalse(live);
    }

    function test_aPriceExactlyMaxAgeOld_isLive_oneSecondOlderIsNot() public {
        source.set(P, NOW - MAX_AGE);
        (bool live,) = _read(address(source));
        assertTrue(live);
        source.set(P, NOW - MAX_AGE - 1);
        (live,) = _read(address(source));
        assertFalse(live);
    }

    function test_aPriceOutsideV4sRange_isNoPrice() public {
        source.set(TickMath.MIN_SQRT_PRICE - 1, NOW);
        (bool live,) = _read(address(source));
        assertFalse(live);
        source.set(TickMath.MAX_SQRT_PRICE, NOW);
        (live,) = _read(address(source));
        assertFalse(live);
        source.set(TickMath.MIN_SQRT_PRICE, NOW);
        (live,) = _read(address(source));
        assertTrue(live);
    }

    function test_aRevertingSource_isNoPrice() public {
        (bool live,) = _read(address(new RevertingPrice()));
        assertFalse(live);
    }

    function test_anAddressWithNoCode_isNoPrice() public view {
        (bool live,) = _read(address(0xDEAD));
        assertFalse(live);
    }

    function test_aMalformedAnswer_isNoPrice() public {
        (bool live,) = _read(address(new MalformedPrice(1, NOW))); // one word
        assertFalse(live);
        (live,) = _read(address(new MalformedPrice(3, NOW))); // three words
        assertFalse(live);
        (live,) = _read(address(new MalformedPrice(2, NOW))); // a price wider than 160 bits
        assertFalse(live);
    }

    /// A source that burns gas is cut off at the cap; the caller keeps the rest and carries on.
    function test_aGasBurningSource_isNoPrice_andCostsAtMostTheCap() public {
        address burner = address(new GasBurningPrice());
        uint256 before = gasleft();
        (bool live,) = _read(burner);
        uint256 used = before - gasleft();
        assertFalse(live);
        assertLt(used, Price.READ_GAS + 10_000);
    }

    function testFuzz_liveExactlyWhenFreshAndInRange(uint160 sqrtP, uint256 updatedAt, uint256 maxAge) public {
        maxAge = bound(maxAge, 1, Price.MAX_PRICE_AGE);
        updatedAt = bound(updatedAt, NOW - 2 * Price.MAX_PRICE_AGE, NOW + 1000);
        source.set(sqrtP, updatedAt);
        (bool live, uint160 got) = Price.read(address(source), C0, C1, maxAge);
        bool expected = sqrtP >= TickMath.MIN_SQRT_PRICE && sqrtP < TickMath.MAX_SQRT_PRICE && updatedAt <= NOW
            && NOW - updatedAt <= maxAge;
        assertEq(live, expected);
        assertEq(got, expected ? sqrtP : 0);
    }
}
