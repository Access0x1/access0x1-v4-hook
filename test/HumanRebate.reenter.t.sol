// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {HumanRebateBase} from "./HumanRebate.t.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {HumanRebate} from "../src/helpers/HumanRebate.sol";

/// A coin that, once aimed, calls one of the pot's four guarded entries (0 swap, 1 collect, 2 cash out, 3 retire) when
/// the PoolManager pays it out to the watched wallet, and keeps what the pot answered. The pot it is aimed at names
/// this coin as its Safe, so the two Safe-only entries get past their Safe check and meet the guard itself.
contract RebateBackCoin is MockERC20("Back", "BK", 18) {
    HumanRebate pot;
    PoolKey key;
    address watch;
    uint8 entry;
    bool public tried;
    bytes public answer;

    function aim(HumanRebate pot_, PoolKey calldata key_, address watch_, uint8 entry_) external {
        (pot, key, watch, entry) = (pot_, key_, watch_, entry_);
    }

    /// The same call, made on its own, outside any swap.
    function fire(uint8 entry_) external returns (bytes memory) {
        return _call(entry_);
    }

    function transfer(address to, uint256 amount) public override returns (bool) {
        if (watch != address(0) && to == watch) {
            watch = address(0); // once
            tried = true;
            answer = _call(entry);
        }
        return super.transfer(to, amount);
    }

    function _call(uint8 e) internal returns (bytes memory reason) {
        if (e == 0) {
            try pot.swap(key, true, 1, 0, block.timestamp) {}
            catch (bytes memory r) {
                reason = r;
            }
        } else if (e == 1) {
            try pot.collect(key) {}
            catch (bytes memory r) {
                reason = r;
            }
        } else if (e == 2) {
            try pot.cashOut(key, 1, 0, 0, block.timestamp) {}
            catch (bytes memory r) {
                reason = r;
            }
        } else {
            try pot.retire(key) {}
            catch (bytes memory r) {
                reason = r;
            }
        }
    }
}

/// Must never happen: a coin calls the pot back while the pot is in the middle of a swap and runs a second action
/// inside the first. The pot's swap has the PoolManager pay the output straight to the caller, so the output coin is
/// called while the pot's swap is still open. Each of the pot's four guarded entries is tried from there: the guard is
/// copied into each, so each copy is proven on its own.
contract HumanRebateReenterTest is HumanRebateBase {
    RebateBackCoin back;
    HumanRebate guarded;
    PoolKey bkey;
    bool backIs0;

    function setUp() public override {
        super.setUp();
        back = new RebateBackCoin();
        guarded = new HumanRebate(hook, address(back)); // the coin is this pot's Safe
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
        token1.approve(address(guarded), type(uint256).max);
    }

    function _buyBack() internal returns (uint256 out) {
        vm.prank(swapper);
        (out,) = guarded.swap(bkey, !backIs0, 1e15, 0, block.timestamp);
    }

    function _refusedMidSwap(uint8 entry) internal {
        back.aim(guarded, bkey, swapper, entry);
        uint256 out = _buyBack();
        assertTrue(back.tried(), "the coin was never paid out");
        assertEq(back.answer(), abi.encodeWithSelector(HumanRebate.Locked.selector), "the pot let a second action in");
        assertGt(out, 0, "the swap paid nothing");
        assertEq(back.balanceOf(swapper), out, "the swapper was not paid what the swap says");
    }

    function test_aSwapCalledMidSwapIsRefused() public {
        _refusedMidSwap(0);
    }

    function test_aCollectCalledMidSwapIsRefused() public {
        _refusedMidSwap(1);
    }

    function test_aCashOutCalledMidSwapIsRefused() public {
        _refusedMidSwap(2);
    }

    function test_aRetireCalledMidSwapIsRefused() public {
        _refusedMidSwap(3);
    }

    /// The control: called on their own, after a swap, the same four calls get past the guard and are answered by their
    /// own rules (the coin has no approval to pay a swap, the pool pays this pot no share, the pot holds no shares and
    /// nothing to retire), never by the guard; so each Locked above is the guard's, met inside the swap.
    function test_theSameCallsOutsideASwapPassTheGuard() public {
        _buyBack();
        back.aim(guarded, bkey, address(0), 0);
        bytes memory locked = abi.encodeWithSelector(HumanRebate.Locked.selector);
        for (uint8 e; e < 4; ++e) {
            bytes memory r = back.fire(e);
            assertGt(r.length, 0, "control: the call outside a swap went through, so it cannot show the guard");
            assertTrue(keccak256(r) != keccak256(locked), "the guard refused a call made outside any swap");
        }
    }
}
