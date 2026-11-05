// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {console} from "forge-std/Script.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {BaseScript} from "./base/BaseScript.sol";
import {IChainlinkFeed} from "src/ChainlinkReferencePrice.sol";

/// @title Holdings
/// @notice Reads only: what the sender holds on this chain, native ETH and every token in feeds/<chainId>.json, valued
///         in dollars by the same Chainlink feeds the hook prices with, largest first. This is the order a deposit or a
///         payment should offer the person's tokens in: their top holding first.
/// @dev Nothing is sent. A token whose feed does not answer is listed last with no value. On Ethereum and Base, a
///      wallet's tokens outside the list come from Coinbase CDP's token-balances API (an app concern, not this script).
///      `forge script script/Holdings.s.sol --rpc-url <chain> --sig 'show(address)' <address>`
contract Holdings is BaseScript {
    struct Row {
        string symbol;
        address token;
        uint256 amount;
        uint8 decimals;
        uint256 usd; // 8 decimals
    }

    function run() external view {
        show(msg.sender);
    }

    function show(address who) public view {
        require(_listed(), string.concat("no token list for chain ", vm.toString(block.chainid)));
        string memory j = vm.readFile(_listPath());
        address ethUsd = vm.parseJsonAddress(j, ".ethUsd");
        uint256 n;
        while (vm.keyExistsJson(j, string.concat(".tokens[", vm.toString(n), "]"))) n++;

        Row[] memory rows = new Row[](n + 1);
        rows[0] = Row("ETH", address(0), who.balance, 18, 0);
        rows[0].usd = _value(who.balance, 18, ethUsd, false, ethUsd);
        for (uint256 i; i < n; i++) {
            string memory path = string.concat(".tokens[", vm.toString(i), "]");
            Row memory r;
            r.symbol = vm.parseJsonString(j, string.concat(path, ".symbol"));
            r.token = vm.parseJsonAddress(j, string.concat(path, ".token"));
            r.decimals = uint8(vm.parseJsonUint(j, string.concat(path, ".decimals")));
            r.amount = IERC20(r.token).balanceOf(who);
            r.usd = _value(
                r.amount,
                r.decimals,
                vm.parseJsonAddress(j, string.concat(path, ".feed")),
                vm.parseJsonBool(j, string.concat(path, ".inEth")),
                ethUsd
            );
            rows[i + 1] = r;
        }
        // Largest dollar value first (insertion sort: a chain's list is small).
        for (uint256 i = 1; i < rows.length; i++) {
            Row memory x = rows[i];
            uint256 k = i;
            while (k > 0 && rows[k - 1].usd < x.usd) {
                rows[k] = rows[k - 1];
                k--;
            }
            rows[k] = x;
        }
        console.log("chain", block.chainid, "holder", who);
        for (uint256 i; i < rows.length; i++) {
            if (rows[i].amount == 0) continue;
            console.log(
                string.concat(
                    "  ",
                    rows[i].symbol,
                    "  ",
                    vm.toString(rows[i].amount),
                    " raw (",
                    vm.toString(rows[i].decimals),
                    " decimals)  $",
                    _dollars(rows[i].usd)
                )
            );
        }
    }

    /// @dev amount in dollars with 8 decimals; 0 when the feed does not answer a positive price.
    function _value(uint256 amount, uint8 dec, address feed, bool inEth, address ethUsd)
        internal
        view
        returns (uint256)
    {
        uint256 p = _answer(feed);
        if (p == 0) return 0;
        uint256 fd = IChainlinkFeed(feed).decimals();
        uint256 v = amount * p * 1e8 / (10 ** dec) / (10 ** fd);
        if (inEth) {
            uint256 e = _answer(ethUsd);
            v = e == 0 ? 0 : v * e / (10 ** IChainlinkFeed(ethUsd).decimals());
        }
        return v;
    }

    function _answer(address feed) internal view returns (uint256) {
        if (feed == address(0) || feed.code.length == 0) return 0;
        try IChainlinkFeed(feed).latestRoundData() returns (uint80, int256 a, uint256, uint256, uint80) {
            return a > 0 ? uint256(a) : 0;
        } catch {
            return 0;
        }
    }

    function _dollars(uint256 usd8) internal pure returns (string memory) {
        uint256 cents = usd8 / 1e6;
        string memory c = vm.toString(cents % 100);
        return string.concat(vm.toString(cents / 100), ".", bytes(c).length == 1 ? string.concat("0", c) : c);
    }
}
