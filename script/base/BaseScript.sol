// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Script, console} from "forge-std/Script.sol";
import {Config} from "forge-std/Config.sol";
import {StdConfig} from "forge-std/StdConfig.sol";
import {LibVariable, Variable} from "forge-std/LibVariable.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
import {IUniswapV4Router04} from "hookmate/interfaces/router/IUniswapV4Router04.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {ChainlinkReferencePrice, IChainlinkFeed} from "src/ChainlinkReferencePrice.sol";

/// @title BaseScript
/// @notice What every numbered script shares, as in Uniswap's v4-template: where the deployment is recorded, the
///         chain's PoolManager and swap router, the pool's key, and how many shares a budget of tokens buys.
/// @dev The chain decides: the node's chain id picks its section of config.toml (forge-std's Config: v4 addresses,
///      Permit2, the default pair) and its list in feeds/<chainId>.json (tokens and Chainlink feeds). Native ETH is
///      the zero address, priced by the chain's ETH/USD feed; it is never wrapped. Nothing is read from the environment. 00_DeployHook writes `deployments/<chainId>.json`, and every later
///      script reads it. A run against anvil (a plain node or a fork) writes `deployments/anvil-<chainId>.json`
///      instead, so a rehearsal can never overwrite or be mistaken for a real chain's record.
abstract contract BaseScript is Script, Config {
    using PoolIdLibrary for PoolKey;
    using LibVariable for Variable;

    /// @dev The pool every numbered script works on: 0.30%, spacing 60.
    uint24 internal constant FEE = 3000;
    int24 internal constant TICK_SPACING = 60;

    /// @dev Native ETH kept back for gas when a script spends "a part of the sender's ETH".
    uint256 internal constant GAS_RESERVE = 0.002 ether;

    /// @dev Tokens per addTokens transaction; each one costs two external reads and a storage write.
    uint256 internal constant BATCH = 25;

    /// @notice What 00_DeployHook deployed (both modes of the hook), and the pair 01_OpenPoolAndDeposit opened and on
    ///         which of the two.
    struct Deployment {
        address poolManager;
        address swapRouter;
        address hook;
        address lens;
        address price;
        address strategy;
        address token0;
        address token1;
        address registry; // the strategy registry (0 in a record written before registries were deployed)
        address owner; // who owns the price source and holds the registry
        address cowHook; // the hook in CoW mode, 0x2888 (0 in a record written before CoW mode); `hook` is the routed one
        address poolHook; // the hook the recorded pair was opened on (01 sets it): `hook` in a record written before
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
        // A record written before registries were deployed (the 1301 deploy of 2026-11-05) has neither key.
        if (vm.keyExistsJson(j, ".registry")) d.registry = vm.parseJsonAddress(j, ".registry");
        if (vm.keyExistsJson(j, ".owner")) d.owner = vm.parseJsonAddress(j, ".owner");
        // A record written before CoW mode has one hook, the routed one, and its pair was opened on it.
        if (vm.keyExistsJson(j, ".cowHook")) d.cowHook = vm.parseJsonAddress(j, ".cowHook");
        d.poolHook = vm.keyExistsJson(j, ".poolHook") ? vm.parseJsonAddress(j, ".poolHook") : d.hook;
    }

    /// @dev A dry run (no --broadcast) writes nothing: only what was really sent may become a chain's record.
    function _save(Deployment memory d) internal {
        if (!vm.isContext(VmSafe.ForgeContext.ScriptBroadcast) && !vm.isContext(VmSafe.ForgeContext.ScriptResume)) {
            return;
        }
        string memory k = "deployment";
        vm.serializeUint(k, "chainId", block.chainid);
        vm.serializeAddress(k, "poolManager", d.poolManager);
        vm.serializeAddress(k, "swapRouter", d.swapRouter);
        vm.serializeAddress(k, "hook", d.hook);
        vm.serializeAddress(k, "lens", d.lens);
        vm.serializeAddress(k, "price", d.price);
        vm.serializeAddress(k, "strategy", d.strategy);
        vm.serializeAddress(k, "token0", d.token0);
        vm.serializeAddress(k, "registry", d.registry);
        vm.serializeAddress(k, "owner", d.owner);
        vm.serializeAddress(k, "cowHook", d.cowHook);
        vm.serializeAddress(k, "poolHook", d.poolHook);
        string memory j = vm.serializeAddress(k, "token1", d.token1);
        vm.writeJson(j, _recordPath());
    }

    // ── the chain ────────────────────────────────────────────────────────────────────────────

    /// @dev config.toml, loaded once. Call it before any broadcast: loading deploys the reader in the simulation only.
    function _chain() internal returns (StdConfig) {
        if (address(config) == address(0)) _loadConfig(string.concat(vm.projectRoot(), "/config.toml"), false);
        return config;
    }

    /// @notice An address from this chain's section of config.toml; 0 when the chain or the key is not there.
    function _chainAddress(string memory key) internal returns (address) {
        StdConfig c = _chain();
        return c.exists(key) ? c.get(key).toAddress() : address(0);
    }

    /// @notice The chain's official PoolManager (config.toml); 0 on a chain the file does not list, such as plain anvil.
    function _officialPoolManager() internal returns (address) {
        return _chainAddress("pool_manager");
    }

    /// @notice The chain's official v4 swap router (config.toml); 0 where none is known.
    function _officialRouter() internal returns (address) {
        return _chainAddress("swap_router");
    }

    /// @notice Who owns the price source and holds the registry: this chain's `owner` in config.toml (a Safe on a
    ///         mainnet), or the sender where none is set.
    function _owner() internal returns (address o) {
        o = _chainAddress("owner");
        if (o == address(0)) o = msg.sender;
    }

    /// @notice The two symbols of the pool the numbered scripts open on this chain ("ETH" is native ether).
    function _pairSymbols() internal returns (string memory, string memory) {
        StdConfig c = _chain();
        require(c.exists("pair"), string.concat("config.toml names no pair for chain ", vm.toString(block.chainid)));
        string[] memory p = c.get("pair").toStringArray();
        require(p.length == 2, "config.toml: pair must name two tokens");
        return (p[0], p[1]);
    }

    // ── the chain's token list ───────────────────────────────────────────────────────────────

    function _listPath() internal view returns (string memory) {
        return string.concat(vm.projectRoot(), "/feeds/", vm.toString(block.chainid), ".json");
    }

    function _listed() internal view returns (bool) {
        return vm.exists(_listPath());
    }

    /// @dev A feed from this chain's list, or the zero address when the list or the entry is missing (a chain with no
    ///      sequencer feed, or no ETH/USD feed).
    function _fromList(string memory key) internal view returns (address) {
        if (!_listed()) return address(0);
        try vm.parseJsonAddress(vm.readFile(_listPath()), key) returns (address a) {
            return a;
        } catch {
            return address(0);
        }
    }

    /// @notice Everything the price source should know on this chain: native ETH first (by the ETH/USD feed, when the
    ///         chain has one), then every checked token of the list.
    function _registerList() internal view returns (address[] memory t, address[] memory f, bool[] memory e) {
        if (!_listed()) return (t, f, e);
        string memory json = vm.readFile(_listPath());
        require(vm.parseJsonUint(json, ".chainId") == block.chainid, "the list is for another chain");
        address[] memory lt = vm.parseJsonAddressArray(json, ".register.tokens");
        address[] memory lf = vm.parseJsonAddressArray(json, ".register.feeds");
        bool[] memory le = vm.parseJsonBoolArray(json, ".register.inEth");
        require(lf.length == lt.length && le.length == lt.length, "the list is malformed");
        address ethUsd = _fromList(".ethUsd");
        uint256 extra = ethUsd == address(0) ? 0 : 1;
        t = new address[](lt.length + extra);
        f = new address[](lt.length + extra);
        e = new bool[](lt.length + extra);
        if (extra == 1) (t[0], f[0]) = (address(0), ethUsd);
        for (uint256 i; i < lt.length; i++) {
            (t[i + extra], f[i + extra], e[i + extra]) = (lt[i], lf[i], le[i]);
        }
    }

    /// @notice This chain's list as the price source's constructor takes it: it is born pricing every token on it.
    function _bornList()
        internal
        view
        returns (Currency[] memory tokens, IChainlinkFeed[] memory feeds, bool[] memory inEth)
    {
        (address[] memory t, address[] memory f, bool[] memory e) = _registerList();
        tokens = new Currency[](t.length);
        feeds = new IChainlinkFeed[](t.length);
        for (uint256 i; i < t.length; i++) {
            (tokens[i], feeds[i]) = (Currency.wrap(t[i]), IChainlinkFeed(f[i]));
        }
        inEth = e;
    }

    /// @notice What: registers this chain's tokens (native ETH included) with the price source, in batches; a token
    ///         already there with the same feed is skipped, one with another feed stops the run before anything is sent.
    /// @dev Run as the price source's owner, inside the caller's broadcast. Returns how many were added. A price source
    ///      owned by a Safe is refused before anything is sent: the Safe adds tokens by a Safe transaction of its own.
    function _registerTokens(ChainlinkReferencePrice price) internal returns (uint256 n) {
        require(
            price.owner() == msg.sender, "the sender does not own the price source (a Safe adds by a Safe transaction)"
        );
        (address[] memory tokens, address[] memory feeds, bool[] memory inEth) = _registerList();
        bool[] memory todo = new bool[](tokens.length);
        for (uint256 i; i < tokens.length; i++) {
            if (inEth[i]) {
                require(address(price.ethUsd()) == _fromList(".ethUsd"), "price source's ETH/USD is not the list's");
            }
            (IChainlinkFeed have,,) = price.feeds(Currency.wrap(tokens[i]));
            if (address(have) == address(0)) {
                todo[i] = true;
                n++;
            } else {
                require(address(have) == feeds[i], string.concat("added with another feed: ", vm.toString(tokens[i])));
            }
        }
        console.log("tokens listed   ", tokens.length);
        console.log("to add          ", n);
        uint256 k;
        while (k < tokens.length) {
            uint256 m;
            Currency[] memory t = new Currency[](BATCH);
            IChainlinkFeed[] memory f = new IChainlinkFeed[](BATCH);
            bool[] memory e = new bool[](BATCH);
            for (; k < tokens.length && m < BATCH; k++) {
                if (!todo[k]) continue;
                (t[m], f[m], e[m]) = (Currency.wrap(tokens[k]), IChainlinkFeed(feeds[k]), inEth[k]);
                m++;
            }
            if (m == 0) break;
            assembly ("memory-safe") {
                mstore(t, m)
                mstore(f, m)
                mstore(e, m)
            }
            price.addTokens(t, f, e);
        }
    }

    // ── the kit's pool: its rules, its bounds, its pair ──────────────────────────────────────

    /// @notice The rules every pool of this kit opens with, for `curator` (the sender on a testnet, the Safe that
    ///         config.toml names as `curator` on a mainnet): a range move of at least 60 ticks, 10% of the gain above
    ///         the high-water mark vesting over 7 days, and a capacity that does not bind.
    function _kitRules(address curator) internal pure returns (Access0x1V4Hook.Rules memory r) {
        r.curator = curator;
        r.minMove = 60;
        r.feeBps = 1000; // 10% of gains above the high-water mark
        r.vestPeriod = 7 days;
        r.capStart = type(uint128).max / 4;
        r.capMax = type(uint128).max / 2;
    }

    /// @notice Where the range may go: each side 600 to 6000 ticks wide, at most 300 off centre, on the deploy's
    ///         strategy. The registry is the deploy's (none in a record from before registries): if its owner ever
    ///         removes the strategy, the pool goes close-only, with withdraw and migrate open.
    function _kitBounds(Deployment memory d, uint32 maxAge) internal pure returns (Access0x1Compass.Bounds memory b) {
        b.strategy = d.strategy;
        b.registry = d.registry;
        b.wMin = 600;
        b.wMax = 6000;
        b.oMax = 300;
        b.maxAge = maxAge;
    }

    /// @notice The pool's curator on this chain: config.toml's `curator` (the Safe, on a mainnet), or none (0), when
    ///         the sender of 01 opens and curates the pool itself (the testnets).
    function _chainCurator() internal returns (address) {
        return _chainAddress("curator");
    }

    /// @dev Two listed tokens, sorted, and a maxAge an hour above the slower feed's heartbeat.
    function _listedPair(string memory symbolA, string memory symbolB)
        internal
        view
        returns (address t0, address t1, uint32 maxAge)
    {
        string memory j = vm.readFile(_listPath());
        (address a, uint256 ha) = _find(j, symbolA);
        (address b, uint256 hb) = _find(j, symbolB);
        (t0, t1) = a < b ? (a, b) : (b, a);
        maxAge = uint32((ha > hb ? ha : hb) + 1 hours);
    }

    /// @dev "ETH" is native ether (the zero address), timed by the chain's ETH/USD feed; any other symbol is a listed
    ///      token. Walked by index: forge's JSON readers refuse a `[*]` path that matches more than one value.
    function _find(string memory j, string memory symbol) internal view returns (address token, uint256 heartbeat) {
        bool native = keccak256(bytes(symbol)) == keccak256("ETH");
        address ethUsd = native ? vm.parseJsonAddress(j, ".ethUsd") : address(0);
        for (uint256 i;; i++) {
            string memory path = string.concat(".tokens[", vm.toString(i), "]");
            if (!vm.keyExistsJson(j, path)) break;
            bool hit = native
                ? vm.parseJsonAddress(j, string.concat(path, ".feed")) == ethUsd
                : keccak256(bytes(vm.parseJsonString(j, string.concat(path, ".symbol")))) == keccak256(bytes(symbol));
            if (hit) {
                token = native ? address(0) : vm.parseJsonAddress(j, string.concat(path, ".token"));
                return (token, vm.parseJsonUint(j, string.concat(path, ".heartbeat")));
            }
        }
        revert(string.concat(symbol, " is not in this chain's list"));
    }

    /// @dev Centred on the price's tick floored to the grid, each side 600 or 1200 ticks: the width the range does not
    ///      have now, so every rebalance really moves it.
    function _nextRange(int24 centre, int24 spacing, int24 lo, int24 hi) internal pure returns (int24, int24) {
        int24 c = centre >= 0 ? (centre / spacing) * spacing : ((centre - spacing + 1) / spacing) * spacing;
        int24 half = (hi - lo) / 2 == 600 ? int24(1200) : int24(600);
        return (c - half, c + half);
    }

    // ── tokens, native ETH included ──────────────────────────────────────────────────────────

    /// @notice What the sender can spend of a token; for native ETH, its balance less GAS_RESERVE.
    function _spendable(address token, address who) internal view returns (uint256) {
        if (token == address(0)) return who.balance > GAS_RESERVE ? who.balance - GAS_RESERVE : 0;
        return IERC20(token).balanceOf(who);
    }

    function _key(Deployment memory d) internal pure returns (PoolKey memory) {
        // token1 is never native ETH (the zero address sorts first), so it alone says whether a pool was recorded.
        require(d.token1 != address(0), "no pool in the record: run 01_OpenPoolAndDeposit first");
        return PoolKey({
            currency0: Currency.wrap(d.token0),
            currency1: Currency.wrap(d.token1),
            fee: FEE,
            tickSpacing: TICK_SPACING,
            hooks: IHooks(d.poolHook)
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
        Access0x1V4Hook hook = Access0x1V4Hook(payable(d.poolHook));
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

    /// @dev Native ETH needs no approval: it is sent with the call.
    function _approve(address token, address spender) internal {
        if (token == address(0)) return;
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
