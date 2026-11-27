// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {JarFixture} from "./TipJar.t.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IVRFCoordinatorV2Plus} from "@chainlink/contracts/src/v0.8/vrf/interfaces/IVRFCoordinatorV2Plus.sol";
import {TipJar} from "../src/helpers/TipJar.sol";
import {Mandate} from "../src/Mandate.sol";
import {IHuman} from "../src/interfaces/IHuman.sol";
import {RevertingHuman, WrongShapeHuman, TwoHuman} from "./mocks/HumanMocks.sol";

/// A winner's wallet that, when paid, tries to come back into the jar (another claim, a donate, a tip), keeps what
/// the jar answered, and takes the payment.
contract ComingBack {
    TipJar public jar;
    PoolKey public key;
    uint256 public day;
    bytes public claimAgain;
    bytes public donateInside;
    bytes public tipInside;

    function arm(TipJar jar_, PoolKey memory key_, uint256 day_) external {
        (jar, key, day) = (jar_, key_, day_);
    }

    function claim(Currency coin) external returns (uint256) {
        return jar.claim(day, coin, address(this));
    }

    receive() external payable {
        try jar.claim(day, Currency.wrap(address(0)), address(this)) {}
        catch (bytes memory why) {
            claimAgain = why;
        }
        try jar.donate(key, 1, 0) {}
        catch (bytes memory why) {
            donateInside = why;
        }
        try jar.tip(Currency.wrap(address(0)), 0) {}
        catch (bytes memory why) {
            tipInside = why;
        }
    }
}

/// A winner's wallet that refuses ETH.
contract NoEth {
    function claim(TipJar jar, uint256 day) external returns (uint256) {
        return jar.claim(day, Currency.wrap(address(0)), address(this));
    }
}

