// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {console} from "forge-std/Script.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {Access0x1V4Hook} from "../src/Access0x1V4Hook.sol";
import {IAccess0x1Book} from "../src/interfaces/IAccess0x1Book.sol";
import {Access0x1V4Lens} from "../src/Access0x1V4Lens.sol";
import {Access0x1CoW} from "../src/Access0x1CoW.sol";
import {BaseScript} from "./base/BaseScript.sol";

/// @title CoWScript
/// @notice Coincidence of wants on the CoW hook (0x2888), live, one transaction per step, each read back from the chain
///         through the lens. The recorded pool must be on the CoW hook (01_OpenPoolAndDeposit `open(bool)` true).
///           wait()      a tenth of the sender's token0 is sold through the chain's own v4 router with the 96 bytes of
///                       hook data that make it WAIT: the hook keeps the whole input and gives nothing out yet. It waits
///                       run_cow_wait_blocks blocks for a price no worse than run_cow_limit_below ticks under the
///                       pool's (config.toml).
///           cross()     the sender sells token1 the other way, half the waiting order's value at the pool's price, with
///                       NO hook data, as any router or bot would: filled from the waiting order first, at the pool's
///                       own price, for half the pool's fee. Stops unless the order's proceeds grew.
///           takeBack()  the order's owner takes it back as it stands: its unsold token0 and its token1 proceeds. The
///                       hook's waiting claims fall by exactly what was paid.
///           close()     anyone, from the order's expiry block: its unsold part is sold through the pool as far as its
///                       limit holds after the pool's fees, and everything is paid to its owner.
///         Each step acts on the latest order (the lens's next order id less one).
/// @dev The hook holds every waiting coin as the PoolManager's ERC-6909 claims (`held`), apart from the pool's idle
///      claims; no step here moves the range, and no step can: only Chainlink's price does.
contract CoWScript is BaseScript {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for *;

    struct Ctx {
        Deployment d;
        PoolKey key;
        Access0x1V4Hook hook;
        Access0x1V4Lens lens;
    }

    /// @dev run_cow_limit_below in ticks; checked at most MAX_TICK, so it fits int24.
    function _limitBelow() internal view returns (int24) {
        // forge-lint: disable-next-line(unsafe-typecast)
        return int24(_kit().cowLimitBelow);
    }

    function _ctx() internal returns (Ctx memory c) {
        c.d = _load();
        require(
            c.d.cowHook != address(0) && c.d.poolHook == c.d.cowHook,
            "the recorded pool is not on the CoW hook: open it with 01_OpenPoolAndDeposit open(bool) true"
        );
        c.key = _key(c.d);
        c.hook = Access0x1V4Hook(payable(c.d.poolHook));
        c.lens = Access0x1V4Lens(c.d.lens);
        require(c.lens.cow(c.hook), "the hook is not in CoW mode");
    }

    function _latest(Ctx memory c) internal view returns (uint256 id, Access0x1CoW.Order memory o) {
        id = c.lens.nextOrderId(c.hook) - 1;
        o = c.lens.order(c.hook, id);
        require(o.owner != address(0), "no waiting order: run wait() first");
    }

    function _held(Ctx memory c) internal view returns (uint256, uint256) {
        return (c.lens.held(c.hook, c.key.currency0), c.lens.held(c.hook, c.key.currency1));
    }

    /// @notice A tenth of the sender's token0 waits for a buyer.
    function wait() external {
        Ctx memory c = _ctx();
        (, int24 tick,,) = _manager(c.d).getSlot0(c.key.toId());
        uint256 id = c.lens.nextOrderId(c.hook);
        uint256 amountIn = _part(_spendable(c.d.token0, msg.sender), _kit().cowWaitBps);
        require(amountIn > 0, "hold some token0 first");
        (uint256 h0,) = _held(c);
        // A waiting swap receives nothing now: its router minimum is 0 by design (the hook refuses to trade it at the
        // market instead).
        BalanceDelta delta =
            _swap(c, true, amountIn, c.lens.waitData(msg.sender, _kit().cowWaitBlocks, tick - _limitBelow()));
        Access0x1CoW.Order memory o = c.lens.order(c.hook, id);
        require(o.owner == msg.sender && o.sellsCurrency0, "the swap did not wait: no order for the sender");
        (uint256 h0After,) = _held(c);
        // In an empty book the whole input waits; orders already waiting the other way would fill part of it now.
        require(h0After > h0, "the hook's waiting claims did not grow");
        (uint256 unsold,) = c.lens.owedTo(c.hook, id);
        console.log("order         ", id);
        console.log("sold in       ", amountIn);
        console.log("waits token0  ", unsold);
        console.log("got now token1", uint256(int256(delta.amount1())));
        console.log("limit tick    ", vm.toString(o.tick), "pool tick", vm.toString(tick));
        console.log("expiry block  ", uint256(o.expiry));
    }

    /// @notice A swap the other way, no hook data, filled from the waiting order.
    function cross() external {
        Ctx memory c = _ctx();
        (uint256 id, Access0x1CoW.Order memory o) = _latest(c);
        require(o.sellsCurrency0, "the latest order sells token1: cross() sells token1 into a token0 order");
        (uint256 unsold, uint256 proceeds) = c.lens.owedTo(c.hook, id);
        (uint160 sqrtP,,,) = _manager(c.d).getSlot0(c.key.toId());
        // Half the order's value in token1 at the pool's price: price = (sqrtP / 2^96)^2 token1 per token0.
        uint256 amountIn = FullMath.mulDiv(FullMath.mulDiv(unsold, sqrtP, 1 << 96), sqrtP, 1 << 96) / 2;
        uint256 have = _spendable(c.d.token1, msg.sender);
        if (amountIn > have) amountIn = have;
        require(amountIn > 0, "hold some token1 first");
        BalanceDelta delta = _swap(c, false, amountIn, "");
        (uint256 unsoldAfter, uint256 proceedsAfter) = c.lens.owedTo(c.hook, id);
        require(proceedsAfter > proceeds, "the swap was not filled from the waiting order");
        (uint256 h0, uint256 h1) = _held(c);
        console.log("crossed in    ", amountIn);
        console.log("taker got     ", uint256(int256(delta.amount0())));
        console.log("order matched ", unsold - unsoldAfter);
        console.log("order earned  ", proceedsAfter - proceeds);
        console.log("waiting held  ", h0, h1);
    }

    /// @notice The order's owner takes it back as it stands.
    function takeBack() external {
        Ctx memory c = _ctx();
        (uint256 id, Access0x1CoW.Order memory o) = _latest(c);
        require(o.owner == msg.sender, "the latest order is not the sender's");
        _exit(c, id, false);
    }

    /// @notice Anyone, from the order's expiry block: sold through the pool down to its limit, the rest paid back.
    function close() external {
        Ctx memory c = _ctx();
        (uint256 id, Access0x1CoW.Order memory o) = _latest(c);
        require(block.number >= o.expiry, "the order has not expired: its owner may take it back instead");
        _exit(c, id, true);
    }

    /// @dev One swap through the chain's own v4 router, exact input, minimum 0 (a demonstration; a waiting swap gets
    ///      nothing now). Native ETH in goes with the call: one transaction, no approval.
    function _swap(Ctx memory c, bool zeroForOne, uint256 amountIn, bytes memory hookData)
        internal
        returns (BalanceDelta delta)
    {
        address tokenIn = zeroForOne ? c.d.token0 : c.d.token1;
        vm.startBroadcast();
        _approve(tokenIn, c.d.swapRouter);
        delta = _router(c.d).swapExactTokensForTokens{value: tokenIn == address(0) ? amountIn : 0}({
            amountIn: amountIn,
            amountOutMin: 0,
            zeroForOne: zeroForOne,
            poolKey: c.key,
            hookData: hookData,
            receiver: msg.sender,
            deadline: block.timestamp + _kit().swapDeadline
        });
        vm.stopBroadcast();
    }

    function _exit(Ctx memory c, uint256 id, bool sell) internal {
        (uint256 unsold, uint256 proceeds) = c.lens.owedTo(c.hook, id);
        (uint256 h0, uint256 h1) = _held(c);
        vm.startBroadcast();
        IAccess0x1Book(address(c.hook)).order(c.key, id, sell);
        vm.stopBroadcast();
        require(c.lens.order(c.hook, id).owner == address(0), "the order is still there");
        (uint256 h0After, uint256 h1After) = _held(c);
        if (!sell) {
            // Taken back as it stood: the hook's waiting claims fall by exactly what its owner was owed.
            require(h0 - h0After == unsold && h1 - h1After == proceeds, "the waiting claims did not fall by the payout");
        }
        console.log(sell ? "closed order  " : "took back     ", id);
        console.log("owed token0   ", unsold);
        console.log("owed token1   ", proceeds);
        console.log("held fell by  ", h0 - h0After, h1 - h1After);
        console.log("waiting held  ", h0After, h1After);
    }
}
