// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IVRFCoordinatorV2Plus} from "@chainlink/contracts/src/v0.8/vrf/interfaces/IVRFCoordinatorV2Plus.sol";
import {VRFV2PlusClient} from "@chainlink/contracts/src/v0.8/vrf/libraries/VRFV2PlusClient.sol";
import {VrfMock} from "./mocks/VrfMock.sol";
import {TipJar} from "../src/helpers/TipJar.sol";
import {IHuman} from "../src/interfaces/IHuman.sol";
import {SetHuman, RevertingHuman, GasHogHuman} from "./mocks/HumanMocks.sol";

/// A coin that keeps 1% of every transferFrom.
contract FeeCoin is MockERC20("Fee", "FEE", 18) {
    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        super.transferFrom(from, to, amount);
        _burn(to, amount / 100);
        return true;
    }
}

/// A TipJar on a Mandate pool with a VRF v2.5 coordinator stand-in: three prize coins (the pool's two tokens and ETH),
/// a hand-set human check, a subscription named by the Safe.
abstract contract JarFixture is Fixture {
    bytes32 constant LANE = keccak256("lane");
    address safe = makeAddr("safe");
    VrfMock vrf;
    uint256 constant sub = 77;
    TipJar jar;
    SetHuman humans;
    Currency constant ETH = Currency.wrap(address(0));

    function setUp() public virtual override {
        super.setUp();
        vrf = new VrfMock();
        jar = _jar(_threeCoins());
        humans = new SetHuman();
        vm.startPrank(safe);
        jar.setHuman(humans);
        jar.setSubscription(sub, false);
        vm.stopPrank();
    }

    function _threeCoins() internal view returns (Currency[] memory c) {
        c = new Currency[](3);
        (c[0], c[1], c[2]) = (Currency.wrap(address(token0)), Currency.wrap(address(token1)), ETH);
    }

    function _jar(Currency[] memory c) internal returns (TipJar j) {
        j = new TipJar(hook, safe, IVRFCoordinatorV2Plus(address(vrf)), LANE, 3, c);
    }

    function _human(address who) internal {
        humans.set(who, true);
    }

    function _enter(address who) internal {
        _human(who);
        vm.prank(who);
        jar.enter();
    }

    function _tipToken(MockERC20 t, uint256 amount) internal {
        address tipper = makeAddr("tipper");
        t.mint(tipper, amount);
        vm.startPrank(tipper);
        t.approve(address(jar), amount);
        jar.tip(Currency.wrap(address(t)), amount);
        vm.stopPrank();
    }

    function _tipEth(uint256 amount) internal {
        address tipper = makeAddr("tipper");
        vm.deal(tipper, amount);
        vm.prank(tipper);
        jar.tip{value: amount}(ETH, amount);
    }

    function _nextDay() internal {
        vm.warp(block.timestamp + 1 days);
    }

    /// The coordinator answers; the jar must take it within the gas it asked for.
    function _answer(uint256 requestId, uint256 word) internal {
        assertTrue(vrf.answer(requestId, word));
    }
}

