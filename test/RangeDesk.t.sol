// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {Store} from "../src/libraries/Store.sol";
import {Intents} from "../src/libraries/Intents.sol";
import {RangeDesk, IArrakisExecutorSource} from "../src/helpers/RangeDesk.sol";

/// Stands in for Arrakis's manager: the one read the desk makes.
contract FakeArrakisManager is IArrakisExecutorSource {
    address public universalExecutor;

    function set(address e) external {
        universalExecutor = e;
    }
}

/// Chooses and then asks the desk about the digest it just used, inside ONE call, so transient storage is still there.
contract ChooseThenAsk {
    function run(RangeDesk desk, PoolKey calldata key, int24 width, uint256 deadline, bytes32 digest)
        external
        returns (bytes4)
    {
        desk.choose(key, width, deadline);
        return desk.isValidSignature(digest, "");
    }
}

/// RANGE DESK: a contract curator that lets a chooser, Arrakis's executor or one CRE workflow choose a pool's width,
/// and nothing else. Black box: every test drives the desk from the outside and reads the hook's book.
contract RangeDeskTest is Fixture {
    using PoolIdLibrary for PoolKey;

    RangeDesk desk;
    FakeArrakisManager arrakis;
    address opener = makeAddr("opener");
    address chooser = makeAddr("chooser");
    address executor = makeAddr("arrakis-executor");
    address forwarder = makeAddr("forwarder");
    bytes32 constant WORKFLOW = keccak256("range-chooser");
    address workflowOwner = makeAddr("workflow-owner");

    function setUp() public override {
        super.setUp();
        arrakis = new FakeArrakisManager();
        arrakis.set(executor);
        desk = new RangeDesk(hook, opener, chooser, arrakis, forwarder, WORKFLOW, workflowOwner);
        vm.prank(opener);
        desk.open(key, _deskSettings(), 1200);
        _fund(alice);
        _join(alice, 1e18);
        vm.roll(block.number + 1);
    }

    function _deskSettings() internal view returns (Store.Settings memory s) {
        s = _settings();
        s.curator = address(desk);
        s.feeCapBps = 0;
    }

    function _metadata(bytes32 wf, address owner) internal pure returns (bytes memory) {
        return abi.encodePacked(wf, bytes10("range"), owner, bytes2(0));
    }

    function _width() internal view returns (int24) {
        Store.Book memory b = hook.bookOf(id);
        return b.upper - b.lower;
    }

    // ---- opening ----

    function test_open_onlyTheOpener_onlyNamingTheDesk_andNeverPayingIt() public {
        PoolKey memory k = _keyWith(500, 60);
        vm.prank(stranger);
        vm.expectRevert(RangeDesk.NotOpener.selector);
        desk.open(k, _deskSettings(), 1200);

        Store.Settings memory paid = _deskSettings();
        paid.feeCapBps = 1000;
        vm.prank(opener);
        vm.expectRevert(RangeDesk.PaysTheCurator.selector);
        desk.open(k, paid, 1200);

        Store.Settings memory other = _deskSettings();
        other.curator = opener; // the hook makes the opener (the desk) the curator, so naming anyone else is refused
        vm.prank(opener);
        vm.expectRevert();
        desk.open(k, other, 1200);

        vm.prank(opener);
        desk.open(k, _deskSettings(), 1200);
        assertEq(hook.settingsOf(k.toId()).curator, address(desk));
    }

    // ---- choosing ----

    function test_choose_theChooser_movesTheRange_once() public {
        uint256 deadline = block.timestamp + 1 hours;
        vm.expectEmit(address(desk));
        emit RangeDesk.Chosen(id, 600, chooser);
        vm.prank(chooser);
        desk.choose(key, 600, deadline);
        assertEq(_width(), 600);
        assertEq(hook.bookOf(id).nonce, 1);
        assertGt(_rangeLiquidity(), 0);

        vm.prank(chooser); // one move per block, as for any curator
        vm.expectRevert(IMandate.AlreadyMoved.selector);
        desk.choose(key, 1200, deadline);
    }

    function test_choose_arrakisExecutor_chooses_andFollowsArrakisWhenItChangesExecutor() public {
        uint256 deadline = block.timestamp + 1 hours;
        vm.prank(executor);
        desk.choose(key, 1800, deadline);
        assertEq(_width(), 1800);

        address next = makeAddr("next-executor");
        arrakis.set(next);
        vm.roll(block.number + 1);
        vm.prank(executor); // the old executor is out the moment Arrakis names another
        vm.expectRevert(RangeDesk.NotChooser.selector);
        desk.choose(key, 600, deadline);
        vm.prank(next);
        desk.choose(key, 600, deadline);
        assertEq(_width(), 600);
    }

    function test_choose_aStranger_andAddressZero_areRefused() public {
        uint256 deadline = block.timestamp + 1 hours;
        vm.prank(stranger);
        vm.expectRevert(RangeDesk.NotChooser.selector);
        desk.choose(key, 600, deadline);
        assertFalse(desk.isChooser(address(0)));

        // a desk with no chooser and Arrakis's door closed: nobody chooses by hand
        RangeDesk shut = new RangeDesk(
            hook, opener, address(0), IArrakisExecutorSource(address(0)), forwarder, WORKFLOW, workflowOwner
        );
        assertFalse(shut.isChooser(address(0)));
        assertFalse(shut.isChooser(executor));
    }

    function test_choose_theHookStillHoldsTheBounds_andTheDeadline() public {
        uint256 deadline = block.timestamp + 1 hours;
        vm.startPrank(chooser);
        vm.expectRevert(IMandate.OutOfBounds.selector);
        desk.choose(key, 12_000, deadline); // wider than widthMax
        vm.expectRevert(IMandate.OutOfBounds.selector);
        desk.choose(key, 120, deadline); // narrower than widthMin
        vm.expectRevert(IMandate.Expired.selector);
        desk.choose(key, 600, block.timestamp - 1);
        vm.stopPrank();
        assertEq(_width(), 1200);
    }

    // ---- the confidential workflow's door ----

    function test_onReport_theOneWorkflow_choosesTheWidth() public {
        bytes memory report = abi.encode(key, int24(2400), block.timestamp + 1 hours);
        vm.expectEmit(address(desk));
        emit RangeDesk.Chosen(id, 2400, forwarder);
        vm.prank(forwarder);
        desk.onReport(_metadata(WORKFLOW, workflowOwner), report);
        assertEq(_width(), 2400);
    }

    function test_onReport_anyoneButTheForwarder_orAnotherWorkflow_isRefused() public {
        bytes memory report = abi.encode(key, int24(2400), block.timestamp + 1 hours);
        vm.prank(stranger);
        vm.expectRevert(RangeDesk.NotForwarder.selector);
        desk.onReport(_metadata(WORKFLOW, workflowOwner), report);

        vm.startPrank(forwarder);
        vm.expectRevert(RangeDesk.WrongWorkflow.selector);
        desk.onReport(_metadata(keccak256("other"), workflowOwner), report);
        vm.expectRevert(RangeDesk.WrongWorkflow.selector);
        desk.onReport(_metadata(WORKFLOW, stranger), report);
        vm.expectRevert(RangeDesk.WrongWorkflow.selector);
        desk.onReport(abi.encodePacked(WORKFLOW, workflowOwner), report); // 52 bytes, not the forwarder's 64
        vm.stopPrank();
        assertEq(_width(), 1200);

        RangeDesk shut = new RangeDesk(hook, opener, chooser, arrakis, address(0), WORKFLOW, workflowOwner);
        vm.prank(address(0));
        vm.expectRevert(RangeDesk.NotForwarder.selector);
        shut.onReport(_metadata(WORKFLOW, workflowOwner), report);
    }

    /// The 64 bytes of metadata exactly as CRE lays them out: rawReport[45:109] of the report the CLI built for
    /// cre/range-chooser on 2026-11-30 (its placeholder workflow id 0x11..11, name "ff1f972d3a", owner 0xaa..aa, report id 1).
    function test_onReport_takesTheMetadataCreBuilds() public {
        bytes memory meta =
            hex"111111111111111111111111111111111111111111111111111111111111111166663166393732643361aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa0001";
        bytes32 wf = bytes32(0x1111111111111111111111111111111111111111111111111111111111111111);
        address owner = 0xaAaAaAaaAaAaAaaAaAAAAAAAAaaaAaAaAaaAaaAa;
        RangeDesk d = new RangeDesk(hook, opener, address(0), IArrakisExecutorSource(address(0)), forwarder, wf, owner);
        PoolKey memory k = _keyWith(500, 60);
        Store.Settings memory s = _settings();
        s.curator = address(d);
        s.feeCapBps = 0;
        vm.prank(opener);
        d.open(k, s, 1200);
        vm.prank(alice);
        hook.join(k, 1e18, type(uint256).max, type(uint256).max, alice, block.timestamp);
        vm.roll(block.number + 1);
        vm.prank(forwarder);
        d.onReport(meta, abi.encode(k, int24(600), block.timestamp + 600));
        assertEq(hook.bookOf(k.toId()).upper - hook.bookOf(k.toId()).lower, 600);
    }

    function test_supportsInterface_answersForReports() public view {
        assertTrue(desk.supportsInterface(0x805f2132)); // IReceiver.onReport
        assertTrue(desk.supportsInterface(0x01ffc9a7));
        assertFalse(desk.supportsInterface(0xffffffff));
    }

    // ---- the desk stands behind nothing else ----

    function test_theDesksApproval_cannotBeBorrowed() public {
        uint256 deadline = block.timestamp + 1 hours;
        // outside its own call the desk approves no digest at all
        assertEq(desk.isValidSignature(bytes32(0), ""), bytes4(0xffffffff));
        assertEq(desk.isValidSignature(keccak256("anything"), ""), bytes4(0xffffffff));
        // a stranger cannot send a width in the desk's name, nor for anyone
        vm.startPrank(stranger);
        vm.expectRevert(IMandate.NotSender.selector);
        hook.steer(key, 600, address(desk), deadline, "");
        vm.expectRevert(IMandate.BadSignature.selector);
        hook.steer(key, 600, address(0), deadline, "");
        vm.stopPrank();
        assertEq(_width(), 1200);
    }

    /// The approval the desk gives lasts exactly its own steer call: asked in the same call right after, it is gone.
    function test_theApproval_isGoneTheMomentTheSteerReturns() public {
        ChooseThenAsk probe = new ChooseThenAsk();
        RangeDesk d =
            new RangeDesk(hook, opener, address(probe), IArrakisExecutorSource(address(0)), address(0), 0, address(0));
        PoolKey memory k = _keyWith(500, 60);
        Store.Settings memory s = _settings();
        s.curator = address(d);
        s.feeCapBps = 0;
        vm.prank(opener);
        d.open(k, s, 1200);
        vm.prank(alice);
        hook.join(k, 1e18, type(uint256).max, type(uint256).max, alice, block.timestamp);
        vm.roll(block.number + 1);
        uint256 deadline = block.timestamp + 1 hours;
        bytes32 used = Intents.digest(address(hook), k.toId(), 600, address(d), 0, deadline);
        assertEq(probe.run(d, k, 600, deadline, used), bytes4(0xffffffff));
        assertEq(hook.bookOf(k.toId()).upper - hook.bookOf(k.toId()).lower, 600);
    }

    function test_providersLeaveWithEverything_whoeverChooses() public {
        vm.prank(executor);
        desk.choose(key, 600, block.timestamp + 1 hours);
        uint256 held = _shares(alice);
        _exit(alice, held);
        assertEq(_shares(alice), 0);
        assertEq(token0.balanceOf(address(desk)), 0);
        assertEq(token1.balanceOf(address(desk)), 0);
    }

    /// Any width inside the pool's bounds on the spacing grid is placed; anything outside is refused.
    function testFuzz_choose_insideTheBounds_isPlaced(int24 width) public {
        width = int24(bound(width, 600, 6000));
        width = width - (width % (2 * SPACING));
        if (width < 600) width = 600;
        vm.prank(chooser);
        desk.choose(key, width, block.timestamp + 1 hours);
        assertEq(_width(), width);
    }
}
