// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {HookTestBase} from "test/utils/HookTestBase.sol";
import {MockReference} from "test/utils/MockReference.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";
import {VolatilityStrategy} from "src/VolatilityStrategy.sol";
import {CuratorSplit} from "src/CuratorSplit.sol";

/// @dev Random calls on a split that curates a real pool. Before and after every call it reads the split's balance and
///      every candidate's, and counts a violation whenever a share leaves the split outside a release, reaches anyone
///      but a recipient of the split in force, or a release leaves shares behind or pays other than the rule.
contract SplitHandler is HookTestBase {
    using PoolIdLibrary for PoolKey;

    uint160 internal constant FLAGS = 0x28C0;

    Access0x1V4Hook public hook;
    CuratorSplit public split;
    MockReference internal ref;
    PoolKey internal key;
    uint256 internal sid;
    address internal owner = makeAddr("split owner");
    address internal donor = makeAddr("donor");
    address internal stranger = makeAddr("stranger");
    address internal lp = makeAddr("lp");
    address[] internal candidates;

    uint256 public violations;
    uint256 public released;
    uint256 public releases;
    uint256 public gifts;

    function shareId() external view returns (uint256) {
        return sid;
    }

    function candidateAt(uint256 i) external view returns (address) {
        return candidates[i];
    }

    /// @dev The world: v4, the routed hook, a split of five curating one pool, an LP and a donor holding shares.
    function init() external {
        _deployV4();
        ref = new MockReference();
        address where = _flagAddress(FLAGS | (uint160(1) << 20));
        _place(abi.encodePacked(type(Access0x1V4Hook).creationCode, abi.encode(manager, ref, false)), where);
        hook = Access0x1V4Hook(payable(where));
        for (uint256 i; i < 10; i++) {
            candidates.push(makeAddr(string.concat("candidate ", vm.toString(i))));
        }
        address[] memory a = new address[](5);
        uint16[] memory w = new uint16[](5);
        for (uint256 i; i < 5; i++) {
            (a[i], w[i]) = (candidates[i], 2000);
        }
        split = new CuratorSplit(hook, owner, a, w);
        key = PoolKey(currency0, currency1, FEE, TICK_SPACING, IHooks(address(hook)));
        sid = uint256(PoolId.unwrap(key.toId()));
        Access0x1V4Hook.Rules memory r;
        (r.curator, r.minMove, r.feeBps, r.vestPeriod, r.capStart, r.capMax) =
        (address(split), 60, 2000, 7 days, 1e36, 1e36);
        Access0x1Compass.Bounds memory b;
        (b.strategy, b.wMin, b.wMax, b.oMax, b.maxAge) =
        (address(new VolatilityStrategy(600, 2)), 600, 6000, 300, 1 hours);
        vm.prank(owner);
        split.openPool(key, r, b);
        address[2] memory people = [lp, donor];
        for (uint256 i; i < 2; i++) {
            MockERC20(Currency.unwrap(currency0)).mint(people[i], 1e30);
            MockERC20(Currency.unwrap(currency1)).mint(people[i], 1e30);
            vm.startPrank(people[i]);
            MockERC20(Currency.unwrap(currency0)).approve(address(hook), type(uint256).max);
            MockERC20(Currency.unwrap(currency1)).approve(address(hook), type(uint256).max);
            hook.deposit(key, 1e21, type(uint256).max, type(uint256).max);
            vm.stopPrank();
        }
        hook.checkpoint(key); // the high-water mark
        candidates.push(donor);
        candidates.push(stranger);
        candidates.push(lp);
    }

    function _snap() internal view returns (uint256 inSplit, uint256[] memory b) {
        inSplit = hook.balanceOf(address(split), sid);
        b = new uint256[](candidates.length);
        for (uint256 i; i < candidates.length; i++) {
            b[i] = hook.balanceOf(candidates[i], sid);
        }
    }

    function _isRecipient(address a) internal view returns (bool, uint16) {
        (address[] memory r, uint16[] memory w) = split.split();
        for (uint256 i; i < r.length; i++) {
            if (r[i] == a) return (true, w[i]);
        }
        return (false, 0);
    }

    /// @dev Outside a release nothing may leave the split, and no candidate's balance may change except the donor's.
    function _checkNoOutflow(uint256 s0, uint256[] memory b0, bool donorMay) internal {
        (uint256 s1, uint256[] memory b1) = _snap();
        if (s1 < s0) violations++;
        for (uint256 i; i < candidates.length; i++) {
            if (donorMay && candidates[i] == donor) continue;
            if (b1[i] != b0[i]) violations++;
        }
    }

    /// @dev After a release: the split is empty; only current recipients gained; and when nothing vested in during the
    ///      call (`exact`), each gained exactly its share of what the split held.
    function _checkRelease(uint256 s0, uint256[] memory b0, bool exact) internal {
        (uint256 s1, uint256[] memory b1) = _snap();
        if (s1 != 0) violations++;
        uint256 total;
        for (uint256 i; i < candidates.length; i++) {
            (bool r,) = _isRecipient(candidates[i]);
            if (b1[i] < b0[i]) violations++;
            uint256 gain = b1[i] - (b1[i] < b0[i] ? b1[i] : b0[i]);
            if (!r && gain != 0) violations++;
            total += gain;
        }
        if (exact) {
            if (total != s0) violations++;
            (address[] memory rs, uint16[] memory w) = split.split();
            for (uint256 j = 1; j < rs.length; j++) {
                for (uint256 i; i < candidates.length; i++) {
                    if (candidates[i] == rs[j] && b1[i] - b0[i] != s0 * w[j] / 10_000) violations++;
                }
            }
        }
        released += total;
        releases++;
    }

    // ── actions ──────────────────────────────────────────────────────────────────────────────

    function gift(uint256 amount) external {
        uint256 have = hook.balanceOf(donor, sid);
        if (have == 0) return;
        amount = bound(amount, 1, have);
        (uint256 s0, uint256[] memory b0) = _snap();
        vm.prank(donor);
        hook.transfer(address(split), sid, amount);
        _checkNoOutflow(s0, b0, true);
        if (hook.balanceOf(address(split), sid) != s0 + amount) violations++;
        gifts++;
    }

    function setSplit(uint256 seed) external {
        uint256 n = bound(seed, 1, 8);
        address[] memory a = new address[](n);
        uint16[] memory w = new uint16[](n);
        uint256 left = 10_000;
        uint256 start = uint256(keccak256(abi.encode(seed))) % 10;
        for (uint256 i; i < n; i++) {
            a[i] = candidates[(start + i) % 10];
            uint256 most = left - (n - 1 - i);
            w[i] = uint16(i == n - 1 ? left : bound(uint256(keccak256(abi.encode(seed, i))), 1, most));
            left -= w[i];
        }
        (uint256 s0, uint256[] memory b0) = _snap();
        vm.prank(owner);
        split.setSplit(a, w);
        _checkNoOutflow(s0, b0, false);
    }

    function release(uint256 who) external {
        (uint256 s0, uint256[] memory b0) = _snap();
        vm.prank(candidates[who % candidates.length]);
        split.release(key.toId());
        _checkRelease(s0, b0, true);
    }

    /// @dev Trade, let time pass, then one call crystallises, vests and pays.
    function earnAndRelease(uint256 rounds, uint256 dt) external {
        rounds = bound(rounds, 0, 3);
        for (uint256 i; i < rounds; i++) {
            _swap(key, true, 1e19);
            _swap(key, false, 1e19);
        }
        vm.warp(block.timestamp + bound(dt, 0, 8 days));
        vm.roll(block.number + 1);
        (uint256 s0, uint256[] memory b0) = _snap();
        split.checkpointAndRelease(key);
        _checkRelease(s0, b0, false);
    }

    /// @dev Everything a stranger could try on the split's shares, each refused; nothing moves.
    function strangerTries(uint256 amount) external {
        (uint256 s0, uint256[] memory b0) = _snap();
        address[] memory a = new address[](1);
        uint16[] memory w = new uint16[](1);
        (a[0], w[0]) = (stranger, 10_000);
        vm.startPrank(stranger);
        try split.setSplit(a, w) {
            violations++;
        } catch {}
        try split.rescue(IERC20(address(hook)), stranger, amount) {
            violations++;
        } catch {}
        try hook.transferFrom(address(split), stranger, sid, bound(amount, 1, type(uint128).max)) {
            violations++;
        } catch {}
        try split.transferOwnership(stranger) {
            violations++;
        } catch {}
        vm.stopPrank();
        _checkNoOutflow(s0, b0, false);
    }
}

