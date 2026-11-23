// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {Fixture} from "./utils/Fixture.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Store} from "../src/libraries/Store.sol";
import {HumanRebate} from "../src/helpers/HumanRebate.sol";
import {PotLists} from "../script/utils/PotLists.sol";

/// The library's functions behind external calls, so a refusal can be expected.
contract PotListsHarness {
    function build(address[] memory owners, uint256[] memory fileBps, address pot)
        external
        pure
        returns (address[] memory, uint16[] memory)
    {
        return PotLists.build(owners, fileBps, pot);
    }

    function check(Store.Split memory got, address[] memory owners, uint256[] memory fileBps, address pot) external pure {
        PotLists.check(got, owners, fileBps, pot);
    }

    function dailyCap(address coin, address feed, uint256 maxAge) external view returns (uint112) {
        return PotLists.dailyCap(coin, feed, maxAge);
    }
}

/// A Chainlink USD feed as far as the cap reads it.
contract StubFeed {
    int256 public answer;
    uint8 public decimals;
    uint256 public updatedAt;

    function set(int256 answer_, uint8 decimals_, uint256 updatedAt_) external {
        (answer, decimals, updatedAt) = (answer_, decimals_, updatedAt_);
    }

    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        return (1, answer, updatedAt, updatedAt, 1);
    }
}

/// A coin with 6 decimals (USDC, EURC).
contract SixDecimalCoin {
    function decimals() external pure returns (uint8) {
        return 6;
    }
}

/// G-R3 from the outside, without a chain: the kit's lists name every owner wallet at 9/10 of its file weight and the pot
/// last at exactly 1,000 of 10,000; a list read back from the hook in any other shape is refused; the pot's daily cap is 5
/// dollars' worth of each coin in that coin's own units.
contract PotListsTest is Test {
    PotListsHarness h = new PotListsHarness();
    address pot = makeAddr("pot");
    address a = makeAddr("owner a");
    address b = makeAddr("owner b");
    uint256 constant NOW = 1_800_000_000;
    uint256 constant AGE = 90_000;

    function _two(address x, address y) internal pure returns (address[] memory o) {
        o = new address[](2);
        (o[0], o[1]) = (x, y);
    }

    function _w(uint256 x, uint256 y) internal pure returns (uint256[] memory w) {
        w = new uint256[](2);
        (w[0], w[1]) = (x, y);
    }

    function _split(address[] memory to, uint16 b0, uint16 b1, uint16 b2) internal pure returns (Store.Split memory s) {
        uint16[] memory bps = new uint16[](3);
        (bps[0], bps[1], bps[2]) = (b0, b1, b2);
        s = Store.Split(to, bps);
    }

    function _three(address x, address y, address z) internal pure returns (address[] memory o) {
        o = new address[](3);
        (o[0], o[1], o[2]) = (x, y, z);
    }

    function test_build_twoOwnersAtNineTenths_thePotLastAtATenth() public view {
        (address[] memory to, uint16[] memory bps) = h.build(_two(a, b), _w(5000, 5000), pot);
        assertEq(to.length, 3);
        assertEq(to[0], a);
        assertEq(to[1], b);
        assertEq(to[2], pot);
        assertEq(uint256(bps[0]), 4500);
        assertEq(uint256(bps[1]), 4500);
        assertEq(uint256(bps[2]), 1000);
    }

    /// Any split of 1 to 7 wallets in tens of basis points: the built list sums to 10,000, every owner is at exactly 9/10,
    /// the pot is last at 1,000, and the read-back check accepts what was built.
    function testFuzz_build_anySplitInTens_sumsTo10000_andChecksBack(uint256 n, uint256 seed) public view {
        n = bound(n, 1, 7);
        address[] memory owners = new address[](n);
        uint256[] memory w = new uint256[](n);
        uint256 left = 1000; // tens of basis points
        for (uint256 i; i < n; ++i) {
            owners[i] = address(uint160(0x1000 + i));
            uint256 tens = i == n - 1 ? left : bound(uint256(keccak256(abi.encode(seed, i))), 1, left - (n - 1 - i));
            w[i] = tens * 10;
            left -= tens;
        }
        (address[] memory to, uint16[] memory bps) = h.build(owners, w, pot);
        uint256 sum;
        for (uint256 i; i < bps.length; ++i) {
            sum += bps[i];
        }
        assertEq(sum, 10_000);
        for (uint256 i; i < n; ++i) {
            assertEq(uint256(bps[i]) * 10, w[i] * 9);
        }
        assertEq(to[n], pot);
        assertEq(uint256(bps[n]), 1000);
        h.check(Store.Split(to, bps), owners, w, pot);
    }

    function test_build_refusesEightOwners_oddWeights_aShortFile_andThePotAsAnOwner() public {
        address[] memory eight = new address[](8);
        uint256[] memory w8 = new uint256[](8);
        for (uint256 i; i < 8; ++i) {
            eight[i] = address(uint160(0x2000 + i));
            w8[i] = 1250;
        }
        vm.expectRevert(bytes("1 to 7 owner wallets: the pot is the eighth name"));
        h.build(eight, w8, pot);
        vm.expectRevert(bytes("1 to 7 owner wallets: the pot is the eighth name"));
        h.build(new address[](0), new uint256[](0), pot);
        vm.expectRevert(bytes("as many weights as wallets"));
        h.build(_two(a, b), new uint256[](1), pot);
        vm.expectRevert(bytes("a weight of 10 to 10,000 bps, in tens"));
        h.build(_two(a, b), _w(5005, 4995), pot);
        vm.expectRevert(bytes("a weight of 10 to 10,000 bps, in tens"));
        h.build(_two(a, b), _w(10_000, 0), pot);
        vm.expectRevert(bytes("the split file must sum to 10,000 basis points"));
        h.build(_two(a, b), _w(5000, 4990), pot);
        vm.expectRevert(bytes("the pot is not an owner wallet"));
        h.build(_two(a, pot), _w(5000, 5000), pot);
        vm.expectRevert(bytes("no pot"));
        h.build(_two(a, b), _w(5000, 5000), address(0));
    }

    function test_check_refusesAPotAt1001_andAt999() public {
        address[] memory to = _three(a, b, pot);
        h.check(_split(to, 4500, 4500, 1000), _two(a, b), _w(5000, 5000), pot);
        vm.expectRevert(bytes("the pot is not at 1,000 of 10,000"));
        h.check(_split(to, 4500, 4500, 1001), _two(a, b), _w(5000, 5000), pot);
        vm.expectRevert(bytes("the pot is not at 1,000 of 10,000"));
        h.check(_split(to, 4500, 4500, 999), _two(a, b), _w(5000, 5000), pot);
    }

    function test_check_refusesAnOwnerOffItsWeight_aMovedName_andTheWrongLength() public {
        vm.expectRevert(bytes("an owner is not at 9/10 of its file weight"));
        h.check(_split(_three(a, b, pot), 4600, 4400, 1000), _two(a, b), _w(5000, 5000), pot);
        vm.expectRevert(bytes("an owner wallet moved"));
        h.check(_split(_three(b, a, pot), 4500, 4500, 1000), _two(a, b), _w(5000, 5000), pot);
        vm.expectRevert(bytes("the pot is not the last name"));
        h.check(_split(_three(a, b, makeAddr("other")), 4500, 4500, 1000), _two(a, b), _w(5000, 5000), pot);
        uint16[] memory two = new uint16[](2);
        (two[0], two[1]) = (5000, 5000);
        vm.expectRevert(bytes("the list's length"));
        h.check(Store.Split(_two(a, b), two), _two(a, b), _w(5000, 5000), pot);
    }

    function test_dailyCap_isFiveDollarsOfEachCoin_inItsOwnUnits() public {
        vm.warp(NOW);
        StubFeed eth = new StubFeed();
        eth.set(300_012_345_678, 8, NOW); // 3,000.12345678 dollars
        assertEq(uint256(h.dailyCap(address(0), address(eth), AGE)), 1_666_598_082_389_064); // 5e26 / 300012345678, in wei
        StubFeed usdc = new StubFeed();
        usdc.set(99_995_000, 8, NOW); // 0.99995 dollars
        assertEq(uint256(h.dailyCap(address(new SixDecimalCoin()), address(usdc), AGE)), 5_000_250); // 5e14 / 99995000
    }

    function test_dailyCap_refusesAStaleFeed_andAnAnswerThatIsNotPositive() public {
        vm.warp(NOW);
        StubFeed f = new StubFeed();
        f.set(300_000_000_000, 8, NOW - AGE); // exactly at the age: still counts
        assertGt(uint256(h.dailyCap(address(0), address(f), AGE)), 0);
        f.set(300_000_000_000, 8, NOW - AGE - 1);
        vm.expectRevert(bytes("the coin's feed is stale"));
        h.dailyCap(address(0), address(f), AGE);
        f.set(0, 8, NOW);
        vm.expectRevert(bytes("the coin's feed is stale"));
        h.dailyCap(address(0), address(f), AGE);
        f.set(-1, 8, NOW);
        vm.expectRevert(bytes("the coin's feed is stale"));
        h.dailyCap(address(0), address(f), AGE);
    }
}

