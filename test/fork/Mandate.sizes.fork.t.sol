// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test, console} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {Mandate} from "../../src/Mandate.sol";
import {Store} from "../../src/libraries/Store.sol";
import {Range} from "../../src/libraries/Range.sol";
import {IReferencePrice} from "../../src/interfaces/IReferencePrice.sol";

/// Whales and little fish against the LIVE ETH/USDC pools of the deployed hook 0x0e35…28c8 (about 5 dollars each), on a
/// fork of each network: a one-million-dollar swap each way, a dust swap, a whale join that makes the pool heavy, a dust
/// join and a dust swap, then every provider leaves. Nothing is sent. Runs only where the network's RPC variable is set:
///   ETHEREUM_RPC=… BASE_RPC=… UNICHAIN_RPC=… forge test --match-path test/fork/Mandate.sizes.fork.t.sol -vv
contract MandateSizesForkTest is Test {
    using PoolIdLibrary for PoolKey;

    Mandate constant HOOK = Mandate(payable(0x0e35514B94E46FBd75Db57606173f72B3E0628c8));
    uint24 constant FEE_CAP = 10_000;

    IPoolManager manager;
    PoolSwapTest router;
    PoolKey key;
    PoolId id;
    IERC20 usdc;
    address whale = makeAddr("whale");
    address fish = makeAddr("fish");
    address payout = makeAddr("first depositor's payout"); // the first depositor's own address is never paid here

    function test_ethereum() public {
        _run("ETHEREUM_RPC", 1, 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48, 0x3690a121f1b83b01bfc50ed3bd68507976439231938a78a0cd95b906dcbc8fba);
    }

    function test_base() public {
        _run("BASE_RPC", 8453, 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913, 0x382133c248f2906089a0034a88e702f5bdf46824d5aa27272e16b12ca022ebe9);
    }

    function test_unichain() public {
        _run("UNICHAIN_RPC", 130, 0x078D782b760474a361dDA0AF3839290b0EF57AD6, 0x72cb6863f2b965db1aac6f7e96a6449a5a68eb7e41d52353c8c4681e606d6926);
    }

    function _run(string memory rpcVar, uint256 chainId, address usdcAt, bytes32 poolId) internal {
        string memory rpc = vm.envOr(rpcVar, string(""));
        if (bytes(rpc).length == 0) {
            console.log("skipped, no RPC:", rpcVar);
            return;
        }
        vm.createSelectFork(rpc);
        require(block.chainid == chainId, "wrong network");
        manager = HOOK.poolManager();
        usdc = IERC20(usdcAt);
        key = PoolKey(Currency.wrap(address(0)), Currency.wrap(usdcAt), LPFeeLibrary.DYNAMIC_FEE_FLAG, 10, IHooks(address(HOOK)));
        id = key.toId();
        require(PoolId.unwrap(id) == poolId, "not the live pool");
        router = new PoolSwapTest(manager);
        console.log("block", block.number);

        // whoever holds shares now (read from the Transfer logs off-chain: the first depositor holds all but the locked
        // 1,000 and the hook's fee escrow); found here by supply minus the locked and the escrow
        uint256 supply0 = _supply();
        (bool live,) = HOOK.ratioOf(key);
        console.log("supply, live price:", supply0, live ? 1 : 0);

        vm.deal(whale, 1e24);
        vm.deal(fish, 1e20);
        deal(address(usdc), whale, 1e15);
        deal(address(usdc), fish, 1e9);
        vm.startPrank(whale);
        usdc.approve(address(router), type(uint256).max);
        usdc.approve(address(HOOK), type(uint256).max);
        vm.stopPrank();
        vm.startPrank(fish);
        usdc.approve(address(router), type(uint256).max);
        usdc.approve(address(HOOK), type(uint256).max);
        vm.stopPrank();

        // 1. a one-million-dollar swap each way, a block apart
        (uint160 ref,) = _ref();
        uint256 ethFor1m = FullMath.mulDiv(1e12, 1 << 192, uint256(ref) * ref); // raw ETH worth 1e12 raw USDC
        _whaleSwap(true, ethFor1m);
        vm.roll(block.number + 1);
        _whaleSwap(false, 1e12);
        vm.roll(block.number + 1);
        // an arbitrageur brings the pool back to Chainlink (the next block's first swap also runs the rule)
        _toChainlink();
        vm.roll(block.number + 1);

        // 2. dust swaps
        _dust(true, 1);
        _dust(false, 1);
        _swapChecked(fish, true, true, 1);
        _swapChecked(fish, false, true, 1);

        // 3. a whale join that makes the pool heavy, a dust join, a dust swap
        uint256 big = _supply() * 1e6;
        uint256 whalePaid0;
        uint256 whalePaid1;
        if (live) {
            vm.prank(whale);
            (whalePaid0, whalePaid1) = HOOK.join{value: 1e24}(key, big, 1e24, type(uint256).max, whale, block.timestamp);
            console.log("whale joined shares, paid wei, raw USDC:", big, whalePaid0);
            console.log("  ...", whalePaid1);
            vm.prank(fish);
            (uint256 f0, uint256 f1) = HOOK.join{value: 1e18}(key, 1, 1e18, type(uint256).max, fish, block.timestamp);
            console.log("fish joined 1 share, paid wei, raw USDC:", f0, f1);
            _dust(true, 1);
            _dust(false, 2);
            _dust(true, 1e15);
        }

        // 4. every provider leaves, the first depositor last, at a fresh block; each gets its share, within the bound
        vm.roll(block.number + 1);
        if (live) HOOK.settle(key);
        _leave(fish, fish);
        _leave(whale, whale);
        address[3] memory others = [0xA121e1eF31BbF0826aa67dc01e7977e80Af58D73, 0x19E56831a10d43CfF5d77f886c799C6b916da7Ae, address(0xaB93895aa49C50977aAe7fddB2780fD74D62F2a9)];
        for (uint256 i; i < others.length; ++i) {
            if (_shares(others[i]) != 0) _leave(others[i], payout);
        }
        console.log("supply left (locked + escrow + others):", _supply(), _shares(address(0)), _shares(address(HOOK)));
    }

    function _dust(bool zeroForOne, uint256 amount) internal {
        (uint160 spot, int24 tick,,) = StateLibrary.getSlot0(manager, id);
        (uint160 ref,) = _ref();
        Store.Book memory b = HOOK.bookOf(id);
        (uint256 paid, uint256 got, uint24 fee) = _swapChecked(fish, zeroForOne, false, amount);
        console.log(zeroForOne ? "fish ETH->USDC in, out, fee:" : "fish USDC->ETH in, out, fee:", paid, got, fee);
        console.log("  pool tick, range lower, upper:");
        console.logInt(tick);
        console.logInt(b.lower);
        console.logInt(b.upper);
        console.log("  pool sqrt, Chainlink sqrt:", spot, ref);
    }

    function _whaleSwap(bool zeroForOne, uint256 amount) internal {
        (uint256 r0, uint256 r1) = _inRange();
        (uint256 paid, uint256 got, uint24 fee) = _swapChecked(whale, zeroForOne, false, amount);
        console.log(zeroForOne ? "whale ETH->USDC in, out, fee:" : "whale USDC->ETH in, out, fee:", paid, got, fee);
        console.log("  the range held ETH, USDC:", r0, r1);
    }

    function _toChainlink() internal {
        (uint160 ref,) = _ref();
        (uint160 spot,,,) = StateLibrary.getSlot0(manager, id);
        if (spot == ref) return;
        bool zf1 = ref < spot;
        vm.prank(whale);
        router.swap{value: zf1 ? 1e22 : 0}(key, SwapParams(zf1, -1e22, ref), PoolSwapTest.TestSettings(false, false), "");
    }

    function _swapChecked(address who, bool zeroForOne, bool exactOut, uint256 amount)
        internal
        returns (uint256 paid, uint256 got, uint24 fee)
    {
        uint256[3] memory b; // price before (the better of pool and Chainlink for the swapper), range token0, token1
        {
            (uint160 spot,,,) = StateLibrary.getSlot0(manager, id);
            uint160 limit = zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1;
            if (zeroForOne ? spot <= limit : spot >= limit) return (0, 0, 0);
            (uint160 ref,) = _ref();
            b[0] = (zeroForOne ? ref > spot : ref < spot) ? ref : spot;
            (b[1], b[2]) = _inRange();
            (uint256 i0, uint256 i1) = _idle();
            (b[1], b[2]) = (b[1] + i0, b[2] + i1);
        }
        BalanceDelta d = _send(who, zeroForOne, exactOut, amount);
        fee = _fee().fee;
        assertLe(fee, FEE_CAP, "fee above the cap");
        if (zeroForOne) {
            paid = uint256(uint128(-d.amount0()));
            got = uint256(uint128(d.amount1()));
            if (got > b[2] + 1) console.log("  out beyond the hook range+idle (other liquidity in the pool or uncollected fees):", got - b[2]);
            assertLe(got, FullMath.mulDivRoundingUp(FullMath.mulDivRoundingUp(paid, b[0], 2 ** 96), b[0], 2 ** 96));
        } else {
            paid = uint256(uint128(-d.amount1()));
            got = uint256(uint128(d.amount0()));
            if (got > b[1] + 1) console.log("  out beyond the hook range+idle (other liquidity in the pool or uncollected fees):", got - b[1]);
            assertLe(got, FullMath.mulDivRoundingUp(FullMath.mulDivRoundingUp(paid, 2 ** 96, b[0]), 2 ** 96, b[0]));
        }
    }

    function _send(address who, bool zeroForOne, bool exactOut, uint256 amount) internal returns (BalanceDelta d) {
        uint160 limit = zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1;
        vm.recordLogs();
        vm.prank(who);
        d = router.swap{value: zeroForOne ? (exactOut ? 1e18 : amount) : 0}(
            key,
            SwapParams(zeroForOne, exactOut ? int256(amount) : -int256(amount), limit),
            PoolSwapTest.TestSettings(false, false),
            ""
        );
    }

    function _idle() internal view returns (uint256, uint256) {
        Store.Book memory bk = HOOK.bookOf(id);
        return (bk.idle0, bk.idle1);
    }

    struct VmSafeLog {
        uint24 fee;
    }

    function _fee() internal view returns (VmSafeLog memory l) {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(manager) && logs[i].topics[0] == IPoolManager.Swap.selector) {
                (,,,,, l.fee) = abi.decode(logs[i].data, (int128, int128, uint160, uint128, int24, uint24));
            }
        }
    }

    function _leave(address holder, address to) internal {
        uint256 shares = _shares(holder);
        if (shares == 0) return;
        uint256[4] memory e;
        {
            (uint256 t0, uint256 t1, uint256 per0, uint256 per1) = _holdings();
            uint256 supply = _supply();
            e = [FullMath.mulDiv(t0, shares, supply), FullMath.mulDiv(t1, shares, supply), per0, per1];
        }
        vm.prank(holder);
        (uint256 o0, uint256 o1) = HOOK.exit(key, shares, 0, 0, to, block.timestamp);
        console.log("exit shares, wei, raw USDC:", shares, o0, o1);
        assertLe(o0, e[0] + 2);
        assertLe(o1, e[1] + 2);
        assertGe(o0 + e[2] + 3, e[0]);
        assertGe(o1 + e[3] + 3, e[1]);
        assertEq(_shares(holder), 0);
    }

    function _ref() internal view returns (uint160 ref, uint256 updatedAt) {
        Store.Settings memory s = HOOK.settingsOf(id);
        return IReferencePrice(s.source).price(key.currency0, key.currency1);
    }

    function _rangeLiquidity(Store.Book memory b) internal view returns (uint128) {
        return StateLibrary.getPositionLiquidity(
            manager, id, keccak256(abi.encodePacked(address(HOOK), b.lower, b.upper, bytes32(0)))
        );
    }

    function _inRange() internal view returns (uint256 r0, uint256 r1) {
        Store.Book memory b = HOOK.bookOf(id);
        (uint160 spot,,,) = StateLibrary.getSlot0(manager, id);
        return Range.amountsAt(spot, b.lower, b.upper, _rangeLiquidity(b));
    }

    function _holdings() internal view returns (uint256 t0, uint256 t1, uint256 per0, uint256 per1) {
        Store.Book memory b = HOOK.bookOf(id);
        (uint160 spot,,,) = StateLibrary.getSlot0(manager, id);
        (t0, t1) = Range.amountsAt(spot, b.lower, b.upper, _rangeLiquidity(b));
        t0 += b.idle0;
        t1 += b.idle1;
        (per0, per1) = Range.amountsAt(spot, b.lower, b.upper, 1);
        (per0, per1) = (per0 + 1, per1 + 1);
    }

    function _supply() internal view returns (uint256) {
        return HOOK.totalSupply(uint256(PoolId.unwrap(id)));
    }

    function _shares(address who) internal view returns (uint256) {
        return HOOK.balanceOf(who, uint256(PoolId.unwrap(id)));
    }
}
