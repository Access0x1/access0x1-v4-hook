// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {IAggregator} from "../src/price/ChainlinkSource.sol";
import {PriceRelay} from "../src/price/PriceRelay.sol";
import {PriceMirrorSender, PriceMirrorReceiver} from "../src/price/PriceMirror.sol";
import {IRouterClient} from "@chainlink/contracts-ccip/contracts/interfaces/IRouterClient.sol";
import {MockAggregator} from "./ChainlinkSource.t.sol";

/// A feed that has never answered: round 0.
contract NoRoundYet {
    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        return (0, 3000e8, block.timestamp, block.timestamp, 0);
    }
}

/// The relay's third door and the mirror's constructors, at their edges: a relay with no feed of its own cannot be
/// poked, a feed that has never answered is no price, and neither half of the mirror can be built with a missing part.
contract PriceRelayEdgesTest is Test {
    function setUp() public {
        vm.warp(1_800_000_000);
    }

    function _relay(IAggregator feed) internal returns (PriceRelay) {
        return new PriceRelay(address(0), bytes32(0), address(0), makeAddr("mirror"), feed, 8, 1000, 1 hours);
    }

    function test_poke_withNoFeedOfItsOwn_isRefused() public {
        PriceRelay relay = _relay(IAggregator(address(0)));
        vm.expectRevert(PriceRelay.NoSourceFeed.selector);
        relay.poke();
        assertEq(relay.round(), 0);
    }

    function test_poke_aFeedThatHasNeverAnswered_isNoPrice() public {
        PriceRelay relay = _relay(IAggregator(address(new NoRoundYet())));
        vm.expectRevert(PriceRelay.BadPrice.selector);
        relay.poke();
        assertEq(relay.price(), 0);
    }

    function test_theMirror_cannotBeBuiltWithAMissingPart() public {
        IRouterClient router = IRouterClient(makeAddr("router"));
        IAggregator feed = IAggregator(address(new MockAggregator()));
        address receiver = makeAddr("receiver");
        vm.expectRevert(PriceMirrorSender.ZeroAddress.selector);
        new PriceMirrorSender(IRouterClient(address(0)), feed, 1, receiver, "");
        vm.expectRevert(PriceMirrorSender.ZeroAddress.selector);
        new PriceMirrorSender(router, IAggregator(address(0)), 1, receiver, "");
        vm.expectRevert(PriceMirrorSender.ZeroAddress.selector);
        new PriceMirrorSender(router, feed, 1, address(0), "");

        PriceRelay relay = _relay(feed);
        address sender = makeAddr("sender");
        vm.expectRevert(PriceMirrorReceiver.ZeroAddress.selector);
        new PriceMirrorReceiver(address(0), 1, sender, relay);
        vm.expectRevert(PriceMirrorReceiver.ZeroAddress.selector);
        new PriceMirrorReceiver(address(router), 1, address(0), relay);
        vm.expectRevert(PriceMirrorReceiver.ZeroAddress.selector);
        new PriceMirrorReceiver(address(router), 1, sender, PriceRelay(address(0)));
    }
}
