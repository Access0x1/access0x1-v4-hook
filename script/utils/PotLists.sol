// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Vm} from "forge-std/Vm.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Store} from "../../src/libraries/Store.sol";
import {IMandate} from "../../src/interfaces/IMandate.sol";
import {Mandate} from "../../src/Mandate.sol";
import {HumanRebate} from "../../src/helpers/HumanRebate.sol";

interface IUsdFeed {
    function decimals() external view returns (uint8);
    function latestRoundData()
        external
        view
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound);
}

interface ICoinDecimals {
    function decimals() external view returns (uint8);
}

/// @title PotLists
/// @notice The pot of plan 08 part R (src/helpers/HumanRebate.sol) in a kit's pool lists, for script/MainnetKit.s.sol and
///         script/RobinhoodChain.s.sol alike. Pool lists are fixed when a pool opens, so the pot is named there or never:
///         - both lists (the curator-fee split and the swap-fee share) carry the same names and weights;
///         - every owner wallet of the private split file at 9/10 of its file weight, then the pot at 1,000 of 10,000;
///         - the weights sum to exactly 10,000, so the curator keeps nothing beside the lists.
///         The pot's daily cap per caller is 5 dollars' worth of each coin, in that coin's own units, from its Chainlink feed
///         at the moment the pool opens (the pot itself never reads a price).
library PotLists {
    using PoolIdLibrary for PoolKey;

    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    /// @notice The pot's weight on each list: a tenth of what the lists pay.
    uint16 internal constant POT_BPS = 1000;
    /// @notice The hook names at most eight wallets on a list; the pot is the eighth.
    uint256 internal constant MAX_OWNERS = 7;
    /// @notice What one caller may be paid back in a day, in dollars' worth of each coin.
    uint256 internal constant DAILY_DOLLARS = 5;

    /// @notice One list: the owner wallets at 9/10 of their file weights, then the pot. A file weight must be a multiple
    ///         of 10 basis points, so 9/10 of it is exact and the list sums to 10,000 with nothing rounded away.
    function build(address[] memory owners, uint256[] memory fileBps, address pot)
        internal
        pure
        returns (address[] memory to, uint16[] memory bps)
    {
        require(owners.length != 0 && owners.length <= MAX_OWNERS, "1 to 7 owner wallets: the pot is the eighth name");
        require(owners.length == fileBps.length, "as many weights as wallets");
        require(pot != address(0), "no pot");
        to = new address[](owners.length + 1);
        bps = new uint16[](owners.length + 1);
        uint256 file;
        uint256 total;
        for (uint256 i; i < owners.length; ++i) {
            require(
                fileBps[i] != 0 && fileBps[i] <= 10_000 && fileBps[i] % 10 == 0, "a weight of 10 to 10,000 bps, in tens"
            );
            require(owners[i] != pot, "the pot is not an owner wallet");
            to[i] = owners[i];
            bps[i] = uint16(fileBps[i] * 9 / 10);
            file += fileBps[i];
            total += bps[i];
        }
        require(file == 10_000, "the split file must sum to 10,000 basis points");
        to[owners.length] = pot;
        bps[owners.length] = POT_BPS;
        total += POT_BPS;
        require(total == 10_000, "the lists must sum to 10,000 basis points");
    }

    /// @notice Read back one list from the hook, against the file it was built from: the same wallets in the same order,
    ///         each owner at exactly 9/10 of its file weight, the pot last at exactly 1,000.
    function check(Store.Split memory got, address[] memory owners, uint256[] memory fileBps, address pot)
        internal
        pure
    {
        require(got.to.length == owners.length + 1 && got.bps.length == got.to.length, "the list's length");
        for (uint256 i; i < owners.length; ++i) {
            require(got.to[i] == owners[i], "an owner wallet moved");
            require(uint256(got.bps[i]) * 10 == fileBps[i] * 9, "an owner is not at 9/10 of its file weight");
        }
        require(got.to[owners.length] == pot, "the pot is not the last name");
        require(got.bps[owners.length] == 1000, "the pot is not at 1,000 of 10,000");
    }

    /// @notice 5 dollars' worth of `coin` (address(0) = the chain's native coin, 18 decimals) at its feed's last answer,
    ///         refused when the answer is not positive or older than `maxAge`.
    function dailyCap(address coin, address feed, uint256 maxAge) internal view returns (uint112) {
        (, int256 answer,, uint256 updatedAt,) = IUsdFeed(feed).latestRoundData();
        require(answer > 0 && updatedAt + maxAge >= block.timestamp, "the coin's feed is stale");
        uint256 coinDecimals = coin == address(0) ? 18 : ICoinDecimals(coin).decimals();
        uint256 cap = DAILY_DOLLARS * 10 ** coinDecimals * 10 ** IUsdFeed(feed).decimals() / uint256(answer);
        require(cap != 0 && cap <= type(uint112).max, "the cap does not fit");
        return uint112(cap);
    }

    // ---------------------------------------------------------------- gate G-R3, on a fork only
    // Sabotaged 2026-11-21 on an Ethereum fork (restored): HumanRebate's COLLECT counting one more turned the gate red at
    // "COLLECT did not move exactly what the hook credited the pot"; the pot's weight at POT_BPS + 1 made the hook refuse
    // the lists at stage 2 (BadSplit). Plan 08, G-R3.

    /// @notice What the hook owed the pot for one pool and what the pot held for it, before SETTLE UP and COLLECT, and the
    ///         share-list parts the hook logged for the pot from `fromBlock` (the fork's first own block) to `toBlock` (its
    ///         latest). Both are the chain's own block numbers, as its node counts them: on an Arbitrum chain (Robinhood
    ///         Chain) the EVM's `block.number` is Ethereum's block, so the caller passes the node's number there.
    struct Before {
        uint256 owed0;
        uint256 owed1;
        uint128 held0;
        uint128 held1;
        uint256 past0;
        uint256 past1;
        uint256 pastLogs;
    }

    /// @notice Read before the step, and refuse a credit the logs do not account for: what the hook owes the pot must be the
    ///         sum of every ShareCredited part it logged for the pot in this pool.
    function before(Mandate hook, HumanRebate pot, PoolKey memory k, uint256 fromBlock, uint256 toBlock)
        internal
        view
        returns (Before memory b)
    {
        PoolId id = k.toId();
        (b.owed0, b.owed1) = hook.owedOf(id, address(pot));
        (b.held0, b.held1) = pot.potOf(id);
        bytes32[] memory topics = new bytes32[](3);
        topics[0] = IMandate.ShareCredited.selector;
        topics[1] = PoolId.unwrap(id);
        topics[2] = bytes32(uint256(uint160(address(pot))));
        Vm.EthGetLogs[] memory logs = vm.eth_getLogs(fromBlock, toBlock, address(hook), topics);
        for (uint256 i; i < logs.length; ++i) {
            (uint256 a0, uint256 a1) = abi.decode(logs[i].data, (uint256, uint256));
            b.past0 += a0;
            b.past1 += a1;
        }
        b.pastLogs = logs.length;
        require(b.owed0 == b.past0 && b.owed1 == b.past1, "the hook owes the pot other than its ShareCredited logs say");
    }

    /// @notice After SETTLE UP and COLLECT (their logs recorded with vm.recordLogs): COLLECT moved exactly every part the hook
    ///         ever credited the pot in this pool, both coins, the pot's ledger for the pool grew by exactly that, and the
    ///         hook owes the pot nothing more. Returns what was credited in all.
    function afterCollect(Before memory b, Mandate hook, HumanRebate pot, PoolKey memory k, uint256 got0, uint256 got1)
        internal
        view
        returns (uint256 credited0, uint256 credited1, uint256 creditLogs)
    {
        PoolId id = k.toId();
        Vm.Log[] memory logs = vm.getRecordedLogs();
        credited0 = b.past0;
        credited1 = b.past1;
        creditLogs = b.pastLogs;
        for (uint256 i; i < logs.length; ++i) {
            Vm.Log memory l = logs[i];
            if (
                l.emitter != address(hook) || l.topics.length != 3 || l.topics[0] != IMandate.ShareCredited.selector
                    || l.topics[1] != PoolId.unwrap(id) || l.topics[2] != bytes32(uint256(uint160(address(pot))))
            ) continue;
            (uint256 a0, uint256 a1) = abi.decode(l.data, (uint256, uint256));
            credited0 += a0;
            credited1 += a1;
            ++creditLogs;
        }
        require(credited0 != 0 && credited1 != 0, "the swaps credited the pot nothing in one of the coins");
        require(got0 == credited0 && got1 == credited1, "COLLECT did not move exactly what the hook credited the pot");
        (uint128 held0, uint128 held1) = pot.potOf(id);
        require(
            held0 == b.held0 + got0 && held1 == b.held1 + got1,
            "the pot's ledger for the pool did not grow by what arrived"
        );
        (uint256 owed0, uint256 owed1) = hook.owedOf(id, address(pot));
        require(owed0 == 0 && owed1 == 0, "the hook still owes the pot after COLLECT");
    }
}
