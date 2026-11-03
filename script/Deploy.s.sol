// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {Script, console} from "forge-std/Script.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {AddressConstants} from "hookmate/constants/AddressConstants.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {VolatilityStrategy} from "src/VolatilityStrategy.sol";
import {IReferencePrice} from "src/interfaces/IReferencePrice.sol";
import {ChainlinkReferencePrice, IChainlinkFeed} from "src/ChainlinkReferencePrice.sol";

/// @title Deploy
/// @notice Deploys Access0x1V4Hook at a mined address whose low 14 bits are exactly its permissions (0x2880), plus the
///         read helper, a volatility strategy and the Chainlink price adapter. Forge deploys the two linked libraries first, so the hook's bytecode,
///         and therefore the mined address, already carries their addresses.
/// @dev The PoolManager is the chain's official one (hookmate's table), or POOL_MANAGER when set. The hook's only price
///      is Chainlink: REFERENCE_PRICE names an adapter already deployed; without it this script deploys a
///      ChainlinkReferencePrice owned by PRICE_OWNER (default: the sender), with the rollup's sequencer uptime feed and the
///      chain's ETH/USD feed taken from feeds/<chainId>.json (SEQUENCER_FEED and ETH_USD_FEED override them).
contract Deploy is Script {
    /// @dev The deterministic CREATE2 deployer present on every public chain and on anvil: salt (32 bytes) then initcode.
    address internal constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;

    uint160 internal constant FLAGS =
        Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_SWAP_FLAG;

    function run() external returns (Access0x1V4Hook hook, Access0x1V4Lens lens, VolatilityStrategy strategy) {
        IPoolManager manager =
            IPoolManager(vm.envOr("POOL_MANAGER", AddressConstants.getPoolManagerAddress(block.chainid)));
        require(address(manager).code.length > 0, "no PoolManager at that address on this chain");
        require(CREATE2_DEPLOYER.code.length > 0, "no CREATE2 deployer on this chain");
        IReferencePrice ref = IReferencePrice(vm.envOr("REFERENCE_PRICE", address(0)));
        if (address(ref) == address(0)) {
            vm.broadcast();
            ref = new ChainlinkReferencePrice(
                vm.envOr("PRICE_OWNER", msg.sender),
                IChainlinkFeed(vm.envOr("SEQUENCER_FEED", _fromList(".sequencer"))),
                IChainlinkFeed(vm.envOr("ETH_USD_FEED", _fromList(".ethUsd")))
            );
        }
        require(address(ref).code.length > 0, "no price adapter at REFERENCE_PRICE");

        // Mine and deploy the same bytes: the creation code (linked to the libraries forge deployed) and the arguments.
        bytes memory initcode = abi.encodePacked(type(Access0x1V4Hook).creationCode, abi.encode(manager, ref));
        (address predicted, bytes32 salt) =
            HookMiner.find(CREATE2_DEPLOYER, FLAGS, type(Access0x1V4Hook).creationCode, abi.encode(manager, ref));

        vm.startBroadcast();
        (bool ok,) = CREATE2_DEPLOYER.call(abi.encodePacked(salt, initcode));
        require(ok, "CREATE2 deployment failed");
        hook = Access0x1V4Hook(payable(predicted));
        lens = new Access0x1V4Lens();
        strategy = new VolatilityStrategy(600, 2);
        vm.stopBroadcast();

        require(address(hook).code.length > 0, "no hook at the mined address");
        require(uint160(address(hook)) & Hooks.ALL_HOOK_MASK == FLAGS, "address does not carry the permissions");

        console.log("chain id      ", block.chainid);
        console.log("PoolManager   ", address(manager));
        console.log("hook          ", address(hook));
        console.log("lens          ", address(lens));
        console.log("price         ", address(ref));
        console.log("strategy      ", address(strategy));
        console.log("hook runtime  ", address(hook).code.length);
    }

    /// @dev A feed from this chain's list in feeds/<chainId>.json, or the zero address when the list or the entry is
    ///      missing (a chain with no sequencer feed, or no ETH/USD feed).
    function _fromList(string memory key) internal view returns (address) {
        string memory path = string.concat(vm.projectRoot(), "/feeds/", vm.toString(block.chainid), ".json");
        if (!vm.exists(path)) return address(0);
        try vm.parseJsonAddress(vm.readFile(path), key) returns (address a) {
            return a;
        } catch {
            return address(0);
        }
    }
}
