// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {console} from "forge-std/Script.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {V4PoolManagerDeployer} from "hookmate/artifacts/V4PoolManager.sol";
import {V4RouterDeployer} from "hookmate/artifacts/V4Router.sol";
import {Permit2Deployer} from "hookmate/artifacts/Permit2.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {VolatilityStrategy} from "src/VolatilityStrategy.sol";
import {StrategyRegistry} from "src/StrategyRegistry.sol";
import {IReferencePrice} from "src/interfaces/IReferencePrice.sol";
import {ChainlinkReferencePrice, IChainlinkFeed} from "src/ChainlinkReferencePrice.sol";
import {BaseScript} from "./base/BaseScript.sol";

/// @title DeployHookScript
/// @notice Deploys Access0x1V4Hook at a mined address whose low 14 bits are exactly its permissions (0x2880), plus the
///         read helper, a volatility strategy, the Chainlink price source and the strategy registry, and records them
///         in deployments/<chainId>.json for the scripts that follow.
/// @dev The PoolManager and the swap router are the chain's official ones (config.toml). On a plain anvil node,
///      which has neither, this script deploys both from their official bytecode first, as Uniswap's v4-template does.
///      The price source is born pricing native ETH and the chain's checked list (feeds/<chainId>.json), with the
///      chain's sequencer uptime and ETH/USD feeds; the registry is born listing the strategy. Both belong to the
///      chain's `owner` in config.toml from the deploy itself (the Safe on a mainnet: no Safe transaction and no
///      48-hour wait before the first pool), or to the sender where none is set. Nothing is read from the environment.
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
        d.owner = _owner();
        d.price = address(_deployPrice(d.owner));

        hook = _deployHook(IPoolManager(d.poolManager), IReferencePrice(d.price));
        vm.startBroadcast();
        lens = new Access0x1V4Lens();
        strategy = new VolatilityStrategy(600, 2);
        address[] memory listed = new address[](1);
        listed[0] = address(strategy);
        d.registry = address(new StrategyRegistry(d.owner, listed));
        vm.stopBroadcast();

        d.hook = address(hook);
        d.lens = address(lens);
        d.strategy = address(strategy);
        _check(d);
        _save(d);

        console.log("chain id      ", block.chainid);
        console.log("PoolManager   ", d.poolManager);
        console.log("swap router   ", d.swapRouter);
        console.log("hook          ", d.hook);
        console.log("lens          ", d.lens);
        console.log("price         ", d.price);
        console.log("strategy      ", d.strategy);
        console.log("registry      ", d.registry);
        console.log("owner         ", d.owner);
        console.log("hook runtime  ", d.hook.code.length);
        console.log("record        ", _recordPath());
    }

    /// @dev The price source, born pricing native ETH and this chain's list, with the chain's sequencer and ETH/USD
    ///      feeds, and owned by `owner` from its first block.
    function _deployPrice(address owner) internal returns (ChainlinkReferencePrice price) {
        (Currency[] memory tokens, IChainlinkFeed[] memory feeds, bool[] memory inEth) = _bornList();
        vm.broadcast();
        price = new ChainlinkReferencePrice(
            owner, IChainlinkFeed(_fromList(".sequencer")), IChainlinkFeed(_fromList(".ethUsd")), tokens, feeds, inEth
        );
        console.log("tokens priced ", tokens.length);
    }

    /// @dev Mine and deploy the same bytes: the creation code (linked to the libraries forge deployed) and the
    ///      arguments. Salt then initcode to the CREATE2 deployer: the address HookMiner predicted, in a dry run, a
    ///      rehearsal and the live run alike. forge records this as a call, so deploy.sh verifies the hook by name.
    function _deployHook(IPoolManager manager, IReferencePrice ref) internal returns (Access0x1V4Hook hook) {
        bytes memory args = abi.encode(manager, ref);
        (address predicted, bytes32 salt) =
            HookMiner.find(CREATE2_DEPLOYER, FLAGS, type(Access0x1V4Hook).creationCode, args);
        vm.broadcast();
        (bool ok,) = CREATE2_DEPLOYER.call(abi.encodePacked(salt, type(Access0x1V4Hook).creationCode, args));
        require(ok, "CREATE2 deployment failed");
        hook = Access0x1V4Hook(payable(predicted));
        require(address(hook).code.length > 0, "the hook did not land at the mined address");
    }

    /// @dev Everything the record will claim, read back from the chain before it is written.
    function _check(Deployment memory d) internal view {
        Access0x1V4Hook hook = Access0x1V4Hook(payable(d.hook));
        require(uint160(d.hook) & Hooks.ALL_HOOK_MASK == FLAGS, "address does not carry the permissions");
        require(address(hook.poolManager()) == d.poolManager, "hook is bound to another PoolManager");
        require(address(hook.referencePrice()) == d.price, "hook reads another price source");
        ChainlinkReferencePrice price = ChainlinkReferencePrice(d.price);
        require(price.owner() == d.owner, "the price source belongs to someone else");
        (Currency[] memory tokens, IChainlinkFeed[] memory feeds,) = _bornList();
        for (uint256 i; i < tokens.length; i++) {
            (IChainlinkFeed have,,) = price.feeds(tokens[i]);
            require(address(have) == address(feeds[i]), "a token of the list is not priced by its feed");
        }
        StrategyRegistry registry = StrategyRegistry(d.registry);
        require(registry.safe() == d.owner, "the registry is held by someone else");
        require(registry.isListed(d.strategy), "the strategy is not listed");
    }
}
