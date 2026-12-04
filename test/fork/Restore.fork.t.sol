// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test, console2} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {Mandate} from "../../src/Mandate.sol";
import {Store} from "../../src/libraries/Store.sol";

interface IPriceOf {
    function price(Currency currency0, Currency currency1) external view returns (uint160, uint256);
}

/// Putting a live pool's price back through a plain router, then joining, on a copy of a main network. Set RESTORE_RPC.
contract RestoreForkTest is Test {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    Mandate constant HOOK = Mandate(0x0e35514B94E46FBd75Db57606173f72B3E0628c8);

    receive() external payable {}

    function _usdc() internal view returns (address) {
        if (block.chainid == 1) return 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
        if (block.chainid == 8453) return 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
        if (block.chainid == 57073) return 0x2D270e6886d130D724215A266106e6832161EAEd;
        return 0x078D782b760474a361dDA0AF3839290b0EF57AD6;
    }

    function _key() internal view returns (PoolKey memory) {
        return PoolKey(Currency.wrap(address(0)), Currency.wrap(_usdc()), 0x800000, 10, IHooks(address(HOOK)));
    }

    function _show(string memory when, PoolKey memory k) internal view {
        IPoolManager m = HOOK.poolManager();
        (, int24 tick,,) = m.getSlot0(k.toId());
        Store.Book memory b = HOOK.bookOf(k.toId());
        console2.log(when);
        console2.log(" tick", int256(tick));
        console2.log(" lower", int256(b.lower));
        console2.log(" upper", int256(b.upper));
        console2.log(" hold0", uint256(b.hold0));
        console2.log(" hold1", uint256(b.hold1));
        console2.log(" liquidity", uint256(m.getLiquidity(k.toId())));
    }

    function _plan(PoolKey memory k, int24 past) internal view returns (uint256 maxIn, uint160 limit) {
        IPoolManager m = HOOK.poolManager();
        (uint160 sqrtP,,,) = m.getSlot0(k.toId());
        (uint160 ref,) = IPriceOf(address(HOOK.sources())).price(k.currency0, k.currency1);
        require(ref < sqrtP, "this run covers the pool above Chainlink");
        uint256 need = SqrtPriceMath.getAmount0Delta(ref, sqrtP, m.getLiquidity(k.toId()), true);
        maxIn = need * 2 * 1e6 / (1e6 - HOOK.settingsOf(k.toId()).feeCap) + 100;
        limit = past == 0 ? ref : TickMath.getSqrtPriceAtTick(TickMath.getTickAtSqrtPrice(ref) - past);
        console2.log("ref tick", int256(TickMath.getTickAtSqrtPrice(ref)));
    }

    function _swap(PoolKey memory k, int24 past) internal {
        (uint256 maxIn, uint160 limit) = _plan(k, past);
        PoolSwapTest router = new PoolSwapTest(HOOK.poolManager());
        vm.deal(address(this), 1 ether);
        router.swap{value: maxIn}(k, SwapParams(true, -int256(maxIn), limit), PoolSwapTest.TestSettings(false, false), "");
        console2.log("maxIn wei", maxIn);
        console2.log("eth left of 1e18", address(this).balance);
        console2.log("got usdc", IERC20(_usdc()).balanceOf(address(this)));
    }

    function _joinExit(PoolKey memory k) internal {
        uint256 shares = HOOK.totalSupply(uint256(PoolId.unwrap(k.toId()))) / 100;
        deal(_usdc(), address(this), 1000e6);
        IERC20(_usdc()).approve(address(HOOK), type(uint256).max);
        try HOOK.join{value: 0.1 ether}(k, shares, 0.1 ether, 1000e6, address(this), block.timestamp + 600) {
            console2.log("JOIN OK, shares", shares);
            (uint256 a, uint256 c) = HOOK.exit(k, shares, 0, 0, address(this), block.timestamp + 600);
            console2.log("EXIT OK", a, c);
        } catch (bytes memory why) {
            console2.log("JOIN REFUSED");
            console2.logBytes(why);
        }
    }

    function _run(int24 past) internal {
        PoolKey memory k = _key();
        require(HOOK.settingsOf(k.toId()).curator != address(0), "pool not found");
        _show("before", k);
        _swap(k, past);
        _show("after", k);
        _joinExit(k);
    }

    function _fork() internal returns (bool) {
        string memory rpc = vm.envOr("RESTORE_RPC", string(""));
        if (bytes(rpc).length == 0) return false;
        vm.createSelectFork(rpc);
        vm.roll(block.number + 1);
        return true;
    }

    /// Out of range: after the first swap the pool's price is outside the range; the next block's first swap asks the rule.
    function _second(PoolKey memory k, bool zeroForOne) internal {
        vm.roll(block.number + 1);
        vm.warp(block.timestamp + 12);
        PoolSwapTest router = new PoolSwapTest(HOOK.poolManager());
        (uint160 ref,) = IPriceOf(address(HOOK.sources())).price(k.currency0, k.currency1);
        int24 rt = TickMath.getTickAtSqrtPrice(ref);
        if (zeroForOne) {
            router.swap{value: 1000000000000}(k, SwapParams(true, -1000000000000, TickMath.getSqrtPriceAtTick(rt - 3)), PoolSwapTest.TestSettings(false, false), "");
        } else {
            IERC20(_usdc()).approve(address(router), type(uint256).max);
            router.swap(k, SwapParams(false, -2000, TickMath.getSqrtPriceAtTick(rt + 3)), PoolSwapTest.TestSettings(false, false), "");
        }
    }

    function _two(bool zeroForOne) internal {
        PoolKey memory k = _key();
        _swap(k, 3);
        _second(k, zeroForOne);
        _show(zeroForOne ? "after second swap, ETH in" : "after second swap, USDC in", k);
        _joinExit(k);
        if (!zeroForOne) _buy(k);
    }

    /// After the range moved beside the price, an ordinary buy of ETH trades in it again.
    function _buy(PoolKey memory k) internal {
        vm.roll(block.number + 1);
        PoolSwapTest router = new PoolSwapTest(HOOK.poolManager());
        IERC20(_usdc()).approve(address(router), type(uint256).max);
        uint256 before = address(this).balance;
        router.swap(k, SwapParams(false, -20000, TickMath.MAX_SQRT_PRICE - 1), PoolSwapTest.TestSettings(false, false), "");
        console2.log("buy got wei", address(this).balance - before);
        _show("after a buy", k);
    }

    function test_secondSwapEthIn() public {
        if (_fork()) _two(true);
    }

    function test_secondSwapUsdcIn() public {
        if (_fork()) _two(false);
    }

    function test_restoreToChainlink() public {
        if (_fork()) _run(0);
    }

    function test_restoreJustPastChainlink() public {
        if (_fork()) _run(3);
    }
}
