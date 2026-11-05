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
    /// @dev 00_DeployHook's price source is born with the list; this script is for one born before its list grew, or
    ///      deployed before price sources were born with one (Unichain Sepolia's). Only the owner can add, so on a
    ///      mainnet, where the Safe owns, this is a Safe transaction, not a keystore run.
    function run() external {
        ChainlinkReferencePrice price = ChainlinkReferencePrice(_load().price);
        require(address(price).code.length > 0, "no price source at that address");
        console.log("chain id        ", block.chainid);
        vm.startBroadcast();
        _registerTokens(price);
        vm.stopBroadcast();
    }
}
