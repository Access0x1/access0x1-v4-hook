// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {PoolDonateTest} from "@uniswap/v4-core/src/test/PoolDonateTest.sol";

/// The hook has no donate bit (the address ends 0x28C8): a donation to one of its pools is the PoolManager's own act,
/// goes to the providers through the range, and can neither be refused nor break an exit.
contract MandateDonateTest is Fixture {
    uint256 constant SHARES = 1e18;
    PoolDonateTest donor;
    address donorAccount = makeAddr("donor");

    function setUp() public override {
        super.setUp();
        _open();
        _fund(alice);
        donor = new PoolDonateTest(manager);
        token0.mint(donorAccount, 1e30);
        token1.mint(donorAccount, 1e30);
        vm.startPrank(donorAccount);
        token0.approve(address(donor), type(uint256).max);
        token1.approve(address(donor), type(uint256).max);
        vm.stopPrank();
    }

    function test_aDonationToTheHooksPool_isNotRefused() public {
        _join(alice, SHARES);
        vm.prank(donorAccount);
        donor.donate(key, 1e16, 1e16, "");
    }

    function test_aDonation_goesToTheProviders_andTheyGetItAtTheExit() public {
        (uint256 paid0, uint256 paid1) = _join(alice, SHARES);
        vm.prank(donorAccount);
        donor.donate(key, 1e17, 1e17, "");
        uint256 mine = _shares(alice);
        vm.prank(alice);
        (uint256 out0, uint256 out1) = hook.exit(key, mine, 0, 0, alice, block.timestamp);
        // the donation is a gain, so the exit's SETTLE UP mints the curator's fee on it (at most 20%): alice gets her
        // deposit back and at least 78% of what was donated, nothing is lost beyond that cap
        assertGe(out0 + out1, paid0 + paid1 + (2e17 * 78) / 100);
        assertLe(out0 + out1, paid0 + paid1 + 2e17);
    }

    function test_aDonation_cannotStopAnExit_evenWithNoPrice() public {
        _join(alice, SHARES);
        vm.prank(donorAccount);
        donor.donate(key, 1e17, 1e17, "");
        vm.warp(block.timestamp + 365 days); // the price is long stale
        uint256 mine = _shares(alice);
        vm.prank(alice);
        (uint256 out0, uint256 out1) = hook.exit(key, mine, 0, 0, alice, block.timestamp);
        assertGt(out0 + out1, 0);
    }

    function test_aDonation_raisesTheValueRatio_soTheNextSettleMintsAFeeOnIt() public {
        _join(alice, SHARES);
        hook.settle(key);
        uint256 before_ = hook.bookOf(id).marks.hwm;
        vm.prank(donorAccount);
        donor.donate(key, 1e17, 1e17, "");
        hook.settle(key);
        assertGt(hook.bookOf(id).marks.hwm, before_);
        assertGt(_shares(address(hook)), 0); // the curator's fee on the gain, held unreleased
    }
}
