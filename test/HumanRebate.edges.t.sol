// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {HumanRebateBase} from "./HumanRebate.t.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {HumanRebate} from "../src/helpers/HumanRebate.sol";

/// A pool coin with three switches a test turns on after the pool is set up: it refuses to pay one address, it keeps
/// a fee on every transferFrom, and when it pays one address it first tries to come back into the pot.
contract SwitchToken is MockERC20("Switch", "SW", 18) {
    address public blocked;
    bool public feeOn;
    HumanRebate public pot;
    PoolKey public key;
    address public reenterOn;
    bytes public inside;

    function block_(address who) external {
        blocked = who;
    }

    function fee(bool on) external {
        feeOn = on;
    }

    function reenter(HumanRebate pot_, PoolKey calldata key_, address on) external {
        (pot, key, reenterOn) = (pot_, key_, on);
    }

    function transfer(address to, uint256 amount) public override returns (bool) {
        if (to == blocked) revert("blocked");
        if (to == reenterOn && reenterOn != address(0)) {
            try pot.collect(key) {}
            catch (bytes memory why) {
                inside = why;
            }
        }
        return super.transfer(to, amount);
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        super.transferFrom(from, to, amount);
        if (feeOn) _burn(to, amount / 100);
        return true;
    }
}

/// HumanRebate's edges, from the outside. A pool of another hook or one the hook does not know pays nothing back; the
/// pot's filling and its Safe calls refuse another hook's pool; a refused rebate in the second coin leaves the books as
/// they were; a swap the pool cannot fill whole, a coin that arrives short, and a coin that tries to come back into
/// the pot while being paid are each refused, and none of them moves the pot.
contract HumanRebateEdgesTest is HumanRebateBase {
    using PoolIdLibrary for PoolKey;

    SwitchToken sw;

    /// A pool of the fixture's lower token and the switch token (the switch token is currency1), with the pot on both
    /// lists, a provider, fees collected into the pot, and terms at the highest rate. It becomes `key`.
    function _switchPool() internal {
        sw = SwitchToken(address(uint160(type(uint160).max - 7)));
        deployCodeTo("HumanRebate.edges.t.sol:SwitchToken", address(sw));
        key = PoolKey(Currency.wrap(address(token0)), Currency.wrap(address(sw)), FEE, SPACING, IHooks(address(hook)));
        id = key.toId();
        _openWithPot(key, _settings());
        address[3] memory who = [alice, swapper, person];
        address[3] memory spender = [address(hook), address(router), address(pot)];
        for (uint256 i; i < 3; ++i) {
            token0.mint(who[i], 1e36);
            sw.mint(who[i], 1e36);
            vm.startPrank(who[i]);
            token0.approve(spender[i], type(uint256).max);
            sw.approve(spender[i], type(uint256).max);
            vm.stopPrank();
        }
        _join(alice, 1e18);
        _churn(swapper, 1e16, 20);
        hook.settle(key);
        pot.collect(key);
        _terms(1_000, BIG, BIG);
    }

    function _other() internal view returns (PoolKey memory k) {
        k = key;
        k.hooks = IHooks(address(0));
    }

    /// G14, the pot's custody rule: it holds money by design, so after every call its balance of each coin equals
    /// exactly `potOf(id)` for the pool under test (native ETH included, zero when the pool has no ETH side), and it
    /// holds none of any other coin this suite moves (token0, token1, the switch token).
    function _potHoldsOnlyItsBooks() internal view {
        _booksMatch();
        address[3] memory coins = [address(token0), address(token1), address(sw)];
        for (uint256 i; i < 3; ++i) {
            address c = coins[i];
            if (c == address(0) || c.code.length == 0) continue;
            if (c == Currency.unwrap(key.currency0) || c == Currency.unwrap(key.currency1)) continue;
            assertEq(MockERC20(c).balanceOf(address(pot)), 0, "the pot holds a coin no book of this pool counts");
        }
    }

    /// The fixture's pool with native ETH as currency0 (it becomes `key`): the pot on both lists, a provider, swaps
    /// both ways, fees collected into the pot, terms at the highest rate.
    function _ethPool() internal {
        key.currency0 = Currency.wrap(address(0));
        id = key.toId();
        _openWithPot(key, _settings());
        _fund(alice);
        vm.deal(alice, 1e30);
        vm.prank(alice);
        hook.join{value: 1e30}(key, 1e18, type(uint256).max, type(uint256).max, alice, block.timestamp);
        _fundSwapper(swapper);
        vm.deal(swapper, 1e30);
        for (uint256 i; i < 3; ++i) {
            vm.prank(swapper);
            router.swap{value: 1e15}(key, _params(true, 1e15), _plain(), "");
            vm.prank(swapper);
            router.swap(key, _params(false, 1e15), _plain(), "");
        }
        hook.settle(key);
        pot.collect(key);
        _terms(1_000, BIG, BIG);
    }

    /// Another hook's pool, and a pool of this hook that was never opened (even with terms set), pay nothing back.
    function test_aPoolOfAnotherHook_orOneNeverOpened_paysNothingBack() public {
        _ready(1e16, 20);
        _terms(1_000, BIG, BIG);
        assertGt(pot.rebateOf(key, true, 1e16, person), 0, "the open pool pays back");
        assertEq(pot.rebateOf(_other(), true, 1e16, person), 0);
        PoolKey memory never = _keyWith(500, 10);
        vm.prank(safe);
        pot.setTerms(never, 1_000, uint112(BIG), uint112(BIG));
        assertEq(pot.lowestFee(never), 0);
        assertEq(pot.rebateOf(never, true, 1e16, person), 0);
        _potHoldsOnlyItsBooks();
    }

    /// Swap, collect, cash out, terms and retire all refuse a pool of another hook.
    function test_thePotsCalls_refuseAnotherHooksPool() public {
        _ready(1e16, 20);
        PoolKey memory other = _other();
        vm.expectRevert(HumanRebate.NotMandate.selector);
        pot.swap(other, true, 1, 0, block.timestamp);
        vm.expectRevert(HumanRebate.NotMandate.selector);
        pot.collect(other);
        vm.startPrank(safe);
        vm.expectRevert(HumanRebate.NotMandate.selector);
        pot.cashOut(other, 1, 0, 0, block.timestamp);
        vm.expectRevert(HumanRebate.NotMandate.selector);
        pot.setTerms(other, 1_000, 1, 1);
        vm.expectRevert(HumanRebate.NotMandate.selector);
        pot.retire(other);
        vm.stopPrank();
        _potHoldsOnlyItsBooks();
    }

    /// A rebate in the second coin that the coin refuses to pay: the swap goes through, the pot and the day are as
    /// they were, and the refusal is logged.
    function test_aRefusedRebateInTheSecondCoin_leavesTheBooksAsTheyWere() public {
        _switchPool();
        (uint128 b0, uint128 b1) = pot.potOf(id);
        assertGt(pot.rebateOf(key, false, 1e16, person), 0, "a rebate is due");
        sw.block_(person);
        vm.expectEmit(true, true, false, false, address(pot));
        emit HumanRebate.RebateRefused(id, person, key.currency1, 0);
        vm.prank(person);
        (uint256 out, uint256 rebate) = pot.swap(key, false, 1e16, 0, block.timestamp);
        assertGt(out, 0, "the swap went through");
        assertEq(rebate, 0);
        (uint128 a0, uint128 a1) = pot.potOf(id);
        assertEq(a0, b0);
        assertEq(a1, b1);
        (, uint256 used1) = pot.usedToday(person, id);
        assertEq(used1, 0);
        _potHoldsOnlyItsBooks();
    }

    /// While the pot pays a rebate, the coin cannot bring anyone back into the pot: Locked, and the rebate is paid once.
    function test_aCoinThatComesBackWhileBeingPaid_isLockedOut() public {
        _switchPool();
        sw.reenter(pot, key, person);
        uint256 due = pot.rebateOf(key, false, 1e16, person);
        assertGt(due, 0);
        vm.prank(person);
        (, uint256 rebate) = pot.swap(key, false, 1e16, 0, block.timestamp);
        assertEq(rebate, due);
        assertEq(bytes4(sw.inside()), HumanRebate.Locked.selector);
        _potHoldsOnlyItsBooks();
    }

    /// A coin that delivers less than the swap needs is refused whole: nothing moves.
    function test_aCoinThatArrivesShort_isRefused() public {
        _switchPool();
        sw.fee(true);
        (uint128 b0, uint128 b1) = pot.potOf(id);
        vm.prank(person);
        vm.expectRevert(HumanRebate.ShortArrival.selector);
        pot.swap(key, false, 1e16, 0, block.timestamp);
        (uint128 a0, uint128 a1) = pot.potOf(id);
        assertEq(a0, b0);
        assertEq(a1, b1);
        _potHoldsOnlyItsBooks();
    }

    /// A swap bigger than the pool can fill is refused whole, never filled in part.
    function test_aSwapThePoolCannotFillWhole_isRefused() public {
        _ready(1e16, 20);
        _give(person, 1e30, 0);
        vm.prank(person);
        vm.expectRevert(HumanRebate.PartFilled.selector);
        pot.swap(key, true, 1e30, 0, block.timestamp);
        _potHoldsOnlyItsBooks();
    }

    /// G14, ERC-20: any amount, either way, on the switch-token pool, with the switch token refusing to pay the
    /// person or not. When it refuses (only when the person spends it, so the rebate is due in it), the swap goes
    /// through and nothing is paid back; otherwise the rebate is what the view said. Either way the pot's two coins
    /// move by exactly the rebate paid and still equal its books.
    function testFuzz_anyAmountEitherWay_refusedOrPaid_thePotHoldsOnlyItsBooks(
        uint256 amountIn,
        bool zeroForOne,
        bool refuse
    ) public {
        amountIn = bound(amountIn, 1e6, 1e16);
        _switchPool();
        refuse = refuse && !zeroForOne; // a blocked person cannot receive sw as output, so refuse only the rebate
        if (refuse) sw.block_(person);
        (uint128 b0, uint128 b1) = pot.potOf(id);
        uint256 due = pot.rebateOf(key, zeroForOne, amountIn, person);
        vm.prank(person);
        (uint256 out, uint256 rebate) = pot.swap(key, zeroForOne, amountIn, 0, block.timestamp);
        assertGt(out, 0, "the swap went through");
        assertEq(rebate, refuse ? 0 : due, "the rebate is not what the view said");
        (uint128 a0, uint128 a1) = pot.potOf(id);
        assertEq(uint256(a0), zeroForOne ? b0 - rebate : b0);
        assertEq(uint256(a1), zeroForOne ? b1 : b1 - rebate);
        _potHoldsOnlyItsBooks();
    }

    /// G14, native ETH: any amount, either way, on a pool of native ETH and a token. ETH in is paid back in ETH, the
    /// token in is paid back in the token; the pot's ETH and token balances equal its books after the swap.
    function testFuzz_anyAmountEitherWay_inAnEthPool_thePotHoldsOnlyItsBooks(uint256 amountIn, bool zeroForOne)
        public
    {
        amountIn = bound(amountIn, 1e6, 1e15);
        _ethPool();
        (uint128 b0, uint128 b1) = pot.potOf(id);
        assertEq(address(pot).balance, b0, "the pot's ETH is off its books before the swap");
        uint256 due = pot.rebateOf(key, zeroForOne, amountIn, person);
        uint256 rebate;
        if (zeroForOne) {
            vm.deal(person, amountIn);
            vm.prank(person);
            (, rebate) = pot.swap{value: amountIn}(key, true, amountIn, 0, block.timestamp);
        } else {
            _give(person, 0, amountIn);
            vm.prank(person);
            (, rebate) = pot.swap(key, false, amountIn, 0, block.timestamp);
        }
        assertEq(rebate, due, "the rebate is not what the view said");
        (uint128 a0, uint128 a1) = pot.potOf(id);
        assertEq(uint256(a0), zeroForOne ? b0 - rebate : b0);
        assertEq(uint256(a1), zeroForOne ? b1 : b1 - rebate);
        _potHoldsOnlyItsBooks();
    }
}
