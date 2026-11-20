// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {Mandate} from "../src/Mandate.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {CustomRevert} from "@uniswap/v4-core/src/libraries/CustomRevert.sol";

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

/// A token that, while the hook takes it from a joiner, swaps in its own pool straight on the PoolManager (which the
/// hook has unlocked) and pays for the swap with claims it holds, so it never touches the PoolManager's sync. Such a
/// swap reaches the hook's swap callbacks without passing the hook's lock: it would re-centre the range and fill
/// waits and orders in the middle of the join, between the payment and the curator's fee carry.
contract SwappingToken is MockERC20("Swapping", "SW", 18) {
    IPoolManager public manager;
    PoolKey public key;
    bool public sellZero;
    bytes public swapRevert;
    bool armed;

    function arm(IPoolManager manager_, PoolKey memory key_, bool sellZero_) external {
        (manager, key, sellZero, armed) = (manager_, key_, sellZero_, true);
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        if (armed) {
            armed = false;
            try this.swapInside() {} catch (bytes memory why) { swapRevert = why; }
        }
        return super.transferFrom(from, to, amount);
    }

    function swapInside() external {
        require(msg.sender == address(this));
        uint256 amountIn = 1e15;
        BalanceDelta d = manager.swap(
            key,
            SwapParams(sellZero, -int256(amountIn), sellZero ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1),
            ""
        );
        (Currency inC, Currency outC) = sellZero ? (key.currency0, key.currency1) : (key.currency1, key.currency0);
        int128 paid = sellZero ? d.amount0() : d.amount1();
        int128 got = sellZero ? d.amount1() : d.amount0();
        manager.burn(address(this), inC.toId(), uint256(uint128(-paid)));
        if (got > 0) manager.mint(address(this), outC.toId(), uint256(uint128(got)));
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

    /// Static analysis 11-20 (forge lint reentrancy-balance on PLACE, and the swap callbacks having no lock): a token
    /// that swaps in its own pool while the hook takes it from a joiner is refused (Locked), so no swap, re-centre,
    /// wait match or order fill can run in the middle of a hook action; the join itself goes through, once.
    function test_aTokenThatSwapsInItsOwnPoolDuringAJoin_isRefused() public {
        SwappingToken evil = new SwappingToken();
        (address a, address b) = address(evil) < address(token1) ? (address(evil), address(token1)) : (address(token1), address(evil));
        PoolKey memory k = PoolKey(Currency.wrap(a), Currency.wrap(b), FEE, SPACING, IHooks(address(hook)));
        _openPool(k, _settings(), 1200);
        // a first provider, so the pool has liquidity to swap against
        evil.mint(bob, 1e30);
        token1.mint(bob, 1e36);
        vm.startPrank(bob);
        evil.approve(address(hook), type(uint256).max);
        token1.approve(address(hook), type(uint256).max);
        hook.join(k, 1e18, type(uint256).max, type(uint256).max, bob, block.timestamp);
        vm.stopPrank();
        // the token holds token1 claims to pay for its swap (bought through an ordinary router in the fixture's pool)
        _open();
        _fund(alice);
        _join(alice, 1e18);
        token0.mint(address(evil), 1e18);
        vm.startPrank(address(evil));
        token0.approve(address(router), type(uint256).max);
        router.swap(key, _params(true, 1e17), PoolSwapTest.TestSettings({takeClaims: true, settleUsingBurn: false}), "");
        vm.stopPrank();
        assertGt(manager.balanceOf(address(evil), key.currency1.toId()), 1e15);

        evil.mint(alice, 1e30);
        token1.mint(alice, 1e36);
        vm.startPrank(alice);
        evil.approve(address(hook), type(uint256).max);
        bool sellToken1First = Currency.unwrap(k.currency0) == address(token1);
        evil.arm(manager, k, sellToken1First);
        uint256 supplyBefore = hook.totalSupply(uint256(PoolId.unwrap(PoolIdLibrary.toId(k))));
        hook.join(k, 1e17, type(uint256).max, type(uint256).max, alice, block.timestamp);
        vm.stopPrank();
        // v4 wraps a hook's revert: WrappedError(hook, beforeSwap selector, the hook's reason, HookCallFailed())
        bytes memory why = evil.swapRevert();
        assertEq(bytes4(why), CustomRevert.WrappedError.selector);
        bytes memory body = new bytes(why.length - 4);
        for (uint256 i = 0; i < body.length; ++i) body[i] = why[i + 4];
        (address target, bytes4 callback, bytes memory reason,) = abi.decode(body, (address, bytes4, bytes, bytes));
        assertEq(target, address(hook));
        assertEq(callback, IHooks.beforeSwap.selector);
        assertEq(bytes4(reason), IMandate.Locked.selector);
        assertEq(hook.totalSupply(uint256(PoolId.unwrap(PoolIdLibrary.toId(k)))) - supplyBefore, 1e17);
    }
}
