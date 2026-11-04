// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {console} from "forge-std/Script.sol";
import {BaseScript} from "./base/BaseScript.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {ChainlinkReferencePrice, IChainlinkFeed} from "src/ChainlinkReferencePrice.sol";

/// @title AddTokens
/// @notice Adds every token in this chain's list, feeds/<chainId>.json, to a ChainlinkReferencePrice, in batches. Run it
///         as the price source's owner. After it, every pair of listed tokens has a price.
/// @dev Refuses a list made for another chain, and a price source whose ETH/USD feed is not the list's when any token
///      is priced in ETH. A token already added with the same feed is skipped, so a stopped run can simply be run
///      again; a token already added with a different feed stops the run before anything is sent, because a token's
///      feed can never be changed. The price source is the one in the deployment record.
contract AddTokens is BaseScript {
    /// @dev Tokens per transaction; each one costs two external reads and a storage write.
    uint256 internal constant BATCH = 25;

    function run() external {
        ChainlinkReferencePrice price = ChainlinkReferencePrice(_load().price);
        require(address(price).code.length > 0, "no price source at that address");
        string memory json =
            vm.readFile(string.concat(vm.projectRoot(), "/feeds/", vm.toString(block.chainid), ".json"));
        require(vm.parseJsonUint(json, ".chainId") == block.chainid, "the list is for another chain");

        (address[] memory tokens, address[] memory feeds, bool[] memory inEth) = _list(json);
        bool anyInEth;
        for (uint256 i; i < inEth.length; i++) {
            anyInEth = anyInEth || inEth[i];
        }
        if (anyInEth) {
            require(
                address(price.ethUsd()) == vm.parseJsonAddress(json, ".ethUsd"),
                "the price source's ETH/USD feed is not the list's"
            );
        }

        // What is left to add; a token already there must have the list's feed.
        uint256 n;
        bool[] memory todo = new bool[](tokens.length);
        for (uint256 i; i < tokens.length; i++) {
            (IChainlinkFeed have,,) = price.feeds(Currency.wrap(tokens[i]));
            if (address(have) == address(0)) {
                todo[i] = true;
                n++;
            } else {
                require(address(have) == feeds[i], string.concat("added with another feed: ", vm.toString(tokens[i])));
            }
        }
        console.log("chain id        ", block.chainid);
        console.log("listed          ", tokens.length);
        console.log("already added   ", tokens.length - n);
        console.log("to add          ", n);

        uint256 k;
        while (k < tokens.length) {
            uint256 m;
            Currency[] memory t = new Currency[](BATCH);
            IChainlinkFeed[] memory f = new IChainlinkFeed[](BATCH);
            bool[] memory e = new bool[](BATCH);
            for (; k < tokens.length && m < BATCH; k++) {
                if (!todo[k]) continue;
                (t[m], f[m], e[m]) = (Currency.wrap(tokens[k]), IChainlinkFeed(feeds[k]), inEth[k]);
                m++;
            }
            if (m == 0) break;
            assembly ("memory-safe") {
                mstore(t, m)
                mstore(f, m)
                mstore(e, m)
            }
            vm.broadcast();
            price.addTokens(t, f, e);
        }
    }

    /// @dev The list's tokens, their feeds and routes (empty arrays when the chain has no priced token).
    function _list(string memory json) internal pure returns (address[] memory t, address[] memory f, bool[] memory e) {
        t = vm.parseJsonAddressArray(json, ".register.tokens");
        f = vm.parseJsonAddressArray(json, ".register.feeds");
        e = vm.parseJsonBoolArray(json, ".register.inEth");
        require(f.length == t.length && e.length == t.length, "the list is malformed");
    }
}
