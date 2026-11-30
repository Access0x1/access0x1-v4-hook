// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {console2} from "forge-std/Script.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {StockGate, IChainlinkFeed} from "../src/helpers/StockGate.sol";
import {SafeOwner, ISafe} from "./utils/SafeOwner.sol";

/// @notice EVERY STOCK AT ONCE: StockGate lists each Robinhood stock token that Chainlink prices and that has a live hookless USDG
///         pool, in ONE transaction of the Safe (a MultiSendCallOnly batch): for each, `addCoin` (its Chainlink feed, the kit's
///         12-hour print limit) and then `addRoute` (its deepest hookless USDG pool, one hop). The list is not typed here: it is
///         `deployments/4663.stocks.json`, which `script/stocks.py` writes from Chainlink's directory, the issuer's asset list and
///         the chain (`python3 script/stocks.py --check` refuses a stale file). Each coin and route counts only after the gate's
///         wait (one hour on this kit); after that anyone may open a Mandate pool of that stock against USDG.
///   payload(sender)  sends nothing: checks every row on chain (the gate does not list the coin yet, the feed answers, the route's
///                    pool id is the one the file's key makes) and prints the Safe and the exact calldata of its one transaction,
///                    which script/robinhood.sh sends with `cast send` at the live node's own gas estimate (on a fork first)
///   readback()       sends nothing: every coin and route read back after the send
///   plan()           sends nothing: prints the rows and the batch's size
/// Run only through script/robinhood.sh (check stocks / live stocks).
contract RobinhoodStocks is SafeOwner {
    using PoolIdLibrary for PoolKey;

    /// Safe 1.4.1's MultiSendCallOnly: no delegatecall inside the batch (read on Robinhood Chain 2026-11-29, the same code hash as on Base).
    address internal constant MULTISEND = 0x9641d764fc13c8B624c04430C7356C1C7C8102e2;
    bytes32 internal constant MULTISEND_CODEHASH = 0xecd5bd14a08c5d2122379900b2f272bdf107a7e92423c10dd5fe3254386c9939;
    address internal constant USDG = 0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168;
    uint256 internal constant PRINT = 12 hours; // the kit's stock print limit (script/RobinhoodChain.s.sol, PRINT)

    struct Row {
        string symbol;
        address token;
        address feed;
        PoolKey route;
        bytes32 poolId;
    }

    function rows() public view returns (Row[] memory r) {
        string memory json = vm.readFile(string.concat(vm.projectRoot(), "/deployments/4663.stocks.json"));
        require(vm.parseJsonUint(json, ".chainId") == 4663, "the stocks file is not Robinhood Chain's");
        string[] memory sym = vm.parseJsonStringArray(json, ".toList.symbol");
        address[] memory token = vm.parseJsonAddressArray(json, ".toList.token");
        address[] memory feed = vm.parseJsonAddressArray(json, ".toList.feed");
        uint256[] memory fee = vm.parseJsonUintArray(json, ".toList.fee");
        uint256[] memory spacing = vm.parseJsonUintArray(json, ".toList.tickSpacing");
        bytes32[] memory id = vm.parseJsonBytes32Array(json, ".toList.poolId");
        uint256 n = sym.length;
        require(token.length == n && feed.length == n && fee.length == n && spacing.length == n && id.length == n, "ragged rows");
        r = new Row[](n);
        for (uint256 i; i < n; i++) {
            (Currency c0, Currency c1) = token[i] < USDG
                ? (Currency.wrap(token[i]), Currency.wrap(USDG))
                : (Currency.wrap(USDG), Currency.wrap(token[i]));
            PoolKey memory k = PoolKey(c0, c1, uint24(fee[i]), int24(int256(spacing[i])), IHooks(address(0)));
            require(PoolId.unwrap(k.toId()) == id[i], string.concat(sym[i], ": the route's pool id"));
            r[i] = Row(sym[i], token[i], feed[i], k, id[i]);
        }
    }

    /// The batch: for each row, addCoin then addRoute (a route needs both its coins listed), packed for MultiSendCallOnly.
    function batch(StockGate gate, Row[] memory r) public pure returns (bytes memory packed) {
        for (uint256 i; i < r.length; i++) {
            bytes memory addCoin =
                abi.encodeCall(StockGate.addCoin, (Currency.wrap(r[i].token), IChainlinkFeed(r[i].feed), PRINT));
            PoolKey[] memory hops = new PoolKey[](1);
            hops[0] = r[i].route;
            bytes memory addRoute = abi.encodeCall(StockGate.addRoute, (Currency.wrap(r[i].token), hops));
            packed = bytes.concat(
                packed,
                abi.encodePacked(uint8(0), address(gate), uint256(0), addCoin.length, addCoin),
                abi.encodePacked(uint8(0), address(gate), uint256(0), addRoute.length, addRoute)
            );
        }
    }

    function _gate() internal view returns (StockGate gate) {
        require(block.chainid == 4663, "not Robinhood Chain");
        gate = StockGate(vm.envAddress("GATE"));
        require(MULTISEND.codehash == MULTISEND_CODEHASH, "not Safe 1.4.1's MultiSendCallOnly");
    }

    function _before(StockGate gate, Row[] memory r) internal view {
        for (uint256 i; i < r.length; i++) {
            (IChainlinkFeed f,,,,,) = gate.coins(Currency.wrap(r[i].token));
            require(address(f) == address(0), string.concat(r[i].symbol, ": the gate lists it already (run script/stocks.py)"));
            (, int256 answer,,,) = IChainlinkFeed(r[i].feed).latestRoundData();
            require(answer > 0, string.concat(r[i].symbol, ": the feed answers no price"));
        }
    }

    function plan() external view {
        StockGate gate = _gate();
        Row[] memory r = rows();
        _before(gate, r);
        for (uint256 i; i < r.length; i++) {
            console2.log(r[i].symbol, r[i].token, r[i].route.fee);
        }
        console2.log("rows", r.length, "batch bytes", batch(gate, r).length);
    }

    /// Sends nothing: the Safe and the exact calldata script/robinhood.sh sends to it, for the live node's own gas estimate (cast estimate).
    function payload(address sender) external view {
        StockGate gate = _gate();
        Row[] memory r = rows();
        _before(gate, r);
        bytes memory data = abi.encodeWithSignature("multiSend(bytes)", batch(gate, r));
        bytes memory signature = abi.encodePacked(uint256(uint160(sender)), uint256(0), uint8(1));
        console2.log("SAFE", gate.owner());
        console2.log("ROWS", r.length);
        console2.logBytes(
            abi.encodeCall(ISafe.execTransaction, (MULTISEND, 0, data, 1, 0, 0, 0, address(0), payable(address(0)), signature))
        );
    }

    /// Sends nothing: after the send, every row is read back from the gate: the coin with its feed, as a stock, the kit's print
    /// limit and a start time (counting only after the gate's wait), and its one-hop route through the file's pool.
    function readback() external view {
        StockGate gate = _gate();
        Row[] memory r = rows();
        for (uint256 i; i < r.length; i++) {
            (IChainlinkFeed f,,, bool stock, uint40 activeAt, uint32 maxPrint) = gate.coins(Currency.wrap(r[i].token));
            require(address(f) == r[i].feed && stock && maxPrint == PRINT && activeAt != 0, string.concat(r[i].symbol, ": the coin"));
            (uint64 from, PoolKey[] memory hops) = gate.routeOf(Currency.wrap(r[i].token), Currency.wrap(USDG));
            require(from != 0 && hops.length == 1 && PoolId.unwrap(hops[0].toId()) == r[i].poolId, string.concat(r[i].symbol, ": the route"));
            console2.log("ok", r[i].symbol, activeAt);
        }
        console2.log("READ", r.length);
    }
}
