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
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
import {IUniswapV4Router04} from "hookmate/interfaces/router/IUniswapV4Router04.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";
import {Access0x1Limits} from "src/Access0x1Limits.sol";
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

    /// @notice Every value the scripts open, run and show a pool with. Each one is a setting in this chain's section of
    ///         config.toml (`[<chain>.uint]`, `[<chain>.address]`, `[<chain>.bytes32]`), read by _readKit and checked
    ///         against the hook's own limits before anything is sent. None has a default in code: a key that is not there
    ///         stops the script with its name and the chain. The hook's fixed limits (MAX_FEE_BPS, MIN_SHARES, the gas
    ///         caps) are not settings: config.toml lists them, and each one protects an LP or a swapper.
    struct Kit {
        // the pool's key
        uint24 fee; // pool_fee: the static LP fee in millionths (3000 = 0.30%)
        int24 tickSpacing; // pool_tick_spacing
        // the pool's rules (Access0x1V4Hook.Rules), fixed for the pool's life when it opens
        uint24 minMove; // pool_min_move
        uint16 feeBps; // pool_fee_bps
        uint32 vestPeriod; // pool_vest_seconds
        uint128 capStart; // pool_cap_start
        uint128 capMax; // pool_cap_max
        address credential; // pool_credential: 0 = no LP gate (swaps are never gated)
        bytes32 credentialId; // pool_credential_id
        address plugin; // pool_plugin: 0 = none
        // where the range may go (Access0x1Compass.Bounds), fixed when the pool opens
        uint24 wMin; // pool_width_min
        uint24 wMax; // pool_width_max
        uint24 oMax; // pool_offset_max
        uint32 priceAgeMargin; // pool_price_age_margin
        uint32 standInPriceAge; // pool_stand_in_price_age
        // the strategy 00_DeployHook deploys and lists
        uint24 strategyBase; // strategy_base
        uint24 strategyK; // strategy_k
        // how the numbered scripts use a pool, as a person would
        uint16 depositBps; // run_deposit_bps
        uint16 swapBps; // run_swap_bps
        uint16 withdrawBps; // run_withdraw_bps
        uint16 cowWaitBps; // run_cow_wait_bps
        uint16 limitBps; // run_limit_bps
        uint16 shareMarginBps; // run_share_margin_bps
        uint32 swapDeadline; // run_swap_deadline
        uint32 intentDeadline; // run_intent_deadline
        uint32 safeDeadline; // run_safe_deadline
        uint64 cowWaitBlocks; // run_cow_wait_blocks
        uint24 cowLimitBelow; // run_cow_limit_below
        uint24 limitSpacings; // run_limit_spacings
        uint32 limitCrossGas; // run_limit_cross_gas
        uint24 rebalanceNarrow; // run_rebalance_narrow
        uint24 rebalanceWide; // run_rebalance_wide
        uint256 gasReserve; // run_gas_reserve
        uint256 tokenBatch; // run_token_batch
    }

    /// @dev The unit of every `_bps` setting: parts in 10,000.
    uint256 internal constant BPS = 10_000;

    /// @dev This chain's settings, read once from config.toml (_readKit, which _load calls first).
    Kit internal kit;
    bool internal kitRead;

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
        uint24 fee; // the recorded pool's LP fee and tick spacing: config.toml's when the pool was opened (01 or the
        int24 tickSpacing; // Safe's open), so a later change of config.toml never points the scripts at another pool
        address split; // the curator split of the routed hook's pools (0 where config.toml names no split_file)
        address cowSplit; // the curator split of the CoW hook's pools (0 where config.toml names no split_file)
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
        _readKit();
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
        // A record 00 wrote before any pool opened has neither key; _key then stops with "run 01 first".
        // forge-lint: disable-next-line(unsafe-typecast)
        if (vm.keyExistsJson(j, ".fee")) d.fee = uint24(vm.parseJsonUint(j, ".fee"));
        // forge-lint: disable-next-line(unsafe-typecast)
        if (vm.keyExistsJson(j, ".tickSpacing")) d.tickSpacing = int24(vm.parseJsonInt(j, ".tickSpacing"));
        // A record written before curator splits has neither key: the chain's curator is a Safe or the sender.
        if (vm.keyExistsJson(j, ".split")) d.split = vm.parseJsonAddress(j, ".split");
        if (vm.keyExistsJson(j, ".cowSplit")) d.cowSplit = vm.parseJsonAddress(j, ".cowSplit");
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
        vm.serializeUint(k, "fee", d.fee);
        vm.serializeInt(k, "tickSpacing", d.tickSpacing);
        vm.serializeAddress(k, "split", d.split);
        vm.serializeAddress(k, "cowSplit", d.cowSplit);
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
        uint256 batch = _kit().tokenBatch;
        uint256 k;
        while (k < tokens.length) {
            uint256 m;
            Currency[] memory t = new Currency[](batch);
            IChainlinkFeed[] memory f = new IChainlinkFeed[](batch);
            bool[] memory e = new bool[](batch);
            for (; k < tokens.length && m < batch; k++) {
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

    // ── the kit's settings: config.toml, never code ──────────────────────────────────────────

    /// @notice What: reads this chain's settings from config.toml, once, and checks them all before any script uses one.
    /// @dev Why: a value written in code is a value nobody sees; every number a pool opens or runs with is in
    ///      config.toml, one section per chain (Cyfrin's HelperConfig, done with forge-std's Config). A missing key or a
    ///      value the hook would refuse stops here, with its name, before anything is simulated or sent.
    function _readKit() internal {
        if (kitRead) return;
        Kit memory k;
        k.fee = uint24(_setting("pool_fee", LPFeeLibrary.MAX_LP_FEE));
        // forge-lint: disable-next-line(unsafe-typecast)
        k.tickSpacing = int24(uint24(_setting("pool_tick_spacing", uint24(TickMath.MAX_TICK_SPACING))));
        k.minMove = uint24(_setting("pool_min_move", type(uint24).max));
        // At most the hook's own MAX_FEE_BPS: _kitRules asks the deployed hook, which has the last word.
        k.feeBps = uint16(_setting("pool_fee_bps", type(uint16).max));
        k.vestPeriod = uint32(_setting("pool_vest_seconds", type(uint32).max));
        k.capStart = uint128(_setting("pool_cap_start", type(uint128).max));
        k.capMax = uint128(_setting("pool_cap_max", type(uint128).max));
        k.credential = _settingAddress("pool_credential");
        k.credentialId = _settingBytes32("pool_credential_id");
        k.plugin = _settingAddress("pool_plugin");
        k.wMin = uint24(_setting("pool_width_min", uint24(TickMath.MAX_TICK)));
        k.wMax = uint24(_setting("pool_width_max", uint24(TickMath.MAX_TICK)));
        k.oMax = uint24(_setting("pool_offset_max", uint24(TickMath.MAX_TICK)));
        k.priceAgeMargin = uint32(_setting("pool_price_age_margin", type(uint32).max));
        k.standInPriceAge = uint32(_setting("pool_stand_in_price_age", type(uint32).max));
        k.strategyBase = uint24(_setting("strategy_base", uint24(TickMath.MAX_TICK)));
        k.strategyK = uint24(_setting("strategy_k", type(uint24).max));
        k.depositBps = uint16(_setting("run_deposit_bps", BPS));
        k.swapBps = uint16(_setting("run_swap_bps", BPS));
        k.withdrawBps = uint16(_setting("run_withdraw_bps", BPS));
        k.cowWaitBps = uint16(_setting("run_cow_wait_bps", BPS));
        k.limitBps = uint16(_setting("run_limit_bps", BPS));
        k.shareMarginBps = uint16(_setting("run_share_margin_bps", BPS - 1));
        k.swapDeadline = uint32(_setting("run_swap_deadline", type(uint32).max));
        k.intentDeadline = uint32(_setting("run_intent_deadline", type(uint32).max));
        k.safeDeadline = uint32(_setting("run_safe_deadline", type(uint32).max));
        k.cowWaitBlocks = uint64(_setting("run_cow_wait_blocks", type(uint64).max));
        k.cowLimitBelow = uint24(_setting("run_cow_limit_below", uint24(TickMath.MAX_TICK)));
        k.limitSpacings = uint24(_setting("run_limit_spacings", uint24(TickMath.MAX_TICK)));
        k.limitCrossGas = uint32(_setting("run_limit_cross_gas", type(uint32).max));
        k.rebalanceNarrow = uint24(_setting("run_rebalance_narrow", uint24(TickMath.MAX_TICK)));
        k.rebalanceWide = uint24(_setting("run_rebalance_wide", uint24(TickMath.MAX_TICK)));
        k.gasReserve = _setting("run_gas_reserve", type(uint128).max);
        k.tokenBatch = _setting("run_token_batch", type(uint16).max);
        _checkKit(k);
        kit = k;
        kitRead = true;
    }

    /// @notice What: the rules the settings must keep together, as the hook and its strategy would judge them.
    /// @dev Pure, so a test can hand it a broken set and watch each one stop with its own message.
    function _checkKit(Kit memory k) internal pure {
        require(k.tickSpacing >= TickMath.MIN_TICK_SPACING, "config.toml: pool_tick_spacing must be at least 1");
        require(
            k.capStart != 0 && k.capStart <= k.capMax,
            "config.toml: pool_cap_start must be above 0 and at most pool_cap_max"
        );
        uint24 sp = uint24(k.tickSpacing);
        require(
            k.wMin != 0 && k.wMin <= k.wMax && k.wMin % sp == 0 && k.wMax % sp == 0,
            "config.toml: pool_width_min and pool_width_max must be multiples of pool_tick_spacing, the min above 0 and at most the max"
        );
        require(k.oMax < k.wMin, "config.toml: pool_offset_max must be below pool_width_min");
        require(k.standInPriceAge != 0, "config.toml: pool_stand_in_price_age must be above 0");
        require(k.strategyBase != 0, "config.toml: strategy_base must be above 0");
        require(
            k.depositBps != 0 && k.swapBps != 0 && k.withdrawBps != 0 && k.cowWaitBps != 0 && k.limitBps != 0,
            "config.toml: run_deposit_bps, run_swap_bps, run_withdraw_bps, run_cow_wait_bps and run_limit_bps must be 1 to 10000"
        );
        // 07_Limit's ask sits run_limit_spacings above the price's bucket and its cross ends half a spacing above it:
        // both inside the narrowest range, even at its widest offset from Chainlink's price.
        require(
            k.limitSpacings != 0 && (uint256(k.limitSpacings) + 2) * sp <= k.wMin - k.oMax,
            "config.toml: run_limit_spacings must be above 0, and that many spacings and two more must fit in pool_width_min less pool_offset_max"
        );
        // A swap that fills orders reverts FillOutOfGas unless the fill's fixed stipend is left at afterSwap.
        require(
            k.limitCrossGas > Access0x1Limits.FILL_GAS_NEEDED,
            "config.toml: run_limit_cross_gas must be above Access0x1Limits.FILL_GAS_NEEDED, the gas a fill needs left at afterSwap"
        );
        require(
            k.swapDeadline != 0 && k.intentDeadline != 0 && k.safeDeadline != 0 && k.cowWaitBlocks != 0
                && k.tokenBatch != 0,
            "config.toml: run_swap_deadline, run_intent_deadline, run_safe_deadline, run_cow_wait_blocks and run_token_batch must be above 0"
        );
        require(
            k.rebalanceNarrow != k.rebalanceWide && k.rebalanceNarrow % sp == 0 && k.rebalanceWide % sp == 0
                && k.rebalanceNarrow >= k.wMin && k.rebalanceWide >= k.wMin && k.rebalanceNarrow <= k.wMax
                && k.rebalanceWide <= k.wMax,
            "config.toml: run_rebalance_narrow and run_rebalance_wide must differ, be multiples of pool_tick_spacing and lie within the pool's widths"
        );
    }

    /// @dev One uint setting of this chain, at most `max`.
    function _setting(string memory key, uint256 max) internal returns (uint256 v) {
        StdConfig c = _chain();
        require(c.exists(key), string.concat("config.toml: chain ", vm.toString(block.chainid), " has no ", key));
        v = c.get(key).toUint256();
        require(v <= max, string.concat("config.toml: ", key, " is above ", vm.toString(max)));
    }

    /// @dev One int setting of this chain, from `min` to `max`.
    function _settingInt(string memory key, int256 min, int256 max) internal returns (int256 v) {
        StdConfig c = _chain();
        require(c.exists(key), string.concat("config.toml: chain ", vm.toString(block.chainid), " has no ", key));
        v = c.get(key).toInt256();
        require(
            v >= min && v <= max,
            string.concat("config.toml: ", key, " is outside ", vm.toString(min), " to ", vm.toString(max))
        );
    }

    function _settingAddress(string memory key) internal returns (address) {
        StdConfig c = _chain();
        require(c.exists(key), string.concat("config.toml: chain ", vm.toString(block.chainid), " has no ", key));
        return c.get(key).toAddress();
    }

    function _settingBytes32(string memory key) internal returns (bytes32) {
        StdConfig c = _chain();
        require(c.exists(key), string.concat("config.toml: chain ", vm.toString(block.chainid), " has no ", key));
        return c.get(key).toBytes32();
    }

    /// @dev The settings, once _readKit has run (every script's _load runs it first).
    function _kit() internal view returns (Kit memory) {
        require(kitRead, "the settings were not read: call _load or _readKit first");
        return kit;
    }

    /// @dev `bps` parts in 10,000 of `amount`, rounded down.
    function _part(uint256 amount, uint256 bps) internal pure returns (uint256) {
        return amount * bps / BPS;
    }

    // ── the kit's pool: its key, its rules, its bounds, its pair ─────────────────────────────

    /// @notice The pool a script opens on this chain: config.toml's fee and spacing, written into the record.
    function _useKitPool(Deployment memory d) internal view {
        Kit memory k = _kit();
        d.fee = k.fee;
        d.tickSpacing = k.tickSpacing;
    }

    /// @notice The rules a pool of this kit opens with on `hook`, for `curator` (the sender on a testnet, the Safe
    ///         config.toml names as `curator` on a mainnet): every value from this chain's config.toml (pool_*), held to
    ///         the deployed hook's own limit on the fee.
    function _kitRules(Access0x1V4Hook hook, address curator) internal view returns (Access0x1V4Hook.Rules memory r) {
        Kit memory k = _kit();
        require(k.feeBps <= hook.MAX_FEE_BPS(), "config.toml: pool_fee_bps is above the hook's MAX_FEE_BPS");
        require(
            k.credential == address(0) || k.credential.code.length != 0,
            "config.toml: pool_credential has no code on this chain"
        );
        require(
            k.plugin == address(0) || k.plugin.code.length != 0, "config.toml: pool_plugin has no code on this chain"
        );
        r.curator = curator;
        r.credential = k.credential;
        r.credentialId = k.credentialId;
        r.minMove = k.minMove;
        r.feeBps = k.feeBps;
        r.vestPeriod = k.vestPeriod;
        r.capStart = k.capStart;
        r.capMax = k.capMax;
        r.plugin = k.plugin;
    }

    /// @notice Where the range may go (pool_width_min, pool_width_max, pool_offset_max), on the deploy's strategy. The
    ///         registry is the deploy's (none in a record from before registries): if its owner ever removes the
    ///         strategy, the pool goes close-only, with withdraw and migrate open.
    function _kitBounds(Deployment memory d, uint32 maxAge) internal view returns (Access0x1Compass.Bounds memory b) {
        Kit memory k = _kit();
        b.strategy = d.strategy;
        b.registry = d.registry;
        b.wMin = k.wMin;
        b.wMax = k.wMax;
        b.oMax = k.oMax;
        require(
            maxAge <= type(uint24).max, "config.toml: the price age does not fit the pool's bounds (uint24 seconds)"
        );
        b.maxAge = uint24(maxAge);
    }

    /// @notice The curator of this chain's pools on the routed hook (cow false) or the CoW hook (cow true): config.toml's
    ///         `curator_cow` for the CoW hook where it is set, else `curator` (a Safe, or on Unichain mainnet the curator
    ///         split 00_DeployHook creates for that hook), or none (0), when the sender of 01 opens and curates the pool
    ///         itself (the testnets). A split serves one hook, so a chain with a split names one per hook.
    function _chainCurator(bool cow) internal returns (address c) {
        if (cow) c = _chainAddress("curator_cow");
        if (c == address(0)) c = _chainAddress("curator");
    }

    // ── the curator split's private file ─────────────────────────────────────────────────────

    /// @notice One recipient of the curator split, as the private file names it.
    struct SplitEntry {
        address account;
        uint16 bps;
        string label;
    }

    /// @notice config.toml's `split_file` for this chain: the private, gitignored file that names the split's recipients
    ///         and their basis points (deployments/split.private.json). Empty where the chain's curator is no split.
    function _splitFile() internal returns (string memory) {
        StdConfig c = _chain();
        return c.exists("split_file") ? c.get("split_file").toString() : "";
    }

    /// @notice What: the split's recipients from the private file, every refusal checked before anything is simulated.
    /// @dev The file is the owner's (gitignored); its committed twin deployments/split.example.json holds made-up
    ///      addresses only. Refused, each with its own message: no file; 1 to 8 recipients (the split's own limit); an
    ///      entry that is not an address; the zero address; the deployer (the key that sends is never paid); an address of
    ///      the example file or one whose 40 digits are a single repeated digit (a placeholder left in); a duplicate; a
    ///      zero share; shares that do not sum to exactly 10,000.
    function _readSplit(address deployer) internal returns (SplitEntry[] memory) {
        string memory rel = _splitFile();
        require(bytes(rel).length != 0, "config.toml names no split_file for this chain");
        string memory path = string.concat(vm.projectRoot(), "/", rel);
        require(
            vm.exists(path),
            string.concat(
                "split file: no ", rel, ": copy deployments/split.example.json there and write the real wallets in it"
            )
        );
        string memory example = string.concat(vm.projectRoot(), "/deployments/split.example.json");
        return _parseSplit(vm.readFile(path), vm.exists(example) ? vm.readFile(example) : "", deployer);
    }

    /// @dev The checks of _readSplit on the file's text, so a test can hand it a broken file and watch each refusal.
    function _parseSplit(string memory json, string memory exampleJson, address deployer)
        internal
        view
        returns (SplitEntry[] memory e)
    {
        uint256 n = _splitCount(json);
        require(n != 0 && n <= 8, "split file: 1 to 8 recipients");
        address[] memory example = _exampleAccounts(exampleJson);
        e = new SplitEntry[](n);
        uint256 sum;
        for (uint256 i; i < n; i++) {
            string memory item = string.concat(".recipients[", vm.toString(i), "]");
            string memory raw = vm.parseJsonString(json, string.concat(item, ".account"));
            require(_isAddress(raw), string.concat("split file: recipient ", vm.toString(i), " is not an address"));
            address a = vm.parseAddress(raw);
            require(a != address(0), string.concat("split file: recipient ", vm.toString(i), " is the zero address"));
            require(a != deployer, string.concat("split file: recipient ", vm.toString(i), " is the deployer"));
            require(
                !_isCuratorSplit(a),
                string.concat("split file: recipient ", vm.toString(i), " is a curator split: it cannot pass shares on")
            );
            require(
                !_isPlaceholder(a, example),
                string.concat("split file: recipient ", vm.toString(i), " is a placeholder: write the real wallet")
            );
            for (uint256 j; j < i; j++) {
                require(e[j].account != a, string.concat("split file: recipient ", vm.toString(i), " is a duplicate"));
            }
            uint256 bps = vm.parseJsonUint(json, string.concat(item, ".bps"));
            require(bps != 0, string.concat("split file: recipient ", vm.toString(i), " has a zero share"));
            require(bps <= 10_000, string.concat("split file: recipient ", vm.toString(i), " has over 10000 bps"));
            sum += bps;
            string memory label = vm.keyExistsJson(json, string.concat(item, ".label"))
                ? vm.parseJsonString(json, string.concat(item, ".label"))
                : "";
            // forge-lint: disable-next-line(unsafe-typecast)
            e[i] = SplitEntry(a, uint16(bps), label);
        }
        require(sum == 10_000, string.concat("split file: the shares sum to ", vm.toString(sum), ", not 10000"));
    }

    /// @dev The split's recipients and shares as CuratorSplit's constructor and setSplit take them.
    function _splitArrays(SplitEntry[] memory e) internal pure returns (address[] memory a, uint16[] memory b) {
        a = new address[](e.length);
        b = new uint16[](e.length);
        for (uint256 i; i < e.length; i++) {
            (a[i], b[i]) = (e[i].account, e[i].bps);
        }
    }

    function _splitCount(string memory json) internal view returns (uint256 n) {
        require(vm.keyExistsJson(json, ".recipients"), "split file: no recipients list");
        while (vm.keyExistsJson(json, string.concat(".recipients[", vm.toString(n), "]"))) n++;
    }

    function _exampleAccounts(string memory exampleJson) internal view returns (address[] memory a) {
        if (bytes(exampleJson).length == 0) return a;
        uint256 n = _splitCount(exampleJson);
        a = new address[](n);
        for (uint256 i; i < n; i++) {
            a[i] = vm.parseJsonAddress(exampleJson, string.concat(".recipients[", vm.toString(i), "].account"));
        }
    }

    /// @dev True when `a` is a contract that answers CuratorSplit's `split()` view (two arrays). Such a recipient could
    ///      hold shares but never pass them on, so shares sent to it would stay there. A wallet or a Safe has no such view.
    function _isCuratorSplit(address a) internal view returns (bool) {
        if (a.code.length == 0) return false;
        (bool ok, bytes memory r) = a.staticcall(abi.encodeWithSignature("split()"));
        return ok && r.length >= 64;
    }

    /// @dev "0x" and 40 hex digits, nothing else.
    function _isAddress(string memory s) internal pure returns (bool) {
        bytes memory b = bytes(s);
        if (b.length != 42 || b[0] != "0" || (b[1] != "x" && b[1] != "X")) return false;
        for (uint256 i = 2; i < 42; i++) {
            bytes1 c = b[i];
            bool hex_ = (c >= "0" && c <= "9") || (c >= "a" && c <= "f") || (c >= "A" && c <= "F");
            if (!hex_) return false;
        }
        return true;
    }

    /// @dev An address of the example file, or one whose 40 digits are all the same digit (0x1111…1111, 0xffff…ffff).
    function _isPlaceholder(address a, address[] memory example) internal pure returns (bool) {
        for (uint256 i; i < example.length; i++) {
            if (example[i] == a) return true;
        }
        uint160 v = uint160(a);
        uint160 digit = v & 0xf;
        for (uint256 i; i < 40; i++) {
            if ((v >> (4 * i)) & 0xf != digit) return false;
        }
        return true;
    }

    /// @dev Two listed tokens, sorted, and a maxAge pool_price_age_margin above the slower feed's heartbeat.
    function _listedPair(string memory symbolA, string memory symbolB)
        internal
        view
        returns (address t0, address t1, uint32 maxAge)
    {
        string memory j = vm.readFile(_listPath());
        (address a, uint256 ha) = _find(j, symbolA);
        (address b, uint256 hb) = _find(j, symbolB);
        (t0, t1) = a < b ? (a, b) : (b, a);
        maxAge = uint32((ha > hb ? ha : hb) + _kit().priceAgeMargin);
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

    /// @dev Centred on the price's tick floored to the grid, each side run_rebalance_narrow or run_rebalance_wide ticks:
    ///      the width the range does not have now, so every rebalance really moves it.
    function _nextRange(int24 centre, int24 spacing, int24 lo, int24 hi) internal view returns (int24, int24) {
        Kit memory k = _kit();
        int24 c = centre >= 0 ? (centre / spacing) * spacing : ((centre - spacing + 1) / spacing) * spacing;
        // Both widths were checked against the pool's bounds (at most MAX_TICK), so they fit int24.
        // forge-lint: disable-next-item(unsafe-typecast)
        int24 half = (hi - lo) / 2 == int24(k.rebalanceNarrow) ? int24(k.rebalanceWide) : int24(k.rebalanceNarrow);
        return (c - half, c + half);
    }

    // ── tokens, native ETH included ──────────────────────────────────────────────────────────

    /// @notice What the sender can spend of a token; for native ETH, its balance less run_gas_reserve.
    function _spendable(address token, address who) internal view returns (uint256) {
        uint256 reserve = _kit().gasReserve;
        if (token == address(0)) return who.balance > reserve ? who.balance - reserve : 0;
        return IERC20(token).balanceOf(who);
    }

    /// @notice The recorded pool's key: its pair, its hook, and the fee and spacing it was opened with.
    function _key(Deployment memory d) internal pure returns (PoolKey memory) {
        // token1 is never native ETH (the zero address sorts first), so it alone says whether a pool was recorded.
        require(d.token1 != address(0), "no pool in the record: run 01_OpenPoolAndDeposit first");
        require(d.tickSpacing != 0, "the record names no fee and spacing for its pool: run 01_OpenPoolAndDeposit");
        return PoolKey({
            currency0: Currency.wrap(d.token0),
            currency1: Currency.wrap(d.token1),
            fee: d.fee,
            tickSpacing: d.tickSpacing,
            hooks: IHooks(d.poolHook)
        });
    }

    /// @notice What: the shares a budget of the two tokens buys now, run_share_margin_bps under, so the deposit's own rounding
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
        shares = _part(shares, BPS - _kit().shareMarginBps);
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
