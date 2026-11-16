// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {Mandate} from "../src/Mandate.sol";

/// A token that calls back into the hook while the hook is taking it from a provider.
contract ReentrantToken is MockERC20("Reentrant", "RE", 18) {
    Mandate public hook;
    PoolKey public key;
    bytes4 public transferAnswer;
    bytes4 public ratioAnswer;
    bytes4 public joinAnswer;
    bool armed;

    function arm(Mandate hook_, PoolKey memory key_) external {
        hook = hook_;
        key = key_;
        armed = true;
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        if (armed) {
            armed = false;
            uint256 id = uint256(PoolId.unwrap(PoolIdLibrary.toId(key)));
            try hook.transfer(address(this), id, 0) {} catch (bytes memory why) { transferAnswer = bytes4(why); }
            try hook.ratioOf(key) {} catch (bytes memory why) { ratioAnswer = bytes4(why); }
            try hook.join(key, 1e18, type(uint256).max, type(uint256).max, from, block.timestamp) {}
            catch (bytes memory why) { joinAnswer = bytes4(why); }
        }
        return super.transferFrom(from, to, amount);
    }
}

/// One action of the hook at a time (09 pattern 7 and D5): a token that calls back in the middle of a JOIN
/// can neither move shares, nor read a half-written value, nor start another action.
contract MandateGuardTest is Fixture {
    function test_aTokenThatCallsBackDuringAJoin_isLockedOutOfTransfersValueViewsAndVerbs() public {
        ReentrantToken evil = new ReentrantToken();
        MockERC20 plain = new MockERC20("Plain", "P", 18);
        (address a, address b) = address(evil) < address(plain) ? (address(evil), address(plain)) : (address(plain), address(evil));
        PoolKey memory k = PoolKey(Currency.wrap(a), Currency.wrap(b), FEE, SPACING, IHooks(address(hook)));
        _openPool(k, _settings(), 1200);
        evil.mint(alice, 1e30);
        plain.mint(alice, 1e30);
        vm.startPrank(alice);
        evil.approve(address(hook), type(uint256).max);
        plain.approve(address(hook), type(uint256).max);
        evil.arm(hook, k);
        hook.join(k, 1e18, type(uint256).max, type(uint256).max, alice, block.timestamp);
        vm.stopPrank();
        assertEq(evil.transferAnswer(), IMandate.Locked.selector);
        assertEq(evil.ratioAnswer(), IMandate.Locked.selector);
        assertEq(evil.joinAnswer(), IMandate.Locked.selector);
        assertEq(hook.totalSupply(uint256(PoolId.unwrap(PoolIdLibrary.toId(k)))), 1e18); // the join itself went through, once
    }
}
