// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {IAggregator} from "../src/price/ChainlinkSource.sol";
import {PriceRelay} from "../src/price/PriceRelay.sol";
import {PriceMirrorReceiver} from "../src/price/PriceMirror.sol";
import {Client} from "@chainlink/contracts-ccip/contracts/libraries/Client.sol";
import {IAny2EVMMessageReceiver} from "@chainlink/contracts-ccip/contracts/interfaces/IAny2EVMMessageReceiver.sol";
import {IReceiver} from "@chainlink/contracts/cre/src/v1/interfaces/IReceiver.sol";
import {MockAggregator} from "./ChainlinkSource.t.sol";

/// The relay's doors: only Chainlink's forwarder with the right workflow, only the CCIP mirror from the
/// right chain and sender, or the feed itself; and no price that is old, future or a wild jump.
contract PriceRelayTest is Test {
    address forwarder = makeAddr("forwarder");
    address router = makeAddr("ccip router");
    address workflowOwner = makeAddr("workflow owner");
    bytes32 constant WORKFLOW = keccak256("price workflow");
    uint64 constant SOURCE = 111;
    address sender = makeAddr("mirror sender");
    MockAggregator feed = new MockAggregator();
    PriceRelay relay;
    PriceMirrorReceiver receiver;

    function setUp() public {
        vm.warp(1_800_000_000);
        // the receiver's address is needed by the relay and the other way round: deploy the receiver at a known address
        address receiverAt = vm.computeCreateAddress(address(this), vm.getNonce(address(this)) + 1);
        relay = new PriceRelay(forwarder, WORKFLOW, workflowOwner, receiverAt, IAggregator(address(feed)), 8, 1000, 1 hours);
        receiver = new PriceMirrorReceiver(router, SOURCE, sender, relay);
        assertEq(address(receiver), receiverAt);
    }

    function _metadata(bytes32 id, address owner) internal pure returns (bytes memory) {
        return abi.encodePacked(id, bytes10("price"), owner, bytes2(0));
    }

    function test_onReport_onlyTheForwarderWithTheRightWorkflow_andOnlyASaneNewerPrice() public {
        bytes memory report = abi.encode(int256(100e8), block.timestamp - 10);
        vm.expectRevert(PriceRelay.NotForwarder.selector);
        relay.onReport(_metadata(WORKFLOW, workflowOwner), report);
        vm.startPrank(forwarder);
        vm.expectRevert(PriceRelay.WrongWorkflow.selector);
        relay.onReport(_metadata(keccak256("another"), workflowOwner), report);
        vm.expectRevert(PriceRelay.WrongWorkflow.selector);
        relay.onReport(_metadata(WORKFLOW, address(this)), report);
        relay.onReport(_metadata(WORKFLOW, workflowOwner), report);
        (uint80 round, int256 answer,, uint256 updatedAt,) = relay.latestRoundData();
        assertEq(round, 1);
        assertEq(answer, 100e8);
        assertEq(updatedAt, block.timestamp - 10);

        vm.expectRevert(PriceRelay.NotNewer.selector); // the same time again
        relay.onReport(_metadata(WORKFLOW, workflowOwner), report);
        vm.expectRevert(PriceRelay.FromTheFuture.selector);
        relay.onReport(_metadata(WORKFLOW, workflowOwner), abi.encode(int256(100e8), block.timestamp + 1));
        vm.expectRevert(PriceRelay.BadPrice.selector);
        relay.onReport(_metadata(WORKFLOW, workflowOwner), abi.encode(int256(0), block.timestamp));
        vm.expectRevert(PriceRelay.JumpTooLarge.selector); // more than 10% in one update
        relay.onReport(_metadata(WORKFLOW, workflowOwner), abi.encode(int256(111e8), block.timestamp));
        relay.onReport(_metadata(WORKFLOW, workflowOwner), abi.encode(int256(110e8), block.timestamp));
        // after the window a real move is accepted: the relay cannot be frozen for ever by one large move
        vm.warp(block.timestamp + 1 hours + 1);
        relay.onReport(_metadata(WORKFLOW, workflowOwner), abi.encode(int256(200e8), block.timestamp));
        vm.stopPrank();
    }

    /// The layout is the one Chainlink's KeystoneForwarder passes on: exactly 64 bytes, id at 0, owner at 42.
    /// A forwarder asks by ERC-165 whether the receiver takes reports before it calls it.
    function test_onReport_metadataIsTheForwardersSixtyFourBytes_andTheInterfacesAreChainlinksOwn() public {
        bytes memory report = abi.encode(int256(100e8), block.timestamp);
        vm.startPrank(forwarder);
        vm.expectRevert(PriceRelay.WrongWorkflow.selector); // one byte short
        relay.onReport(abi.encodePacked(WORKFLOW, bytes10("price"), workflowOwner, bytes1(0)), report);
        vm.expectRevert(PriceRelay.WrongWorkflow.selector); // one byte long
        relay.onReport(abi.encodePacked(WORKFLOW, bytes10("price"), workflowOwner, bytes3(0)), report);
        vm.expectRevert(PriceRelay.WrongWorkflow.selector); // the owner one byte to the left
        relay.onReport(abi.encodePacked(WORKFLOW, bytes9("price"), workflowOwner, bytes3(0)), report);
        relay.onReport(_metadata(WORKFLOW, workflowOwner), report);
        vm.stopPrank();
        assertEq(relay.price(), 100e8);
        assertTrue(relay.supportsInterface(type(IReceiver).interfaceId));
        assertTrue(receiver.supportsInterface(type(IAny2EVMMessageReceiver).interfaceId));
        assertFalse(relay.supportsInterface(0xffffffff));
    }

    function test_mirrorAndPoke_onlyTheRouterFromTheRightChainAndSender_andAnyoneMayPokeTheFeed() public {
        Client.Any2EVMMessage memory m = Client.Any2EVMMessage({
            messageId: bytes32(uint256(1)),
            sourceChainSelector: SOURCE,
            sender: abi.encode(sender),
            data: abi.encode(int256(50e8), block.timestamp - 5),
            destTokenAmounts: new Client.EVMTokenAmount[](0)
        });
        vm.expectRevert(PriceMirrorReceiver.NotRouter.selector);
        receiver.ccipReceive(m);
        vm.expectRevert(PriceRelay.NotMirror.selector);
        relay.write(50e8, block.timestamp);
        vm.startPrank(router);
        m.sourceChainSelector = SOURCE + 1;
        vm.expectRevert(PriceMirrorReceiver.WrongSource.selector);
        receiver.ccipReceive(m);
        m.sourceChainSelector = SOURCE;
        m.sender = abi.encode(address(this));
        vm.expectRevert(PriceMirrorReceiver.WrongSource.selector);
        receiver.ccipReceive(m);
        m.sender = abi.encode(sender);
        receiver.ccipReceive(m);
        assertEq(relay.price(), 50e8);
        receiver.ccipReceive(m); // the same message again: dropped by the relay, not a failed message
        assertEq(relay.round(), 1);
        vm.stopPrank();

        feed.set(52e8, block.timestamp);
        vm.prank(makeAddr("anyone"));
        relay.poke();
        assertEq(relay.price(), 52e8);
        assertEq(relay.updatedAt(), block.timestamp);
    }
}
