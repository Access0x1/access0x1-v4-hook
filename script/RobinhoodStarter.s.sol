// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {console2} from "forge-std/Script.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {Mandate} from "../src/Mandate.sol";
import {StockGate} from "../src/helpers/StockGate.sol";
import {StockStarter} from "../src/helpers/StockStarter.sol";
import {OneAddress} from "./utils/OneAddress.sol";
import {PotLists} from "./utils/PotLists.sol";

/// @notice StockStarter on Robinhood Chain (4663): ONE CREATE3 through CreateX at the type's one address (salt "StockStarter"),
///         naming the live hook, gate and USDG of deployments/4663.mandate.json and the kit's swap-fee share (the split file's
///         wallets, nine tenths of their weights, and the pot last, as every kit pool: script/utils/PotLists.sol). After it, any
///         holder of a stock the gate lists starts that stock's Mandate pool with the stock alone (src/helpers/StockStarter.sol).
///   deploy()   SENDS the one creation from the deployer (CreateX sees it as the sender), then reads every immutable back
///   expect()   sends nothing: the one address it lands at, and that nothing is there yet
/// Run only through script/robinhood.sh (check starter / live starter). SPLIT_TO, SPLIT_BPS, SHARE_BPS come from the private
/// split file (split_env), never from this repository.
contract RobinhoodStarter is OneAddress {
    address internal constant USDG = 0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168;

    function _args() internal view returns (bytes memory args, Mandate hook, StockGate gate, uint16 share) {
        require(block.chainid == 4663, "not Robinhood Chain");
        string memory rec = vm.readFile(string.concat(vm.projectRoot(), "/deployments/4663.mandate.json"));
        hook = Mandate(vm.parseJsonAddress(rec, ".hook"));
        gate = StockGate(vm.parseJsonAddress(rec, ".gate"));
        require(address(hook) == HOOK, "the record's hook is not the one address");
        require(gate.isApproved(address(gate)), "the gate is not its own approved source");
        (address[] memory to, uint16[] memory bps) =
            PotLists.build(vm.envAddress("SPLIT_TO", ","), vm.envUint("SPLIT_BPS", ","), vm.parseJsonAddress(rec, ".pot"));
        uint256 s = vm.envUint("SHARE_BPS");
        require(s != 0 && s <= 3000, "SHARE_BPS: 1 to 3,000");
        share = uint16(s);
        args = abi.encode(hook, gate, Currency.wrap(USDG), share, to, bps);
    }

    function expect() external view {
        _args();
        address at = addressOf("StockStarter");
        require(at.code.length == 0, "StockStarter is deployed already");
        console2.log("STARTER", at);
    }

    /// @return starter_ where it landed
    /// @return manifest_ "StockStarter:address:args;" for the verification step (script/utils/explorer_verify.py reads it)
    function deploy() external returns (address starter_, string memory manifest_) {
        require(msg.sender == DEPLOYER, "the sender is not the deployer every one address belongs to");
        (bytes memory args, Mandate hook, StockGate gate, uint16 share) = _args();
        vm.startBroadcast(DEPLOYER);
        StockStarter starter = StockStarter(_deployOne("StockStarter", type(StockStarter).creationCode, args));
        vm.stopBroadcast();
        require(address(starter.hook()) == address(hook), "hook");
        require(address(starter.gate()) == address(gate), "gate");
        require(Currency.unwrap(starter.usdg()) == USDG, "USDG");
        require(starter.shareBps() == share, "share");
        (address[] memory to,) = starter.lists();
        require(to.length >= 2, "lists");
        (starter_, manifest_) = (address(starter), manifest);
    }
}
