// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {console2} from "forge-std/console2.sol";
import {Vm} from "forge-std/Vm.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {SwapParams, ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";
import {FixedPoint96} from "@uniswap/v4-core/src/libraries/FixedPoint96.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Store} from "../../src/libraries/Store.sol";
import {FeeCurve} from "../../src/libraries/FeeCurve.sol";
import {Compass} from "../../src/libraries/Compass.sol";
import {IMandate} from "../../src/interfaces/IMandate.sol";
import {MainnetKit} from "../../script/MainnetKit.s.sol";
import {Fixture} from "../utils/Fixture.sol";
import {EthUsdRounds} from "./EthUsdRounds.sol";

/// The live ETH/USDC pool's numbers, read from the deploy script that opened it (script/MainnetKit.s.sol), never typed here.
contract KitNumbers is MainnetKit {
    function width() external pure returns (int24) {
        return WIDTH;
    }

    function spacing() external pure returns (int24) {
        return SPACING;
    }

    function feeBase() external pure returns (uint24) {
        return FEE_BASE;
    }
}

/// What a provider earns per dollar in a Mandate pool against the same dollars in three plain v4 positions, measured by replaying
/// one real price path (500 Chainlink ETH / USD rounds, test/measure/eth-usd-rounds.json) through four pools in one local chain:
///   Mandate     the live Ethereum pool's settings (MainnetKit.poolSettings, width WIDTH, spacing SPACING, a changing fee from
///               FEE_BASE), its swap-fee share at the live pool's 1,000 bps, one provider holding every share but the locked ones
///   same        a plain v4 pool, no hook, fee FEE_BASE, spacing SPACING, one position on the ticks Mandate opened with, never moved
///   full        a plain v4 pool as above, one full-range position, never moved
///   re-centred  a plain v4 pool as above on Mandate's opening ticks, moved by the test with Mandate's own rule (Compass: when the
///               range is no longer inside the bounds around Chainlink's tick, on the first swap of a block, at most once a block,
///               not when the pool's price is more than offsetMax from Chainlink's), its fees put back into the range at each move
/// Each plain pool is on its own pair of the same coins, so the keys differ.
/// Each step: a new block where Chainlink's answer is the round's and an arbitrageur trades each pool to the market; then a second
/// block where a fixed stream of small trades crosses each pool both ways. Seven runs vary one thing each (see the tests).
/// The table is printed with console2; nothing is written. Run: forge test --match-path "test/measure/*" -vv
contract EarningsTest is Fixture {
    using PoolIdLibrary for PoolKey;

    /// The live pool's swap-fee share. Read by the author of this test from the chain on 2026-11-27 (settingsOf on the live hook,
    /// field shareBps; test/measure/live-settings.sh prints every field). The private split file that sets it is not in this
    /// repository.
    uint16 constant SHARE_BPS = 1000;
    /// Each pool starts with about this many dollars (USDC units, 6 decimals), half in each coin.
    uint256 constant START_USD = 1_000_000e6;
    /// The stream: ROUND_TRIPS times per step, sell TRADE_USD worth of ETH, then sell back the USDC it gave.
    uint256 constant TRADE_USD = 5_000e6;
    uint256 constant ROUND_TRIPS = 2;
    /// A stream trade's price limit, in ticks from the pool's price: wide enough that a TRADE_USD trade fills in every pool here (the
    /// full-range one moves about 2%, some 200 ticks, for it); it only stops a trade from running through empty ticks.
    int24 constant SLIPPAGE_TICKS = 300;
    uint256 constant BLOCK_SECONDS = 12;
    uint256 constant WAD = 1e18;
    uint256 constant POOLS = 4;
    uint8 constant NONE = 0;
    uint8 constant ARB = 1;
    uint8 constant STREAM = 2;

    /// One run: what it changes against the first two.
    struct Config {
        string title;
        bool rational; // the arbitrageur stops where the fee eats the gain (else it trades to the market price whatever the fee)
        bool feeFixed; // Mandate's fee is fixed at FEE_BASE: its gap and move slopes are zero, the rest of its settings as live
        bool elastic; // a stream trade goes to an outside pool at FEE_BASE when this pool would charge it more
        bool lag; // the market is one round ahead of Chainlink: the hook sees round i - 1 while the market trades at round i
        bool nudge; // block two opens with a 1-unit swap on Mandate's pool whose limit lies one tick past Chainlink's price
    }

    struct Pool {
        string name;
        uint256 index;
        IPoolManager pm;
        MockERC20 t0; // the pool's ETH stand-in
        MockERC20 t1; // its USDC stand-in
        PoolSwapTest swapper;
        PoolModifyLiquidityTest lp;
        PoolKey key;
        PoolId id;
        bool hooked;
        bool managed; // a plain position the test moves by Mandate's rule
        int24 openLower; // the ticks it opened on
        int24 openUpper;
        int24 lower; // a plain position's ticks now (Mandate's are read from its book)
        int24 upper;
        uint128 openLiquidity;
        uint128 liquidity;
        uint256 lookedBlock; // the managed position: the last block whose first swap asked the rule
        uint256 moves;
        uint256 movesSkipped;
        uint256 idle0; // the managed position: coins taken out at a move that did not fit the new range
        uint256 idle1;
        uint256 paid0;
        uint256 paid1;
        uint256 inRange;
        uint256 arbUsd;
        uint256 streamUsd;
        uint256 offered; // stream legs offered to this pool
        uint256 taken; // stream legs it traded
        uint256 expectFee; // the fee the next swap is expected to pay, read from the outside before it
        uint256 expectMove; // the move term of that fee, read before it (the hook's own swap does not change it)
        bool expectZeroForOne; // that swap's direction
        uint256[3] vol; // USDC side of the router's swaps by source (none, arbitrage, stream), from the PoolManager's Swap events
        uint256[3] feeVol; // the same, each swap times its fee in pips
        uint256 fees0; // the provider's fees: a plain position's collected fees; Mandate's FeesCollected less ShareCredited
        uint256 fees1;
        uint256 end0;
        uint256 end1;
    }

    struct Gas {
        uint256 recentres;
        uint256 recentreGas;
        uint256 recentreMin;
        uint256 recentreMax;
        uint256 firstSwaps; // first swaps of a block that did not re-centre
        uint256 firstSwapGas;
        uint256 gross0; // every FeesCollected, before the share list's slice
        uint256 gross1;
        uint256 share0; // every ShareCredited
        uint256 share1;
        uint256 skipped; // RecentreSkipped events
        uint256 skippedOff; // of them, PoolPriceOff: the reset refused (the asking swap's limit at or short of Chainlink's price, or a coin moved) or the pool's price beyond the move gap
    }

    MockERC20 eth;
    MockERC20 usd;
    MockERC20[2][3] pairs; // the three plain pools' pairs: the same coins, so the keys differ
    KitNumbers kit;
    Pool[4] pools;
    Gas g;
    Config cfg;
    address arber = makeAddr("arber");
    address flow = makeAddr("flow");
    address shareList = makeAddr("shareList");
    uint256 steps;
    /// the first round's price: a start value is the coins paid in at it
    uint160 startPrice;
    /// what the price source (Chainlink's stand-in) answers now
    uint160 oracleP;

    function setUp() public override {
        super.setUp(); // vm.chainId(31337), the PoolManager, the hook at its mined address, the settable price source
        vm.chainId(31337);
        kit = new KitNumbers();
        (eth, usd) = _pair();
        for (uint256 k; k < 3; ++k) {
            (pairs[k][0], pairs[k][1]) = _pair();
        }
    }

    /// The live pool has ETH as currency0: keep that order so ticks run the same way.
    function _pair() internal returns (MockERC20 e, MockERC20 u) {
        e = new MockERC20("ETH stand-in", "ETH", 18);
        u = new MockERC20("USDC stand-in", "USDC", 6);
        while (address(u) < address(e)) u = new MockERC20("USDC stand-in", "USDC", 6);
    }

    /// The arbitrageur trades every pool all the way to Chainlink's price, whatever the fee (as test/utils/Fixture.sol `_arbitrage`).
    function test_earnings_arbitrageToChainlink() public {
        _run(Config("arbitrage trades to Chainlink's price", false, false, false, false, false));
    }

    /// The arbitrageur stops where the fee eats the gain: the pool is left at Chainlink's price times (1 - fee) or over (1 - fee).
    function test_earnings_arbitrageStopsAtTheFee() public {
        _run(Config("arbitrage stops where the fee eats the gain", true, false, false, false, false));
    }

    /// Control: Mandate with its fee fixed at the plain pools' fee, everything else as the first run. What is left of the gap to the
    /// plain positions is the range's management, not the fee.
    function test_earnings_feeFixedAtBase_arbitrageToChainlink() public {
        _run(Config("CONTROL, Mandate's fee fixed at the plain fee; arbitrage trades to Chainlink's price", false, true, false, false, false));
    }

    /// Control: Mandate with its fee fixed at the plain pools' fee, everything else as the second run.
    function test_earnings_feeFixedAtBase_arbitrageStopsAtTheFee() public {
        _run(Config("CONTROL, Mandate's fee fixed at the plain fee; arbitrage stops at the fee", true, true, false, false, false));
    }

    /// Demand that answers the fee: an outside pool charging the plain fee takes every stream trade a pool would charge more for.
    function test_earnings_streamGoesWhereTheFeeIsLower() public {
        _run(Config("an outside pool at the plain fee takes any dearer stream trade; arbitrage stops at the fee", true, false, true, false, false));
    }

    /// Chainlink one round behind the market: the arbitrageur trades to round i while the hook reads round i - 1.
    function test_earnings_chainlinkOneRoundBehindTheMarket() public {
        _run(Config("Chainlink one round behind the market; arbitrage stops at the fee", true, false, false, true, false));
    }

    /// As the second run, with one swap more: block two opens with a 1-unit swap on Mandate's pool whose price limit lies one
    /// tick past Chainlink's price, before the stream. A two-coin pool that floats is first reset to Chainlink's price by the
    /// hook's own swap, and that reset is refused when the asking swap's limit is at or short of Chainlink's price, which every
    /// arbitrage swap's is; this swap's limit lies past it, so a due move can happen on it (as script/nudge.sh sends).
    function test_earnings_arbitrageToChainlink_withANudgeEachBlock() public {
        _run(Config("arbitrage trades to Chainlink's price; a 1-unit swap past Chainlink's price opens block two", false, false, false, false, true));
    }

    // ------------------------------------------------------------------ the run

    function _run(Config memory c) internal {
        cfg = c;
        (uint256[] memory answers, uint256[] memory times) = EthUsdRounds.all();
        uint256 t = times[0];
        vm.warp(t);
        vm.roll(1000);
        uint160 p = _sqrtOf(answers[0]);
        startPrice = p;
        _setOracle(p, t);
        _openAll(p);
        _assertSameStart(p);
        vm.recordLogs();
        // about 7,500 swaps do not fit the test's gas limit: metering is off, and on only around the Mandate swaps whose gas is read
        vm.pauseGasMetering();

        for (uint256 i = 1; i < answers.length; ++i) {
            // block one: Chainlink's new round (the one before, when it lags the market), then the arbitrage to the market
            t = times[i] > t + BLOCK_SECONDS ? times[i] : t + BLOCK_SECONDS;
            vm.roll(block.number + 1);
            vm.warp(t);
            p = _sqrtOf(answers[i]);
            _setOracle(cfg.lag ? _sqrtOf(answers[i - 1]) : p, t);
            for (uint256 k; k < POOLS; ++k) {
                _arbitrage(pools[k], p);
            }
            for (uint256 k; k < POOLS; ++k) {
                if (_inRange(pools[k])) pools[k].inRange++;
            }
            // block two: the stream
            t += BLOCK_SECONDS;
            vm.roll(block.number + 1);
            vm.warp(t);
            if (cfg.nudge) _nudge(pools[0]);
            for (uint256 k; k < POOLS; ++k) {
                _stream(pools[k], p);
            }
            steps++;
        }

        // the end: one more block, every provider leaves; values at the last round's price
        t += BLOCK_SECONDS;
        vm.roll(block.number + 1);
        vm.warp(t);
        _setOracle(oracleP, t);
        _assertNeverMoved(pools[1]);
        _assertNeverMoved(pools[2]);
        for (uint256 k; k < POOLS; ++k) {
            _close(pools[k]);
        }
        _readLogs(NONE);
        pools[0].fees0 = g.gross0 - g.share0;
        pools[0].fees1 = g.gross1 - g.share1;
        // nothing of the provider is left behind: every share but the locked ones was burned
        assertEq(hook.balanceOf(alice, uint256(PoolId.unwrap(pools[0].id))), 0, "the provider still holds shares");
        _print(p, answers, times);
    }

    function _setOracle(uint160 o, uint256 t) internal {
        oracleP = o;
        source.set(o, t);
    }

    // ------------------------------------------------------------------ opening

    function _openAll(uint160 p) internal {
        (int24 lower, int24 upper) = _openMandate(p);
        // plain, same width: the ticks Mandate opened with, the same liquidity
        _openPlain(pools[1], 1, "plain, same width", pairs[0], p, lower, upper, pools[0].liquidity);
        // plain, full range: liquidity for the same dollars, half in each coin
        uint256 v = _value(pools[0].paid0, pools[0].paid1, p);
        int24 lo = TickMath.minUsableTick(kit.spacing());
        int24 hi = TickMath.maxUsableTick(kit.spacing());
        uint128 full = LiquidityAmounts.getLiquidityForAmounts(
            p, TickMath.getSqrtPriceAtTick(lo), TickMath.getSqrtPriceAtTick(hi), _ethFor(v / 2, p), v / 2
        );
        _openPlain(pools[2], 2, "plain, full range", pairs[1], p, lo, hi, full);
        // plain, re-centred: as the same-width one, then moved by Mandate's rule
        _openPlain(pools[3], 3, "plain, re-centred", pairs[2], p, lower, upper, pools[0].liquidity);
        pools[3].managed = true;
        for (uint256 k; k < POOLS; ++k) {
            _allow(pools[k], arber);
            _allow(pools[k], flow);
        }
    }

    /// The Mandate pool's settings: the live pool's, or (the control) the same with a flat fee at the base.
    function _mandateSettings() internal view returns (Store.Settings memory s) {
        s = kit.poolSettings(curator, address(source), SHARE_BPS);
        if (cfg.feeFixed) {
            s.gapSlope = 0;
            s.moveSlope = 0;
        }
    }

    /// Mandate: the live pool's settings and width, its share slice to one list address (only the slice's size matters here),
    /// then one provider joins with about START_USD.
    function _openMandate(uint160 p) internal returns (int24 lower, int24 upper) {
        Pool storage m = pools[0];
        m.name = "Mandate";
        m.index = 0;
        m.pm = manager;
        m.t0 = eth;
        m.t1 = usd;
        m.swapper = router;
        m.hooked = true;
        m.key = PoolKey(
            Currency.wrap(address(eth)),
            Currency.wrap(address(usd)),
            LPFeeLibrary.DYNAMIC_FEE_FLAG,
            kit.spacing(),
            IHooks(address(hook))
        );
        m.id = m.key.toId();
        address[] memory to = new address[](1);
        to[0] = shareList;
        uint16[] memory bps = new uint16[](1);
        bps[0] = 10_000;
        Store.Settings memory settings = _mandateSettings();
        int24 width = kit.width();
        vm.prank(curator); // after the reads: a prank is spent by the next call
        hook.openWith(m.key, settings, width, Store.Lists(to, bps, to, bps));
        Store.Book memory b = hook.bookOf(m.id);
        (lower, upper) = (b.lower, b.upper);
        m.liquidity = LiquidityAmounts.getLiquidityForAmounts(
            p, TickMath.getSqrtPriceAtTick(lower), TickMath.getSqrtPriceAtTick(upper), _ethFor(START_USD / 2, p), START_USD / 2
        );
        eth.mint(alice, 1e30);
        usd.mint(alice, 1e30);
        vm.startPrank(alice);
        eth.approve(address(hook), type(uint256).max);
        usd.approve(address(hook), type(uint256).max);
        (m.paid0, m.paid1) = hook.join(m.key, m.liquidity, type(uint256).max, type(uint256).max, alice, block.timestamp);
        vm.stopPrank();
    }

    function _openPlain(
        Pool storage pl,
        uint256 index,
        string memory name,
        MockERC20[2] storage pair,
        uint160 p,
        int24 lower,
        int24 upper,
        uint128 liquidity
    ) internal {
        pl.name = name;
        pl.index = index;
        pl.pm = manager;
        pl.t0 = pair[0];
        pl.t1 = pair[1];
        pl.swapper = router;
        pl.lp = new PoolModifyLiquidityTest(manager);
        pl.key = PoolKey(
            Currency.wrap(address(pl.t0)), Currency.wrap(address(pl.t1)), kit.feeBase(), kit.spacing(), IHooks(address(0))
        );
        pl.id = pl.key.toId();
        pl.lower = lower;
        pl.upper = upper;
        pl.openLower = lower;
        pl.openUpper = upper;
        pl.liquidity = liquidity;
        pl.openLiquidity = liquidity;
        manager.initialize(pl.key, p);
        pl.t0.mint(address(this), 1e30);
        pl.t1.mint(address(this), 1e30);
        pl.t0.approve(address(pl.lp), type(uint256).max);
        pl.t1.approve(address(pl.lp), type(uint256).max);
        BalanceDelta d = pl.lp.modifyLiquidity(pl.key, ModifyLiquidityParams(lower, upper, int256(uint256(liquidity)), 0), "");
        pl.paid0 = uint256(uint128(-d.amount0()));
        pl.paid1 = uint256(uint128(-d.amount1()));
    }

    function _allow(Pool storage pl, address who) internal {
        pl.t0.mint(who, 1e33);
        pl.t1.mint(who, 1e33);
        vm.startPrank(who);
        pl.t0.approve(address(pl.swapper), type(uint256).max);
        pl.t1.approve(address(pl.swapper), type(uint256).max);
        vm.stopPrank();
    }

    /// The pools start with the same dollars to within one part in 10,000, or the comparison means nothing.
    function _assertSameStart(uint160 p) internal view {
        uint256 v0 = _value(pools[0].paid0, pools[0].paid1, p);
        for (uint256 k = 1; k < POOLS; ++k) {
            assertApproxEqRel(_value(pools[k].paid0, pools[k].paid1, p), v0, 1e14, "the pools do not start with the same dollars");
        }
    }

    /// A never-moved position is where it opened, with the liquidity it opened with, read from the PoolManager.
    function _assertNeverMoved(Pool storage pl) internal view {
        assertEq(pl.lower, pl.openLower, "a never-moved position changed its lower tick");
        assertEq(pl.upper, pl.openUpper, "a never-moved position changed its upper tick");
        assertEq(pl.moves, 0, "a never-moved position was moved");
        uint128 l = StateLibrary.getPositionLiquidity(
            manager, pl.id, keccak256(abi.encodePacked(address(pl.lp), pl.openLower, pl.openUpper, bytes32(0)))
        );
        assertEq(l, pl.openLiquidity, "a never-moved position's liquidity changed");
    }

    // ------------------------------------------------------------------ one step

    function _arbitrage(Pool storage pl, uint160 ref) internal {
        (uint160 spot,,,) = StateLibrary.getSlot0(pl.pm, pl.id);
        if (spot == ref) return;
        bool zeroForOne = ref < spot;
        uint160 target = ref;
        if (cfg.rational) {
            uint256 s = Math.sqrt((1e6 - uint256(_fee(pl, zeroForOne))) * 1e30); // sqrt(1 - fee) x 1e18
            uint160 low = uint160(FullMath.mulDiv(ref, s, WAD));
            uint160 high = uint160(FullMath.mulDiv(ref, WAD, s));
            if (spot >= low && spot <= high) return; // the fee is more than the gain
            target = spot < low ? low : high;
        }
        BalanceDelta d = _swap(pl, arber, zeroForOne, 1e30, target, ARB);
        pl.arbUsd += _abs(d.amount1());
        if (!cfg.rational) {
            (uint160 after_,,,) = StateLibrary.getSlot0(pl.pm, pl.id);
            assertEq(after_, target, "the arbitrage did not reach the market price");
        }
    }

    /// One unit in, the price limit one tick past Chainlink's price in the swap's direction, so the hook's reset of a floating
    /// two-coin pool is not refused by this swap's limit (Curation._reset refuses a limit at or short of Chainlink's price).
    function _nudge(Pool storage pl) internal {
        (uint160 spot,,,) = StateLibrary.getSlot0(pl.pm, pl.id);
        int24 refTick = TickMath.getTickAtSqrtPrice(oracleP);
        bool zeroForOne = spot >= oracleP;
        uint160 limit = TickMath.getSqrtPriceAtTick(zeroForOne ? refTick - 1 : refTick + 1);
        _swap(pl, flow, zeroForOne, 1, limit, NONE);
    }

    /// The fee a swap in this direction will pay, read from the outside before it: a plain pool's fixed fee; for Mandate its curve
    /// as the hook computes it (src/libraries/Swapping.sol `_curve`): min(cap, base + gap x gapSlope + move x moveSlope), the move
    /// counted afresh on the first swap of a block and carried to the block's later swaps, the gap only on the side the flow
    /// setting charges. Every swap then checks that the PoolManager's Swap event carried exactly this fee.
    function _fee(Pool storage pl, bool zeroForOne) internal view returns (uint24) {
        if (!pl.hooked) return pl.key.fee;
        (, int24 spot,,) = StateLibrary.getSlot0(pl.pm, pl.id);
        return _feeAt(pl, zeroForOne, spot, _move(pl));
    }

    /// The fee curve at a given pool tick. Plan 16, D2: the hook's rule runs before the fee is read, so when its own
    /// swap sets a floating pool's price to Chainlink's, the user's swap pays the curve at that price.
    function _feeAt(Pool storage pl, bool zeroForOne, int24 spot, uint256 move) internal view returns (uint24) {
        Store.Settings memory s = hook.settingsOf(pl.id);
        int24 refTick = TickMath.getTickAtSqrtPrice(oracleP);
        uint256 gap = FeeCurve.gap(s.flow, spot, refTick, zeroForOne);
        return FeeCurve.lpFee(s.feeBase, s.feeCap, s.gapSlope, s.moveSlope, gap, move);
    }

    function _move(Pool storage pl) internal view returns (uint256 move) {
        Store.Book memory b = hook.bookOf(pl.id);
        int24 refTick = TickMath.getTickAtSqrtPrice(oracleP);
        // the hook's own rule (Swapping._curve, MOVE_BLOCKS = 5): the running move stays owed 5 blocks from the block it
        // last grew in (fix round D10); a swap adds Chainlink's move since the pool's last swap when that swap is in this
        // block or at most 5 blocks back
        uint256 since = b.lookedBlock == block.number
            ? 0
            : (b.lookedBlock == 0 || b.lookedBlock > block.number) ? type(uint256).max : block.number - b.lookedBlock;
        if (since <= 5) move = _dist(refTick, b.lastRefTick);
        if (b.moveBlock <= block.number && block.number - b.moveBlock <= 5) move += b.moveTicks;
        if (move > type(uint24).max) move = type(uint24).max;
    }

    function _stream(Pool storage pl, uint160 ref) internal {
        // a router quotes first: a pool with no liquidity at its price gets no flow
        if (StateLibrary.getLiquidity(pl.pm, pl.id) == 0) return;
        uint256 sell0 = _ethFor(TRADE_USD, ref);
        for (uint256 r; r < ROUND_TRIPS; ++r) {
            // the way out: sell ETH
            uint256 got1;
            pl.offered++;
            if (cfg.elastic && _fee(pl, true) > kit.feeBase()) {
                got1 = FullMath.mulDiv(TRADE_USD, 1e6 - kit.feeBase(), 1e6); // the outside pool's answer, at the market price
            } else {
                pl.taken++;
                (, int24 tick,,) = StateLibrary.getSlot0(pl.pm, pl.id);
                BalanceDelta there = _swap(pl, flow, true, sell0, TickMath.getSqrtPriceAtTick(tick - SLIPPAGE_TICKS), STREAM);
                got1 = _abs(there.amount1());
                pl.streamUsd += got1;
                if (got1 == 0) return;
            }
            // the way back: sell the USDC it gave
            pl.offered++;
            if (cfg.elastic && _fee(pl, false) > kit.feeBase()) continue;
            pl.taken++;
            (, int24 t2,,) = StateLibrary.getSlot0(pl.pm, pl.id);
            BalanceDelta back = _swap(pl, flow, false, got1, TickMath.getSqrtPriceAtTick(t2 + SLIPPAGE_TICKS), STREAM);
            pl.streamUsd += _abs(back.amount1());
        }
    }

    /// One exact-input swap. Before it, the fee it must pay is read from the outside; after it, the PoolManager's Swap event is
    /// read and its fee must be that one. For Mandate, the gas of a first swap of the block, split by whether it re-centred.
    function _swap(Pool storage pl, address who, bool zeroForOne, uint256 amountIn, uint160 limit, uint8 src)
        internal
        returns (BalanceDelta d)
    {
        _rule(pl);
        pl.expectFee = _fee(pl, zeroForOne);
        if (pl.hooked) {
            pl.expectMove = _move(pl);
            pl.expectZeroForOne = zeroForOne;
        }
        bool first;
        uint48 movedBefore;
        if (pl.hooked) {
            Store.Book memory b = hook.bookOf(pl.id);
            first = b.lookedBlock != block.number;
            movedBefore = b.movedBlock;
        }
        if (first) vm.resumeGasMetering();
        vm.prank(who);
        uint256 before = gasleft();
        d = pl.swapper.swap(
            pl.key, SwapParams(zeroForOne, -int256(amountIn), limit), PoolSwapTest.TestSettings(false, false), ""
        );
        uint256 used = before - gasleft();
        if (first) {
            vm.pauseGasMetering();
            _tally(used, hook.bookOf(pl.id).movedBlock != movedBefore);
        }
        _readLogs(src);
    }

    /// The re-centred plain position: Mandate's rule (src/libraries/Curation.sol `recentre`), applied by the test on the first swap
    /// of a block. When the range is still inside the bounds around Chainlink's tick it stays. When the pool's price is more than
    /// offsetMax from Chainlink's it is not moved (Mandate refuses with PoolPriceOff). Otherwise the fees and the range come out,
    /// the range is centred on Chainlink's tick with its width, and as much as fits goes back at the pool's price, less one wei of
    /// each coin; the rest waits, still the provider's.
    function _rule(Pool storage pl) internal {
        if (!pl.managed || pl.lookedBlock == block.number) return;
        pl.lookedBlock = block.number;
        Store.Settings memory s = kit.poolSettings(curator, address(source), SHARE_BPS);
        Compass.Bounds memory bounds = Compass.Bounds(s.widthMin, s.widthMax, s.offsetMax);
        int24 refTick = TickMath.getTickAtSqrtPrice(oracleP);
        if (Compass.inside(bounds, pl.lower, pl.upper, refTick, pl.key.tickSpacing)) return;
        (uint160 spotP, int24 spot,,) = StateLibrary.getSlot0(pl.pm, pl.id);
        if (_dist(spot, refTick) > uint256(int256(s.offsetMax))) {
            pl.movesSkipped++;
            return;
        }
        (int24 lower, int24 upper) = Compass.centre(refTick, pl.upper - pl.lower, pl.key.tickSpacing);
        _collect(pl);
        BalanceDelta out =
            pl.lp.modifyLiquidity(pl.key, ModifyLiquidityParams(pl.lower, pl.upper, -int256(uint256(pl.liquidity)), 0), "");
        pl.idle0 += uint256(uint128(out.amount0()));
        pl.idle1 += uint256(uint128(out.amount1()));
        (pl.lower, pl.upper) = (lower, upper);
        pl.liquidity = LiquidityAmounts.getLiquidityForAmounts(
            spotP,
            TickMath.getSqrtPriceAtTick(lower),
            TickMath.getSqrtPriceAtTick(upper),
            pl.idle0 == 0 ? 0 : pl.idle0 - 1,
            pl.idle1 == 0 ? 0 : pl.idle1 - 1
        );
        if (pl.liquidity != 0) {
            BalanceDelta put =
                pl.lp.modifyLiquidity(pl.key, ModifyLiquidityParams(lower, upper, int256(uint256(pl.liquidity)), 0), "");
            pl.idle0 -= uint256(uint128(-put.amount0()));
            pl.idle1 -= uint256(uint128(-put.amount1()));
        }
        pl.moves++;
    }

    /// A plain position's fees: a zero change collects them; the managed one keeps them to put back.
    function _collect(Pool storage pl) internal returns (uint256 f0, uint256 f1) {
        BalanceDelta f = pl.lp.modifyLiquidity(pl.key, ModifyLiquidityParams(pl.lower, pl.upper, 0, 0), "");
        f0 = uint256(uint128(f.amount0()));
        f1 = uint256(uint128(f.amount1()));
        pl.fees0 += f0;
        pl.fees1 += f1;
        if (pl.managed) {
            pl.idle0 += f0;
            pl.idle1 += f1;
        }
    }

    function _tally(uint256 used, bool moved) internal {
        if (moved) {
            g.recentres++;
            g.recentreGas += used;
            if (g.recentreMin == 0 || used < g.recentreMin) g.recentreMin = used;
            if (used > g.recentreMax) g.recentreMax = used;
        } else {
            g.firstSwaps++;
            g.firstSwapGas += used;
        }
    }

    /// In range: the pool's price inside the position's ticks, after the step's arbitrage.
    function _inRange(Pool storage pl) internal view returns (bool) {
        (, int24 tick,,) = StateLibrary.getSlot0(pl.pm, pl.id);
        (int24 lower, int24 upper) = (pl.lower, pl.upper);
        if (pl.hooked) {
            Store.Book memory b = hook.bookOf(pl.id);
            (lower, upper) = (b.lower, b.upper);
        }
        return tick >= lower && tick < upper;
    }

    /// Reads every log since the last read: the PoolManager's Swap events of the test router (each one's USDC side and fee, by
    /// source, and the fee checked against the one read before the swap), and Mandate's FeesCollected, ShareCredited and
    /// RecentreSkipped for its pool.
    function _readLogs(uint8 src) internal {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bytes32 id = PoolId.unwrap(pools[0].id);
        // The recorder keeps the logs of a call that later reverted. A skipped move (the rule's try reverted) takes the range
        // out first, so its FeesCollected is in the record although nothing was collected: counted, the same unpaid fees
        // came back at every skip (S9, 2026-11-28: 5832231.560591 against 73951.152017 charged). A FeesCollected is held
        // until the router's swap that follows commits it, and dropped when a RecentreSkipped says its move was undone.
        uint256 pending0;
        uint256 pending1;
        uint256 pendingShare0; // the share list's slice of those fees (Range._share, before FeesCollected): undone with them
        uint256 pendingShare1;
        for (uint256 i; i < logs.length; ++i) {
            Vm.Log memory l = logs[i];
            if (l.topics.length == 0) continue;
            if (l.emitter == address(manager) && l.topics[0] == IPoolManager.Swap.selector) {
                if (l.topics[2] != bytes32(uint256(uint160(address(hook))))) {
                    g.gross0 += pending0;
                    g.gross1 += pending1;
                    g.share0 += pendingShare0;
                    g.share1 += pendingShare1;
                    (pending0, pending1, pendingShare0, pendingShare1) = (0, 0, 0, 0);
                }
                _swapLog(l, src);
                continue;
            }
            if (l.emitter != address(hook) || l.topics.length < 2 || l.topics[1] != id) continue;
            if (l.topics[0] == IMandate.FeesCollected.selector) {
                (uint256 a0, uint256 a1) = abi.decode(l.data, (uint256, uint256));
                pending0 += a0;
                pending1 += a1;
            } else if (l.topics[0] == IMandate.ShareCredited.selector) {
                (uint256 a0, uint256 a1) = abi.decode(l.data, (uint256, uint256));
                pendingShare0 += a0;
                pendingShare1 += a1;
            } else if (l.topics[0] == IMandate.RecentreSkipped.selector) {
                g.skipped++;
                if (bytes4(abi.decode(l.data, (bytes4))) == IMandate.PoolPriceOff.selector) g.skippedOff++;
                (pending0, pending1, pendingShare0, pendingShare1) = (0, 0, 0, 0); // the skipped move's collect was undone with it
            }
        }
        g.gross0 += pending0;
        g.gross1 += pending1;
        g.share0 += pendingShare0;
        g.share1 += pendingShare1;
    }

    function _swapLog(Vm.Log memory l, uint8 src) internal {
        // plan 16, D2: the hook's own swap that sets a floating pool's price to Chainlink's; it moves no coin
        if (l.topics[2] == bytes32(uint256(uint160(address(hook))))) {
            (int128 h0, int128 h1,,, int24 landed,) = abi.decode(l.data, (int128, int128, uint160, uint128, int24, uint24));
            assertEq(h0, 0, "the hook's own swap moved token0");
            assertEq(h1, 0, "the hook's own swap moved token1");
            // the router's swap that follows starts at the price the hook's swap landed on, and pays the curve there
            for (uint256 k; k < POOLS; ++k) {
                Pool storage hp = pools[k];
                if (l.topics[1] != PoolId.unwrap(hp.id) || !hp.hooked) continue;
                hp.expectFee = _feeAt(hp, hp.expectZeroForOne, landed, hp.expectMove);
            }
            return;
        }
        assertEq(l.topics[2], bytes32(uint256(uint160(address(router)))), "a swap not sent by the test router");
        (, int128 a1,,,, uint24 fee) = abi.decode(l.data, (int128, int128, uint160, uint128, int24, uint24));
        for (uint256 k; k < POOLS; ++k) {
            Pool storage pl = pools[k];
            if (l.topics[1] != PoolId.unwrap(pl.id)) continue;
            assertEq(fee, pl.expectFee, "the fee charged is not the fee read before the swap");
            if (cfg.feeFixed || !pl.hooked) assertEq(fee, kit.feeBase(), "a pool meant to charge the plain fee charged another");
            uint256 v = _abs(a1);
            pl.vol[src] += v;
            pl.feeVol[src] += v * fee;
            return;
        }
        revert("a swap on no pool of this test");
    }

    // ------------------------------------------------------------------ the end

    function _close(Pool storage pl) internal {
        if (pl.hooked) {
            uint256 shares = hook.balanceOf(alice, uint256(PoolId.unwrap(pl.id)));
            vm.prank(alice);
            (pl.end0, pl.end1) = hook.exit(pl.key, shares, 0, 0, alice, block.timestamp);
            return;
        }
        // first the fees alone, then the position; a managed one also has what waited beside its range
        (uint256 f0, uint256 f1) = _collect(pl);
        BalanceDelta out =
            pl.lp.modifyLiquidity(pl.key, ModifyLiquidityParams(pl.lower, pl.upper, -int256(uint256(pl.liquidity)), 0), "");
        pl.end0 = (pl.managed ? pl.idle0 : f0) + uint256(uint128(out.amount0()));
        pl.end1 = (pl.managed ? pl.idle1 : f1) + uint256(uint128(out.amount1()));
    }

    function _print(uint160 p, uint256[] memory answers, uint256[] memory times) internal view {
        console2.log("");
        console2.log(string.concat("EARNINGS, ", cfg.title));
        (uint256 hiAt, uint256 loAt) = _extremes(answers);
        console2.log(
            string.concat(
                "path: ",
                vm.toString(answers.length),
                " Chainlink ETH / USD rounds ",
                vm.toString(EthUsdRounds.FIRST_ROUND_ID),
                " to ",
                vm.toString(EthUsdRounds.FIRST_ROUND_ID + answers.length - 1),
                ", updatedAt ",
                vm.toString(times[0]),
                " to ",
                vm.toString(times[times.length - 1])
            )
        );
        console2.log(
            string.concat(
                "path extremes: highest ",
                _dec(answers[hiAt], 8),
                " (entry ",
                vm.toString(hiAt),
                " of the file, from 0), lowest ",
                _dec(answers[loAt], 8),
                " (entry ",
                vm.toString(loAt),
                ")"
            )
        );
        console2.log(
            string.concat(
                "price: start ",
                _dec(answers[0], 8),
                " end ",
                _dec(answers[answers.length - 1], 8),
                " USD per ETH; ",
                vm.toString(steps),
                " steps; values in USDC: start at the first price, the rest at the last"
            )
        );
        console2.log(
            string.concat("row | ", pools[0].name, " | ", pools[1].name, " | ", pools[2].name, " | ", pools[3].name)
        );
        _row("start value", p, 0);
        _row("end value (fees included)", p, 1);
        _row("hold value (the start coins held)", p, 2);
        _row("end minus start", p, 3);
        _row("end minus hold", p, 4);
        _row("end / start", p, 5);
        _row("end / hold", p, 6);
        _row("provider fees", p, 7);
        _row("provider fees per dollar of start", p, 8);
        _row("steps in range", p, 9);
        _row("arbitrage volume (USDC side)", p, 10);
        _row("stream volume (USDC side)", p, 11);
        _row("stream legs traded of offered", p, 12);
        _row("fee on arbitrage, USDC-volume-weighted (pips)", p, 13);
        _row("fee on the stream, USDC-volume-weighted (pips)", p, 14);
        _row("fee on all swaps, USDC-volume-weighted (pips)", p, 15);
        _row("fees charged on arbitrage (USDC side x fee)", p, 16);
        _row("fees charged on the stream (USDC side x fee)", p, 17);
        _row("position moves (skipped)", p, 18);
        console2.log(string.concat("Mandate moves skipped with PoolPriceOff: ", vm.toString(g.skippedOff), " of ", vm.toString(g.skipped)));
        console2.log(
            string.concat(
                "Mandate fees collected by the range, before the share list: ",
                _dec(_value(g.gross0, g.gross1, p), 6),
                "; to the share list (",
                vm.toString(SHARE_BPS),
                " bps): ",
                _dec(_value(g.share0, g.share1, p), 6)
            )
        );
        uint256 shareId = uint256(PoolId.unwrap(pools[0].id));
        console2.log(
            string.concat(
                "Mandate after the provider left: supply ",
                vm.toString(hook.totalSupply(shareId)),
                " shares (1000 locked at the first join; curator-fee shares in escrow ",
                vm.toString(hook.balanceOf(address(hook), shareId)),
                ", with the curator ",
                vm.toString(hook.balanceOf(curator, shareId)),
                "), worth ",
                _dec(_leftInMandate(p), 6)
            )
        );
        console2.log(
            string.concat(
                "Mandate re-centres: ",
                vm.toString(g.recentres),
                "; gas of the swaps that carried one: total ",
                vm.toString(g.recentreGas),
                ", mean ",
                vm.toString(g.recentres == 0 ? 0 : g.recentreGas / g.recentres),
                ", min ",
                vm.toString(g.recentreMin),
                ", max ",
                vm.toString(g.recentreMax)
            )
        );
        console2.log(
            string.concat(
                "Mandate first swaps of a block with no re-centre: ",
                vm.toString(g.firstSwaps),
                ", mean gas ",
                vm.toString(g.firstSwaps == 0 ? 0 : g.firstSwapGas / g.firstSwaps),
                " (gas in one test transaction, warm storage, router included)"
            )
        );
    }

    function _extremes(uint256[] memory a) internal pure returns (uint256 hiAt, uint256 loAt) {
        for (uint256 i = 1; i < a.length; ++i) {
            if (a[i] > a[hiAt]) hiAt = i;
            if (a[i] < a[loAt]) loAt = i;
        }
    }

    function _row(string memory label, uint160 p, uint256 what) internal view {
        string memory line = label;
        for (uint256 k; k < POOLS; ++k) {
            line = string.concat(line, " | ", _cell(pools[k], p, what));
        }
        console2.log(line);
    }

    function _cell(Pool storage pl, uint160 p, uint256 what) internal view returns (string memory) {
        uint256 start = _value(pl.paid0, pl.paid1, startPrice);
        uint256 end = _value(pl.end0, pl.end1, p);
        uint256 hold = _value(pl.paid0, pl.paid1, p);
        if (what == 0) return _dec(start, 6);
        if (what == 1) return _dec(end, 6);
        if (what == 2) return _dec(hold, 6);
        if (what == 3) return _sdec(int256(end) - int256(start), 6);
        if (what == 4) return _sdec(int256(end) - int256(hold), 6);
        if (what == 5) return _dec(FullMath.mulDiv(end, WAD, start), 18);
        if (what == 6) return _dec(FullMath.mulDiv(end, WAD, hold), 18);
        uint256 fees = _value(pl.fees0, pl.fees1, p);
        if (what == 7) return _dec(fees, 6);
        if (what == 8) return _dec(FullMath.mulDiv(fees, WAD, start), 18);
        if (what == 9) return string.concat(vm.toString(pl.inRange), " of ", vm.toString(steps));
        if (what == 10) return _dec(pl.arbUsd, 6);
        if (what == 11) return _dec(pl.streamUsd, 6);
        if (what == 12) return string.concat(vm.toString(pl.taken), " of ", vm.toString(pl.offered));
        if (what == 13) return _pips(pl.feeVol[ARB], pl.vol[ARB]);
        if (what == 14) return _pips(pl.feeVol[STREAM], pl.vol[STREAM]);
        if (what == 15) return _pips(pl.feeVol[ARB] + pl.feeVol[STREAM], pl.vol[ARB] + pl.vol[STREAM]);
        if (what == 16) return _dec(pl.feeVol[ARB] / 1e6, 6);
        if (what == 17) return _dec(pl.feeVol[STREAM] / 1e6, 6);
        uint256 moves = pl.hooked ? g.recentres : pl.moves;
        uint256 skipped = pl.hooked ? g.skipped : pl.movesSkipped;
        return string.concat(vm.toString(moves), " (", vm.toString(skipped), ")");
    }

    /// A volume-weighted fee in pips (millionths), six decimals.
    function _pips(uint256 feeVol, uint256 vol) internal pure returns (string memory) {
        if (vol == 0) return "none";
        return _dec(FullMath.mulDiv(feeVol, 1e6, vol), 6);
    }

    /// What stays in the Mandate pool after the provider's exit, at the last price: its range's coins and idle.
    function _leftInMandate(uint160 p) internal view returns (uint256) {
        Store.Book memory b = hook.bookOf(pools[0].id);
        uint128 l = StateLibrary.getPositionLiquidity(
            manager, pools[0].id, keccak256(abi.encodePacked(address(hook), b.lower, b.upper, bytes32(0)))
        );
        uint160 lo = TickMath.getSqrtPriceAtTick(b.lower);
        uint160 hi = TickMath.getSqrtPriceAtTick(b.upper);
        uint160 here = p < lo ? lo : (p > hi ? hi : p);
        uint256 a0 = SqrtPriceMath.getAmount0Delta(here, hi, l, false);
        uint256 a1 = SqrtPriceMath.getAmount1Delta(lo, here, l, false);
        return _value(a0 + b.idle0, a1 + b.idle1, p);
    }

    // ------------------------------------------------------------------ numbers

    /// Chainlink's USD per ETH (8 decimals) as the pool's sqrtPriceX96: raw USDC per raw ETH is answer x 1e6 / (1e8 x 1e18).
    function _sqrtOf(uint256 answer) internal pure returns (uint160) {
        return uint160(Math.sqrt((answer << 192) / 1e20));
    }

    /// Raw ETH worth `usdc` raw USDC at a price.
    function _ethFor(uint256 usdc, uint160 sqrtP) internal pure returns (uint256) {
        return FullMath.mulDiv(FullMath.mulDiv(usdc, FixedPoint96.Q96, sqrtP), FixedPoint96.Q96, sqrtP);
    }

    /// Two amounts in raw USDC at a price, rounded down (as PoolMath.valueOf).
    function _value(uint256 amount0, uint256 amount1, uint160 sqrtP) internal pure returns (uint256) {
        return FullMath.mulDiv(FullMath.mulDiv(amount0, sqrtP, FixedPoint96.Q96), sqrtP, FixedPoint96.Q96) + amount1;
    }

    function _dist(int24 a, int24 b) internal pure returns (uint256) {
        return a > b ? uint256(int256(a) - b) : uint256(int256(b) - a);
    }

    function _abs(int128 x) internal pure returns (uint256) {
        return x < 0 ? uint256(uint128(-x)) : uint256(uint128(x));
    }

    /// Every digit, a decimal point `decimals` from the right.
    function _dec(uint256 v, uint256 decimals) internal pure returns (string memory) {
        uint256 unit = 10 ** decimals;
        string memory frac = vm.toString(v % unit);
        while (bytes(frac).length < decimals) frac = string.concat("0", frac);
        return string.concat(vm.toString(v / unit), ".", frac);
    }

    function _sdec(int256 v, uint256 decimals) internal pure returns (string memory) {
        return v < 0 ? string.concat("-", _dec(uint256(-v), decimals)) : string.concat("+", _dec(uint256(v), decimals));
    }
}
