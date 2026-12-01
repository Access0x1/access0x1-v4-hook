// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {HumanRebateBase} from "./HumanRebate.t.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {HumanRebate} from "../src/helpers/HumanRebate.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";

/// A coin that, once aimed, calls the pot back when the PoolManager pays it out to the watched wallet, and keeps
/// what the pot answered.
contract RebateBackCoin is MockERC20("Back", "BK", 18) {
    HumanRebate pot;
    PoolKey key;
    address watch;
    bool public tried;
    bytes public answer;

    function aim(HumanRebate pot_, PoolKey calldata key_, address watch_) external {
        (pot, key, watch) = (pot_, key_, watch_);
    }

    function transfer(address to, uint256 amount) public override returns (bool) {
        if (watch != address(0) && to == watch) {
            watch = address(0); // once
            tried = true;
            try pot.collect(key) {}
            catch (bytes memory reason) {
                answer = reason;
            }
        }
        return super.transfer(to, amount);
    }
}

/// Must never happen: a coin calls the pot back while the pot is in the middle of a swap and runs a second action
/// inside the first. The pot's swap has the PoolManager pay the output straight to the caller, so the output coin
/// is called while the pot's swap is still open.
contract HumanRebateReenterTest is HumanRebateBase {
    RebateBackCoin back;
    PoolKey bkey;
    bool backIs0;

    function setUp() public override {
        super.setUp();
        back = new RebateBackCoin();
        backIs0 = address(back) < address(token1);
        bkey = PoolKey({
            currency0: Currency.wrap(backIs0 ? address(back) : address(token1)),
            currency1: Currency.wrap(backIs0 ? address(token1) : address(back)),
            fee: FEE,
            tickSpacing: SPACING,
            hooks: IHooks(address(hook))
        });
        _openPool(bkey, _settings(), 1200);
        back.mint(alice, 1e36);
        token1.mint(alice, 1e36);
        vm.startPrank(alice);
        back.approve(address(hook), type(uint256).max);
        token1.approve(address(hook), type(uint256).max);
        hook.join(bkey, 1e18, type(uint256).max, type(uint256).max, alice, block.timestamp);
        vm.stopPrank();
        token1.mint(swapper, 1e18);
        vm.prank(swapper);
        token1.approve(address(pot), type(uint256).max);
    }

    function _buyBack() internal returns (uint256 out) {
        vm.prank(swapper);
        (out,) = pot.swap(bkey, !backIs0, 1e15, 0, block.timestamp);
    }

    function test_aCoinCallingBackMidSwapIsRefused() public {
        back.aim(pot, bkey, swapper);
        uint256 out = _buyBack();
        assertTrue(back.tried(), "the coin was never paid out");
        assertEq(back.answer(), abi.encodeWithSelector(HumanRebate.Locked.selector), "the pot let a second action in");
        assertGt(out, 0, "the swap paid nothing");
        assertEq(back.balanceOf(swapper), out, "the swapper was not paid what the swap says");
    }

    /// The control: called on its own, after the swap, the same collect gets past the guard and is answered by the
    /// hook itself (this pool pays the pot no share, so there is nothing to collect); so the Locked above is the
    /// pot's guard against the call that came inside the swap, not the collect's own answer.
    function test_theSameCollectOutsideASwapPassesTheGuard() public {
        _buyBack();
        vm.expectRevert(IMandate.NothingPaid.selector);
        pot.collect(bkey);
    }
}
