// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {console} from "forge-std/Script.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";
import {ChainlinkReferencePrice, IChainlinkFeed} from "src/ChainlinkReferencePrice.sol";
import {BaseScript} from "./base/BaseScript.sol";
import {DemoFeed} from "./base/DemoFeed.sol";

/// @title OpenPoolAndDepositScript
/// @notice Opens a curated pool at Chainlink's price, with the sender as its curator, and makes the first deposit.
///         The counterpart of v4-template's 01_CreatePoolAndAddLiquidity: a pool on this hook is opened through the
///         hook's openPool, never through the PoolManager, and liquidity goes in as a deposit for shares.
/// @dev On a real chain the pair is the one config.toml names for the chain (ETH and USDC: native ether, never
///      WETH), or two other symbols through `--sig 'openPair(string,string)' LINK USDC`, registered by the deploy, and
///      the deposit is a tenth of the sender's balance of each (ETH less a gas reserve, sent with the call). On anvil, which has no Chainlink feeds of its own, it makes two test tokens priced by stand-in feeds at
///      $2,000 each. The pair, and the hook it was opened on, are written to the deployment record for 02, 03, 04 and 05.
///      The pool opens on the routed hook (0x2880); `--sig 'open(bool)' true`, or `openPair(string,string,bool)` with
///      true, opens it on the CoW hook (0x2888) instead, where swaps may wait and are matched against each other.
contract OpenPoolAndDepositScript is BaseScript {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for *;

    /// @dev The pair this chain's section of config.toml names (ETH/USDC on the testnets). A plain anvil has neither a
    ///      section nor a token list: openPair makes its own test pair there and the symbols are not read.
    function run() external {
        open(false);
    }

    /// @param cow true to open the pair on the CoW hook, false on the routed one. (forge refuses a second `run`.)
    function open(bool cow) public {
        if (_isAnvil() && !_listed()) {
            openPair("", "", cow);
        } else {
            (string memory a, string memory b) = _pairSymbols();
            openPair(a, b, cow);
        }
    }

    function openPair(string memory symbolA, string memory symbolB) external {
        openPair(symbolA, symbolB, false);
    }

    /// @param symbolA, symbolB two symbols from feeds/<chainId>.json; ignored on a plain anvil with no list.
    /// @param cow true to open the pair on the CoW hook (the record must name one), false on the routed one.
    function openPair(string memory symbolA, string memory symbolB, bool cow) public {
        Deployment memory d = _load();
        d.poolHook = cow ? d.cowHook : d.hook;
        require(d.poolHook != address(0), "the record names no CoW hook: deploy with this version of 00_DeployHook");
        uint32 maxAge;
        if (_isAnvil() && !_listed()) {
            (d.token0, d.token1) = _testPair(ChainlinkReferencePrice(d.price));
            maxAge = 1 hours;
        } else {
            (d.token0, d.token1, maxAge) = _listedPair(symbolA, symbolB);
        }
        _save(d);
        PoolKey memory key = _key(d);
        Access0x1V4Hook hook = Access0x1V4Hook(payable(d.poolHook));

        _priced(ChainlinkReferencePrice(d.price), d.token0, d.token1);

        (uint160 sqrtP,,,) = _manager(d).getSlot0(key.toId());
        if (sqrtP == 0) {
            Access0x1V4Hook.Rules memory r;
            r.curator = msg.sender;
            r.minMove = 60;
            r.feeBps = 1000; // 10% of gains above the high-water mark
            r.vestPeriod = 7 days;
            r.capStart = type(uint128).max / 4;
            r.capMax = type(uint128).max / 2;
            Access0x1Compass.Bounds memory b;
            b.strategy = d.strategy;
            // The registry the deploy made (none in a record from before registries): if its owner ever removes the
            // strategy, the pool goes close-only, with withdraw and migrate open.
            b.registry = d.registry;
            b.wMin = 600;
            b.wMax = 6000;
            b.oMax = 300;
            b.maxAge = maxAge;
            vm.broadcast();
            hook.openPool(key, r, b);
            console.log("opened pool   ", vm.toString(PoolId.unwrap(key.toId())));
            console.log("on hook       ", d.poolHook, cow ? "CoW mode, 0x2888" : "routed, 0x2880");
        }

        uint256 a0 = _spendable(d.token0, msg.sender) / 10;
        uint256 a1 = _spendable(d.token1, msg.sender) / 10;
        require(a0 > 0 && a1 > 0, "hold some of both tokens on this chain first");
        uint256 shares = _sharesFor(d, key, a0, a1);
        vm.startBroadcast();
        _approve(d.token0, d.poolHook);
        _approve(d.token1, d.poolHook);
        // Native ETH (always token0: the zero address sorts first) goes with the call; the hook refunds what it does
        // not use.
        (uint256 in0, uint256 in1) = hook.deposit{value: d.token0 == address(0) ? a0 : 0}(key, shares, a0, a1);
        vm.stopBroadcast();
        console.log("token0        ", d.token0);
        console.log("token1        ", d.token1);
        console.log("shares        ", shares);
        console.log("paid token0   ", in0);
        console.log("paid token1   ", in1);
    }

    /// @dev When the price source does not price the pair yet, its owner registers the chain's list in this same run
    ///      (one password, not two: AddTokens is folded in); anyone else is told who has to.
    function _priced(ChainlinkReferencePrice price, address t0, address t1) internal {
        (IChainlinkFeed f0,,) = price.feeds(Currency.wrap(t0));
        (IChainlinkFeed f1,,) = price.feeds(Currency.wrap(t1));
        if (address(f0) != address(0) && address(f1) != address(0)) return;
        require(price.owner() == msg.sender, "the price source does not price this pair yet: its owner runs AddTokens");
        vm.startBroadcast();
        uint256 n = _registerTokens(price);
        vm.stopBroadcast();
        console.log("registered    ", n, "tokens");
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

    /// @dev anvil only: two test tokens minted to the sender, priced at $2,000 each by stand-in feeds the sender sets.
    function _testPair(ChainlinkReferencePrice price) internal returns (address, address) {
        vm.startBroadcast();
        MockERC20 a = new MockERC20("Test A", "TA", 18);
        MockERC20 b = new MockERC20("Test B", "TB", 18);
        (MockERC20 t0, MockERC20 t1) = address(a) < address(b) ? (a, b) : (b, a);
        t0.mint(msg.sender, 1e24);
        t1.mint(msg.sender, 1e24);
        DemoFeed f0 = new DemoFeed();
        DemoFeed f1 = new DemoFeed();
        f0.set(2000e8);
        f1.set(2000e8);
        Currency[] memory tokens = new Currency[](2);
        IChainlinkFeed[] memory feeds = new IChainlinkFeed[](2);
        (tokens[0], tokens[1]) = (Currency.wrap(address(t0)), Currency.wrap(address(t1)));
        (feeds[0], feeds[1]) = (IChainlinkFeed(address(f0)), IChainlinkFeed(address(f1)));
        price.addTokens(tokens, feeds, new bool[](2));
        vm.stopBroadcast();
        return (address(t0), address(t1));
    }
}
