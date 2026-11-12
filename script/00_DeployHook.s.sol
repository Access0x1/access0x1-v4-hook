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
import {CuratorSplit} from "src/CuratorSplit.sol";
import {BaseScript} from "./base/BaseScript.sol";

/// @title DeployHookScript
/// @notice Deploys Access0x1V4Hook once, at one mined address whose low 14 bits are exactly its permissions (0x28C8:
///         beforeInitialize, beforeAddLiquidity, beforeSwap, afterSwap, beforeSwapReturnDelta). The mode is each pool's own,
///         chosen when the pool opens: routed (the fund and one-tick limit orders filled in afterSwap) or CoW (a swap may
///         also wait and is matched against swaps the other way). Because the returns-delta bit is set, Uniswap's own
///         routing sends swaps to the hook only once it is allowlisted, for pools of either mode. The hook shares one
///         Chainlink price source with one strategy registry, one read helper and one volatility strategy, and the
///         linked libraries forge deploys once. All of it is recorded in deployments/<chainId>.json for the scripts that
///         follow.
/// @dev The PoolManager and the swap router are the chain's official ones (config.toml). On a plain anvil node,
///      which has neither, this script deploys both from their official bytecode first, as Uniswap's v4-template does.
///      The price source is born pricing native ETH and the chain's checked list (feeds/<chainId>.json), with the
///      chain's sequencer uptime and ETH/USD feeds; the registry is born listing the strategy. Both belong to the
///      chain's `owner` in config.toml from the deploy itself (the Safe on a mainnet: no Safe transaction and no
///      48-hour wait before the first pool), or to the sender where none is set. Nothing is read from the environment.
///      On a chain whose config.toml names a `split_file` (Unichain mainnet), the run ends with one curator split, owned
///      by the chain's owner (the Safe) and paying the recipients of that private file: the curator of the hook's pools
///      (config.toml's `curator`). A pool's curator is fixed when it opens, so the split comes first and its address is
///      predicted: the sender's next nonce after the rest of the deploy, which `predict()` prints and the run refuses to
///      differ from (nothing is sent: forge simulates the whole run first).
contract DeployHookScript is BaseScript {
    /// @dev The deterministic CREATE2 deployer present on every public chain and on anvil: salt (32 bytes) then initcode.
    address internal constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;

    /// @dev The one address, 0x28C8: beforeInitialize, beforeAddLiquidity, beforeSwap, afterSwap (fills the routed pools'
    ///      one-tick limit orders) and the right to return a delta from beforeSwap (the CoW pools' matches).
    uint160 internal constant FLAGS = Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG
        | Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG | Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG;

    /// @dev Set by predict(): the run stops before the splits and prints where they will be.
    bool internal predicting;

    /// @notice A dry run only (never with --broadcast): the whole deploy as run() simulates it, then the address the
    ///         curator split will have, for config.toml's `curator`. It is the sender's next nonce after the rest of the
    ///         deploy, so it holds while the sender sends nothing else on this chain.
    function predict() external {
        predicting = true;
        _deploy();
    }

    function run() external returns (Access0x1V4Hook hook, Access0x1V4Lens lens, VolatilityStrategy strategy) {
        return _deploy();
    }

    function _deploy() internal returns (Access0x1V4Hook hook, Access0x1V4Lens lens, VolatilityStrategy strategy) {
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

        hook = _deployHook(IPoolManager(d.poolManager), IReferencePrice(d.price));
        vm.startBroadcast();
        lens = new Access0x1V4Lens();
        strategy = new VolatilityStrategy(_kit().strategyBase, _kit().strategyK);
        address[] memory listed = new address[](1);
        listed[0] = address(strategy);
        d.registry = address(new StrategyRegistry(d.owner, listed));
        vm.stopBroadcast();
        if (bytes(_splitFile()).length != 0) {
            if (predicting) {
                console.log("split         ", vm.computeCreateAddress(msg.sender, vm.getNonce(msg.sender)));
                console.log("first nonce   ", uint256(vm.getNonce(msg.sender)));
                return (hook, lens, strategy);
            }
            d.split = _deploySplit(hook, d.owner);
        }

        d.hook = address(hook);
        d.hook = d.hook;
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
        if (d.split != address(0)) {
            console.log("split         ", d.split);
        }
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

    /// @dev The curator split, owned by `owner` and paying the private file's recipients, at the address config.toml names
    ///      as `curator`; refused, before anything is sent, if it differs.
    function _deploySplit(Access0x1V4Hook hook, address owner) internal returns (address split) {
        require(owner.code.length != 0, "a curator split is owned by config.toml's owner, which must be a Safe");
        SplitEntry[] memory e = _readSplit(msg.sender);
        (address[] memory a, uint16[] memory b) = _splitArrays(e);
        uint64 n = vm.getNonce(msg.sender);
        address next = vm.computeCreateAddress(msg.sender, n);
        require(
            _chainCurator() == next,
            string.concat(
                "config.toml's curator is not the split this deploy creates (",
                vm.toString(next),
                ", sender nonce ",
                vm.toString(n),
                "): run predict, write it in config.toml, commit"
            )
        );
        for (uint256 i; i < e.length; i++) {
            console.log("split pays    ", e[i].account, e[i].bps, e[i].label);
        }
        vm.startBroadcast();
        split = address(new CuratorSplit(hook, owner, a, b));
        vm.stopBroadcast();
        require(split == next, "the split did not land at its predicted address");
    }

    /// @dev Mine and deploy the same bytes: the creation code (linked to the libraries forge deployed) and the
    ///      arguments. Salt then initcode to the CREATE2 deployer: the address HookMiner predicted, in a
    ///      dry run, a rehearsal and the live run alike. forge records this as a call, so deploy.sh verifies the hook by
    ///      name.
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
    function _check(Deployment memory d) internal {
        _checkHook(d, d.hook);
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
        if (d.split != address(0)) {
            _checkSplit(d.split, d.hook, d.owner);
        }
    }

    /// @dev One split: bound to its hook, owned by the owner, paying exactly the private file's recipients and shares.
    function _checkSplit(address where, address hook, address owner) internal {
        CuratorSplit s = CuratorSplit(where);
        require(address(s.hook()) == hook, "a split serves another hook");
        require(s.owner() == owner, "a split belongs to someone else");
        require(s.pendingOwner() == address(0), "a split has an ownership transfer pending");
        (address[] memory want, uint16[] memory wantBps) = _splitArrays(_readSplit(msg.sender));
        (address[] memory have, uint16[] memory haveBps) = s.split();
        require(have.length == want.length, "a split pays another number of recipients");
        for (uint256 i; i < want.length; i++) {
            require(have[i] == want[i] && haveBps[i] == wantBps[i], "a split pays other recipients than the file");
        }
    }

    /// @dev The hook: its address carries exactly the one mask, it declares the same, and it is bound to the chain's
    ///      PoolManager and the price source.
    function _checkHook(Deployment memory d, address where) internal view {
        Access0x1V4Hook hook = Access0x1V4Hook(payable(where));
        require(uint160(where) & Hooks.ALL_HOOK_MASK == FLAGS, "address does not carry the permissions");
        Hooks.Permissions memory p = hook.getHookPermissions();
        require(p.beforeSwapReturnDelta && p.afterSwap, "the hook declares other permissions");
        require(address(hook.poolManager()) == d.poolManager, "hook is bound to another PoolManager");
        require(address(hook.referencePrice()) == d.price, "hook reads another price source");
    }
}
