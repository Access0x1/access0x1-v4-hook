// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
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

/// RANGE DESK: a contract curator that lets Arrakis's executor or one CRE workflow choose a pool's width, and nothing
/// else; its pools pay their lists, and what the curator's fee leaves at the desk goes on to the payee. Black box: every
/// test drives the desk from the outside and reads the hook's book and ledger.
contract RangeDeskTest is Fixture {
    using PoolIdLibrary for PoolKey;

    RangeDesk desk;
    FakeArrakisManager arrakis;
    address opener = makeAddr("opener");
    address executor = makeAddr("arrakis-executor");
    address forwarder = makeAddr("forwarder");
    address workflowOwner = makeAddr("workflow-owner");
    address payee = makeAddr("payee");
    address owner1 = makeAddr("owner-1");
    address pot = makeAddr("pot");
    address swapper = makeAddr("swapper");
    /// The 10 name bytes CRE writes for a workflow: the ASCII of the first 10 hex characters of sha256(name).
    bytes10 constant NAME = bytes10("ff1f972d3a");

    function setUp() public override {
        super.setUp();
        arrakis = new FakeArrakisManager();
        arrakis.set(executor);
        desk = new RangeDesk(hook, opener, arrakis, forwarder, workflowOwner, NAME, payee);
        vm.prank(opener);
        desk.open(key, _deskSettings(address(desk)), 1200, _noLists());
        _fund(alice);
        _join(alice, 1e18);
        vm.roll(block.number + 1);
    }

    function _deskSettings(address d) internal view returns (Store.Settings memory s) {
        s = _settings();
        s.curator = d;
    }

    /// Settings for a pool that pays its lists: a 10% slice of every swap fee for the share list.
    function _paySettings(address d) internal view returns (Store.Settings memory s) {
        s = _deskSettings(d);
        s.shareBps = 1000;
    }

    function _noLists() internal pure returns (Store.Lists memory) {
        return Store.Lists(new address[](0), new uint16[](0), new address[](0), new uint16[](0));
    }

    /// The live pools' shape: the owner at 9/10 of its weight, the pot at 1000, the same list for both (two copies, so a
    /// test can change one list without the other).
    function _payLists() internal view returns (Store.Lists memory l) {
        (address[] memory to, uint16[] memory bps) = _payList();
        (address[] memory to2, uint16[] memory bps2) = _payList();
        l = Store.Lists(to, bps, to2, bps2);
    }

    function _payList() internal view returns (address[] memory to, uint16[] memory bps) {
        to = new address[](2);
        bps = new uint16[](2);
        to[0] = owner1;
        bps[0] = 8100;
        to[1] = pot;
        bps[1] = 1000;
    }

    function _metadata(bytes32 wf, bytes10 name, address owner) internal pure returns (bytes memory) {
        return abi.encodePacked(wf, name, owner, bytes2(0x0001));
    }

    function _width() internal view returns (int24) {
        Store.Book memory b = hook.bookOf(id);
        return b.upper - b.lower;
    }

    function _shareOf(address who, PoolKey memory k) internal view returns (uint256) {
        return hook.balanceOf(who, uint256(PoolId.unwrap(k.toId())));
    }

    // ---- opening ----

    function test_open_onlyTheOpener_andOnlyWithTheDeskAsCurator() public {
        PoolKey memory k = _keyWith(500, 60);
        vm.prank(stranger);
        vm.expectRevert(RangeDesk.NotOpener.selector);
        desk.open(k, _paySettings(address(desk)), 1200, _payLists());

        vm.prank(opener); // the hook makes the opener (the desk) the curator, so naming anyone else is refused
        vm.expectRevert();
        desk.open(k, _paySettings(opener), 1200, _payLists());

        vm.expectEmit(address(desk));
        emit RangeDesk.Opened(k.toId(), 1200);
        vm.prank(opener);
        desk.open(k, _paySettings(address(desk)), 1200, _payLists());
        assertEq(hook.settingsOf(k.toId()).curator, address(desk));
        Store.Split memory split = hook.splitOf(k.toId());
        assertEq(split.to.length, 2);
        assertEq(split.to[0], owner1);
        assertEq(split.bps[1], 1000);
    }

    function test_open_refusesListsThatNameTheDesk() public {
        PoolKey memory k = _keyWith(500, 60);
        Store.Lists memory l = _payLists();
        l.splitTo[1] = address(desk);
        vm.prank(opener);
        vm.expectRevert(RangeDesk.ListsNameTheDesk.selector);
        desk.open(k, _paySettings(address(desk)), 1200, l);

        l = _payLists();
        l.shareTo = new address[](1);
        l.shareBps = new uint16[](1);
        l.shareTo[0] = address(desk);
        l.shareBps[0] = 100;
        vm.prank(opener);
        vm.expectRevert(RangeDesk.ListsNameTheDesk.selector);
        desk.open(k, _paySettings(address(desk)), 1200, l);
    }

    function test_constructor_refusesNoPayee() public {
        vm.expectRevert(RangeDesk.NoPayee.selector);
        new RangeDesk(hook, opener, arrakis, forwarder, workflowOwner, NAME, address(0));
    }

    // ---- paying ----

    /// The curator's fee pays the list first; the rest lands at the desk, and `forward` sends every share of it to the
    /// payee, so the desk ends holding nothing. Anyone may call it.
    function test_forward_sendsTheCuratorsRest_toThePayee() public {
        PoolKey memory k = _keyWith(500, 60);
        vm.prank(opener);
        desk.open(k, _paySettings(address(desk)), 1200, _payLists());
        vm.prank(alice);
        hook.join(k, 1e18, type(uint256).max, type(uint256).max, alice, block.timestamp);
        _fundSwapper(swapper);
        for (uint256 i; i < 5; ++i) {
            vm.prank(swapper);
            BalanceDelta there = router.swap(k, _params(true, 1e16), _plain(), "");
            vm.prank(swapper);
            router.swap(k, _params(false, uint256(uint128(there.amount1()))), _plain(), "");
        }
        hook.settle(k);
        vm.warp(block.timestamp + 30 days);
        source.set(PRICE_ONE, block.timestamp);
        hook.settle(k);

        uint256 atDesk = _shareOf(address(desk), k);
        assertGt(atDesk, 0, "the curator's rest reached the desk");
        assertGt(_shareOf(owner1, k), 0, "the list was paid directly");
        assertGt(_shareOf(pot, k), 0);

        vm.expectEmit(address(desk));
        emit RangeDesk.Forwarded(k.toId(), payee, atDesk);
        vm.prank(stranger);
        assertEq(desk.forward(k), atDesk);
        assertEq(_shareOf(address(desk), k), 0);
        assertEq(_shareOf(payee, k), atDesk);

        // a second call finds nothing and moves nothing
        assertEq(desk.forward(k), 0);
        assertEq(_shareOf(payee, k), atDesk);
    }

    // ---- choosing ----

    function test_choose_arrakisExecutor_movesTheRange_once() public {
        uint256 deadline = block.timestamp + 1 hours;
        vm.expectEmit(address(desk));
        emit RangeDesk.Chosen(id, 600, executor);
        vm.prank(executor);
        desk.choose(key, 600, deadline);
        assertEq(_width(), 600);
        assertEq(hook.bookOf(id).nonce, 1);
        assertGt(_rangeLiquidity(), 0);

        vm.prank(executor); // one move per block, as for any curator
        vm.expectRevert(IMandate.AlreadyMoved.selector);
        desk.choose(key, 1200, deadline);
    }

    function test_choose_followsArrakisWhenItChangesExecutor() public {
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

    function test_choose_aStranger_theOpener_andAddressZero_areRefused() public {
        uint256 deadline = block.timestamp + 1 hours;
        vm.prank(stranger);
        vm.expectRevert(RangeDesk.NotChooser.selector);
        desk.choose(key, 600, deadline);
        vm.prank(opener); // opening a pool is not choosing its width
        vm.expectRevert(RangeDesk.NotChooser.selector);
        desk.choose(key, 600, deadline);
        assertFalse(desk.isChooser(address(0)));

        // Arrakis naming no executor does not open the door to address zero
        arrakis.set(address(0));
        assertFalse(desk.isChooser(address(0)));

        // Arrakis's door closed: nobody chooses by hand
        RangeDesk shut =
            new RangeDesk(hook, opener, IArrakisExecutorSource(address(0)), forwarder, workflowOwner, NAME, payee);
        assertFalse(shut.isChooser(address(0)));
        assertFalse(shut.isChooser(executor));
    }

    function test_choose_theHookStillHoldsTheBounds_andTheDeadline() public {
        uint256 deadline = block.timestamp + 1 hours;
        vm.startPrank(executor);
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

    function test_onReport_theOneWorkflow_choosesTheWidth_whateverItsBuild() public {
        bytes memory report = abi.encode(key, int24(2400), block.timestamp + 1 hours);
        vm.expectEmit(address(desk));
        emit RangeDesk.Chosen(id, 2400, forwarder);
        vm.prank(forwarder);
        desk.onReport(_metadata(keccak256("build-1"), NAME, workflowOwner), report);
        assertEq(_width(), 2400);

        // a new build of the same workflow (a new id, same owner and name) still counts
        vm.roll(block.number + 1);
        vm.prank(forwarder);
        desk.onReport(
            _metadata(keccak256("build-2"), NAME, workflowOwner), abi.encode(key, int24(600), block.timestamp + 1)
        );
        assertEq(_width(), 600);
    }

    function test_onReport_anyoneButTheForwarder_orAnotherWorkflow_isRefused() public {
        bytes memory report = abi.encode(key, int24(2400), block.timestamp + 1 hours);
        vm.prank(stranger);
        vm.expectRevert(RangeDesk.NotForwarder.selector);
        desk.onReport(_metadata(0, NAME, workflowOwner), report);

        vm.startPrank(forwarder);
        vm.expectRevert(RangeDesk.WrongWorkflow.selector);
        desk.onReport(_metadata(0, bytes10("0000000000"), workflowOwner), report); // another name
        vm.expectRevert(RangeDesk.WrongWorkflow.selector);
        desk.onReport(_metadata(0, NAME, stranger), report); // the same name under another owner
        vm.expectRevert(RangeDesk.WrongWorkflow.selector);
        desk.onReport(abi.encodePacked(NAME, workflowOwner), report); // 30 bytes, not the forwarder's 64
        vm.expectRevert(RangeDesk.WrongWorkflow.selector);
        desk.onReport(abi.encodePacked(_metadata(0, NAME, workflowOwner), bytes1(0)), report); // 65 bytes
        vm.stopPrank();
        assertEq(_width(), 1200);

        RangeDesk shut = new RangeDesk(hook, opener, arrakis, address(0), workflowOwner, NAME, payee);
        vm.prank(address(0));
        vm.expectRevert(RangeDesk.NotForwarder.selector);
        shut.onReport(_metadata(0, NAME, workflowOwner), report);
    }

    /// The 64 bytes of metadata exactly as CRE lays them out: rawReport[45:109] of the report the CLI built for
    /// cre/range-chooser on 2026-11-30 (its placeholder workflow id 0x11..11, name "ff1f972d3a", owner 0xaa..aa, report id 1).
    function test_onReport_takesTheMetadataCreBuilds() public {
        bytes memory meta =
            hex"111111111111111111111111111111111111111111111111111111111111111166663166393732643361aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa0001";
        address owner = 0xaAaAaAaaAaAaAaaAaAAAAAAAAaaaAaAaAaaAaaAa;
        RangeDesk d = new RangeDesk(hook, opener, IArrakisExecutorSource(address(0)), forwarder, owner, NAME, payee);
        PoolKey memory k = _keyWith(500, 60);
        vm.prank(opener);
        d.open(k, _deskSettings(address(d)), 1200, _noLists());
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
        arrakis.set(address(probe));
        uint256 deadline = block.timestamp + 1 hours;
        bytes32 used = Intents.digest(address(hook), id, 600, address(desk), 0, deadline);
        assertEq(probe.run(desk, key, 600, deadline, used), bytes4(0xffffffff));
        assertEq(_width(), 600);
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

    /// Any width inside the pool's bounds on the spacing grid is placed.
    function testFuzz_choose_insideTheBounds_isPlaced(int24 width) public {
        width = int24(bound(width, 600, 6000));
        width = width - (width % (2 * SPACING));
        if (width < 600) width = 600;
        vm.prank(executor);
        desk.choose(key, width, block.timestamp + 1 hours);
        assertEq(_width(), width);
    }
}
