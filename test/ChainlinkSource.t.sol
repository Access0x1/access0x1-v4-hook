// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {ChainlinkSource, IAggregator} from "../src/price/ChainlinkSource.sol";
import {Price} from "../src/libraries/Price.sol";

contract MockAggregator {
    uint8 public decimals = 8;
    int256 public answer;
    uint256 public updatedAt;

    function set(int256 answer_, uint256 updatedAt_) external {
        answer = answer_;
        updatedAt = updatedAt_;
    }

    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        return (1, answer, updatedAt, updatedAt, 1);
    }
}

/// The one guard that matters for money: the price the hook gets is the feeds' price, and a stale or
/// not-yet-active feed is no price.
contract ChainlinkSourceTest is Fixture {
    ChainlinkSource chainlink;
    MockAggregator feed0 = new MockAggregator();
    MockAggregator feed1 = new MockAggregator();
    Currency c0;
    Currency c1;

    function setUp() public override {
        super.setUp();
        chainlink = new ChainlinkSource(address(this), 10 minutes, IAggregator(address(0)));
        (c0, c1) = (key.currency0, key.currency1);
        feed0.set(2000e8, NOW);
        feed1.set(1e8, NOW);
        chainlink.addCoin(c0, IAggregator(address(feed0)));
        chainlink.addCoin(c1, IAggregator(address(feed1)));
    }

    function test_price_isTheFeedsPriceInRawUnits_afterTheWait_andStaleIsNoPrice() public {
        (bool live,) = Price.read(address(chainlink), c0, c1, 3600);
        assertFalse(live, "a coin counts only after the public wait");
        vm.warp(NOW + 10 minutes);
        (bool ok, uint160 sqrtP) = Price.read(address(chainlink), c0, c1, 3600);
        assertTrue(ok);
        // 2000 USD over 1 USD, scaled by the tokens' decimals: price = 2000 x 10^d1 / 10^d0
        uint256 d0 = token0.decimals();
        uint256 d1 = token1.decimals();
        uint256 price = uint256(sqrtP) * sqrtP / 2 ** 96 * 10 ** d0 / 10 ** d1; // x 2^96
        assertApproxEqRel(price, 2000 * 2 ** 96, 1e12);
        // the OLDER feed decides: one fresh feed does not make a stale pair live
        vm.warp(NOW + 3601);
        feed0.set(2000e8, block.timestamp);
        (ok,) = Price.read(address(chainlink), c0, c1, 3600);
        assertFalse(ok);
    }

    function test_addCoin_isOwnerOnlyAndAddOnly() public {
        vm.prank(stranger);
        vm.expectRevert(ChainlinkSource.NotOwner.selector);
        chainlink.addCoin(Currency.wrap(address(1)), IAggregator(address(feed0)));
        vm.expectRevert(ChainlinkSource.AlreadyAdded.selector);
        chainlink.addCoin(c0, IAggregator(address(feed1)));
    }
}
