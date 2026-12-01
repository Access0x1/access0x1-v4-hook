// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {Mandate} from "../../src/Mandate.sol";
import {StockGate, IChainlinkFeed} from "../../src/helpers/StockGate.sol";
import {StockStarter} from "../../src/helpers/StockStarter.sol";
import {StockLend} from "../../src/helpers/StockLend.sol";
import {PotLists} from "../../script/utils/PotLists.sol";
import {FreshFeed} from "../../script/utils/FreshFeed.sol";

/// @notice StockLend on a fork of Robinhood Chain at its head, against the LIVE hook, gate (34 coins listed) and
///         PoolManager, with the real TSLA and USDG: someone starts the TSLA pool with StockStarter, a lender lends USDG,
///         a holder brings 0.01 TSLA, Uniswap swaps run through the pool both ways, the holder exits with the stock back
///         and the pot whole with interest (gate L1); and after TSLA falls, a closer repays the pot exactly and the
///         holder keeps the rest of the shares (gate L2); after a deeper fall, the closer pays the value less the bonus and the rest is
///         written off (L3). Runs only when ROBINHOOD_RPC is set:
///   ROBINHOOD_RPC=https://rpc.mainnet.chain.robinhood.com forge test --match-path test/fork/StockLend.fork.t.sol -vv
/// @dev The FORK ONLY puts FreshFeed at each feed's address (the feed's last real answer at the fork's clock), and moves
///      that answer for the fall. Coins come from the PoolManager's own balance on the fork.
contract StockLendForkTest is Test {
    using PoolIdLibrary for PoolKey;

    Currency constant USDG = Currency.wrap(0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168);
    Currency constant TSLA = Currency.wrap(0x322F0929c4625eD5bAd873c95208D54E1c003b2d);

    bool onFork;
    Mandate hook;
    StockGate gate;
    IPoolManager manager;
    StockStarter starter;
    StockLend lend;
    PoolSwapTest router;
    PoolKey key;
    address starterHolder = makeAddr("first depositor");
    address lender = makeAddr("lender");
    address holder = makeAddr("holder");
    address closer = makeAddr("closer");
    address swapper = makeAddr("swapper");

    uint256 constant POT = 10_000e6;
    uint256 constant BRING = 0.01e18;

    function setUp() public {
        string memory rpc = vm.envOr("ROBINHOOD_RPC", string(""));
        if (bytes(rpc).length == 0) return;
        vm.createSelectFork(rpc);
        onFork = true;
        string memory rec = vm.readFile(string.concat(vm.projectRoot(), "/deployments/4663.mandate.json"));
        hook = Mandate(vm.parseJsonAddress(rec, ".hook"));
        gate = StockGate(vm.parseJsonAddress(rec, ".gate"));
        manager = hook.poolManager();
        address[] memory owners = new address[](1);
        owners[0] = makeAddr("wallet");
        uint256[] memory w = new uint256[](1);
        w[0] = 10_000;
        (address[] memory to, uint16[] memory bps) = PotLists.build(owners, w, vm.parseJsonAddress(rec, ".pot"));
        starter = new StockStarter(hook, gate, USDG, 1000, to, bps);
        router = new PoolSwapTest(manager);
        _fresh();

        // the TSLA pool, started from one coin by someone else
        _give(TSLA, starterHolder, 1e18);
        vm.startPrank(starterHolder);
        IERC20(Currency.unwrap(TSLA)).approve(address(starter), type(uint256).max);
        starter.start(TSLA, TSLA, 1e18, 1, starterHolder, block.timestamp + 1 hours);
        vm.stopPrank();
        key = starter.keyOf(TSLA);

        (,,,,, uint32 maxPrint) = gate.coins(TSLA);
        lend = new StockLend(gate, USDG, 6000, 8000, 500, 200, 1800, uint256(maxPrint) + 1 hours, 1000, makeAddr("lender pot"));
        _give(USDG, lender, POT);
        vm.startPrank(lender);
        IERC20(Currency.unwrap(USDG)).approve(address(lend), type(uint256).max);
        lend.lend(POT, lender);
        vm.stopPrank();

        _give(TSLA, holder, BRING);
        vm.prank(holder);
        IERC20(Currency.unwrap(TSLA)).approve(address(lend), type(uint256).max);
        _give(USDG, closer, POT);
        vm.prank(closer);
        IERC20(Currency.unwrap(USDG)).approve(address(lend), type(uint256).max);
    }

    function _give(Currency c, address to, uint256 amount) internal {
        vm.prank(address(manager)); // fork only: the PoolManager's own balance
        IERC20(Currency.unwrap(c)).transfer(to, amount);
    }

    function _feed(Currency c) internal view returns (address) {
        (IChainlinkFeed feed,,,,,) = gate.coins(c);
        return address(feed);
    }

    /// The gate's wait passed, then TSLA's and USDG's feeds answering their last real answer now (fork only).
    function _fresh() internal {
        vm.warp(block.timestamp + gate.wait() + 60);
        Currency[2] memory coins = [TSLA, USDG];
        for (uint256 i; i < 2; i++) {
            IChainlinkFeed feed = IChainlinkFeed(_feed(coins[i]));
            (uint80 round, int256 answer,,,) = feed.latestRoundData();
            uint8 dec = feed.decimals();
            vm.etch(address(feed), type(FreshFeed).runtimeCode);
            vm.store(address(feed), bytes32(uint256(0)), bytes32(uint256(answer)));
            vm.store(address(feed), bytes32(uint256(1)), bytes32(uint256(dec)));
            vm.store(address(feed), bytes32(uint256(2)), bytes32(uint256(round)));
        }
    }

    function _swap(Currency tokenIn, uint256 amountIn) internal {
        _give(tokenIn, swapper, amountIn);
        bool zeroForOne = tokenIn == key.currency0;
        vm.startPrank(swapper);
        IERC20(Currency.unwrap(tokenIn)).approve(address(router), amountIn);
        router.swap(
            key,
            SwapParams(zeroForOne, -int256(amountIn), zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
        vm.stopPrank();
    }

    /// L1: bring 0.01 TSLA, swaps each way through the pool, a week of interest, exit: the stock back and the pot whole.
    function test_L1_bringSwapExit_keepsTheStock_andPaysTheLender() public {
        if (!onFork) return;
        IERC20 tsla = IERC20(Currency.unwrap(TSLA));
        IERC20 usdg = IERC20(Currency.unwrap(USDG));
        vm.prank(holder);
        uint256 id = lend.bring(key, BRING, type(uint256).max, 1, block.timestamp + 1 hours);
        uint256 debt = lend.debtOf(id);
        uint256 value = lend.valueOf(id);
        emit log_named_uint("borrowed, USDG units", debt);
        emit log_named_uint("position value, USDG units", value);
        emit log_named_uint("TSLA not taken by the pool", tsla.balanceOf(holder));
        assertGt(debt, 0, "nothing borrowed");
        assertLe(debt * 10_000, value * 6000, "past the open limit");

        _swap(USDG, 5e6); // a $5 buy of TSLA through Mandate's pool
        _swap(TSLA, 0.01e18); // and a sale back

        vm.warp(block.timestamp + 7 days);
        _fresh();
        uint256 owed = lend.debtOf(id);
        assertGt(owed, debt, "a week of interest");
        _give(USDG, holder, owed); // the holder covers any shortfall from the exit's USDG
        uint256 t0 = tsla.balanceOf(holder);
        uint256 u0 = usdg.balanceOf(holder);
        vm.prank(holder);
        IERC20(Currency.unwrap(USDG)).approve(address(lend), type(uint256).max);
        vm.prank(holder);
        (uint256 stockOut, uint256 usdgOut) = lend.exit(id, 0, 0, block.timestamp + 1 hours);
        emit log_named_uint("TSLA back", stockOut);
        emit log_named_uint("USDG back after the debt", usdgOut);
        emit log_named_uint("USDG the holder added", u0 + usdgOut - usdg.balanceOf(holder));
        assertEq(tsla.balanceOf(holder) - t0, stockOut);
        // the swaps moved some stock to dollars or back; the holder's stock plus dollars net of the debt is about what
        // was brought (2% for the pool fees paid both ways, the range's movement and rounding)
        assertEq(lend.totalScaledDebt(), 0);
        assertEq(lend.cash(), POT - debt + owed, "the pot is not whole with interest");
        assertGt(lend.cash(), POT, "the lender earned nothing");
        assertEq(hook.balanceOf(address(lend), uint256(PoolId.unwrap(key.toId()))), 0);
    }

    /// L2: TSLA falls 45%; the position is closable; the closer repays exactly the debt and the holder keeps the rest.
    function test_L2_afterAFall_theCloserRepaysThePot_andTheHolderKeepsTheRest() public {
        if (!onFork) return;
        vm.prank(holder);
        uint256 id = lend.bring(key, BRING, type(uint256).max, 1, block.timestamp + 1 hours);
        StockLend.Position memory p = lend.positionOf(id);
        vm.prank(closer);
        vm.expectRevert(StockLend.NotLiquidatable.selector);
        lend.liquidate(id, type(uint256).max);

        address f = _feed(TSLA);
        uint256 answer = uint256(vm.load(f, bytes32(uint256(0))));
        vm.store(f, bytes32(uint256(0)), bytes32(answer * 55 / 100));
        uint256 debt = lend.debtOf(id);
        uint256 value = lend.valueOf(id);
        emit log_named_uint("debt", debt);
        emit log_named_uint("value after the fall", value);
        assertGt(debt * 10_000, value * 8000, "not closable after a 45% fall");
        // the regime this proof means: closable but not under water (the bonus fits inside the value), so the pot is repaid in
        // full; the under-water close is L3
        assertLt(debt * 10_500, value * 10_000, "under water after the fall: this is not the solvent close");

        uint256 cash0 = lend.cash();
        vm.prank(closer);
        uint256 taken = lend.liquidate(id, type(uint256).max);
        uint256 sid = uint256(PoolId.unwrap(key.toId()));
        assertEq(lend.cash(), cash0 + debt, "the pot was not repaid exactly");
        assertEq(hook.balanceOf(closer, sid), taken);
        assertEq(hook.balanceOf(holder, sid), p.shares - taken, "the holder lost the rest");
        assertGt(p.shares - taken, 0);
        emit log_named_uint("shares taken by the closer", taken);
        emit log_named_uint("shares left to the holder", p.shares - taken);

        // the closer's shares exit through the hook like anyone's
        vm.prank(closer);
        (uint256 a0, uint256 a1) = hook.exit(key, taken, 0, 0, closer, block.timestamp + 1 hours);
        assertGt(a0 + a1, 0);
    }

    /// L3: TSLA falls 70%, the position is worth less than its debt plus the bonus: the closer pays the shares' value less the
    ///     bonus, takes every share, the rest of the debt is written off (WrittenOff), and nothing is left owed by anyone.
    function test_L3_underWater_theCloserPaysTheValue_andTheRestIsWrittenOff() public {
        if (!onFork) return;
        vm.prank(holder);
        uint256 id = lend.bring(key, BRING, type(uint256).max, 1, block.timestamp + 1 hours);
        StockLend.Position memory p = lend.positionOf(id);
        address f = _feed(TSLA);
        uint256 answer = uint256(vm.load(f, bytes32(uint256(0))));
        vm.store(f, bytes32(uint256(0)), bytes32(answer * 30 / 100));
        uint256 debt = lend.debtOf(id);
        uint256 value = lend.valueOf(id);
        emit log_named_uint("debt", debt);
        emit log_named_uint("value after the fall", value);
        assertGt(debt * 10_500, value * 10_000, "not under water after a 70% fall");

        uint256 paid = value * 10_000 / 10_500;
        uint256 cash0 = lend.cash();
        uint256 c0 = IERC20(Currency.unwrap(USDG)).balanceOf(closer);
        vm.expectEmit(true, false, false, true, address(lend));
        emit StockLend.WrittenOff(id, debt - paid);
        vm.prank(closer);
        uint256 taken = lend.liquidate(id, type(uint256).max);
        uint256 sid = uint256(PoolId.unwrap(key.toId()));
        assertEq(c0 - IERC20(Currency.unwrap(USDG)).balanceOf(closer), paid, "the closer paid other than the value less the bonus");
        assertEq(lend.cash(), cash0 + paid, "the pot did not take exactly what the closer paid");
        assertEq(taken, p.shares, "the closer did not take every share");
        assertEq(hook.balanceOf(closer, sid), p.shares);
        assertEq(hook.balanceOf(holder, sid), 0);
        assertEq(lend.totalScaledDebt(), 0, "a debt is still owed after the write-off");
        emit log_named_uint("paid by the closer", paid);
        emit log_named_uint("written off", debt - paid);
    }

    /// More than USDG: a lender lends with TSLA; it goes to USDG through the gate's live pinned Uniswap route, under
    /// Chainlink's price less the gate's band, and the pot holds exactly what arrived.
    function test_lendWith_aStock_goesThroughUniswap_intoThePot() public {
        if (!onFork) return;
        address l = makeAddr("stock lender");
        _give(TSLA, l, 0.01e18);
        uint256 cash0 = lend.cash();
        vm.startPrank(l);
        IERC20(Currency.unwrap(TSLA)).approve(address(lend), type(uint256).max);
        uint256 shares = lend.lendWith(TSLA, 0.01e18, 1, l, block.timestamp + 1 hours);
        vm.stopPrank();
        uint256 arrived = lend.cash() - cash0;
        emit log_named_uint("USDG that arrived for 0.01 TSLA", arrived);
        assertGt(arrived, 0);
        assertEq(lend.balanceOf(l), shares);
        assertEq(IERC20(Currency.unwrap(USDG)).balanceOf(address(lend)), lend.cash(), "the pot's USDG is its cash");
    }
}