/// TipJar's edges, from the outside: a winner cannot come back in while being paid, a prize is never sent to nobody
/// or lost to a wallet that refuses it, a coordinator answer for a request it never made or with no word changes
/// nothing, a jar cannot be built on a coordinator or a coin that is not a contract, and the reads say what is there.
contract TipJarEdgesTest is JarFixture {
    /// The first day any jar in this test could have a prize: the day setUp ran.
    uint256 internal _firstDay;

    function setUp() public override {
        super.setUp();
        _firstDay = jar.today();
    }

    /// What the jar owes in `c` by its own public books: the open tips plus every day's prize not yet claimed.
    function _owed(TipJar j, Currency c) internal view returns (uint256 owed) {
        if (!j.isPrizeCoin(c)) return 0;
        owed = j.open(c);
        uint256 last = j.today();
        for (uint256 d = _firstDay; d <= last; ++d) {
            if (!j.claimed(d, c)) owed += j.prizeOf(d, c);
        }
    }

    /// G14 for a jar that holds money by design: its balance of every coin this suite moves (token0, token1, native ETH)
    /// equals exactly what its books say it owes, no more and no less. A coin that is not a prize coin is owed 0.
    function _jarHoldsItsBooks(TipJar j) internal view {
        Currency t0 = Currency.wrap(address(token0));
        Currency t1 = Currency.wrap(address(token1));
        assertEq(token0.balanceOf(address(j)), _owed(j, t0), "token0 held differs from the jar's books");
        assertEq(token1.balanceOf(address(j)), _owed(j, t1), "token1 held differs from the jar's books");
        assertEq(address(j).balance, _owed(j, ETH), "ETH held differs from the jar's books");
    }

    function _wonBy(address winner) internal returns (uint256 day) {
        _enter(winner);
        _tipEth(1 ether);
        day = jar.today();
        _nextDay();
        (, uint256 requestId) = jar.close();
        _answer(requestId, 0);
        assertEq(jar.dayOf(day).winner, winner);
    }

    /// While the jar pays a winner in ETH, nothing can come back in: a second claim, a donate and a tip from inside the
    /// payment are each refused as Locked, and the prize is paid exactly once.
    function test_aWinnerBeingPaid_cannotComeBackIn() public {
        ComingBack w = new ComingBack();
        uint256 day = _wonBy(address(w));
        w.arm(jar, key, day);
        assertEq(w.claim(ETH), 1 ether);
        assertEq(address(w).balance, 1 ether);
        assertEq(address(jar).balance, 0);
        assertEq(bytes4(w.claimAgain()), TipJar.Locked.selector);
        assertEq(bytes4(w.donateInside()), TipJar.Locked.selector);
        assertEq(bytes4(w.tipInside()), TipJar.Locked.selector);
        assertTrue(jar.claimed(day, ETH));
        _jarHoldsItsBooks(jar);
    }

    /// A wallet that refuses ETH makes the claim fail as PayFailed, and the prize stays to be claimed elsewhere.
    function test_aPrizeTheWalletRefuses_failsWhole_andStaysClaimable() public {
        NoEth w = new NoEth();
        uint256 day = _wonBy(address(w));
        vm.expectRevert(TipJar.PayFailed.selector);
        w.claim(jar, day);
        assertFalse(jar.claimed(day, ETH));
        assertEq(address(jar).balance, 1 ether);
        address elsewhere = makeAddr("elsewhere");
        vm.prank(address(w));
        jar.claim(day, ETH, elsewhere);
        assertEq(elsewhere.balance, 1 ether);
        _jarHoldsItsBooks(jar);
    }

    /// A prize is never sent to the zero address.
    function test_aPrizeToNobody_isRefused() public {
        uint256 day = _wonBy(alice);
        vm.prank(alice);
        vm.expectRevert(TipJar.NoRecipient.selector);
        jar.claim(day, ETH, address(0));
        _jarHoldsItsBooks(jar);
    }

    /// The coordinator answering a request the jar never made, or with no word, changes nothing; the real answer then
    /// still picks the winner.
    function test_anAnswerForNoRequest_orWithNoWord_changesNothing() public {
        _enter(alice);
        _tipEth(1 ether);
        uint256 day = jar.today();
        _nextDay();
        (, uint256 requestId) = jar.close();
        uint256[] memory words = new uint256[](1);
        vm.prank(address(vrf));
        jar.rawFulfillRandomWords(requestId + 1000, words);
        vm.prank(address(vrf));
        jar.rawFulfillRandomWords(requestId, new uint256[](0));
        assertEq(uint256(jar.dayOf(day).state), uint256(TipJar.State.Asked));
        assertEq(jar.dayOf(day).winner, address(0));
        _answer(requestId, 0);
        assertEq(jar.dayOf(day).winner, alice);
        _jarHoldsItsBooks(jar);
    }

    /// A jar is not built on a coordinator that is not a contract, or with a prize coin that is not one (ETH is).
    function test_constructor_refusesACoordinatorOrACoinWithNoCode() public {
        vm.expectRevert(TipJar.NoCode.selector);
        new TipJar(Mandate(payable(makeAddr("no hook"))), safe, IVRFCoordinatorV2Plus(address(vrf)), LANE, 3, _threeCoins());
        vm.expectRevert(TipJar.NoCode.selector);
        new TipJar(hook, safe, IVRFCoordinatorV2Plus(makeAddr("no code")), LANE, 3, _threeCoins());
        Currency[] memory c = _threeCoins();
        c[0] = Currency.wrap(makeAddr("not a token"));
        vm.expectRevert(TipJar.NoCode.selector);
        new TipJar(hook, safe, IVRFCoordinatorV2Plus(address(vrf)), LANE, 3, c);
        _jarHoldsItsBooks(jar);
    }

    /// The Safe cannot name a human check that is not a contract.
    function test_setHuman_refusesAnAddressWithNoCode() public {
        TipJar fresh = _jar(_threeCoins());
        vm.prank(safe);
        vm.expectRevert(TipJar.NoCode.selector);
        fresh.setHuman(IHuman(makeAddr("no code")));
        _jarHoldsItsBooks(fresh);
        _jarHoldsItsBooks(jar);
    }

    /// A check that reverts, answers in the wrong shape, or answers 2 is "not human"; only a 32-byte 1 is yes.
    function test_isHuman_onlyAThirtyTwoByteOne_isYes() public {
        address[3] memory checks = [address(new RevertingHuman()), address(new WrongShapeHuman()), address(new TwoHuman())];
        for (uint256 i; i < checks.length; ++i) {
            TipJar fresh = _jar(_threeCoins());
            assertFalse(fresh.isHuman(alice), "no check named");
            vm.prank(safe);
            fresh.setHuman(IHuman(checks[i]));
            assertFalse(fresh.isHuman(alice));
            _jarHoldsItsBooks(fresh);
        }
        _human(alice);
        assertTrue(jar.isHuman(alice));
        _jarHoldsItsBooks(jar);
    }

    /// The reads: who entered in which place, the prize coins in order, and the next day to close.
    function test_reads_entrants_coins_andTheNextDayToClose() public {
        (bool any,) = jar.nextToClose();
        assertFalse(any);
        _enter(alice);
        _enter(bob);
        uint256 day = jar.today();
        assertEq(jar.entrantOf(day, 0), alice);
        assertEq(jar.entrantOf(day, 1), bob);
        assertEq(jar.entrantOf(day, 2), address(0));
        Currency[] memory c = jar.coins();
        assertEq(c.length, 3);
        assertEq(Currency.unwrap(c[0]), address(token0));
        assertEq(Currency.unwrap(c[1]), address(token1));
        assertEq(Currency.unwrap(c[2]), address(0));
        uint256 next;
        (any, next) = jar.nextToClose();
        assertTrue(any);
        assertEq(next, day);
        _tipEth(1);
        _nextDay();
        jar.close();
        (any,) = jar.nextToClose();
        assertFalse(any);
        _jarHoldsItsBooks(jar);
    }

    // ---- fuzz: the jar holds exactly its books ----

    /// Any tip amounts in an ERC-20 and in native ETH, a day closed and won, then a claim of one coin, an expire of a
    /// second day, and the rest claimed: after every call the jar holds exactly its books in token0, token1 and ETH.
    function testFuzz_tipCloseClaimExpire_theJarHoldsExactlyItsBooks(uint256 t0, uint256 tEth, uint256 t1, uint256 eth2)
        public
    {
        t0 = bound(t0, 1, 1e30);
        tEth = bound(tEth, 1, 1e24);
        t1 = bound(t1, 1, 1e30);
        eth2 = bound(eth2, 1, 1e24);
        _enter(alice);
        _tipToken(token0, t0);
        _jarHoldsItsBooks(jar);
        _tipEth(tEth);
        _jarHoldsItsBooks(jar);
        uint256 day = jar.today();
        _nextDay();
        (, uint256 requestId) = jar.close();
        _jarHoldsItsBooks(jar);
        _answer(requestId, 0);
        // new tips while the first prize waits: they belong to the open tips, not to the won day
        _tipToken(token1, t1);
        _tipEth(eth2);
        _jarHoldsItsBooks(jar);
        vm.prank(alice);
        assertEq(jar.claim(day, ETH, alice), tEth);
        _jarHoldsItsBooks(jar);
        // a second day is asked and never answered: it expires and its prize goes back to the tips
        _enter(bob);
        uint256 day2 = jar.today();
        _nextDay();
        (, uint256 request2) = jar.close();
        assertTrue(request2 != 0);
        _jarHoldsItsBooks(jar);
        vm.warp(block.timestamp + jar.ANSWER_WAIT());
        jar.expire(day2);
        _jarHoldsItsBooks(jar);
        vm.prank(alice);
        assertEq(jar.claim(day, Currency.wrap(address(token0)), alice), t0);
        assertEq(token0.balanceOf(alice), t0);
        assertEq(alice.balance, tEth);
        assertEq(jar.open(Currency.wrap(address(token1))), t1);
        assertEq(jar.open(ETH), eth2);
        _jarHoldsItsBooks(jar);
    }

    /// Any donate amounts in the two ERC-20s: everything goes to the PoolManager and the jar keeps none of it.
    function testFuzz_donate_theJarKeepsNoneOfIt(uint256 a0, uint256 a1) public {
        a0 = bound(a0, 0, 1e24);
        a1 = bound(a1, a0 == 0 ? 1 : 0, 1e24);
        _open();
        _fund(alice);
        _join(alice, 1e18);
        address donor = makeAddr("donor");
        token0.mint(donor, a0);
        token1.mint(donor, a1);
        vm.startPrank(donor);
        token0.approve(address(jar), a0);
        token1.approve(address(jar), a1);
        jar.donate(key, a0, a1);
        vm.stopPrank();
        assertEq(token0.balanceOf(donor), 0);
        assertEq(token1.balanceOf(donor), 0);
        _jarHoldsItsBooks(jar);
    }
}
