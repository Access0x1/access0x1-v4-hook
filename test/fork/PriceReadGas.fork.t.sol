// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test, console} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";
import {ExactRead} from "src/ExactRead.sol";
import {IReferencePrice} from "src/interfaces/IReferencePrice.sol";
import {ChainlinkReferencePrice, IChainlinkFeed} from "src/ChainlinkReferencePrice.sol";

/// @title PriceReadGasForkTest
/// @notice The hook reads its price with a fixed gas cap that can never change after the deploy. This measures, on a
///         fork of each chain the deploy kit sends to, what that read really costs when everything it touches is cold
///         (the first price read of a transaction): every pair of the chain's list, against the live Chainlink feeds,
///         the rollup's sequencer uptime feed included. It found that Unichain mainnet's read does not fit 60,000 gas
///         (2026-11-05, the deploy rehearsal: openPool reverted NoPrice).
/// @dev How: one warm read records every account it touches (a feed's proxy, its aggregator, anything they call);
///      each probe cools all of them and calls with ExactRead, the hook's own reader; a binary search finds the least
///      gas that still returns the whole answer. The cap must hold that much HEADROOM times over: Chainlink can point a
///      feed's proxy at a new aggregator, and a network upgrade can reprice cold access, after the hook is immutable.
contract PriceReadGasForkTest is Test {
    uint256 internal constant HEADROOM = 4;

    function test_unichain() public {
        _chain("unichain", 130, true);
    }

    function test_unichainSepolia() public {
        _chain("unichain-sepolia", 1301, false);
    }

    function test_baseSepolia() public {
        _chain("base-sepolia", 84532, false);
    }

    function test_arbitrumSepolia() public {
        _chain("arbitrum-sepolia", 421614, false);
    }

    /// @param sequenced whether the chain's list must carry a sequencer uptime feed (a rollup mainnet).
    function _chain(string memory rpc, uint256 chainId, bool sequenced) internal {
        vm.createSelectFork(rpc);
        assertEq(block.chainid, chainId, "the endpoint is another chain");
        string memory list = vm.readFile(string.concat(vm.projectRoot(), "/feeds/", vm.toString(chainId), ".json"));
        (ChainlinkReferencePrice price, Currency[] memory all) = _born(list);
        if (sequenced) {
            assertTrue(address(price.sequencer()) != address(0), "a rollup mainnet without its uptime feed");
        }

        uint256 worst;
        uint256 pairs;
        for (uint256 i; i < all.length; i++) {
            for (uint256 j = i + 1; j < all.length; j++) {
                (uint256 gas, bool live) = _coldCost(price, all[i], all[j]);
                pairs++;
                console.log(
                    string.concat(
                        vm.toString(Currency.unwrap(all[i])),
                        " / ",
                        vm.toString(Currency.unwrap(all[j])),
                        ": ",
                        vm.toString(gas),
                        live ? " gas" : " gas (no live answer: a cheaper path)"
                    )
                );
                if (gas > worst) worst = gas;
            }
        }
        console.log(
            string.concat("chain ", vm.toString(chainId), ": ", vm.toString(pairs), " pairs, worst cold read "), worst
        );
        console.log("cap", Access0x1Compass.PRICE_GAS, "needed with headroom", worst * HEADROOM);
        assertGt(pairs, 0, "no pairs to measure");
        assertLe(worst * HEADROOM, Access0x1Compass.PRICE_GAS, "the price read does not fit its cap with headroom");
    }

    /// @dev The price source as 00_DeployHook makes it: native ETH first (by ETH/USD), then the list's tokens.
    function _born(string memory list) internal returns (ChainlinkReferencePrice price, Currency[] memory all) {
        address[] memory t = vm.parseJsonAddressArray(list, ".register.tokens");
        address[] memory f = vm.parseJsonAddressArray(list, ".register.feeds");
        bool[] memory e = vm.parseJsonBoolArray(list, ".register.inEth");
        address ethUsd = _orZero(list, ".ethUsd");
        uint256 extra = ethUsd == address(0) ? 0 : 1;
        all = new Currency[](t.length + extra);
        IChainlinkFeed[] memory feeds = new IChainlinkFeed[](t.length + extra);
        bool[] memory inEth = new bool[](t.length + extra);
        if (extra == 1) (all[0], feeds[0]) = (Currency.wrap(address(0)), IChainlinkFeed(ethUsd));
        for (uint256 i; i < t.length; i++) {
            (all[i + extra], feeds[i + extra], inEth[i + extra]) = (Currency.wrap(t[i]), IChainlinkFeed(f[i]), e[i]);
        }
        price = new ChainlinkReferencePrice(
            address(this), IChainlinkFeed(_orZero(list, ".sequencer")), IChainlinkFeed(ethUsd), all, feeds, inEth
        );
    }

    function _orZero(string memory list, string memory key) internal pure returns (address a) {
        try vm.parseJsonAddress(list, key) returns (address v) {
            a = v;
        } catch {}
    }

    /// @dev The least gas with which ExactRead gets the whole answer, everything the read touches cold each time.
    function _coldCost(ChainlinkReferencePrice price, Currency a, Currency b) internal returns (uint256, bool live) {
        bytes memory data = abi.encodeCall(IReferencePrice.referencePrice, (a, b));
        vm.startStateDiffRecording();
        (bool ok, bytes memory answer) = address(price).staticcall(data);
        Vm.AccountAccess[] memory touched = vm.stopAndReturnStateDiff();
        assertTrue(ok && answer.length == 64, "the price source does not answer with plenty of gas");
        (uint256 p,) = abi.decode(answer, (uint256, uint256));
        live = p != 0;
        uint256 lo;
        uint256 hi = 2_000_000;
        assertTrue(_fits(price, data, answer, touched, hi), "no answer even with 2,000,000 gas");
        while (lo + 1 < hi) {
            uint256 mid = (lo + hi) / 2;
            if (_fits(price, data, answer, touched, mid)) hi = mid;
            else lo = mid;
        }
        return (hi, live);
    }

    function _fits(
        ChainlinkReferencePrice price,
        bytes memory data,
        bytes memory answer,
        Vm.AccountAccess[] memory touched,
        uint256 gas
    ) internal returns (bool) {
        for (uint256 k; k < touched.length; k++) {
            address acc = touched[k].account;
            if (acc != address(this) && acc != address(vm)) vm.cool(acc);
        }
        (bool ok, bytes memory ret) = ExactRead.call(address(price), gas, data, 64);
        return ok && keccak256(ret) == keccak256(answer);
    }

    /// @notice The instrument's own control: it must tell a warm read from a cold one, or a low number above could be a
    ///         warm number. The same ETH/USDC read, warmed inside the same call just before the capped read, must need
    ///         far less gas. Measured 2026-11-05 on Unichain mainnet: 63,478 cold, 18,478 warm.
    function test_unichain_instrumentSeesWarmReads() public {
        vm.createSelectFork("unichain");
        string memory list = vm.readFile(string.concat(vm.projectRoot(), "/feeds/130.json"));
        (ChainlinkReferencePrice price, Currency[] memory all) = _born(list);
        address usdc = 0x078D782b760474a361dDA0AF3839290b0EF57AD6;
        Currency other;
        for (uint256 i; i < all.length; i++) {
            if (Currency.unwrap(all[i]) == usdc) other = all[i];
        }
        assertEq(Currency.unwrap(other), usdc, "USDC is not in the Unichain list");
        bytes memory data = abi.encodeCall(IReferencePrice.referencePrice, (all[0], other));
        WarmProbe probe = new WarmProbe();
        uint256 cold = _least(probe, address(price), data, false);
        uint256 warm = _least(probe, address(price), data, true);
        console.log("ETH/USDC least gas: cold", cold, "warm", warm);
        (uint256 measured,) = _coldCost(price, all[0], other);
        assertEq(measured, cold, "the cooled search and a fresh call disagree on the cold cost");
        assertLt(warm * 2, cold, "the instrument cannot see warm reads");
    }

    function _least(WarmProbe probe, address price, bytes memory data, bool warm) internal view returns (uint256 hi) {
        uint256 lo;
        hi = 2_000_000;
        while (lo + 1 < hi) {
            uint256 mid = (lo + hi) / 2;
            if (probe.probe(price, data, mid, warm)) hi = mid;
            else lo = mid;
        }
    }
}

/// @dev Reads the price with ExactRead and a gas cap, after an unrestricted read in the same call when `warm`.
contract WarmProbe {
    function probe(address price, bytes calldata data, uint256 gas, bool warm) external view returns (bool ok) {
        if (warm) {
            (bool w,) = price.staticcall(data);
            require(w, "the warming read failed");
        }
        bytes memory ret;
        (ok, ret) = ExactRead.call(price, gas, data, 64);
        ok = ok && ret.length == 64;
    }
}
