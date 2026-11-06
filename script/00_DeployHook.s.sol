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
/// @notice Deploys Access0x1V4Hook twice, once in each mode, each at a mined address whose low 14 bits are exactly its
///         permissions: routed (0x28C0), the fund and one-tick limit orders filled in afterSwap, which any router
///         reaches; and CoW (0x2888), where a swap may also wait and is matched against swaps the other way
///         (beforeSwapReturnDelta, so on Uniswap's own routing only once allowlisted). Both share one Chainlink price source, one strategy registry, one read helper and one
///         volatility strategy, and the three linked libraries forge deploys once. All of it is recorded in
///         deployments/<chainId>.json for the scripts that follow.
/// @dev The PoolManager and the swap router are the chain's official ones (config.toml). On a plain anvil node,
///      which has neither, this script deploys both from their official bytecode first, as Uniswap's v4-template does.
///      The price source is born pricing native ETH and the chain's checked list (feeds/<chainId>.json), with the
///      chain's sequencer uptime and ETH/USD feeds; the registry is born listing the strategy. Both belong to the
///      chain's `owner` in config.toml from the deploy itself (the Safe on a mainnet: no Safe transaction and no
///      48-hour wait before the first pool), or to the sender where none is set. Nothing is read from the environment.
contract DeployHookScript is BaseScript {
    /// @dev The deterministic CREATE2 deployer present on every public chain and on anvil: salt (32 bytes) then initcode.
    address internal constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;

    /// @dev What both modes declare, 0x2880: beforeInitialize, beforeAddLiquidity, beforeSwap.
    uint160 internal constant SHARED =
        Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_SWAP_FLAG;
    /// @dev The routed mode, 0x28C0: the shared permissions and afterSwap, which fills the one-tick limit orders.
    uint160 internal constant FLAGS = SHARED | Hooks.AFTER_SWAP_FLAG;
    /// @dev The CoW mode, 0x2888: the shared permissions and the one that lets beforeSwap return a delta.
    uint160 internal constant COW_FLAGS = SHARED | Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG;

    function run()
        external
        returns (Access0x1V4Hook hook, Access0x1V4Hook cowHook, Access0x1V4Lens lens, VolatilityStrategy strategy)
    {
        _readKit();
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

        hook = _deployHook(IPoolManager(d.poolManager), IReferencePrice(d.price), false);
        cowHook = _deployHook(IPoolManager(d.poolManager), IReferencePrice(d.price), true);
        vm.startBroadcast();
        lens = new Access0x1V4Lens();
        strategy = new VolatilityStrategy(_kit().strategyBase, _kit().strategyK);
        address[] memory listed = new address[](1);
        listed[0] = address(strategy);
        d.registry = address(new StrategyRegistry(d.owner, listed));
        vm.stopBroadcast();

        d.hook = address(hook);
        d.cowHook = address(cowHook);
        d.poolHook = d.hook;
        d.lens = address(lens);
        d.strategy = address(strategy);
        _check(d);
        _save(d);

        console.log("chain id      ", block.chainid);
        console.log("PoolManager   ", d.poolManager);
        console.log("swap router   ", d.swapRouter);
        console.log("hook (routed) ", d.hook);
        console.log("hook (CoW)    ", d.cowHook);
        console.log("lens          ", d.lens);
        console.log("price         ", d.price);
        console.log("strategy      ", d.strategy);
        console.log("registry      ", d.registry);
        console.log("owner         ", d.owner);
        console.log("hook runtime  ", d.hook.code.length);
        console.log("CoW runtime   ", d.cowHook.code.length);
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
    ///      arguments, the mode last. Salt then initcode to the CREATE2 deployer: the address HookMiner predicted, in a
    ///      dry run, a rehearsal and the live run alike. forge records this as a call, so deploy.sh verifies the hooks by
    ///      name. The two modes differ in their arguments, so each has its own salt and address.
    function _deployHook(IPoolManager manager, IReferencePrice ref, bool cow) internal returns (Access0x1V4Hook hook) {
        bytes memory args = abi.encode(manager, ref, cow);
        (address predicted, bytes32 salt) =
            HookMiner.find(CREATE2_DEPLOYER, cow ? COW_FLAGS : FLAGS, type(Access0x1V4Hook).creationCode, args);
        vm.broadcast();
        (bool ok,) = CREATE2_DEPLOYER.call(abi.encodePacked(salt, type(Access0x1V4Hook).creationCode, args));
        require(ok, "CREATE2 deployment failed");
        hook = Access0x1V4Hook(payable(predicted));
        require(address(hook).code.length > 0, "the hook did not land at the mined address");
    }

    /// @dev Everything the record will claim, read back from the chain before it is written.
    function _check(Deployment memory d) internal view {
        _checkHook(d, d.hook, false);
        _checkHook(d, d.cowHook, true);
        require(d.hook != d.cowHook, "the two modes are one address");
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

    /// @dev One hook: its address carries exactly its mode's permissions, it declares the same, and it is bound to the
    ///      chain's PoolManager and the shared price source.
    function _checkHook(Deployment memory d, address where, bool cow) internal view {
        Access0x1V4Hook hook = Access0x1V4Hook(payable(where));
        uint160 want = cow ? COW_FLAGS : FLAGS;
        require(uint160(where) & Hooks.ALL_HOOK_MASK == want, "address does not carry the permissions");
        Hooks.Permissions memory p = hook.getHookPermissions();
        require(p.beforeSwapReturnDelta == cow && p.afterSwap == !cow, "the hook declares the other mode");
        require(address(hook.poolManager()) == d.poolManager, "hook is bound to another PoolManager");
        require(address(hook.referencePrice()) == d.price, "hook reads another price source");
    }
}
