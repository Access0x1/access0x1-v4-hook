// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Vm} from "forge-std/Vm.sol";
import {Fixture} from "./utils/Fixture.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {Store} from "../src/libraries/Store.sol";
import {Standing} from "../src/libraries/Standing.sol";
import {Intents} from "../src/libraries/Intents.sol";
import {StrategyRegistry} from "../src/helpers/StrategyRegistry.sol";
import {StockDoor} from "../src/helpers/StockDoor.sol";
import {ChainlinkSource, IAggregator} from "../src/price/ChainlinkSource.sol";
import {PriceRelay} from "../src/price/PriceRelay.sol";
import {PriceMirrorReceiver} from "../src/price/PriceMirror.sol";
import {Client} from "@chainlink/contracts-ccip/contracts/libraries/Client.sol";
import {MockAggregator} from "./ChainlinkSource.t.sol";

/// The stranger: an account with no role, no signature and no allowance from anyone, calling every external
/// function that changes state. Each call either reverts, or changes nothing that belongs to someone else.
/// Alice and Bob hold shares, a limit order, a wait and a standing order before the stranger starts.
contract MandateStrangerTest is Fixture {
    using PoolIdLibrary for PoolKey;

    address provider;
    uint256 providerKey;
    uint256 strangerKey;
    PoolKey other;
    uint256 shareId;

    bytes4 constant NOT_POOL_MANAGER = bytes4(keccak256("NotPoolManager()"));

    function setUp() public override {
        super.setUp();
        (provider, providerKey) = makeAddrAndKey("provider");
        (stranger, strangerKey) = makeAddrAndKey("stranger with a key");
        Store.Settings memory s = _settings();
        s.standing = 1;
        _openPool(key, s, 1200);
        other = _keyWith(500, 10);
        _openPool(other, _settings(), 1200);
        shareId = uint256(PoolId.unwrap(id));
        _fund(alice);
        _fund(bob);
        _fund(provider);
        _fund(stranger);
        _join(alice, 1e18);
        _join(bob, 1e18);
        _join(provider, 1e18);
    }

    // ---- what the stranger must never be able to move ----

    struct Snap {
        uint256 alice;
        uint256 bob;
        uint256 provider;
        uint256 supply;
        uint64 epochAlice;
        uint64 epochProvider;
        address curator;
    }

    function _snap() internal view returns (Snap memory) {
        return Snap(
            _shares(alice),
            _shares(bob),
            _shares(provider),
            _supply(),
            hook.orderEpochOf(alice),
            hook.orderEpochOf(provider),
            hook.settingsOf(id).curator
        );
    }

    function _same(Snap memory a, Snap memory b) internal pure {
        assertEq(a.alice, b.alice, "alice's shares");
        assertEq(a.bob, b.bob, "bob's shares");
        assertEq(a.provider, b.provider, "provider's shares");
        assertEq(a.supply, b.supply, "supply");
        assertEq(a.epochAlice, b.epochAlice, "alice's order epoch");
        assertEq(a.epochProvider, b.epochProvider, "provider's order epoch");
        assertEq(a.curator, b.curator, "curator");
    }

    // ---- OPEN ----

    function test_stranger_cannotOpenAPoolInSomeoneElsesName_norInitializeOneBehindOpen() public {
        PoolKey memory fresh = _keyWith(100, 1);
        vm.prank(stranger);
        vm.expectRevert(IMandate.NotCurator.selector);
        hook.open(fresh, _settings(), 1200);
        Store.Lists memory none;
        vm.prank(stranger);
        vm.expectRevert(IMandate.NotCurator.selector);
        hook.openWith(fresh, _settings(), 1200, none);
        vm.prank(stranger);
        vm.expectRevert(IMandate.AlreadyOpen.selector);
        Store.Settings memory mine = _settings();
        mine.curator = stranger;
        hook.open(key, mine, 1200);
        assertEq(hook.settingsOf(id).curator, curator);
    }

    // ---- the money verbs ----

    function test_stranger_cannotLeaveOrSwitchWithSomeoneElsesShares() public {
        Snap memory before = _snap();
        vm.startPrank(stranger);
        vm.expectRevert(IMandate.InsufficientBalance.selector);
        hook.exit(key, 1e17, 0, 0, stranger, block.timestamp);
        vm.expectRevert(IMandate.InsufficientBalance.selector);
        hook.switchPool(key, other, 1e17, 1e16, 0, 0, block.timestamp);
        vm.stopPrank();
        _same(before, _snap());
    }

    function test_stranger_joiningForSomeoneElse_paysWithHisOwnMoney_andTouchesNoOrderOfTheirs() public {
        Snap memory before = _snap();
        uint256 a0 = token0.balanceOf(alice);
        uint256 a1 = token1.balanceOf(alice);
        vm.prank(stranger);
        hook.join(key, 1e17, type(uint256).max, type(uint256).max, alice, block.timestamp);
        assertEq(_shares(alice), before.alice + 1e17);
        assertEq(token0.balanceOf(alice), a0); // alice paid nothing
        assertEq(token1.balanceOf(alice), a1);
        assertEq(hook.orderEpochOf(alice), before.epochAlice); // a gift kills none of her orders
        assertEq(_shares(stranger), 0);
    }

    function test_stranger_cannotMoveSharesHeHasNoAllowanceFor_andHisOwnApprovalsGiveHimNothing() public {
        Snap memory before = _snap();
        vm.startPrank(stranger);
        vm.expectRevert(IMandate.InsufficientBalance.selector);
        hook.transfer(stranger, shareId, 1);
        vm.expectRevert(IMandate.InsufficientAllowance.selector);
        hook.transferFrom(alice, stranger, shareId, 1);
        hook.approve(stranger, shareId, type(uint256).max); // his own allowance, to himself
        hook.setOperator(stranger, true); // his own operator
        vm.expectRevert(IMandate.InsufficientAllowance.selector);
        hook.transferFrom(alice, stranger, shareId, 1);
        vm.stopPrank();
        assertEq(hook.allowance(alice, stranger, shareId), 0);
        assertFalse(hook.isOperator(alice, stranger));
        _same(before, _snap());
    }

    function test_stranger_sendingSharesToSomeone_killsNoOrderOfTheirs() public {
        vm.prank(stranger);
        hook.join(key, 1e17, type(uint256).max, type(uint256).max, stranger, block.timestamp);
        uint64 e = hook.orderEpochOf(alice);
        vm.prank(stranger);
        hook.transfer(alice, shareId, 1);
        assertEq(hook.orderEpochOf(alice), e); // only the sender's epoch moves
        assertEq(hook.orderEpochOf(stranger), 1);
    }

    function test_stranger_cannotClaimAShareThatIsNotHis() public {
        vm.prank(stranger);
        vm.expectRevert(IMandate.NothingPaid.selector);
        hook.claimShare(key);
    }

    function test_stranger_settlingUp_paysHimNothing_andMovesNoOnesShares() public {
        Snap memory before = _snap();
        uint256 s0 = token0.balanceOf(stranger);
        uint256 s1 = token1.balanceOf(stranger);
        vm.prank(stranger);
        hook.settle(key);
        assertEq(token0.balanceOf(stranger), s0);
        assertEq(token1.balanceOf(stranger), s1);
        assertEq(_shares(stranger), 0);
        assertEq(_shares(alice), before.alice);
        assertEq(_shares(bob), before.bob);
        assertEq(_shares(provider), before.provider);
    }

    // ---- limit orders and waits: keyed by their owner ----

    /// The epoch the last order placed since `vm.recordLogs()` went into, read from its OrderPlaced event (never typed).
    function _placedEpoch() internal view returns (uint256 epoch) {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bool found;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(hook) && logs[i].topics[0] == IMandate.OrderPlaced.selector) {
                (,, epoch,) = abi.decode(logs[i].data, (int24, bool, uint256, uint128));
                found = true;
            }
        }
        assertTrue(found, "no OrderPlaced event");
    }

    function test_stranger_cannotCancelOrTakeSomeoneElsesLimitOrder() public {
        vm.recordLogs();
        vm.prank(bob);
        hook.place(key, 120, true, 1e18);
        uint256 epoch = _placedEpoch();
        vm.prank(stranger);
        vm.expectRevert(IMandate.NoOrder.selector); // the order rests: only its owner may cancel it
        hook.cancel(key, 120, true);
        // cross it first, so the bucket is filled and a stranger's take can fail only because the order is not his
        address swapper = makeAddr("swapper");
        _fundSwapper(swapper);
        _swap(swapper, false, 1e17); // three providers' range: more than the orders suite needs to pass tick 180
        (, int24 tick,,) = StateLibrary.getSlot0(manager, id);
        assertGt(tick, 180, "the swap did not cross the order");
        vm.prank(stranger);
        vm.expectRevert(IMandate.NoOrder.selector);
        hook.take(key, 120, true, epoch); // bob's filled bucket, read from his event
        vm.prank(stranger);
        vm.expectRevert(IMandate.NoOrder.selector); // filled: nothing to cancel, for anyone
        hook.cancel(key, 120, true);
        uint256 b1 = token1.balanceOf(bob);
        vm.prank(bob);
        hook.take(key, 120, true, epoch); // still bob's, whole
        assertGt(token1.balanceOf(bob), b1, "the owner was not paid");
    }

    function test_stranger_cannotTakeBackSomeoneElsesWait() public {
        vm.prank(bob);
        uint256 number = hook.park(key, false, 1e15, 0, 0);
        vm.prank(stranger);
        vm.expectRevert(IMandate.NoOrder.selector);
        hook.takeBack(key, number);
        uint256 b1 = token1.balanceOf(bob);
        vm.prank(bob);
        hook.takeBack(key, number);
        assertEq(token1.balanceOf(bob) - b1, 1e15); // all of it came back to bob
    }

    // ---- signatures ----

    function _rangeSig(uint256 pk, int24 lower, int24 upper, uint256 deadline) internal view returns (bytes memory) {
        bytes32 domain = keccak256(
            abi.encode(Intents.DOMAIN_TYPEHASH, keccak256("Mandate"), keccak256("1"), block.chainid, address(hook))
        );
        bytes32 range =
            keccak256(abi.encode(Intents.RANGE_TYPEHASH, PoolId.unwrap(id), lower, upper, address(0), 0, deadline));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, keccak256(abi.encodePacked("\x19\x01", domain, range)));
        return abi.encodePacked(r, s, v);
    }

    function test_stranger_cannotSteerAPoolWithHisOwnSignature() public {
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sig = _rangeSig(strangerKey, -720, 600, deadline);
        vm.prank(stranger);
        vm.expectRevert(IMandate.BadSignature.selector);
        hook.steer(key, -720, 600, address(0), deadline, sig);
    }

    function _order(address owner, uint256 shares) internal view returns (Standing.Order memory) {
        return Standing.Order({
            key: key,
            owner: owner,
            kind: Standing.EXIT_BELOW,
            trigger: PRICE_ONE,
            shares: shares,
            min0: 0,
            min1: 0,
            tipBps: 0,
            epoch: hook.orderEpochOf(owner),
            deadline: block.timestamp + 1 days
        });
    }

    function _signOrder(uint256 pk, Standing.Order memory o) internal view returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, hook.orderDigest(o));
        return abi.encodePacked(r, s, v);
    }

    function test_stranger_cannotRunAnOrderInSomeoneElsesName_norCancelTheirOrders() public {
        Standing.Order memory o = _order(provider, 1e17);
        bytes memory forged = _signOrder(strangerKey, o);
        vm.prank(stranger);
        vm.expectRevert(IMandate.BadSignature.selector);
        hook.runOrder(o, forged);
        vm.prank(stranger);
        hook.cancelOrders(); // raises his own epoch only
        assertEq(hook.orderEpochOf(provider), 0);
        assertEq(hook.orderEpochOf(stranger), 1);
        // the provider's own order still runs
        bytes memory good = _signOrder(providerKey, o);
        vm.prank(stranger);
        hook.runOrder(o, good);
        assertEq(_shares(provider), 1e18 - 1e17);
    }

    /// The stranger copies a provider's stop-loss field for field (it was handed to keepers, so it is public),
    /// signs the copy about his own shares and runs it first. The provider's order must still run.
    function test_stranger_mirroringAStopLoss_doesNotUseUpTheProvidersOrder() public {
        vm.prank(stranger);
        hook.join(key, 1e18, type(uint256).max, type(uint256).max, stranger, block.timestamp);
        assertEq(hook.orderEpochOf(stranger), hook.orderEpochOf(provider)); // both 0: every other field the same

        Standing.Order memory theirs = _order(provider, 1e17);
        bytes memory theirSig = _signOrder(providerKey, theirs);
        Standing.Order memory copy = _order(stranger, 1e17);
        bytes memory copySig = _signOrder(strangerKey, copy);

        vm.prank(stranger);
        hook.runOrder(copy, copySig);
        vm.prank(bob); // any keeper
        hook.runOrder(theirs, theirSig);
        assertEq(_shares(provider), 1e18 - 1e17);
    }

    function test_stranger_cannotAdmitAnAccountTheListDoesNotHold() public {
        PoolKey memory gated = _keyWith(100, 1);
        Store.Settings memory s = _settings();
        (s.gate, s.gateRoot) = (1, keccak256(bytes.concat(keccak256(abi.encode(alice)))));
        _openPool(gated, s, 1200);
        bytes32[] memory none = new bytes32[](0);
        vm.startPrank(stranger);
        vm.expectRevert(IMandate.BadProof.selector);
        hook.admit(gated, stranger, none);
        hook.admit(gated, alice, none); // a one-leaf list: the root is alice's leaf, the proof is empty
        vm.stopPrank();
        assertTrue(hook.admittedOf(gated.toId(), alice));
        assertFalse(hook.admittedOf(gated.toId(), stranger));
    }

    // ---- the PoolManager's doors ----

    function test_stranger_cannotCallTheHooksPoolManagerDoors() public {
        vm.startPrank(stranger);
        vm.expectRevert(NOT_POOL_MANAGER);
        hook.unlockCallback(abi.encode(uint8(1), bytes("")));
        vm.expectRevert(NOT_POOL_MANAGER);
        IHooks(address(hook)).beforeInitialize(stranger, key, PRICE_ONE);
        vm.expectRevert(NOT_POOL_MANAGER);
        IHooks(address(hook)).beforeAddLiquidity(stranger, key, ModifyLiquidityParams(-60, 60, 1e18, 0), "");
        vm.expectRevert(NOT_POOL_MANAGER);
        IHooks(address(hook)).beforeSwap(stranger, key, _params(true, 1e15), "");
        vm.expectRevert(NOT_POOL_MANAGER);
        IHooks(address(hook)).afterSwap(stranger, key, _params(true, 1e15), BalanceDelta.wrap(0), "");
        vm.stopPrank();
    }

    // ---- the helpers around the hook ----

    /// The stock door's one-sided join spends only the caller's own tokens, and only the PoolManager may call it back:
    /// a stranger cannot make it swap, pay or join with anyone else's money.
    function test_stranger_cannotMakeTheStockDoorMoveAnyoneElsesMoney() public {
        StockDoor door = new StockDoor(hook);
        vm.prank(alice);
        token0.approve(address(door), type(uint256).max); // alice trusts the door; that gives a stranger nothing
        Snap memory before = _snap();
        vm.startPrank(stranger);
        vm.expectRevert(StockDoor.NotManager.selector);
        door.unlockCallback(abi.encode(key, true, uint256(1e17)));
        vm.expectRevert(); // the stranger never approved the door: nothing of anyone's can be pulled
        door.joinOne(key, true, 1e17, 1, stranger, block.timestamp);
        vm.stopPrank();
        _same(before, _snap());
        assertEq(token0.balanceOf(address(door)) + token1.balanceOf(address(door)), 0);
    }

    function test_stranger_cannotChangeTheRegistry() public {
        StrategyRegistry registry = new StrategyRegistry(address(this), new address[](0));
        registry.propose(curator, true);
        vm.startPrank(stranger);
        vm.expectRevert(StrategyRegistry.NotOwner.selector);
        registry.propose(stranger, true);
        vm.expectRevert(StrategyRegistry.NotOwner.selector);
        registry.cancel(curator, true);
        vm.expectRevert(StrategyRegistry.NotProposed.selector);
        registry.execute(stranger, true);
        vm.expectRevert(StrategyRegistry.TooEarly.selector);
        registry.execute(curator, true); // anyone may carry out the owner's proposal, but only after the wait
        vm.stopPrank();
        assertFalse(registry.listed(stranger));
        assertFalse(registry.listed(curator));
    }

    function test_stranger_cannotWriteAPrice_norAddACoin() public {
        MockAggregator feed = new MockAggregator();
        feed.set(1e8, block.timestamp);
        address forwarder = makeAddr("forwarder");
        address mirror = makeAddr("mirror");
        PriceRelay relay = new PriceRelay(forwarder, bytes32("wf"), makeAddr("wo"), mirror, IAggregator(address(feed)), 8, 1000, 1 hours);
        vm.startPrank(stranger);
        vm.expectRevert(PriceRelay.NotForwarder.selector);
        relay.onReport(new bytes(64), abi.encode(int256(2e8), block.timestamp));
        vm.expectRevert(PriceRelay.NotMirror.selector);
        relay.write(2e8, block.timestamp);
        relay.poke(); // anyone may: it stores only the feed's own answer
        vm.stopPrank();
        (, int256 p,,,) = relay.latestRoundData();
        assertEq(p, 1e8);

        ChainlinkSource chainlink = new ChainlinkSource(address(this), 1 hours, IAggregator(address(0)));
        vm.prank(stranger);
        vm.expectRevert(ChainlinkSource.NotOwner.selector);
        chainlink.addCoin(Currency.wrap(address(token0)), IAggregator(address(feed)), 1 days);

        address ccipRouter = makeAddr("ccip router");
        PriceMirrorReceiver receiver = new PriceMirrorReceiver(ccipRouter, 1, makeAddr("sender"), relay);
        Client.Any2EVMMessage memory m;
        vm.prank(stranger);
        vm.expectRevert(PriceMirrorReceiver.NotRouter.selector);
        receiver.ccipReceive(m);
    }
}