/// @notice The split's one promise, after every random call (256 sequences of 50): its shares leave only by a release,
///         only to the recipients of the split in force, every release empties it, and a plain release pays each
///         recipient exactly its share.
contract CuratorSplitInvariantTest is HookTestBase {
    SplitHandler internal handler;

    function setUp() public {
        handler = new SplitHandler();
        handler.init();
        targetContract(address(handler));
        bytes4[] memory s = new bytes4[](5);
        (s[0], s[1], s[2], s[3], s[4]) =
        (
            SplitHandler.gift.selector,
            SplitHandler.setSplit.selector,
            SplitHandler.release.selector,
            SplitHandler.earnAndRelease.selector,
            SplitHandler.strangerTries.selector
        );
        targetSelector(FuzzSelector({addr: address(handler), selectors: s}));
    }

    function invariant_sharesLeaveOnlyByReleaseToTheRecipients() public view {
        assertEq(handler.violations(), 0, "a share left the split another way, or reached someone else");
    }

    /// @dev Every share that ever reached a recipient came through a release: what the recipients hold is what was
    ///      released, since nothing else ever paid them and they never spend in this run.
    function invariant_recipientsHoldExactlyWhatWasReleased() public view {
        uint256 total;
        for (uint256 i; i < 10; i++) {
            total += handler.hook().balanceOf(handler.candidateAt(i), handler.shareId());
        }
        assertEq(total, handler.released(), "recipients hold other than what was released");
    }

    function afterInvariant() external view {
        // The run did something: a sequence that never released proves nothing.
        assertGt(handler.releases(), 0, "no release in the run");
    }
}
