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
    }

    /// A prize is never sent to the zero address.
    function test_aPrizeToNobody_isRefused() public {
        uint256 day = _wonBy(alice);
        vm.prank(alice);
        vm.expectRevert(TipJar.NoRecipient.selector);
        jar.claim(day, ETH, address(0));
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
    }

    /// The Safe cannot name a human check that is not a contract.
    function test_setHuman_refusesAnAddressWithNoCode() public {
        TipJar fresh = _jar(_threeCoins());
        vm.prank(safe);
        vm.expectRevert(TipJar.NoCode.selector);
        fresh.setHuman(IHuman(makeAddr("no code")));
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
        }
        _human(alice);
        assertTrue(jar.isHuman(alice));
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
    }
}
