// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {console} from "forge-std/Script.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {V4PoolManagerDeployer} from "hookmate/artifacts/V4PoolManager.sol";
import {V4RouterDeployer} from "hookmate/artifacts/V4Router.sol";
import {Permit2Deployer} from "hookmate/artifacts/Permit2.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {VolatilityStrategy} from "src/VolatilityStrategy.sol";
import {IReferencePrice} from "src/interfaces/IReferencePrice.sol";
import {ChainlinkReferencePrice, IChainlinkFeed} from "src/ChainlinkReferencePrice.sol";
import {BaseScript} from "./base/BaseScript.sol";

/// @title DeployHookScript
/// @notice Deploys Access0x1V4Hook at a mined address whose low 14 bits are exactly its permissions (0x2880), plus the
///         read helper, a volatility strategy and the Chainlink price source, and records them in
///         deployments/<chainId>.json for the scripts that follow.
/// @dev The PoolManager and the swap router are the chain's official ones (config.toml). On a plain anvil node,
///      which has neither, this script deploys both from their official bytecode first, as Uniswap's v4-template does.
///      The price source takes the chain's sequencer uptime feed and ETH/USD feed from feeds/<chainId>.json; its
///      owner is the sender, and the same run registers native ETH and the chain's checked list of tokens with it.
///      Nothing is read from the environment: the PoolManager and router come from this chain's section of config.toml, the feeds from feeds/<chainId>.json, and the price source's owner is the sender.
contract DeployHookScript is BaseScript {
    /// @dev The deterministic CREATE2 deployer present on every public chain and on anvil: salt (32 bytes) then initcode.
    address internal constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;

    uint160 internal constant FLAGS =
        Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_SWAP_FLAG;

    function run() external returns (Access0x1V4Hook hook, Access0x1V4Lens lens, VolatilityStrategy strategy) {
        Deployment memory d;
        d.poolManager = _officialPoolManager();
        d.swapRouter = _officialRouter();
        if (d.poolManager == address(0) || d.poolManager.code.length == 0) {
            require(_isAnvil(), "no official PoolManager on this chain");
            // A plain anvil node: the official v4 bytecode from hookmate, owned by the sender.
            vm.startBroadcast();
            d.poolManager = V4PoolManagerDeployer.deploy(msg.sender);
            d.swapRouter = V4RouterDeployer.deploy(d.poolManager, Permit2Deployer.deploy());
            vm.stopBroadcast();
        }
        require(CREATE2_DEPLOYER.code.length > 0, "no CREATE2 deployer on this chain");

        vm.broadcast();
        IReferencePrice ref = new ChainlinkReferencePrice(
            msg.sender, IChainlinkFeed(_fromList(".sequencer")), IChainlinkFeed(_fromList(".ethUsd"))
        );

        // Mine and deploy the same bytes: the creation code (linked to the libraries forge deployed) and the arguments.
        IPoolManager manager = IPoolManager(d.poolManager);
        bytes memory args = abi.encode(manager, ref);
        bytes memory initcode = abi.encodePacked(type(Access0x1V4Hook).creationCode, args);
        (address predicted, bytes32 salt) =
            HookMiner.find(CREATE2_DEPLOYER, FLAGS, type(Access0x1V4Hook).creationCode, args);

        vm.startBroadcast();
        // Salt then initcode to the CREATE2 deployer: the address HookMiner predicted, in a dry run, a rehearsal and the
        // live run alike. forge records this as a call, so deploy.sh verifies the hook by name after the send.
        (bool ok,) = CREATE2_DEPLOYER.call(abi.encodePacked(salt, initcode));
        require(ok, "CREATE2 deployment failed");
        hook = Access0x1V4Hook(payable(predicted));
        require(address(hook).code.length > 0, "the hook did not land at the mined address");
        lens = new Access0x1V4Lens();
        strategy = new VolatilityStrategy(600, 2);
        // The chain's tokens, native ETH first, in the same run: a pool can open straight after the deploy.
        _registerTokens(ChainlinkReferencePrice(address(ref)));
        vm.stopBroadcast();

        require(address(hook).code.length > 0, "no hook at the mined address");
        require(uint160(address(hook)) & Hooks.ALL_HOOK_MASK == FLAGS, "address does not carry the permissions");
        require(address(hook.poolManager()) == d.poolManager, "hook is bound to another PoolManager");

        d.hook = address(hook);
        d.lens = address(lens);
        d.price = address(ref);
        d.strategy = address(strategy);
        _save(d);

        console.log("chain id      ", block.chainid);
        console.log("PoolManager   ", d.poolManager);
        console.log("swap router   ", d.swapRouter);
        console.log("hook          ", d.hook);
        console.log("lens          ", d.lens);
        console.log("price         ", d.price);
        console.log("strategy      ", d.strategy);
        console.log("hook runtime  ", address(hook).code.length);
        console.log("record        ", _recordPath());
    }
}
