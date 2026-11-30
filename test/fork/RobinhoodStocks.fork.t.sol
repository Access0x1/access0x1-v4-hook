// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {StockGate, IChainlinkFeed} from "../../src/helpers/StockGate.sol";
import {RobinhoodStocks} from "../../script/RobinhoodStocks.s.sol";
import {ISafe} from "../../script/utils/SafeOwner.sol";
import {FreshFeed} from "../../script/utils/FreshFeed.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";

/// @notice The batch of script/RobinhoodStocks.s.sol on a fork of Robinhood Chain at its head, against the LIVE gate and Safe:
///         one Safe transaction lists every row of deployments/4663.stocks.json (coin then route), nothing else in the gate
///         moves, nothing counts before the gate's wait and every route counts after it, and a second send of the same batch is
///         refused whole. Runs only when ROBINHOOD_RPC is set:
///   ROBINHOOD_RPC=https://rpc.mainnet.chain.robinhood.com forge test --match-path test/fork/RobinhoodStocks.fork.t.sol -vv
contract RobinhoodStocksForkTest is Test {
    using PoolIdLibrary for PoolKey;

    address constant DEPLOYER = 0xA121e1eF31BbF0826aa67dc01e7977e80Af58D73;
    address constant USDG = 0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168;
    address constant WETH = 0x0Bd7D308f8E1639FAb988df18A8011f41EAcAD73;
    address constant NVDA = 0xd0601CE157Db5bdC3162BbaC2a2C8aF5320D9EEC;
    address constant MULTISEND = 0x9641d764fc13c8B624c04430C7356C1C7C8102e2;

    bool onFork;
    StockGate gate;
    RobinhoodStocks script;

    function setUp() public {
        string memory rpc = vm.envOr("ROBINHOOD_RPC", string(""));
        if (bytes(rpc).length == 0) return;
        vm.createSelectFork(rpc);
        onFork = true;
        string memory rec = vm.readFile(string.concat(vm.projectRoot(), "/deployments/4663.mandate.json"));
        gate = StockGate(vm.parseJsonAddress(rec, ".gate"));
        script = new RobinhoodStocks();
    }

    function _send() internal returns (bool) {
        bytes memory data =
            abi.encodeWithSignature("multiSend(bytes)", script.batch(gate, script.coinRows(), script.routeRows()));
        bytes memory sig = abi.encodePacked(uint256(uint160(DEPLOYER)), uint256(0), uint8(1));
        ISafe safe = ISafe(gate.owner()); // read before the prank: a prank is spent on the next call, whichever it is
        vm.prank(DEPLOYER, DEPLOYER);
        return safe.execTransaction(MULTISEND, 0, data, 1, 0, 0, 0, address(0), payable(address(0)), sig);
    }

    function test_oneSafeTransaction_listsEveryCoinAndRoute_countingOnlyAfterTheWait() public {
        if (!onFork) return;
        RobinhoodStocks.CoinRow[] memory c = script.coinRows();
        RobinhoodStocks.RouteRow[] memory r = script.routeRows();
        assertGt(c.length, 0, "coins");
        assertGt(r.length, 0, "routes");
        address safe = gate.owner();
        uint256 calls = ISafe(safe).nonce();
        (IChainlinkFeed nvdaFeed,,,, uint40 nvdaAt,) = gate.coins(Currency.wrap(NVDA));

        assertTrue(_send(), "the Safe's batch");
        assertEq(ISafe(safe).nonce(), calls + 1, "ONE Safe transaction");

        uint256 wait = gate.wait();
        for (uint256 i; i < c.length; i++) {
            (IChainlinkFeed f,,, bool stock, uint40 activeAt, uint32 maxPrint) = gate.coins(Currency.wrap(c[i].token));
            assertEq(address(f), c[i].feed, c[i].symbol);
            assertEq(stock, c[i].token != WETH, c[i].symbol); // every row is a stock token, but WETH
            assertEq(maxPrint, c[i].maxPrint, c[i].symbol);
            assertEq(activeAt, block.timestamp + wait, c[i].symbol);
        }
        for (uint256 i; i < r.length; i++) {
            (uint64 from, PoolKey[] memory hops) = gate.routeOf(Currency.wrap(r[i].tokenIn), Currency.wrap(r[i].tokenOut));
            assertEq(from, block.timestamp + wait, r[i].symbol);
            assertEq(hops.length, r[i].hops.length, r[i].symbol);
            for (uint256 j; j < hops.length; j++) {
                assertEq(PoolId.unwrap(hops[j].toId()), PoolId.unwrap(r[i].hops[j].toId()), r[i].symbol);
            }
            assertTrue(r[i].tokenIn == USDG || r[i].tokenOut == USDG, "every route has USDG at one end");
        }
        // what was listed before is untouched
        (IChainlinkFeed nvdaFeed2,,,, uint40 nvdaAt2,) = gate.coins(Currency.wrap(NVDA));
        assertEq(address(nvdaFeed2), address(nvdaFeed));
        assertEq(nvdaAt2, nvdaAt);
    }

    function test_theSameBatchTwice_isRefusedWhole() public {
        if (!onFork) return;
        assertTrue(_send());
        uint256 calls = ISafe(gate.owner()).nonce();
        vm.expectRevert(); // AlreadyAdded inside the batch reverts the Safe transaction (safeTxGas 0, gasPrice 0)
        this.sendAgain();
        assertEq(ISafe(gate.owner()).nonce(), calls, "nothing sent the second time");
    }

    function sendAgain() external {
        require(_send(), "refused");
    }

    function test_onlyTheDeployer_canSendTheSafesBatch() public {
        if (!onFork) return;
        bytes memory data =
            abi.encodeWithSignature("multiSend(bytes)", script.batch(gate, script.coinRows(), script.routeRows()));
        address eve = makeAddr("eve");
        bytes memory sig = abi.encodePacked(uint256(uint160(eve)), uint256(0), uint8(1));
        address safe = gate.owner();
        vm.prank(eve, eve);
        vm.expectRevert(bytes("GS026")); // eve sends her own pre-validated signature (GS025 passes), but she is not an owner
        ISafe(safe).execTransaction(MULTISEND, 0, data, 1, 0, 0, 0, address(0), payable(address(0)), sig);
    }

    /// @dev Fork only: `coin`'s feed answers its last real answer now, so a swap is priced as it would be on a trading day.
    function _fresh(Currency coin) internal {
        (IChainlinkFeed feed,,,,,) = gate.coins(coin);
        if (address(feed).code.length == type(FreshFeed).runtimeCode.length) return;
        (uint80 round, int256 answer,,,) = feed.latestRoundData();
        uint8 dec = feed.decimals();
        vm.etch(address(feed), type(FreshFeed).runtimeCode);
        vm.store(address(feed), bytes32(uint256(0)), bytes32(uint256(answer)));
        vm.store(address(feed), bytes32(uint256(1)), bytes32(uint256(dec)));
        vm.store(address(feed), bytes32(uint256(2)), bytes32(uint256(round)));
    }

    /// @notice Every route the batch pins takes a $20 swap whole, under the gate's Chainlink band: a pool that is deep by its
    ///         in-range liquidity but one narrow position (PartFilled) or a price off the feed (BelowFeed) is caught here,
    ///         before the Safe signs. Every failing route is named, not only the first.
    function test_everyRoute_takesATwentyDollarSwap_afterTheWait() public {
        if (!onFork) return;
        RobinhoodStocks.RouteRow[] memory r = script.routeRows();
        assertTrue(_send(), "the Safe's batch");
        vm.warp(block.timestamp + gate.wait() + 60);
        address who = makeAddr("swapper");
        uint256 failed;
        for (uint256 i; i < r.length; i++) {
            Currency tin = Currency.wrap(r[i].tokenIn);
            Currency tout = Currency.wrap(r[i].tokenOut);
            _fresh(tin);
            _fresh(tout);
            (IChainlinkFeed feed,,,,,) = gate.coins(tin);
            (, int256 answer,,,) = feed.latestRoundData();
            uint256 dec = IERC20(r[i].tokenIn).decimals();
            uint256 amount = FullMath.mulDiv(20 * 10 ** feed.decimals(), 10 ** dec, uint256(answer)); // $20 of tokenIn
            deal(r[i].tokenIn, who, amount);
            vm.startPrank(who);
            IERC20(r[i].tokenIn).approve(address(gate), amount);
            try gate.swap(tin, tout, amount, 1, who, block.timestamp + 1 hours) returns (uint256 got) {
                assertGt(got, 0, r[i].symbol);
            } catch (bytes memory why) {
                failed++;
                emit log_named_bytes(string.concat(r[i].symbol, r[i].tokenOut == USDG ? " out" : " in"), why);
                // one line per pool, read by script/stocks-prove.sh so script/stocks.py picks another pool next round
                for (uint256 j; j < r[i].hops.length; j++) {
                    emit log(string.concat("REFUSED ", vm.toString(PoolId.unwrap(r[i].hops[j].toId()))));
                }
            }
            vm.stopPrank();
        }
        assertEq(failed, 0, "routes that refused a $20 swap");
    }
}
