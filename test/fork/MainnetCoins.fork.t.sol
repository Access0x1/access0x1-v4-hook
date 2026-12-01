// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {ChainlinkSource, IAggregator} from "../../src/price/ChainlinkSource.sol";
import {MainnetCoins} from "../../script/MainnetCoins.s.sol";
import {ISafe} from "../../script/utils/SafeOwner.sol";
import {FreshFeed} from "../../script/utils/FreshFeed.sol";

interface IDescribedFeed {
    function description() external view returns (string memory);
}

/// @notice The batch of script/MainnetCoins.s.sol on a fork of each main network at its head, against the LIVE source and Safe:
///         one Safe transaction lists every row of deployments/<id>.coins.json with the feed and age limit the file gives; nothing
///         counts before the source's wait and every coin is priced after it; a second addCoin of a listed coin is refused
///         (AlreadyAdded, add-only for ever); nobody but the Safe can add a coin, and nobody but the Safe's owner can send its batch.
///         Each network runs only when its variable is set (ETHEREUM_RPC, BASE_RPC, UNICHAIN_RPC); a network whose file lists
///         nothing is named and skipped:
///   ETHEREUM_RPC=... BASE_RPC=... UNICHAIN_RPC=... forge test --match-path test/fork/MainnetCoins.fork.t.sol -vv
contract MainnetCoinsForkTest is Test {
    address constant DEPLOYER = 0xA121e1eF31BbF0826aa67dc01e7977e80Af58D73;
    address constant MULTISEND = 0x9641d764fc13c8B624c04430C7356C1C7C8102e2;
    string[3] NAMES = ["ETHEREUM_RPC", "BASE_RPC", "UNICHAIN_RPC"];
    uint256[3] IDS = [uint256(1), 8453, 130];

    MainnetCoins script;
    ChainlinkSource src;

    /// Selects the fork of network `k` when its variable is set and its file lists a coin; false otherwise.
    function _on(uint256 k) internal returns (bool) {
        string memory rpc = vm.envOr(NAMES[k], string(""));
        if (bytes(rpc).length == 0) {
            emit log_named_string("skipped, not set", NAMES[k]);
            return false;
        }
        vm.createSelectFork(rpc);
        assertEq(block.chainid, IDS[k], NAMES[k]);
        script = new MainnetCoins();
        src = script.source();
        if (script.rows().length == 0) {
            emit log_named_uint("nothing to list on chain", block.chainid);
            return false;
        }
        return true;
    }

    function _send(MainnetCoins.Row[] memory r) internal returns (bool) {
        bytes memory call_ = script.safeCall(src, r, DEPLOYER);
        address safe = src.owner(); // read before the prank: a prank is spent on the next call, whichever it is
        vm.prank(DEPLOYER, DEPLOYER);
        (bool ok, bytes memory ret) = safe.call(call_);
        return ok && abi.decode(ret, (bool));
    }

    function _fresh(address feed) internal {
        if (feed.code.length == type(FreshFeed).runtimeCode.length) return;
        (uint80 round, int256 answer,,,) = IAggregator(feed).latestRoundData();
        uint8 dec = IAggregator(feed).decimals();
        vm.etch(feed, type(FreshFeed).runtimeCode);
        vm.store(feed, bytes32(uint256(0)), bytes32(uint256(answer)));
        vm.store(feed, bytes32(uint256(1)), bytes32(uint256(dec)));
        vm.store(feed, bytes32(uint256(2)), bytes32(uint256(round)));
    }

    function _rowHash(address coin) internal view returns (bytes32) {
        (IAggregator f, uint8 fdec, uint8 tdec, uint40 activeAt, uint32 limit) = src.feeds(Currency.wrap(coin));
        return keccak256(abi.encode(f, fdec, tdec, activeAt, limit));
    }

    function _listed(MainnetCoins.Row memory row, uint256 wait, address usdc) internal view {
        (IAggregator f, uint8 fdec, uint8 tdec, uint40 activeAt, uint32 limit) = src.feeds(Currency.wrap(row.token));
        assertEq(address(f), row.feed, row.symbol);
        assertEq(limit, row.ageLimit, row.symbol);
        assertEq(fdec, row.feedDecimals, row.symbol);
        assertEq(tdec, row.tokenDecimals, row.symbol);
        assertEq(activeAt, block.timestamp + wait, row.symbol);
        assertEq(script.priceE18(src, row, usdc), 0, string.concat(row.symbol, ": priced before the wait"));
    }

    function test_oneSafeTransaction_listsEveryCoin_withTheFilesFeedAndAgeLimit_pricedOnlyAfterTheWait() public {
        for (uint256 k; k < 3; k++) {
            if (!_on(k)) continue;
            MainnetCoins.Row[] memory r = script.rows();
            address usdc = script.usdc();
            ISafe safe = ISafe(src.owner());
            uint256 calls = safe.nonce();
            bytes32 usdcRow = _rowHash(usdc);

            assertTrue(_send(r), "the Safe's batch");
            assertEq(safe.nonce(), calls + 1, "ONE Safe transaction");

            uint256 wait = src.wait();
            string memory json =
                vm.readFile(string.concat(vm.projectRoot(), "/deployments/", vm.toString(block.chainid), ".coins.json"));
            for (uint256 i; i < r.length; i++) {
                _listed(r[i], wait, usdc);
                // held to the rule, not only to the file: the age limit is the directory's heartbeat plus a tenth
                // (MainnetKit._beat), and the feed's own description() is the row's
                uint256 hb = vm.parseJsonUint(json, string.concat(".coins[", vm.toString(i), "].heartbeat"));
                assertEq(r[i].ageLimit, hb + hb / 10, string.concat(r[i].symbol, ": age limit is not heartbeat + a tenth"));
                assertEq(IDescribedFeed(r[i].feed).description(), r[i].description, r[i].symbol);
            }
            assertEq(_rowHash(usdc), usdcRow, "what was listed before (USDC) is untouched");

            // the wait passes; every feed holds its last real answer at the new clock (this fork only)
            (IAggregator usdcFeed,,,,) = src.feeds(Currency.wrap(usdc));
            _fresh(address(usdcFeed));
            for (uint256 i; i < r.length; i++) {
                _fresh(r[i].feed);
            }
            vm.warp(block.timestamp + wait + 60);
            for (uint256 i; i < r.length; i++) {
                uint256 p = script.priceE18(src, r[i], usdc);
                assertGt(p, 0, string.concat(r[i].symbol, ": no price after the wait"));
                // within 2% of the pool price coins.py wrote with the file
                assertApproxEqRel(p, r[i].poolPriceE18, 0.02e18, r[i].symbol);
            }
            emit log_named_uint(string.concat("listed and priced on chain ", vm.toString(block.chainid)), r.length);
        }
    }

    function test_aSecondAddCoin_ofAListedCoin_revertsAlreadyAdded() public {
        for (uint256 k; k < 3; k++) {
            if (!_on(k)) continue;
            MainnetCoins.Row[] memory r = script.rows();
            assertTrue(_send(r), "the Safe's batch");
            address safe = src.owner();
            for (uint256 i; i < r.length; i++) {
                vm.prank(safe);
                vm.expectRevert(ChainlinkSource.AlreadyAdded.selector);
                src.addCoin(Currency.wrap(r[i].token), IAggregator(r[i].feed), r[i].ageLimit);
                // nor with another feed or limit: a listing is fixed for ever
                vm.prank(safe);
                vm.expectRevert(ChainlinkSource.AlreadyAdded.selector);
                src.addCoin(Currency.wrap(r[i].token), IAggregator(r[(i + 1) % r.length].feed), r[i].ageLimit * 2);
            }
            // the same batch again is refused whole: the Safe's nonce does not move
            uint256 calls = ISafe(safe).nonce();
            assertFalse(this.sendAgain(r), "a second batch");
            assertEq(ISafe(safe).nonce(), calls, "nothing sent the second time");
        }
    }

    function sendAgain(MainnetCoins.Row[] memory r) external returns (bool) {
        try this.sendOrRevert(r) {
            return true;
        } catch {
            return false;
        }
    }

    function sendOrRevert(MainnetCoins.Row[] memory r) external {
        require(_send(r), "refused");
    }

    function test_aNonOwner_cannotAddACoin_norSendTheSafesBatch() public {
        for (uint256 k; k < 3; k++) {
            if (!_on(k)) continue;
            MainnetCoins.Row[] memory r = script.rows();
            address eve = makeAddr("eve");
            for (uint256 i; i < r.length; i++) {
                vm.prank(eve);
                vm.expectRevert(ChainlinkSource.NotOwner.selector);
                src.addCoin(Currency.wrap(r[i].token), IAggregator(r[i].feed), r[i].ageLimit);
            }
            vm.prank(DEPLOYER); // the Safe's owner, calling the source directly, is not the Safe either
            vm.expectRevert(ChainlinkSource.NotOwner.selector);
            src.addCoin(Currency.wrap(r[0].token), IAggregator(r[0].feed), r[0].ageLimit);
            bytes memory call_ = script.safeCall(src, r, eve);
            address safe = src.owner();
            vm.prank(eve, eve);
            (bool ok, bytes memory ret) = safe.call(call_);
            assertFalse(ok, "eve's batch");
            assertEq(ret, abi.encodeWithSignature("Error(string)", "GS026"), "eve is not an owner (GS026)");
            for (uint256 i; i < r.length; i++) {
                (, , , uint40 activeAt,) = src.feeds(Currency.wrap(r[i].token));
                assertEq(activeAt, 0, r[i].symbol);
            }
        }
    }
}
