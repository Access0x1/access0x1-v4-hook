// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {V4PoolManagerDeployer} from "hookmate/artifacts/V4PoolManager.sol";
import {Mandate} from "../../src/Mandate.sol";
import {ISources} from "../../src/interfaces/IReferencePrice.sol";
import {OneAddress, ICreateX} from "../../script/utils/OneAddress.sol";
import {CreateXCode} from "./CreateXCode.sol";

/// The kits' _deployOne, callable from a test, with CreateX seeing `as_` as its sender (a broadcast, as in the kits).
contract OneAddressHarness is OneAddress {
    function deployAs(address as_, string memory name, bytes memory creationCode, bytes memory args)
        external
        returns (address got)
    {
        vm.startBroadcast(as_);
        got = _deployOne(name, creationCode, args);
        vm.stopBroadcast();
    }

    function hookTry() external pure returns (uint256) {
        return HOOK_TRY;
    }

    function hook() external pure returns (address) {
        return HOOK;
    }

    function deployer() external pure returns (address) {
        return DEPLOYER;
    }

    function manifestNow() external view returns (string memory) {
        return manifest;
    }
}

/// ONE address for the hook (and every kit contract type) on every network (script/utils/OneAddress.sol). CreateX here is its
/// real runtime code (test/script/CreateXCode.sol, the code hash the four networks answered on 2026-11-29).
/// "Another network" in one test process: the state goes back to before the deployment, the chain id changes and another
/// PoolManager is deployed at another address, with another price source: everything a CREATE2 address would depend on.
contract OneAddressTest is Test {
    ICreateX internal constant CREATEX = ICreateX(0xba5Ed099633D3B313e4D5F7bdc1305d3c28ba5Ed);
    bytes32 internal constant CREATEX_CODEHASH = 0xbd8a7ea8cfca7b4e5f5041d7d4b17bc317c5ce42cfbc42066a00cf26b43eb53f;
    address internal constant DEPLOYER = 0xA121e1eF31BbF0826aa67dc01e7977e80Af58D73;
    address internal constant HOOK = 0x0e35514B94E46FBd75Db57606173f72B3E0628c8;

    OneAddressHarness internal one;
    address internal stranger = makeAddr("stranger");

    string[13] internal names = [
        "Mandate",
        "ChainlinkSource",
        "MandateStats",
        "HumanRebate",
        "TipJar",
        "FloorToDollars",
        "StockDoor",
        "StockGate",
        "StockLens",
        "StockShelf",
        "AgentFloat",
        "CredentialSbt", // World ID's badges (script/HumanStage.sol)
        "HumanCheck"
    ];

    function setUp() public {
        vm.etch(address(CREATEX), CreateXCode.RUNTIME);
        one = new OneAddressHarness();
    }

    function _hookArgs(IPoolManager manager, address source) internal pure returns (bytes memory) {
        return abi.encode(manager, ISources(source));
    }

    // ---- the fixture is CreateX, and the arithmetic is CreateX's ----

    function test_TheFixtureIsTheCreateXOnTheFourNetworks() public view {
        assertEq(CreateXCode.RUNTIME.length, 11_838, "CreateX's runtime code is 11,838 bytes on every network");
        assertEq(address(CREATEX).codehash, CREATEX_CODEHASH, "the fixture is not CreateX");
        one.checkCreateX();
    }

    function testFuzz_TheAddressIsWhatCreateXComputes(address who, string memory label, uint256 n) public view {
        bytes32 salt = one.oneSalt(who, label, n);
        // CreateX guards a salt that starts with its sender and has 0x00 next like this: no chain id in it
        bytes32 guarded = keccak256(abi.encodePacked(bytes32(uint256(uint160(who))), salt));
        assertEq(one.create3Address(who, salt), CREATEX.computeCreate3Address(guarded), "not CreateX's address");
    }

    /// The address arithmetic against where CreateX's real code puts a contract, for every type the kits deploy.
    function test_EveryTypeLandsWhereTheArithmeticSays_AndEachTypeHasItsOwnAddress() public {
        for (uint256 i; i < names.length; ++i) {
            bytes32 salt = one.saltOf(names[i]);
            assertEq(address(bytes20(salt)), DEPLOYER, "a salt does not start with the deployer");
            assertEq(uint8(salt[20]), 0, "byte 21 is not 0x00: the chain id would be mixed in");
            for (uint256 j; j < i; ++j) {
                assertTrue(one.addressOf(names[i]) != one.addressOf(names[j]), "two contract types share an address");
            }
        }
        // a contract with no constructor argument stands in for each type: the address never depends on the code
        uint256 before = vm.snapshotState();
        for (uint256 i = 1; i < names.length; ++i) {
            vm.revertToState(before);
            address got = one.deployAs(DEPLOYER, names[i], type(Empty).creationCode, "");
            assertEq(got, one.addressOf(names[i]), names[i]);
        }
    }

    // ---- the hook: its one address, mined once ----

    function test_TheHookConstant_IsTheMinedAddress_WithAllFourteenBits() public view {
        assertEq(one.hook(), HOOK, "the harness reads another constant");
        assertEq(one.deployer(), DEPLOYER, "the harness reads another deployer");
        assertEq(one.addressOf("Mandate"), HOOK, "the fixed salt does not give the fixed address");
        assertEq(uint160(HOOK) & Hooks.ALL_HOOK_MASK, 0x28C8, "the hook's address does not end in 0x28C8");
        assertTrue(uint160(HOOK) >> 152 != 0x91, "the hook's address starts with 0x91");
        // mined again from zero: the first try that fits is exactly the constant one (a miner that checks fewer bits stops earlier)
        (uint256 n, address mined) = one.mineHook(DEPLOYER);
        assertEq(n, one.hookTry(), "the constant try is not the first that fits every bit");
        assertEq(mined, HOOK, "the miner finds another address");
    }

    /// The hook, created through CreateX, on two "networks" with different PoolManagers and price sources: the same address,
    /// BaseHook's own permission check passes there (its constructor runs at that address), and each binds its own PoolManager.
    function test_TheHook_SameAddressOnTwoNetworks_WithDifferentPoolManagersAndSources() public {
        IPoolManager onEthereum = IPoolManager(V4PoolManagerDeployer.deploy(address(this)));
        // the second network's PoolManager: the same code at another address (enough to test where a hook LANDS; it is never
        // asked to open a pool here)
        IPoolManager onRobinhood = IPoolManager(makeAddr("Robinhood Chain's PoolManager"));
        vm.etch(address(onRobinhood), address(onEthereum).code);
        uint256 before = vm.snapshotState();
        vm.chainId(1);
        address a =
            one.deployAs(DEPLOYER, "Mandate", type(Mandate).creationCode, _hookArgs(onEthereum, makeAddr("source on 1")));
        assertEq(a, HOOK, "Ethereum");
        assertEq(address(Mandate(a).poolManager()), address(onEthereum), "Ethereum: PoolManager");
        assertEq(address(Mandate(a).sources()), makeAddr("source on 1"), "Ethereum: source");
        Hooks.validateHookPermissions(IHooks(a), Mandate(a).getHookPermissions()); // BaseHook's own check, again

        vm.revertToState(before);
        vm.chainId(4663);
        assertTrue(address(onRobinhood) != address(onEthereum), "the second network needs another PoolManager");
        assertEq(HOOK.code.length, 0, "the first network's hook is still here");
        address b = one.deployAs(
            DEPLOYER, "Mandate", type(Mandate).creationCode, _hookArgs(onRobinhood, makeAddr("gate on 4663"))
        );
        assertEq(b, a, "the hook's address differs between the two networks");
        assertEq(address(Mandate(b).poolManager()), address(onRobinhood), "Robinhood Chain: PoolManager");
        assertEq(address(Mandate(b).sources()), makeAddr("gate on 4663"), "Robinhood Chain: source");
        // the hook's own code sits at the address (a CREATE3 proxy is 16 bytes and sits elsewhere): nothing in front of it.
        // script/utils/code_match.py proves the rehearsal's code is the build's, byte for byte outside the immutables
        assertGt(b.code.length, 20_000, "the code at the address is not the hook's");
    }

    function test_TheManifest_NamesEachContractWithItsArguments() public {
        IPoolManager manager = IPoolManager(V4PoolManagerDeployer.deploy(address(this)));
        bytes memory args = _hookArgs(manager, makeAddr("source"));
        one.deployAs(DEPLOYER, "Mandate", type(Mandate).creationCode, args);
        assertEq(
            one.manifestNow(),
            string.concat("Mandate:", vm.toString(HOOK), ":", vm.toString(args), ";"),
            "the manifest does not name the hook with its arguments"
        );
    }

    // ---- who may take the address, and what is refused ----

    function test_AStrangerSendingTheOwnersSalt_LandsElsewhere() public {
        IPoolManager manager = IPoolManager(V4PoolManagerDeployer.deploy(address(this)));
        bytes memory initCode = abi.encodePacked(type(Mandate).creationCode, _hookArgs(manager, makeAddr("source")));
        bytes32 salt = one.saltOf("Mandate");
        vm.prank(stranger);
        try CREATEX.deployCreate3(salt, initCode) returns (address landed) {
            assertTrue(landed != HOOK, "a stranger landed on the owner's address");
        } catch {}
        assertEq(HOOK.code.length, 0, "something is at the owner's address");
        // and a stranger's own salt of the same rule is another address
        assertTrue(
            one.create3Address(stranger, one.oneSalt(stranger, "Mandate", one.hookTry())) != HOOK, "two accounts share it"
        );
        // the owner still gets it
        assertEq(one.deployAs(DEPLOYER, "Mandate", type(Mandate).creationCode, _hookArgs(manager, makeAddr("source"))), HOOK);
    }

    function test_RevertWhen_SentTwiceOnANetwork() public {
        IPoolManager manager = IPoolManager(V4PoolManagerDeployer.deploy(address(this)));
        bytes memory code = type(Mandate).creationCode;
        bytes memory args = _hookArgs(manager, makeAddr("source"));
        one.deployAs(DEPLOYER, "Mandate", code, args);
        vm.expectRevert(abi.encodeWithSelector(OneAddress.AlreadyDeployedAt.selector, "Mandate", HOOK));
        one.deployAs(DEPLOYER, "Mandate", code, args);
    }

    function test_RevertWhen_AnotherSenderRunsTheKit() public {
        IPoolManager manager = IPoolManager(V4PoolManagerDeployer.deploy(address(this)));
        bytes memory code = type(Mandate).creationCode;
        bytes memory args = _hookArgs(manager, makeAddr("source"));
        vm.expectRevert(); // CreateX takes the salt as another sender's and the contract lands elsewhere, or BaseHook refuses
        one.deployAs(stranger, "Mandate", code, args);
        assertEq(HOOK.code.length, 0, "something is at the owner's address");
    }

    function test_RevertWhen_TheNetworkHasNoCreateX_OrAnotherOne() public {
        vm.etch(address(CREATEX), hex"00");
        vm.expectRevert(abi.encodeWithSelector(OneAddress.NotTheCreateXThisKitKnows.selector, keccak256(hex"00")));
        one.checkCreateX();
        vm.etch(address(CREATEX), "");
        vm.expectRevert(OneAddress.NoCreateXOnThisNetwork.selector);
        one.checkCreateX();
    }
}

/// A contract with no constructor argument: where a type lands does not depend on its code.
contract Empty {}