/// The lists on a real pool: what the kit builds opens a pool whose two lists read back as built; and a list the hook would
/// take (owners and pot still summing to 10,000, the pot at 1,001) is refused only by the kit's read-back, which is why the
/// kit reads both lists back after every open.
contract PotListsPoolTest is Fixture {
    using PoolIdLibrary for PoolKey;

    PotListsHarness h;
    HumanRebate pot;
    address owner = makeAddr("owner");

    function setUp() public override {
        super.setUp();
        h = new PotListsHarness();
        pot = new HumanRebate(hook, makeAddr("safe"));
    }

    function test_theKitsLists_openAPool_andReadBackAsBuilt() public {
        address[] memory owners = new address[](1);
        owners[0] = owner;
        uint256[] memory w = new uint256[](1);
        w[0] = 10_000;
        (address[] memory to, uint16[] memory bps) = h.build(owners, w, address(pot));
        Store.Settings memory s = _settings();
        s.shareBps = 1000;
        vm.prank(curator);
        hook.openWith(key, s, 1200, Store.Lists(to, bps, to, bps));
        h.check(hook.splitOf(id), owners, w, address(pot));
        h.check(hook.shareOf(id), owners, w, address(pot));
        assertEq(uint256(hook.shareOf(id).bps[1]), 1000);
    }

    function test_aPotAt1001_isTakenByTheHook_butRefusedByTheKitsReadBack() public {
        address[] memory to = new address[](2);
        uint16[] memory bps = new uint16[](2);
        (to[0], to[1], bps[0], bps[1]) = (owner, address(pot), 8999, 1001);
        Store.Settings memory s = _settings();
        s.shareBps = 1000;
        vm.prank(curator);
        hook.openWith(key, s, 1200, Store.Lists(to, bps, to, bps));
        address[] memory owners = new address[](1);
        owners[0] = owner;
        uint256[] memory w = new uint256[](1);
        w[0] = 10_000;
        Store.Split memory got = hook.shareOf(id);
        vm.expectRevert(bytes("an owner is not at 9/10 of its file weight"));
        h.check(got, owners, w, address(pot));
    }
}
