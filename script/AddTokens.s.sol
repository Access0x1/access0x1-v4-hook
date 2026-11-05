// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {console} from "forge-std/Script.sol";
import {BaseScript} from "./base/BaseScript.sol";
import {ChainlinkReferencePrice} from "src/ChainlinkReferencePrice.sol";

/// @title AddTokens
/// @notice Adds native ETH (by the chain's ETH/USD feed) and every token in this chain's list, feeds/<chainId>.json, to a
///         ChainlinkReferencePrice, in batches. Run it
///         as the price source's owner. After it, every pair of listed tokens has a price.
/// @dev Refuses a list made for another chain, and a price source whose ETH/USD feed is not the list's when any token
///      is priced in ETH. A token already added with the same feed is skipped, so a stopped run can simply be run
///      again; a token already added with a different feed stops the run before anything is sent, because a token's
///      feed can never be changed. The price source is the one in the deployment record.
contract AddTokens is BaseScript {
    /// @dev 00_DeployHook already does this in the deploy run; this script is for a price source deployed before it
    ///      did, or a list that grew since.
    function run() external {
        ChainlinkReferencePrice price = ChainlinkReferencePrice(_load().price);
        require(address(price).code.length > 0, "no price source at that address");
        console.log("chain id        ", block.chainid);
        vm.startBroadcast();
        _registerTokens(price);
        vm.stopBroadcast();
    }
}
