// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {Script} from "forge-std/Script.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
import {AddressConstants} from "hookmate/constants/AddressConstants.sol";
import {IUniswapV4Router04} from "hookmate/interfaces/router/IUniswapV4Router04.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";

/// @notice hookmate's tables, behind an external call so a revert on an unknown chain can be caught. Created outside
///         any broadcast, so it exists only in the script's simulation and is never sent.
contract OfficialAddresses {
    /// @dev Robinhood Chain testnet (46630) is not in hookmate's table or on Uniswap's deployments page, yet it carries
    ///      the PoolManager runtime that page lists for Robinhood Chain mainnet (4663), at the same address: 24,009 bytes,
    ///      the same keccak (checked 2026-09-04 and 2026-11-04). Its owner is not Uniswap's usual testnet owner, so it is
    ///      used here as "the same bytecode", never called Uniswap's official deployment.
    function poolManager(uint256 chainId) external pure returns (address) {
        if (chainId == 46630) return 0x8366a39CC670B4001A1121B8F6A443A643e40951;
        return AddressConstants.getPoolManagerAddress(chainId);
    }

    function router(uint256 chainId) external pure returns (address) {
        return AddressConstants.getV4SwapRouterAddress(chainId);
    }
}

/// @title BaseScript
/// @notice What every numbered script shares, as in Uniswap's v4-template: where the deployment is recorded, the
///         chain's PoolManager and swap router, the pool's key, and how many shares a budget of tokens buys.
/// @dev Nothing is read from the environment. 00_DeployHook writes `deployments/<chainId>.json`, and every later
///      script reads it. A run against anvil (a plain node or a fork) writes `deployments/anvil-<chainId>.json`
///      instead, so a rehearsal can never overwrite or be mistaken for a real chain's record.
abstract contract BaseScript is Script {
    using PoolIdLibrary for PoolKey;

    /// @dev The pool every numbered script works on: 0.30%, spacing 60.
    uint24 internal constant FEE = 3000;
    int24 internal constant TICK_SPACING = 60;

    /// @notice What 00_DeployHook deployed, and the pair 01_OpenPoolAndDeposit opened.
    struct Deployment {
        address poolManager;
        address swapRouter;
        address hook;
        address lens;
        address price;
        address strategy;
        address token0;
        address token1;
    }

    /// @notice Whether the node is anvil (a local chain or a fork), asked of the node itself.
    function _isAnvil() internal returns (bool) {
        try vm.rpc("web3_clientVersion", "[]") returns (bytes memory r) {
            return vm.contains(abi.decode(r, (string)), "anvil");
        } catch {
            return false;
        }
    }

    function _recordPath() internal returns (string memory) {
        string memory name = string.concat(_isAnvil() ? "anvil-" : "", vm.toString(block.chainid), ".json");
        return string.concat(vm.projectRoot(), "/deployments/", name);
    }

    function _load() internal returns (Deployment memory d) {
        string memory path = _recordPath();
        require(vm.exists(path), string.concat("no deployment record at ", path, ": run 00_DeployHook first"));
        string memory j = vm.readFile(path);
        d.poolManager = vm.parseJsonAddress(j, ".poolManager");
        d.swapRouter = vm.parseJsonAddress(j, ".swapRouter");
        d.hook = vm.parseJsonAddress(j, ".hook");
        d.lens = vm.parseJsonAddress(j, ".lens");
        d.price = vm.parseJsonAddress(j, ".price");
        d.strategy = vm.parseJsonAddress(j, ".strategy");
        d.token0 = vm.parseJsonAddress(j, ".token0");
        d.token1 = vm.parseJsonAddress(j, ".token1");
    }

    /// @dev A dry run (no --broadcast) writes nothing: only what was really sent may become a chain's record.
    function _save(Deployment memory d) internal {
        if (!vm.isContext(VmSafe.ForgeContext.ScriptBroadcast) && !vm.isContext(VmSafe.ForgeContext.ScriptResume)) return;
        string memory k = "deployment";
        vm.serializeUint(k, "chainId", block.chainid);
        vm.serializeAddress(k, "poolManager", d.poolManager);
        vm.serializeAddress(k, "swapRouter", d.swapRouter);
        vm.serializeAddress(k, "hook", d.hook);
        vm.serializeAddress(k, "lens", d.lens);
        vm.serializeAddress(k, "price", d.price);
        vm.serializeAddress(k, "strategy", d.strategy);
        vm.serializeAddress(k, "token0", d.token0);
        string memory j = vm.serializeAddress(k, "token1", d.token1);
        vm.writeJson(j, _recordPath());
    }

    /// @notice The chain's official PoolManager (hookmate's table); 0 on a chain the table does not know.
    function _officialPoolManager() internal returns (address) {
        try new OfficialAddresses().poolManager(block.chainid) returns (address a) {
            return a;
        } catch {
            return address(0);
        }
    }

    /// @notice The chain's official v4 swap router (hookmate's table); 0 on a chain the table does not know.
    function _officialRouter() internal returns (address) {
        try new OfficialAddresses().router(block.chainid) returns (address a) {
            return a;
        } catch {
            return address(0);
        }
    }

    function _key(Deployment memory d) internal pure returns (PoolKey memory) {
        require(d.token0 != address(0), "no pool in the record: run 01_OpenPoolAndDeposit first");
        return PoolKey({
            currency0: Currency.wrap(d.token0),
            currency1: Currency.wrap(d.token1),
            fee: FEE,
            tickSpacing: TICK_SPACING,
            hooks: IHooks(d.hook)
        });
    }

    /// @notice What: the shares a budget of the two tokens buys now, a hundredth under, so the deposit's own rounding
    ///         never asks for more than the budget.
    /// @dev Why: a share is a unit of the range's liquidity (the first deposit sets the unit). The range and the price
    ///      are read from the lens; for a pool that already has holders, shares are liquidity scaled by supply.
    function _sharesFor(Deployment memory d, PoolKey memory key, uint256 amount0, uint256 amount1)
        internal
        view
        returns (uint256 shares)
    {
        Access0x1V4Hook hook = Access0x1V4Hook(payable(d.hook));
        Access0x1V4Lens lens = Access0x1V4Lens(d.lens);
        PoolId id = key.toId();
        Access0x1V4Hook.State memory s = lens.state(hook, id);
        (bool live, uint160 sqrtP,) = lens.price(hook, id);
        require(live, "no live Chainlink price for this pool");
        uint128 l = LiquidityAmounts.getLiquidityForAmounts(
            sqrtP, TickMath.getSqrtPriceAtTick(s.lower), TickMath.getSqrtPriceAtTick(s.upper), amount0, amount1
        );
        uint256 supply = hook.totalSupply(uint256(PoolId.unwrap(id)));
        uint256 total = lens.liquidity(hook, id);
        shares = supply == 0 || total == 0 ? l : uint256(l) * supply / total;
        shares = shares * 99 / 100;
    }

    function _approve(address token, address spender) internal {
        if (IERC20(token).allowance(msg.sender, spender) < type(uint128).max) {
            IERC20(token).approve(spender, type(uint256).max);
        }
    }

    function _router(Deployment memory d) internal pure returns (IUniswapV4Router04) {
        return IUniswapV4Router04(payable(d.swapRouter));
    }

    function _manager(Deployment memory d) internal pure returns (IPoolManager) {
        return IPoolManager(d.poolManager);
    }
}
