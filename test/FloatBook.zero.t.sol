// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {StockGate} from "../src/helpers/StockGate.sol";
import {FloatBook} from "../src/helpers/FloatBook.sol";

/// Calls the book the way AgentFloat does, from a contract.
contract FloatBookCaller {
    function poolOut(StockGate gate, Currency cash, address owner, PoolKey calldata key, uint256 shares, bool up)
        external
        view
        returns (uint256, uint256)
    {
        return FloatBook.poolOut(gate, cash, owner, key, shares, 0, up);
    }

    function coinOut(StockGate gate, Currency coin, Currency cash, uint256 amountIn, bool up)
        external
        view
        returns (uint256, uint256)
    {
        return FloatBook.coinOut(gate, coin, cash, amountIn, 0, up);
    }
}

/// Must never happen: an empty position is held up by a price. Zero shares of a pool and zero of a coin are worth
/// zero without asking anyone, so a float that holds nothing of a coin is never stopped by that coin's dead feed.
/// The gate here is an address with no code: any read of it reverts, so a zero answer proves nothing was read.
contract FloatBookZeroTest is Test {
    FloatBookCaller book = new FloatBookCaller();
    StockGate noGate = StockGate(makeAddr("no gate"));
    Currency cash = Currency.wrap(makeAddr("cash"));
    Currency coin = Currency.wrap(makeAddr("coin"));
    PoolKey key;

    function test_zeroSharesAreWorthZeroUnread() public view {
        for (uint256 i; i < 2; ++i) {
            (uint256 all, uint256 own) = book.poolOut(noGate, cash, address(this), key, 0, i == 0);
            assertEq(all, 0, "zero shares priced");
            assertEq(own, 0, "zero own shares priced");
        }
    }

    function test_zeroOfACoinIsWorthZeroUnread() public view {
        for (uint256 i; i < 2; ++i) {
            (uint256 all, uint256 own) = book.coinOut(noGate, coin, cash, 0, i == 0);
            assertEq(all, 0, "zero coins priced");
            assertEq(own, 0, "zero own coins priced");
        }
    }

    /// The control: one share or one unit does read the gate, and with no gate it stops. The zero answers above are
    /// the early returns, not a gate that happens to answer zero.
    function test_oneUnitReadsTheGate() public {
        vm.expectRevert();
        book.poolOut(noGate, cash, address(this), key, 1, true);
        vm.expectRevert();
        book.coinOut(noGate, coin, cash, 1, true);
    }
}
