// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {Fixture} from "./utils/Fixture.sol";

/// The hook's own share of a swap's gas: the same swap, same direction, same size, against the same range holding the same
/// liquidity at the same price, once in a pool with NO hook and once in a Mandate pool. The difference is what the hook's
/// callbacks cost. Uniswap's v4 hook security guide gives `beforeSwap` a target of 50,000 gas and a hard ceiling of 150,000,
/// and `afterSwap` 30,000 and 100,000; the ceiling for both callbacks together is 250,000.
///     forge test --match-contract MandateGasShareTest --isolate     (each call its own transaction, as on a chain)
/// Written to snapshots/mandate-share.json.
contract MandateGasShareTest is Fixture {
    using StateLibrary for *;
    using PoolIdLibrary for PoolKey;

    uint256 constant CEILING = 250_000; // beforeSwap 150,000 + afterSwap 100,000 (the guide's hard ceilings)

    address swapper = makeAddr("swapper");
    PoolModifyLiquidityTest lp;
    PoolKey plain;

    function test_gasShare_ofEverySwapPath() public {
        _fund(alice);
        _fund(bob);
        _fundSwapper(swapper);
        vm.prank(curator);
        hook.open(key, _settings(), 1200);
        vm.prank(alice);
        hook.join(key, 1e18, type(uint256).max, type(uint256).max, alice, block.timestamp);

        _plainTwin();

        // an ordinary swap, the first of its block (the rule asks and leaves the range alone)
        uint256 plainA = _plainSwap(true, 1e15, "plain_zeroForOne");
        _swap(swapper, true, 1e15);
        uint256 hookA = vm.snapshotGasLastFrame("mandate-share", "mandate_zeroForOne");

        // a later swap of the same block, the other way
        uint256 plainB = _plainSwap(false, 1e15, "plain_oneForZero");
        _swap(swapper, false, 1e15);
        uint256 hookB = vm.snapshotGasLastFrame("mandate-share", "mandate_oneForZero");

        // a swap filled entirely by a waiting swap the other way (the hook's returned delta)
        vm.prank(bob);
        hook.park(key, false, 1e15, 0, 0);
        uint256 plainC = _plainSwap(true, 4e14, "plain_smallZeroForOne");
        _swap(swapper, true, 4e14);
        uint256 hookC = vm.snapshotGasLastFrame("mandate-share", "mandate_filledByAWait");

        vm.snapshotValue("mandate-share", "share_zeroForOne", hookA - plainA);
        vm.snapshotValue("mandate-share", "share_oneForZero", hookB - plainB);
        vm.snapshotValue("mandate-share", "share_filledByAWait", hookC - plainC);
        emit log_named_uint("hook share, first swap of a block", hookA - plainA);
        emit log_named_uint("hook share, later swap of the block", hookB - plainB);
        emit log_named_uint("hook share, swap filled by a waiting swap", hookC - plainC);

        assertGt(hookA, plainA, "the hook costs something");
        assertLt(hookA - plainA, CEILING, "first swap of a block: inside the guide's ceiling");
        assertLt(hookB - plainB, CEILING, "later swap of a block: inside the guide's ceiling");
        assertLt(hookC - plainC, CEILING, "swap filled by a wait: inside the guide's ceiling");
    }

    /// The move: the first swap of a block after the market left the range (plan 16, D2: Chainlink 900 ticks away and
    /// the market following it out of the range; before, 300 ticks inside the range moved it) pays for moving the
    /// hook's whole range (one remove and one add of liquidity inside the swap). It happens at most once per block per pool.
    function test_gasShare_ofARecentre() public {
        _fund(alice);
        _fundSwapper(swapper);
        vm.prank(curator);
        hook.open(key, _settings(), 1200);
        vm.prank(alice);
        hook.join(key, 1e18, type(uint256).max, type(uint256).max, alice, block.timestamp);
        _plainTwin();

        _chainlinkAt(900);
        _arbitrage(swapper);
        _plainArbitrage();
        vm.roll(block.number + 1);
        uint256 plainR = _plainSwap(true, 1e12, "plain_afterMove");
        _swap(swapper, true, 1e12);
        uint256 hookR = vm.snapshotGasLastFrame("mandate-share", "mandate_recentre");
        assertTrue(hook.bookOf(id).lower != -600, "the range moved, so this is the gas of a move");
        vm.snapshotValue("mandate-share", "share_recentre", hookR - plainR);
        emit log_named_uint("hook share, swap that re-centres", hookR - plainR);
    }

    /// A pool with no hook beside the Mandate pool: same tokens, fee and spacing, the same price, and the Mandate range's
    /// ticks holding exactly the Mandate pool's liquidity.
    function _plainTwin() internal {
        plain = PoolKey({
            currency0: Currency.wrap(address(token0)),
            currency1: Currency.wrap(address(token1)),
            fee: FEE,
            tickSpacing: SPACING,
            hooks: IHooks(address(0))
        });
        (uint160 sqrtPrice,,,) = manager.getSlot0(id);
        manager.initialize(plain, sqrtPrice);
        lp = new PoolModifyLiquidityTest(manager);
        token0.mint(address(this), 1e36);
        token1.mint(address(this), 1e36);
        token0.approve(address(lp), type(uint256).max);
        token1.approve(address(lp), type(uint256).max);
        int24 lower = hook.bookOf(id).lower;
        int24 upper = hook.bookOf(id).upper;
        uint128 liquidity = _rangeLiquidity();
        assertGt(liquidity, 0, "the Mandate range holds liquidity");
        lp.modifyLiquidity(
            plain,
            ModifyLiquidityParams({
                tickLower: lower, tickUpper: upper, liquidityDelta: int256(uint256(liquidity)), salt: bytes32(0)
            }),
            ""
        );
        assertEq(manager.getLiquidity(plain.toId()), liquidity, "the twin holds the same liquidity");
    }

    function _plainSwap(bool zeroForOne, uint256 amountIn, string memory name) internal returns (uint256) {
        vm.prank(swapper);
        router.swap(plain, _params(zeroForOne, amountIn), _plain(), "");
        return vm.snapshotGasLastFrame("mandate-share", name);
    }

    /// The plain pool follows the market to the same price the Mandate pool's arbitrage left it at.
    function _plainArbitrage() internal {
        (uint160 target,,,) = manager.getSlot0(id);
        (uint160 now_,,,) = manager.getSlot0(plain.toId());
        if (now_ == target) return;
        bool zeroForOne = now_ > target;
        vm.prank(swapper);
        router.swap(plain, SwapParams({zeroForOne: zeroForOne, amountSpecified: -1e30, sqrtPriceLimitX96: target}), _plain(), "");
    }
}
