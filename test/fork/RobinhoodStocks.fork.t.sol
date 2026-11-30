// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {StockGate, IChainlinkFeed} from "../../src/helpers/StockGate.sol";
import {RobinhoodStocks} from "../../script/RobinhoodStocks.s.sol";
import {ISafe} from "../../script/utils/SafeOwner.sol";

/// @notice The batch of script/RobinhoodStocks.s.sol on a fork of Robinhood Chain at its head, against the LIVE gate and Safe:
///         one Safe transaction lists every row of deployments/4663.stocks.json (coin then route), nothing else in the gate
///         moves, nothing counts before the gate's wait and every route counts after it, and a second send of the same batch is
///         refused whole. Runs only when ROBINHOOD_RPC is set:
///   ROBINHOOD_RPC=https://rpc.mainnet.chain.robinhood.com forge test --match-path test/fork/RobinhoodStocks.fork.t.sol -vv
contract RobinhoodStocksForkTest is Test {
    using PoolIdLibrary for PoolKey;

    address constant DEPLOYER = 0xA121e1eF31BbF0826aa67dc01e7977e80Af58D73;
    address constant USDG = 0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168;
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
        RobinhoodStocks.Row[] memory r = script.rows();
        bytes memory data = abi.encodeWithSignature("multiSend(bytes)", script.batch(gate, r));
        bytes memory sig = abi.encodePacked(uint256(uint160(DEPLOYER)), uint256(0), uint8(1));
        ISafe safe = ISafe(gate.owner()); // read before the prank: a prank is spent on the next call, whichever it is
        vm.prank(DEPLOYER, DEPLOYER);
        return safe.execTransaction(MULTISEND, 0, data, 1, 0, 0, 0, address(0), payable(address(0)), sig);
    }

    function test_oneSafeTransaction_listsEveryRow_coinThenRoute_countingOnlyAfterTheWait() public {
        if (!onFork) return;
        RobinhoodStocks.Row[] memory r = script.rows();
        assertGt(r.length, 0, "rows");
        address safe = gate.owner();
        uint256 calls = ISafe(safe).nonce();
        (IChainlinkFeed nvdaFeed,,,, uint40 nvdaAt,) = gate.coins(Currency.wrap(NVDA));

        assertTrue(_send(), "the Safe's batch");
        assertEq(ISafe(safe).nonce(), calls + 1, "ONE Safe transaction");

        uint256 wait = gate.wait();
        for (uint256 i; i < r.length; i++) {
            (IChainlinkFeed f,,, bool stock, uint40 activeAt, uint32 maxPrint) = gate.coins(Currency.wrap(r[i].token));
            assertEq(address(f), r[i].feed, r[i].symbol);
            assertTrue(stock, r[i].symbol);
            assertEq(maxPrint, 12 hours, r[i].symbol);
            assertEq(activeAt, block.timestamp + wait, r[i].symbol);
            (uint64 from, PoolKey[] memory hops) = gate.routeOf(Currency.wrap(r[i].token), Currency.wrap(USDG));
            assertEq(from, block.timestamp + wait, r[i].symbol);
            assertEq(hops.length, 1);
            assertEq(PoolId.unwrap(hops[0].toId()), r[i].poolId, r[i].symbol);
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
        RobinhoodStocks.Row[] memory r = script.rows();
        bytes memory data = abi.encodeWithSignature("multiSend(bytes)", script.batch(gate, r));
        address eve = makeAddr("eve");
        bytes memory sig = abi.encodePacked(uint256(uint160(eve)), uint256(0), uint8(1));
        address safe = gate.owner();
        vm.prank(eve, eve);
        vm.expectRevert(bytes("GS026")); // eve sends her own pre-validated signature (GS025 passes), but she is not an owner
        ISafe(safe).execTransaction(MULTISEND, 0, data, 1, 0, 0, 0, address(0), payable(address(0)), sig);
    }
}
