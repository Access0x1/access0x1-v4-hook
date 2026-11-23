// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PausingStock} from "./mocks/StockMocks.sol";

/// WHAT AN ISSUER'S PAUSE DOES (finding 5d). A pool of a stock token the issuer can pause, and a dollar. The hook has
/// no pause of its own and no one can stop an exit THROUGH THE HOOK, but an exit pays both tokens in one call, and the
/// PoolManager pays a token by calling its `transfer`. This file states what then happens, as it is: while the token is
/// paused an exit that would pay any of it reverts whole, the dollar side with it; nothing is lost or moved; the shares
/// can still change hands; an exit that pays no stock goes through; and the exit pays in full once the pause is lifted. No code in the hook can change this short of a redeploy.
contract StockPausedTest is Fixture {
    PausingStock stock;
    MockERC20 dollar;
    PoolKey pkey;
    uint256 shareId;
    bool stockIs0;

    function setUp() public override {
        super.setUp();
        stock = new PausingStock("Paused Stock", "PSTK");
        dollar = new MockERC20("Dollar", "USD", 18);
        stockIs0 = address(stock) < address(dollar);
        pkey = stockIs0
            ? PoolKey(Currency.wrap(address(stock)), Currency.wrap(address(dollar)), FEE, SPACING, IHooks(address(hook)))
            : PoolKey(Currency.wrap(address(dollar)), Currency.wrap(address(stock)), FEE, SPACING, IHooks(address(hook)));
        shareId = uint256(PoolId.unwrap(pkey.toId()));
        _openPool(pkey, _settings(), 1200);
        stock.mint(alice, 1e30);
        dollar.mint(alice, 1e30);
        vm.startPrank(alice);
        stock.approve(address(hook), type(uint256).max);
        dollar.approve(address(hook), type(uint256).max);
        hook.join(pkey, 1e18, type(uint256).max, type(uint256).max, alice, block.timestamp);
        vm.stopPrank();
    }

    function _held() internal view returns (uint256 shares, uint256 stockHeld, uint256 dollarHeld) {
        return (hook.balanceOf(alice, shareId), stock.balanceOf(alice), dollar.balanceOf(alice));
    }

    /// While the issuer pauses the stock token, an exit that would pay any stock reverts as a whole: the member gets
    /// neither the stock nor the dollars. Nothing moves and no share is burned.
    function test_whileTheIssuerPausesTheStock_anExitRevertsWhole_theDollarSideToo() public {
        (uint256 shares, uint256 stockBefore, uint256 dollarBefore) = _held();
        stock.setTransfersPaused(true);
        vm.startPrank(alice);
        vm.expectRevert();
        hook.exit(pkey, shares, 0, 0, alice, block.timestamp);
        vm.expectRevert();
        hook.exit(pkey, shares / 2, 0, 0, bob, block.timestamp); // paying another address changes nothing
        vm.stopPrank();
        (uint256 sharesAfter, uint256 stockAfter, uint256 dollarAfter) = _held();
        assertEq(sharesAfter, shares, "shares were burned by an exit that paid nothing");
        assertEq(stockAfter, stockBefore);
        assertEq(dollarAfter, dollarBefore, "the dollar side was paid: the statement in the docs is wrong");
    }

    /// The exit is blocked only by the paused token's own transfer. Once buyers have taken all the stock out of the
    /// range (the pool's price is above it, so the pool holds dollars only), an exit pays no stock and goes through
    /// while the token is still paused.
    function test_whileTheStockIsPaused_anExitThatPaysNoStock_goesThrough() public {
        dollar.mint(bob, 1e30);
        vm.startPrank(bob);
        dollar.approve(address(router), type(uint256).max);
        // buy stock with dollars until the range is empty of it
        router.swap(pkey, _params(!stockIs0, 1e24), _plain(), "");
        vm.stopPrank();
        (uint256 shares, uint256 stockBefore, uint256 dollarBefore) = _held();
        stock.setTransfersPaused(true);
        vm.prank(alice);
        (uint256 out0, uint256 out1) = hook.exit(pkey, shares, 0, 0, alice, block.timestamp);
        (uint256 stockOut, uint256 dollarOut) = stockIs0 ? (out0, out1) : (out1, out0);
        assertEq(stockOut, 0, "the pool still held stock: this is not the case the test is about");
        assertGt(dollarOut, 0);
        (, uint256 stockAfter, uint256 dollarAfter) = _held();
        assertEq(stockAfter, stockBefore);
        assertEq(dollarAfter - dollarBefore, dollarOut);
    }

    /// The pause holds nothing back for good: lifted, the same exit pays both tokens in full.
    function test_whenThePauseIsLifted_theSameExitPaysBothTokens() public {
        (uint256 shares, uint256 stockBefore, uint256 dollarBefore) = _held();
        stock.setTransfersPaused(true);
        vm.warp(block.timestamp + 30 days); // however long it lasts, and with every price stale
        vm.prank(alice);
        vm.expectRevert();
        hook.exit(pkey, shares, 0, 0, alice, block.timestamp);
        stock.setTransfersPaused(false);
        vm.prank(alice);
        (uint256 out0, uint256 out1) = hook.exit(pkey, shares, 0, 0, alice, block.timestamp);
        assertGt(out0, 0);
        assertGt(out1, 0);
        (uint256 sharesAfter, uint256 stockAfter, uint256 dollarAfter) = _held();
        assertEq(sharesAfter, 0);
        (uint256 stockOut, uint256 dollarOut) = stockIs0 ? (out0, out1) : (out1, out0);
        assertEq(stockAfter - stockBefore, stockOut);
        assertEq(dollarAfter - dollarBefore, dollarOut);
    }

    /// The shares are the hook's own ledger, not the token's: they change hands while the token is paused, so a
    /// position can still be passed on (the new holder waits for the pause to lift like anyone else).
    function test_whileTheStockIsPaused_theSharesStillChangeHands() public {
        (uint256 shares,,) = _held();
        stock.setTransfersPaused(true);
        vm.prank(alice);
        hook.transfer(bob, shareId, shares);
        assertEq(hook.balanceOf(bob, shareId), shares);
        stock.setTransfersPaused(false);
        vm.prank(bob);
        (uint256 out0, uint256 out1) = hook.exit(pkey, shares, 0, 0, bob, block.timestamp);
        assertGt(out0 + out1, 0);
    }
}