/// R3 and R4 from the outside: DONATE reaches the providers, TIP fills the next prize, ENTER is free and once a day for
/// verified humans, the winner is VRF's word mod the entries, an unanswered day gives its prize back to the tips.
contract TipJarTest is JarFixture {
    using PoolIdLibrary for PoolKey;

    address donor = makeAddr("donor");

    // ---- donate ----

    function _donor() internal {
        token0.mint(donor, 1e30);
        token1.mint(donor, 1e30);
        vm.startPrank(donor);
        token0.approve(address(jar), type(uint256).max);
        token1.approve(address(jar), type(uint256).max);
        vm.stopPrank();
    }

    function test_donate_goesToTheProviders_andTheJarKeepsNothing() public {
        _open();
        _fund(alice);
        (uint256 paid0, uint256 paid1) = _join(alice, 1e18);
        _donor();
        vm.expectEmit(true, true, false, true, address(jar));
        emit TipJar.Donated(id, donor, 1e17, 1e17);
        vm.prank(donor);
        jar.donate(key, 1e17, 1e17);
        assertEq(token0.balanceOf(address(jar)), 0);
        assertEq(token1.balanceOf(address(jar)), 0);
        (uint256 out0, uint256 out1) = _exit(alice, _shares(alice));
        // the donation is a gain for the providers: the curator's fee on it is at most 20%, the rest is alice's
        assertGe(out0 + out1, paid0 + paid1 + (2e17 * 78) / 100);
        assertLe(out0 + out1, paid0 + paid1 + 2e17);
    }

    function test_donate_refusesAnotherHooksPool_nothing_andValueOnATokenPool() public {
        _open();
        _fund(alice);
        _join(alice, 1e18);
        _donor();
        PoolKey memory other = key;
        other.hooks = IHooks(address(0));
        vm.startPrank(donor);
        vm.expectRevert(TipJar.NotMandate.selector);
        jar.donate(other, 1e17, 1e17);
        vm.expectRevert(TipJar.Nothing.selector);
        jar.donate(key, 0, 0);
        vm.deal(donor, 1 ether);
        vm.expectRevert(TipJar.BadValue.selector);
        jar.donate{value: 1}(key, 1e17, 1e17);
        vm.stopPrank();
    }

    function test_donate_pullsOnlyFromTheCaller_neverFromSomeoneWhoApprovedTheJar() public {
        _open();
        _fund(alice);
        _join(alice, 1e18);
        _donor(); // the donor approved the jar and holds coins
        uint256 before0 = token0.balanceOf(donor);
        vm.prank(stranger); // holds nothing
        vm.expectRevert();
        jar.donate(key, 1e17, 1e17);
        assertEq(token0.balanceOf(donor), before0);
    }

    function test_unlockCallback_onlyFromTheManager_andOnlyInsideADonate() public {
        bytes memory data = abi.encode(donor, key, uint256(1), uint256(1));
        vm.prank(stranger);
        vm.expectRevert(TipJar.NotManager.selector);
        jar.unlockCallback(data);
        vm.prank(address(manager));
        vm.expectRevert(TipJar.Locked.selector);
        jar.unlockCallback(data);
    }

    // ---- tip ----

    function test_tip_fillsTheOpenPrize_ineachCoin() public {
        _tipToken(token0, 3e18);
        _tipEth(2 ether);
        assertEq(jar.open(Currency.wrap(address(token0))), 3e18);
        assertEq(jar.open(ETH), 2 ether);
        assertEq(token0.balanceOf(address(jar)), 3e18);
        assertEq(address(jar).balance, 2 ether);
    }

    function test_tip_countsWhatArrives_notWhatWasAsked() public {
        FeeCoin fee = new FeeCoin();
        Currency[] memory c = new Currency[](1);
        c[0] = Currency.wrap(address(fee));
        jar = _jar(c);
        fee.mint(donor, 100);
        vm.startPrank(donor);
        fee.approve(address(jar), 100);
        jar.tip(c[0], 100);
        vm.stopPrank();
        assertEq(jar.open(c[0]), 99);
        assertEq(fee.balanceOf(address(jar)), 99);
    }

    function test_tip_refusesACoinNotOnTheList_zero_andAWrongValue() public {
        MockERC20 junk = new MockERC20("Junk", "J", 18);
        junk.mint(donor, 1e18);
        vm.deal(donor, 1 ether);
        vm.startPrank(donor);
        junk.approve(address(jar), 1e18);
        vm.expectRevert(TipJar.NotAPrizeCoin.selector);
        jar.tip(Currency.wrap(address(junk)), 1e18);
        vm.expectRevert(TipJar.Nothing.selector);
        jar.tip(ETH, 0);
        vm.expectRevert(TipJar.BadValue.selector);
        jar.tip{value: 1}(ETH, 2);
        vm.expectRevert(TipJar.BadValue.selector);
        jar.tip{value: 1}(Currency.wrap(address(token0)), 1);
        vm.stopPrank();
    }

    // ---- enter ----

    function test_enter_onlyVerifiedHumans_onceADay_andAgainTomorrow() public {
        vm.prank(stranger);
        vm.expectRevert(TipJar.NotHuman.selector);
        jar.enter();
        _enter(alice);
        vm.prank(alice);
        vm.expectRevert(TipJar.AlreadyIn.selector);
        jar.enter();
        _nextDay();
        vm.prank(alice);
        jar.enter();
        assertEq(jar.dayOf(jar.today()).entries, 1);
        assertEq(jar.dayOf(jar.today() - 1).entries, 1);
    }

    function test_enter_isFree_notPayable_andMovesNoCoin() public {
        _human(alice);
        _fund(alice);
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        (bool ok,) = address(jar).call{value: 1}(abi.encodeCall(TipJar.enter, ()));
        assertFalse(ok); // enter refuses any value
        uint256 a0 = token0.balanceOf(alice);
        uint256 a1 = token1.balanceOf(alice);
        uint256 eth = alice.balance;
        vm.prank(alice);
        jar.enter();
        assertEq(token0.balanceOf(alice), a0);
        assertEq(token1.balanceOf(alice), a1);
        assertEq(alice.balance, eth);
        assertEq(address(jar).balance, 0);
    }

    function test_enter_beforeTheSafeNamesAHumanCheck_refusesEveryone_andARevertingCheckCountsAsNo() public {
        TipJar fresh = _jar(_threeCoins());
        _human(alice);
        vm.prank(alice);
        vm.expectRevert(TipJar.NotHuman.selector);
        fresh.enter();
        RevertingHuman down = new RevertingHuman();
        vm.prank(safe);
        fresh.setHuman(down);
        vm.prank(alice);
        vm.expectRevert(TipJar.NotHuman.selector);
        fresh.enter();
    }

    function test_aHumanCheckThatBurnsEveryGas_countsAsNo_atACappedCost() public {
        TipJar fresh = _jar(_threeCoins());
        GasHogHuman hog = new GasHogHuman();
        vm.prank(safe);
        fresh.setHuman(hog);
        uint256 g = gasleft();
        assertFalse(fresh.isHuman(alice));
        uint256 used = g - gasleft();
        assertGt(used, fresh.HUMAN_GAS());
        assertLt(used, fresh.HUMAN_GAS() + 20_000);
    }

    // ---- close, answer, claim ----

    function test_aDayClosesOnlyWhenOver_andTheWinnerIsTheWordModEntries() public {
        address carol = makeAddr("carol");
        _enter(alice);
        _enter(bob);
        _enter(carol);
        _tipToken(token0, 3e18);
        _tipEth(2 ether);
        uint256 day = jar.today();
        vm.expectRevert(TipJar.DayNotOver.selector);
        jar.close();
        _nextDay();
        (uint256 closed, uint256 requestId) = jar.close();
        assertEq(closed, day);
        assertEq(uint256(jar.dayOf(day).state), uint256(TipJar.State.Asked));
        assertEq(jar.prizeOf(day, Currency.wrap(address(token0))), 3e18);
        assertEq(jar.open(Currency.wrap(address(token0))), 0);
        _answer(requestId, 7); // 7 mod 3 = 1: the second entrant
        assertEq(jar.dayOf(day).winner, bob);
        vm.prank(alice);
        vm.expectRevert(TipJar.NotTheWinner.selector);
        jar.claim(day, Currency.wrap(address(token0)), alice);
        address to = makeAddr("bob's other wallet");
        vm.startPrank(bob);
        jar.claim(day, Currency.wrap(address(token0)), to);
        jar.claim(day, ETH, to);
        vm.expectRevert(TipJar.NothingToClaim.selector);
        jar.claim(day, Currency.wrap(address(token0)), to);
        vm.expectRevert(TipJar.NothingToClaim.selector);
        jar.claim(day, Currency.wrap(address(token1)), to); // nothing was tipped in it
        vm.stopPrank();
        assertEq(token0.balanceOf(to), 3e18);
        assertEq(to.balance, 2 ether);
        assertEq(token0.balanceOf(address(jar)), 0);
        assertEq(address(jar).balance, 0);
    }

    function test_aDayWithNoEntries_hasNoDraw_andItsTipsWaitForTheNextOne() public {
        _tipToken(token0, 1e18); // day 0: tips, nobody enters
        _nextDay();
        vm.expectRevert(TipJar.NothingToClose.selector);
        jar.close();
        _enter(alice); // day 1
        _tipToken(token0, 2e18);
        uint256 day = jar.today();
        _nextDay();
        (, uint256 requestId) = jar.close();
        _answer(requestId, 0);
        vm.prank(alice);
        assertEq(jar.claim(day, Currency.wrap(address(token0)), alice), 3e18);
    }

    function test_aDayWithNoPrize_closesWithNoRequest_andNoWinner() public {
        _enter(alice);
        uint256 day = jar.today();
        _nextDay();
        (uint256 closed, uint256 requestId) = jar.close();
        assertEq(closed, day);
        assertEq(requestId, 0);
        assertEq(vrf.requests(), 0);
        assertEq(uint256(jar.dayOf(day).state), uint256(TipJar.State.Lapsed));
        assertEq(jar.dayOf(day).winner, address(0));
    }

    function test_withNoSubscription_nothingCloses() public {
        TipJar fresh = _jar(_threeCoins());
        vm.prank(safe);
        fresh.setHuman(humans);
        _human(alice);
        vm.prank(alice);
        fresh.enter();
        _nextDay();
        vm.expectRevert(TipJar.NoSubscription.selector);
        fresh.close();
    }

    function test_anUnansweredDay_expiresAfterThreeDays_itsPrizeGoesToTheNextDraw_andALateAnswerIsIgnored() public {
        _enter(alice);
        _tipToken(token0, 5e18);
        uint256 first = jar.today();
        _nextDay();
        (, uint256 lateId) = jar.close();
        vm.expectRevert(TipJar.TooSoon.selector);
        jar.expire(first);
        vm.warp(block.timestamp + 3 days);
        jar.expire(first);
        assertEq(uint256(jar.dayOf(first).state), uint256(TipJar.State.Lapsed));
        assertEq(jar.open(Currency.wrap(address(token0))), 5e18);
        assertEq(jar.prizeOf(first, Currency.wrap(address(token0))), 0);
        vm.expectRevert(TipJar.NotAsked.selector);
        jar.expire(first);
        _answer(lateId, 0); // too late: ignored
        assertEq(jar.dayOf(first).winner, address(0));
        vm.prank(alice);
        vm.expectRevert(TipJar.NotTheWinner.selector);
        jar.claim(first, Currency.wrap(address(token0)), alice);
        // the next draw takes the prize back
        _enter(bob);
        uint256 second = jar.today();
        _nextDay();
        (, uint256 id2) = jar.close();
        _answer(id2, 0);
        vm.prank(bob);
        assertEq(jar.claim(second, Currency.wrap(address(token0)), bob), 5e18);
    }

    function test_onlyTheCoordinator_answers() public {
        _enter(alice);
        _tipToken(token0, 1e18);
        _nextDay();
        (, uint256 requestId) = jar.close();
        uint256[] memory w = new uint256[](1);
        vm.prank(stranger);
        vm.expectRevert(TipJar.NotCoordinator.selector);
        jar.rawFulfillRandomWords(requestId, w);
    }

    function test_daysClose_oldestFirst_eachPrizeIsEveryTipNotYetWon() public {
        _enter(alice);
        _tipToken(token0, 1e18);
        uint256 d0 = jar.today();
        _nextDay();
        _enter(bob);
        _tipToken(token0, 2e18);
        uint256 d1 = jar.today();
        _nextDay();
        (uint256 c0, uint256 r0) = jar.close();
        assertEq(c0, d0);
        assertEq(jar.prizeOf(d0, Currency.wrap(address(token0))), 3e18); // day 1's tip came before day 0 closed
        (uint256 c1, uint256 r1) = jar.close();
        assertEq(c1, d1);
        assertEq(r1, 0); // nothing left to win on day 1
        _answer(r0, 0);
        assertEq(jar.dayOf(d0).winner, alice);
        vm.expectRevert(TipJar.NothingToClose.selector);
        jar.close();
    }

    function test_theRequest_isOneWord_onTheJarsLane_subscription_confirmations_andGas() public {
        _enter(alice);
        _tipEth(1);
        _nextDay();
        (, uint256 requestId) = jar.close();
        VRFV2PlusClient.RandomWordsRequest memory r = vrf.requestOf(requestId);
        assertEq(r.keyHash, LANE);
        assertEq(r.subId, sub);
        assertEq(uint256(r.requestConfirmations), 3);
        assertEq(uint256(r.callbackGasLimit), uint256(jar.CALLBACK_GAS()));
        assertEq(uint256(r.numWords), 1);
        assertEq(r.extraArgs, VRFV2PlusClient._argsToBytes(VRFV2PlusClient.ExtraArgsV1({nativePayment: false})));
        vm.prank(safe);
        jar.setSubscription(sub, true);
        _enter(bob);
        _tipEth(1);
        _nextDay();
        (, uint256 second) = jar.close();
        assertEq(
            vrf.requestOf(second).extraArgs,
            VRFV2PlusClient._argsToBytes(VRFV2PlusClient.ExtraArgsV1({nativePayment: true}))
        );
    }

    // ---- the Safe ----

    function test_onlyTheSafe_namesTheHumanCheckOnce_andTheSubscription() public {
        vm.prank(stranger);
        vm.expectRevert(TipJar.NotSafe.selector);
        jar.setSubscription(1, true);
        vm.prank(stranger);
        vm.expectRevert(TipJar.NotSafe.selector);
        jar.setHuman(IHuman(address(humans)));
        SetHuman another = new SetHuman();
        vm.startPrank(safe);
        vm.expectRevert(TipJar.HumanAlreadySet.selector);
        jar.setHuman(another);
        vm.expectRevert(TipJar.NoSubscription.selector);
        jar.setSubscription(0, false);
        jar.setSubscription(sub, true);
        vm.stopPrank();
        assertEq(jar.subId(), sub);
        assertTrue(jar.payInNative());
    }

    // ---- a chain with no VRF ----

    function test_aJarWithNoCoordinator_onlyDonates() public {
        TipJar plain = new TipJar(hook, safe, IVRFCoordinatorV2Plus(address(0)), bytes32(0), 0, new Currency[](0));
        vm.expectRevert(TipJar.NoDraw.selector);
        plain.tip(ETH, 1);
        vm.expectRevert(TipJar.NoDraw.selector);
        plain.enter();
        vm.expectRevert(TipJar.NoDraw.selector);
        plain.close();
        vm.prank(safe);
        vm.expectRevert(TipJar.NoDraw.selector);
        plain.setSubscription(1, false);
        _open();
        _fund(alice);
        _join(alice, 1e18);
        token0.mint(donor, 1e18);
        vm.startPrank(donor);
        token0.approve(address(plain), 1e18);
        plain.donate(key, 1e18, 0);
        vm.stopPrank();
        assertEq(token0.balanceOf(donor), 0);
    }

    function test_constructor_refusesAHalfDraw_andBadCoins() public {
        Currency[] memory none = new Currency[](0);
        Currency[] memory nine = new Currency[](9);
        Currency[] memory twice = new Currency[](2);
        (twice[0], twice[1]) = (ETH, ETH);
        IVRFCoordinatorV2Plus c = IVRFCoordinatorV2Plus(address(vrf));
        vm.expectRevert(TipJar.BadDraw.selector);
        new TipJar(hook, safe, IVRFCoordinatorV2Plus(address(0)), bytes32(0), 0, _threeCoins());
        vm.expectRevert(TipJar.BadDraw.selector);
        new TipJar(hook, safe, c, bytes32(0), 3, _threeCoins());
        vm.expectRevert(TipJar.BadDraw.selector);
        new TipJar(hook, safe, c, LANE, 201, _threeCoins());
        vm.expectRevert(TipJar.BadCoins.selector);
        new TipJar(hook, safe, c, LANE, 3, none);
        vm.expectRevert(TipJar.BadCoins.selector);
        new TipJar(hook, safe, c, LANE, 3, nine);
        vm.expectRevert(TipJar.BadCoins.selector);
        new TipJar(hook, safe, c, LANE, 3, twice);
        vm.expectRevert(TipJar.NoCode.selector);
        new TipJar(hook, address(0), c, LANE, 3, _threeCoins());
    }

    // ---- fuzz ----

    /// Any number of entrants and any word: the winner is the entrant at word mod entries, the jar holds exactly the open
    /// tips plus the unclaimed prize at every step, and the winner takes every tip.
    function testFuzz_theWinnerIsTheWordModEntries_andTakesEveryTip(uint256 n, uint256 word, uint256 t0, uint256 tEth)
        public
    {
        n = bound(n, 1, 40);
        t0 = bound(t0, 1, 1e30);
        tEth = bound(tEth, 1, 1e24);
        for (uint256 i; i < n; ++i) {
            _enter(address(uint160(0x10000 + i)));
        }
        _tipToken(token0, t0);
        _tipEth(tEth);
        uint256 day = jar.today();
        _nextDay();
        (, uint256 requestId) = jar.close();
        assertEq(token0.balanceOf(address(jar)), jar.prizeOf(day, Currency.wrap(address(token0))));
        _answer(requestId, word);
        address winner = address(uint160(0x10000 + word % n));
        assertEq(jar.dayOf(day).winner, winner);
        vm.startPrank(winner);
        assertEq(jar.claim(day, Currency.wrap(address(token0)), winner), t0);
        assertEq(jar.claim(day, ETH, winner), tEth);
        vm.stopPrank();
        assertEq(token0.balanceOf(winner), t0);
        assertEq(winner.balance, tEth);
        assertEq(token0.balanceOf(address(jar)), 0);
        assertEq(address(jar).balance, 0);
    }
}

