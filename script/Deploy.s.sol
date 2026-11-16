// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Script, console2} from "forge-std/Script.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {Mandate} from "../src/Mandate.sol";
import {ISources} from "../src/interfaces/IReferencePrice.sol";
import {ChainlinkSource, IAggregator} from "../src/price/ChainlinkSource.sol";

/// Deploys the price source (unless one is given) and the hook at an address mined for the mask 0x28C8.
/// Every address comes from the environment; there is no key in this repository. Run it through
/// script/deploy.sh: `rehearse` simulates it against a fork and sends nothing.
///
///   POOL_MANAGER   the chain's Uniswap v4 PoolManager (from Uniswap's deployments page)
///   SOURCES        an existing approved-sources contract; leave unset to deploy a ChainlinkSource
///   SOURCE_OWNER   the account that may add coins to the new ChainlinkSource (a Safe)
///   SOURCE_WAIT    seconds before an added coin counts (testnet 600, mainnet 86400)
///   SEQUENCER      the chain's sequencer-uptime feed, or unset where Chainlink publishes none
contract Deploy is Script {
    uint160 constant MASK = 0x28C8;
    /// The deterministic CREATE2 deployer (Arachnid's proxy), present on most chains; the script checks it has code.
    address constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;

    function run() external returns (Mandate hook, address sources) {
        IPoolManager manager = IPoolManager(vm.envAddress("POOL_MANAGER"));
        require(address(manager).code.length != 0, "POOL_MANAGER has no code on this chain");
        require(CREATE2_DEPLOYER.code.length != 0, "no CREATE2 deployer on this chain");
        sources = vm.envOr("SOURCES", address(0));

        vm.startBroadcast();
        if (sources == address(0)) {
            sources = address(
                new ChainlinkSource(
                    vm.envAddress("SOURCE_OWNER"),
                    vm.envUint("SOURCE_WAIT"),
                    IAggregator(vm.envOr("SEQUENCER", address(0)))
                )
            );
        }
        bytes memory args = abi.encode(manager, ISources(sources));
        (address expected, bytes32 salt) = HookMiner.find(CREATE2_DEPLOYER, MASK, type(Mandate).creationCode, args);
        // the CREATE2 deployer is called directly (salt, then init code), so the address does not depend on
        // how forge routes a salted `new`; the rehearsal caught that it did not go through the deployer
        (bool ok,) = CREATE2_DEPLOYER.call(abi.encodePacked(salt, type(Mandate).creationCode, args));
        require(ok && expected.code.length != 0, "the hook's constructor refused the address");
        hook = Mandate(expected);
        vm.stopBroadcast();

        // the deploy refuses itself if the address is not the permissions
        require(address(hook) == expected, "hook is not at the mined address");
        require(uint160(address(hook)) & Hooks.ALL_HOOK_MASK == MASK, "address bits are not 0x28C8");
        require(address(hook.poolManager()) == address(manager), "wrong PoolManager");
        require(address(hook.sources()) == sources, "wrong sources");
        console2.log("chain", block.chainid);
        console2.log("sources", sources);
        console2.log("hook", address(hook));
        console2.logBytes32(salt);
    }
}
