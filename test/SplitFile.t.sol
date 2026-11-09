// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {BaseScript} from "script/base/BaseScript.sol";
import {KitReader} from "test/utils/KitReader.sol";

/// @notice The curator split's private file (deployments/split.private.json, gitignored): the checks every script runs on
///         it before anything is simulated or sent (BaseScript._parseSplit), each refusal with its own message, and the
///         chains config.toml gives a split. The file's text is built here from made-up addresses: no test reads the
///         owner's file, and the real wallets never enter this repository.
contract SplitFileTest is Test {
    KitReader internal reader;
    string internal example;
    address internal deployer = makeAddr("deployer");
    address[5] internal who;

    function setUp() public {
        vm.chainId(130);
        reader = new KitReader();
        example = vm.readFile(string.concat(vm.projectRoot(), "/deployments/split.example.json"));
        for (uint256 i; i < 5; i++) {
            who[i] = makeAddr(string.concat("recipient ", vm.toString(i)));
        }
    }

    // ── the file's text ──────────────────────────────────────────────────────────────────────

    function _entry(string memory account, uint256 bps) internal pure returns (string memory) {
        return string.concat('{"account":"', account, '","bps":', vm.toString(bps), ',"label":"made up"}');
    }

    function _file(string[] memory accounts, uint256[] memory bps) internal pure returns (string memory j) {
        j = '{"recipients":[';
        for (uint256 i; i < accounts.length; i++) {
            j = string.concat(j, i == 0 ? "" : ",", _entry(accounts[i], bps[i]));
        }
        j = string.concat(j, "]}");
    }

    /// @dev Five made-up recipients at 20% each, with recipient `slot` replaced by `account` and its share by `share`.
    function _five(uint256 slot, string memory account, uint256 share) internal view returns (string memory) {
        string[] memory a = new string[](5);
        uint256[] memory b = new uint256[](5);
        for (uint256 i; i < 5; i++) {
            (a[i], b[i]) = (vm.toString(who[i]), 2000);
        }
        if (slot < 5) (a[slot], b[slot]) = (account, share);
        return _file(a, b);
    }

    function _refused(string memory json, string memory why) internal {
        vm.expectRevert(bytes(why));
        reader.parseSplit(json, example, deployer);
    }

    // ── a good file ──────────────────────────────────────────────────────────────────────────

    function test_fiveRealLookingWalletsPass() public view {
        BaseScript.SplitEntry[] memory e = reader.parseSplit(_five(9, "", 0), example, deployer);
        assertEq(e.length, 5, "five recipients");
        uint256 sum;
        for (uint256 i; i < 5; i++) {
            assertEq(e[i].account, who[i], "recipient in file order");
            assertEq(e[i].label, "made up", "the label is read");
            sum += e[i].bps;
        }
        assertEq(sum, 10_000, "the shares sum to 10,000");
    }

    /// @dev Any shares of 10,000 over five distinct made-up wallets pass, in the file's order.
    function testFuzz_anyFiveSharesOfTenThousandPass(uint16 a, uint16 b, uint16 c, uint16 d) public view {
        uint256[] memory s = new uint256[](5);
        s[0] = bound(a, 1, 9996);
        s[1] = bound(b, 1, 9997 - s[0]);
        s[2] = bound(c, 1, 9998 - s[0] - s[1]);
        s[3] = bound(d, 1, 9999 - s[0] - s[1] - s[2]);
        s[4] = 10_000 - s[0] - s[1] - s[2] - s[3];
        string[] memory w = new string[](5);
        for (uint256 i; i < 5; i++) {
            w[i] = vm.toString(who[i]);
        }
        BaseScript.SplitEntry[] memory e = reader.parseSplit(_file(w, s), example, deployer);
        for (uint256 i; i < 5; i++) {
            assertEq(e[i].bps, s[i], "share as written");
        }
    }

    // ── each refusal ─────────────────────────────────────────────────────────────────────────

    function test_theExampleFileItselfIsRefused() public {
        _refused(example, "split file: recipient 0 is a placeholder: write the real wallet");
    }

    function test_anExampleAddressLeftInIsRefused() public {
        _refused(
            _five(3, "0x1000000000000000000000000000000000000004", 2000),
            "split file: recipient 3 is a placeholder: write the real wallet"
        );
    }

    function test_aRepeatedDigitPlaceholderIsRefused() public {
        _refused(
            _five(1, "0x1111111111111111111111111111111111111111", 2000),
            "split file: recipient 1 is a placeholder: write the real wallet"
        );
        _refused(
            _five(2, "0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF", 2000),
            "split file: recipient 2 is a placeholder: write the real wallet"
        );
    }

    function test_theZeroAddressIsRefused() public {
        _refused(
            _five(4, "0x0000000000000000000000000000000000000000", 2000), "split file: recipient 4 is the zero address"
        );
    }

    function test_theDeployerIsRefused() public {
        _refused(_five(2, vm.toString(deployer), 2000), "split file: recipient 2 is the deployer");
    }

    // ── a recipient that cannot pass shares on ───────────────────────────────────────────────

    function test_aCuratorSplitAsRecipientIsRefused() public {
        address sibling = address(new SplitLike());
        _refused(
            _five(2, vm.toString(sibling), 2000), "split file: recipient 2 is a curator split: it cannot pass shares on"
        );
    }

    function test_aSafeLikeContractAsRecipientPasses() public {
        address safe = address(new SafeLike());
        BaseScript.SplitEntry[] memory e = reader.parseSplit(_five(2, vm.toString(safe), 2000), example, deployer);
        assertEq(e[2].account, safe, "a contract with no split() view is a fine recipient");
    }

    function test_aContractThatRevertsOnEverythingPasses() public {
        address bad = address(new Reverter());
        BaseScript.SplitEntry[] memory e = reader.parseSplit(_five(0, vm.toString(bad), 2000), example, deployer);
        assertEq(e[0].account, bad, "only an answer shaped like split() is refused");
    }

    function test_aDuplicateIsRefused() public {
        _refused(_five(3, vm.toString(who[0]), 2000), "split file: recipient 3 is a duplicate");
    }

    function test_sharesNotSummingToTenThousandAreRefused() public {
        _refused(_five(0, vm.toString(who[0]), 1999), "split file: the shares sum to 9999, not 10000");
        _refused(_five(0, vm.toString(who[0]), 2001), "split file: the shares sum to 10001, not 10000");
    }

    function test_aZeroShareIsRefused() public {
        _refused(_five(1, vm.toString(who[1]), 0), "split file: recipient 1 has a zero share");
    }

    function test_somethingNotAnAddressIsRefused() public {
        _refused(_five(0, "WALLET_ONE", 2000), "split file: recipient 0 is not an address");
        _refused(
            _five(0, "0x10000000000000000000000000000000000000", 2000), "split file: recipient 0 is not an address"
        );
    }

    function test_noneOrMoreThanEightAreRefused() public {
        _refused('{"recipients":[]}', "split file: 1 to 8 recipients");
        string[] memory a = new string[](9);
        uint256[] memory b = new uint256[](9);
        for (uint256 i; i < 9; i++) {
            (a[i], b[i]) = (vm.toString(makeAddr(string.concat("nine ", vm.toString(i)))), i == 0 ? 2000 : 1000);
        }
        _refused(_file(a, b), "split file: 1 to 8 recipients");
        _refused('{"wallets":[]}', "split file: no recipients list");
    }

    // ── which chains have a split ────────────────────────────────────────────────────────────

    /// @dev Unichain mainnet names the private file and one split per hook (they differ: a split serves one hook); every
    ///      other chain names no split, so its curator stays the sender of 01 (the testnets) and nothing changes there.
    function test_onlyUnichainMainnetHasSplits() public {
        assertEq(reader.splitFile(), "deployments/split.private.json", "130's split_file");
        address routed = reader.chainCurator(false);
        address cow = reader.chainCurator(true);
        assertTrue(routed != address(0) && cow != address(0), "130 names both splits");
        assertTrue(routed != cow, "one split per hook");
        uint256[5] memory others = [uint256(1301), 84532, 421614, 46630, 31337];
        for (uint256 i; i < others.length; i++) {
            vm.chainId(others[i]);
            KitReader r = new KitReader();
            assertEq(r.splitFile(), "", "a testnet names no split_file");
            assertEq(r.chainCurator(false), address(0), "a testnet names no curator");
            assertEq(r.chainCurator(true), address(0), "a testnet names no CoW curator");
        }
    }
}

/// @dev Answers split() like CuratorSplit does: two (empty) arrays.
contract SplitLike {
    function split() external pure returns (address[] memory a, uint16[] memory b) {
        return (a, b);
    }
}

/// @dev A Safe-shaped contract: no split() view, a payable fallback.
contract SafeLike {
    fallback() external payable {}
}

contract Reverter {
    fallback() external payable {
        revert("no");
    }
}
