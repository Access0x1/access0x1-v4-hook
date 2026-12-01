// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {Store} from "../src/libraries/Store.sol";
import {Mandate} from "../src/Mandate.sol";
import {HumanRebate} from "../src/helpers/HumanRebate.sol";

/// A stand-in for the hook that answers only what the pot asks of it here: the PoolManager (once, when the pot is made)
/// and a pool's settings. It can hold settings the real hook never opens a pool with.
contract SettingsStandIn {
    Store.Settings internal s;

    function set(Store.Settings calldata s_) external {
        s = s_;
    }

    function poolManager() external pure returns (address) {
        return address(0xB0B);
    }

    function settingsOf(PoolId) external view returns (Store.Settings memory) {
        return s;
    }
}

/// Must never happen: the pot prices a rebate from the dynamic-fee flag. A changing-fee key carries 0x800000 in its fee
/// field (8,388,608 pips, over 800%), which is a flag, not a fee; a pool the hook knows with a changing fee and no curve
/// has no lowest fee, so the pot answers zero for it. The real hook never opens such a pool (Opening refuses a changing
/// fee without a curve, BadCurve), so only a stand-in that holds one can ask; the pot's own rule is what is proven.
contract HumanRebateLowestFeeTest is Test {
    SettingsStandIn standIn = new SettingsStandIn();
    HumanRebate pot;
    PoolKey changing;
    PoolKey fixedFee;
    address curator = makeAddr("curator");

    function setUp() public {
        pot = new HumanRebate(Mandate(payable(address(standIn))), makeAddr("safe"));
        changing.fee = LPFeeLibrary.DYNAMIC_FEE_FLAG;
        fixedFee.fee = 3000;
    }

    function _set(address curator_, uint24 base, uint24 cap) internal {
        Store.Settings memory s;
        s.curator = curator_;
        s.feeBase = base;
        s.feeCap = cap;
        standIn.set(s);
    }

    function test_aChangingFeePoolWithNoCurve_hasNoLowestFee() public {
        _set(curator, 0, 0);
        assertEq(pot.lowestFee(changing), 0, "the dynamic-fee flag was taken for the pool's lowest fee");
    }

    /// The controls: the same rule's other answers, so the zero above is the changing-fee case's own, not a pot that
    /// answers zero for everything: a fixed-fee pool answers its fee, a curve answers its base, and a pool the hook does
    /// not know answers zero whatever its key.
    function test_theRulesOtherAnswers() public {
        _set(curator, 0, 0);
        assertEq(pot.lowestFee(fixedFee), 3000, "a fixed-fee pool did not answer its fee");
        _set(curator, 500, 3000);
        assertEq(pot.lowestFee(changing), 500, "a curve did not answer its base");
        _set(address(0), 500, 3000);
        assertEq(pot.lowestFee(changing), 0, "a pool the hook does not know answered a fee");
        assertEq(pot.lowestFee(fixedFee), 0, "a pool the hook does not know answered a fee");
    }
}