/// DONATE on a pool of native ETH: the value goes to the providers through the PoolManager, exactly.
contract TipJarNativeTest is JarFixture {
    using PoolIdLibrary for PoolKey;

    function setUp() public override {
        super.setUp();
        key.currency0 = Currency.wrap(address(0));
        key.currency1 = Currency.wrap(address(token1));
        id = key.toId();
        _open();
        _fund(alice);
        vm.deal(alice, 1e30);
        vm.prank(alice);
        hook.join{value: 1e24}(key, 1e18, 1e24, type(uint256).max, alice, block.timestamp);
    }

    function test_donate_nativeEth_isTheCallsValue_exactly() public {
        address donor = makeAddr("donor");
        vm.deal(donor, 2 ether);
        token1.mint(donor, 1e18);
        vm.startPrank(donor);
        token1.approve(address(jar), 1e18);
        vm.expectRevert(TipJar.BadValue.selector);
        jar.donate{value: 1 ether - 1}(key, 1 ether, 1e18);
        uint256 managerEth = address(manager).balance;
        jar.donate{value: 1 ether}(key, 1 ether, 1e18);
        vm.stopPrank();
        assertEq(address(manager).balance, managerEth + 1 ether);
        assertEq(donor.balance, 1 ether);
        assertEq(address(jar).balance, 0);
        assertEq(token1.balanceOf(donor), 0);
    }
}
