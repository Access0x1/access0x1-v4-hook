// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {console2} from "forge-std/Script.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {StockGate, IChainlinkFeed} from "../src/helpers/StockGate.sol";
import {SafeOwner, ISafe} from "./utils/SafeOwner.sol";

/// @notice EVERY STOCK AT ONCE, AND EVERY ROUTE EACH WAY: StockGate lists, in ONE transaction of the Safe (a MultiSendCallOnly
///         batch), every coin the gate does not list yet (each Robinhood stock token Chainlink prices, and WETH with ETH / USD)
///         with `addCoin`, then every route it does not have yet with `addRoute`: each coin to USDG and USDG to each coin,
///         through the deepest live hookless USDG pool or two hookless hops through one middle coin. The list is not typed here:
///         it is `deployments/4663.stocks.json` ("batch.flat"), which `script/stocks.py` writes from Chainlink's directory, the
///         issuer's asset list, the pools `script/pools.py` read and the chain (`python3 script/stocks.py --check` refuses a
///         stale file). Each coin and route counts only after the gate's wait (one hour on this kit).
///   payload(sender)  sends nothing: checks every row on chain (the coin is not listed yet, its feed answers; every hop's pool
///                    id is the one its key makes) and prints the Safe and the exact calldata of its one transaction, which
///                    script/robinhood.sh sends with `cast send` at the live node's own gas estimate (on a fork first)
///   readback()       sends nothing: every coin and route read back after the send
///   plan()           sends nothing: prints the rows and the batch's size
/// Run only through script/robinhood.sh (check stocks / live stocks).
contract RobinhoodStocks is SafeOwner {
    using PoolIdLibrary for PoolKey;

    /// Safe 1.4.1's MultiSendCallOnly: no delegatecall inside the batch (read on Robinhood Chain 2026-11-29, the same code hash as on Base).
    address internal constant MULTISEND = 0x9641d764fc13c8B624c04430C7356C1C7C8102e2;
    bytes32 internal constant MULTISEND_CODEHASH = 0xecd5bd14a08c5d2122379900b2f272bdf107a7e92423c10dd5fe3254386c9939;
    address internal constant USDG = 0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168;

    struct CoinRow {
        string symbol;
        address token;
        address feed;
        uint256 maxPrint;
    }

    struct RouteRow {
        string symbol;
        address tokenIn;
        address tokenOut;
        PoolKey[] hops;
    }

    function _json() internal view returns (string memory json) {
        json = vm.readFile(string.concat(vm.projectRoot(), "/deployments/4663.stocks.json"));
        require(vm.parseJsonUint(json, ".chainId") == 4663, "the stocks file is not Robinhood Chain's");
    }

    function coinRows() public view returns (CoinRow[] memory r) {
        string memory json = _json();
        string[] memory sym = vm.parseJsonStringArray(json, ".batch.flat.coinSymbol");
        address[] memory token = vm.parseJsonAddressArray(json, ".batch.flat.coinToken");
        address[] memory feed = vm.parseJsonAddressArray(json, ".batch.flat.coinFeed");
        uint256[] memory maxPrint = vm.parseJsonUintArray(json, ".batch.flat.coinMaxPrint");
        uint256 n = sym.length;
        require(token.length == n && feed.length == n && maxPrint.length == n, "ragged coin rows");
        r = new CoinRow[](n);
        for (uint256 i; i < n; i++) {
            r[i] = CoinRow(sym[i], token[i], feed[i], maxPrint[i]);
        }
    }

    function routeRows() public view returns (RouteRow[] memory r) {
        string memory json = _json();
        string[] memory sym = vm.parseJsonStringArray(json, ".batch.flat.routeSymbol");
        address[] memory tin = vm.parseJsonAddressArray(json, ".batch.flat.routeIn");
        address[] memory tout = vm.parseJsonAddressArray(json, ".batch.flat.routeOut");
        uint256[] memory n = vm.parseJsonUintArray(json, ".batch.flat.routeHops");
        address[] memory c0 = vm.parseJsonAddressArray(json, ".batch.flat.hopC0");
        address[] memory c1 = vm.parseJsonAddressArray(json, ".batch.flat.hopC1");
        uint256[] memory fee = vm.parseJsonUintArray(json, ".batch.flat.hopFee");
        uint256[] memory sp = vm.parseJsonUintArray(json, ".batch.flat.hopSpacing");
        bytes32[] memory id = vm.parseJsonBytes32Array(json, ".batch.flat.hopId");
        require(tin.length == sym.length && tout.length == sym.length && n.length == sym.length, "ragged route rows");
        require(c1.length == c0.length && fee.length == c0.length && sp.length == c0.length && id.length == c0.length, "ragged hops");
        r = new RouteRow[](sym.length);
        uint256 h;
        for (uint256 i; i < sym.length; i++) {
            PoolKey[] memory hops = new PoolKey[](n[i]);
            for (uint256 j; j < n[i]; j++) {
                require(c0[h] < c1[h], string.concat(sym[i], ": a hop's coins out of order"));
                hops[j] = PoolKey(Currency.wrap(c0[h]), Currency.wrap(c1[h]), uint24(fee[h]), int24(int256(sp[h])), IHooks(address(0)));
                require(PoolId.unwrap(hops[j].toId()) == id[h], string.concat(sym[i], ": a hop's pool id"));
                h++;
            }
            r[i] = RouteRow(sym[i], tin[i], tout[i], hops);
        }
        require(h == c0.length, "hops left over");
    }

    /// The batch: every addCoin, then every addRoute (a route needs both its ends listed), packed for MultiSendCallOnly.
    function batch(StockGate gate, CoinRow[] memory c, RouteRow[] memory r) public pure returns (bytes memory packed) {
        for (uint256 i; i < c.length; i++) {
            bytes memory addCoin =
                abi.encodeCall(StockGate.addCoin, (Currency.wrap(c[i].token), IChainlinkFeed(c[i].feed), c[i].maxPrint));
            packed = bytes.concat(packed, abi.encodePacked(uint8(0), address(gate), uint256(0), addCoin.length, addCoin));
        }
        for (uint256 i; i < r.length; i++) {
            bytes memory addRoute = abi.encodeCall(StockGate.addRoute, (Currency.wrap(r[i].tokenIn), r[i].hops));
            packed = bytes.concat(packed, abi.encodePacked(uint8(0), address(gate), uint256(0), addRoute.length, addRoute));
        }
    }

    function _gate() internal view returns (StockGate gate) {
        require(block.chainid == 4663, "not Robinhood Chain");
        gate = StockGate(vm.envAddress("GATE"));
        require(MULTISEND.codehash == MULTISEND_CODEHASH, "not Safe 1.4.1's MultiSendCallOnly");
    }

    function _before(StockGate gate, CoinRow[] memory c, RouteRow[] memory r) internal view {
        for (uint256 i; i < c.length; i++) {
            (IChainlinkFeed f,,,,,) = gate.coins(Currency.wrap(c[i].token));
            require(address(f) == address(0), string.concat(c[i].symbol, ": the gate lists it already (run script/stocks.py)"));
            (, int256 answer,,,) = IChainlinkFeed(c[i].feed).latestRoundData();
            require(answer > 0, string.concat(c[i].symbol, ": the feed answers no price"));
        }
        for (uint256 i; i < r.length; i++) {
            (uint64 from,) = gate.routeOf(Currency.wrap(r[i].tokenIn), Currency.wrap(r[i].tokenOut));
            require(from == 0, string.concat(r[i].symbol, ": the gate has this route already (run script/stocks.py)"));
        }
    }

    function plan() external view {
        StockGate gate = _gate();
        (CoinRow[] memory c, RouteRow[] memory r) = (coinRows(), routeRows());
        _before(gate, c, r);
        for (uint256 i; i < c.length; i++) {
            console2.log("coin", c[i].symbol, c[i].token);
        }
        for (uint256 i; i < r.length; i++) {
            console2.log("route", r[i].symbol, r[i].tokenOut == USDG ? "to USDG" : "from USDG", r[i].hops.length);
        }
        console2.log("coins", c.length, "routes", r.length);
        console2.log("batch bytes", batch(gate, c, r).length);
    }

    /// Sends nothing: the Safe and the exact calldata script/robinhood.sh sends to it, for the live node's own gas estimate (cast estimate).
    function payload(address sender) external view {
        StockGate gate = _gate();
        (CoinRow[] memory c, RouteRow[] memory r) = (coinRows(), routeRows());
        _before(gate, c, r);
        bytes memory data = abi.encodeWithSignature("multiSend(bytes)", batch(gate, c, r));
        bytes memory signature = abi.encodePacked(uint256(uint160(sender)), uint256(0), uint8(1));
        console2.log("SAFE", gate.owner());
        console2.log("ROWS", c.length + r.length);
        console2.logBytes(
            abi.encodeCall(ISafe.execTransaction, (MULTISEND, 0, data, 1, 0, 0, 0, address(0), payable(address(0)), signature))
        );
    }

    /// Sends nothing: after the send, every coin is read back (its feed, its print limit, a start time) and every route (its
    /// hops, pool by pool).
    function readback() external view {
        StockGate gate = _gate();
        (CoinRow[] memory c, RouteRow[] memory r) = (coinRows(), routeRows());
        for (uint256 i; i < c.length; i++) {
            (IChainlinkFeed f,,,, uint40 activeAt, uint32 maxPrint) = gate.coins(Currency.wrap(c[i].token));
            require(address(f) == c[i].feed && maxPrint == c[i].maxPrint && activeAt != 0, string.concat(c[i].symbol, ": the coin"));
            console2.log("ok coin", c[i].symbol, activeAt);
        }
        for (uint256 i; i < r.length; i++) {
            (uint64 from, PoolKey[] memory hops) = gate.routeOf(Currency.wrap(r[i].tokenIn), Currency.wrap(r[i].tokenOut));
            require(from != 0 && hops.length == r[i].hops.length, string.concat(r[i].symbol, ": the route"));
            for (uint256 j; j < hops.length; j++) {
                require(PoolId.unwrap(hops[j].toId()) == PoolId.unwrap(r[i].hops[j].toId()), string.concat(r[i].symbol, ": a hop"));
            }
            console2.log("ok route", r[i].symbol, from);
        }
        console2.log("READ", c.length + r.length);
    }
}
