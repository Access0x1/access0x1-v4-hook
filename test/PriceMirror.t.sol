// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test, Vm} from "forge-std/Test.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IAggregator, ChainlinkSource} from "../src/price/ChainlinkSource.sol";
import {PriceRelay} from "../src/price/PriceRelay.sol";
import {PriceMirrorSender, PriceMirrorReceiver} from "../src/price/PriceMirror.sol";
import {Client} from "@chainlink/contracts-ccip/contracts/libraries/Client.sol";
import {IRouterClient} from "@chainlink/contracts-ccip/contracts/interfaces/IRouterClient.sol";
import {MockCCIPRouter} from "@chainlink/contracts-ccip/contracts/test/mocks/MockRouter.sol";
import {MockAggregator} from "./ChainlinkSource.t.sol";

contract SixDecimals {
    uint8 public decimals = 6;
}

contract RefusesEth {
    function call(PriceMirrorSender s) external payable {
        s.mirror{value: msg.value}();
    }
}

/// The CCIP mirror end to end, through Chainlink's own MockCCIPRouter (it delivers the message on the same chain,
/// as the destination router would, and names Sepolia as the source): a Data Feed's answer is read on one side,
/// carried as data only, checked at the receiver as the one (chain, sender) pair, and stored by the relay, which
/// then answers like the feed. Anyone pays the CCIP fee in the native coin and gets the rest back.
contract PriceMirrorTest is Test {
    uint64 constant SEPOLIA = 16015286601757825753; // the source selector MockCCIPRouter writes into every message
    uint64 constant DEST = 1234;
    uint256 constant FEE = 0.001 ether;

    MockCCIPRouter router;
    MockAggregator feed;
    PriceRelay relay;
    PriceMirrorReceiver receiver;
    PriceMirrorSender sender;
    address alice = makeAddr("alice");

    function setUp() public {
        vm.warp(1_800_000_000);
        router = new MockCCIPRouter();
        router.setFee(FEE);
        feed = new MockAggregator();
        feed.set(3000e8, block.timestamp - 30);
        // three contracts that each need the next one's address: relay (n), receiver (n + 1), sender (n + 2)
        uint256 n = vm.getNonce(address(this));
        address receiverAt = vm.computeCreateAddress(address(this), n + 1);
        address senderAt = vm.computeCreateAddress(address(this), n + 2);
        relay = new PriceRelay(address(0), bytes32(0), address(0), receiverAt, IAggregator(address(0)), 8, 1000, 1 hours);
        receiver = new PriceMirrorReceiver(address(router), SEPOLIA, senderAt, relay);
        sender = new PriceMirrorSender(
            IRouterClient(address(router)),
            IAggregator(address(feed)),
            DEST,
            address(receiver),
            Client._argsToBytes(Client.GenericExtraArgsV2({gasLimit: 200_000, allowOutOfOrderExecution: true}))
        );
        assertEq(address(receiver), receiverAt);
        assertEq(address(sender), senderAt);
        vm.deal(alice, 1 ether);
    }

    function _mirror(uint256 value) internal returns (bytes32) {
        vm.prank(alice);
        return sender.mirror{value: value}();
    }

    // ---- the path ----

    function test_mirror_carriesTheFeedsAnswerAcross_andTheRelayAnswersLikeTheFeed() public {
        _mirror(0.05 ether);
        assertEq(relay.price(), 3000e8);
        assertEq(relay.updatedAt(), block.timestamp - 30);
        (uint80 round, int256 answer,, uint256 updatedAt,) = relay.latestRoundData();
        (, int256 feedAnswer,, uint256 feedAt,) = feed.latestRoundData();
        assertEq(round, 1);
        assertEq(answer, feedAnswer);
        assertEq(updatedAt, feedAt);
        assertEq(relay.decimals(), feed.decimals());
        // the caller paid exactly the CCIP fee and got the rest back
        assertEq(alice.balance, 1 ether - FEE);
        assertEq(address(router).balance, FEE);
        assertEq(address(sender).balance, 0);
    }

    function testFuzz_whatArrivesIsWhatTheFeedSaid(int256 answer, uint256 age) public {
        answer = bound(answer, 1, 1e30);
        age = bound(age, 0, 1_000_000);
        feed.set(answer, block.timestamp - age);
        _mirror(FEE);
        assertEq(relay.price(), answer);
        assertEq(relay.updatedAt(), block.timestamp - age);
    }

    /// The hook's price source cannot tell a relayed feed from the feed: the same pair gives the same price.
    function test_aSourceReadingTheRelay_givesTheSamePriceAsOneReadingTheFeed() public {
        _mirror(FEE);
        MockAggregator usd = new MockAggregator();
        usd.set(1e8, block.timestamp - 10);
        Currency eth = Currency.wrap(address(0));
        Currency usdc = Currency.wrap(address(new SixDecimals()));
        ChainlinkSource direct = new ChainlinkSource(address(this), 0, IAggregator(address(0)));
        ChainlinkSource relayed = new ChainlinkSource(address(this), 0, IAggregator(address(0)));
        direct.addCoin(eth, IAggregator(address(feed)), 1 days);
        direct.addCoin(usdc, IAggregator(address(usd)), 1 days);
        relayed.addCoin(eth, IAggregator(address(relay)), 1 days);
        relayed.addCoin(usdc, IAggregator(address(usd)), 1 days);
        (uint160 a, uint256 atA) = direct.price(eth, usdc);
        (uint160 b, uint256 atB) = relayed.price(eth, usdc);
        assertGt(a, 0);
        assertEq(a, b);
        assertEq(atA, atB);
    }

    // ---- what the sender refuses ----

    function test_mirror_refusesWhatIsNotAPrice() public {
        int256[2] memory bad = [int256(0), -1];
        for (uint256 i; i < 2; ++i) {
            feed.set(bad[i], block.timestamp);
            vm.expectRevert(PriceMirrorSender.BadPrice.selector);
            _mirror(FEE);
        }
        feed.set(3000e8, 0);
        vm.expectRevert(PriceMirrorSender.BadPrice.selector);
        _mirror(FEE);
        feed.set(3000e8, block.timestamp + 1);
        vm.expectRevert(PriceMirrorSender.BadPrice.selector);
        _mirror(FEE);
        feed.set(3000e8, block.timestamp);
        vm.mockCall(address(feed), abi.encodeWithSignature("latestRoundData()"), abi.encode(uint80(0), int256(3000e8), block.timestamp, block.timestamp, uint80(0)));
        vm.expectRevert(PriceMirrorSender.BadPrice.selector);
        _mirror(FEE);
        assertEq(relay.round(), 0);
    }

    function test_mirror_refusesTooSmallAFee_anUnsupportedLane_andACallerThatRefusesItsChange() public {
        vm.expectRevert(PriceMirrorSender.FeeTooLow.selector);
        _mirror(FEE - 1);
        vm.mockCall(address(router), abi.encodeWithSelector(IRouterClient.isChainSupported.selector, DEST), abi.encode(false));
        vm.expectRevert(PriceMirrorSender.ChainNotSupported.selector);
        _mirror(FEE);
        vm.clearMockedCalls();
        RefusesEth r = new RefusesEth();
        vm.deal(address(r), 1 ether);
        vm.expectRevert(PriceMirrorSender.RefundFailed.selector);
        r.call{value: FEE + 1}(sender);
        r.call{value: FEE}(sender); // exactly the fee: no change to refuse
        assertEq(relay.price(), 3000e8);
    }

    // ---- what the receiver and the relay drop ----

    function test_aSecondSender_isRefusedByTheReceiver_andTheMessageFails() public {
        PriceMirrorSender other = new PriceMirrorSender(IRouterClient(address(router)), IAggregator(address(feed)), DEST, address(receiver), "");
        vm.deal(address(this), 1 ether);
        vm.expectRevert(
            abi.encodeWithSelector(
                MockCCIPRouter.ReceiverError.selector, abi.encodeWithSelector(PriceMirrorReceiver.WrongSource.selector)
            )
        );
        other.mirror{value: FEE}();
        assertEq(relay.round(), 0);
    }

    function test_anOlderOrWildPrice_isDroppedWithAnEvent_andTheMessageDoesNotFail() public {
        _mirror(FEE);
        // the same answer again (not newer): dropped
        vm.recordLogs();
        _mirror(FEE);
        assertEq(_rejected(vm.getRecordedLogs()), 1);
        // a jump of 20% inside the hour: dropped
        feed.set(3600e8, block.timestamp);
        vm.recordLogs();
        _mirror(FEE);
        assertEq(_rejected(vm.getRecordedLogs()), 1);
        assertEq(relay.price(), 3000e8);
        // within 10%: stored
        feed.set(3290e8, block.timestamp);
        _mirror(FEE);
        assertEq(relay.price(), 3290e8);
        // after the window a real move is accepted
        vm.warp(block.timestamp + 1 hours + 1);
        feed.set(4000e8, block.timestamp);
        _mirror(FEE);
        assertEq(relay.price(), 4000e8);
    }

    function test_aReceiverForAnotherChain_refusesAMessageFromThisOne() public {
        uint256 n = vm.getNonce(address(this));
        address senderAt = vm.computeCreateAddress(address(this), n + 1);
        PriceMirrorReceiver elsewhere = new PriceMirrorReceiver(address(router), SEPOLIA + 1, senderAt, relay);
        PriceMirrorSender s = new PriceMirrorSender(IRouterClient(address(router)), IAggregator(address(feed)), DEST, address(elsewhere), "");
        assertEq(address(s), senderAt);
        vm.deal(address(this), 1 ether);
        vm.expectRevert(
            abi.encodeWithSelector(
                MockCCIPRouter.ReceiverError.selector, abi.encodeWithSelector(PriceMirrorReceiver.WrongSource.selector)
            )
        );
        s.mirror{value: FEE}();
    }

    function _rejected(Vm.Log[] memory logs) internal view returns (uint256 n) {
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(receiver) && logs[i].topics[0] == PriceMirrorReceiver.Rejected.selector) ++n;
        }
    }

    receive() external payable {}
}
