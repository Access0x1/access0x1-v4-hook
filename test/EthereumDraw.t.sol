// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {EthereumDraw} from "../script/EthereumDraw.s.sol";

/// What the Ethereum draw kit (script/EthereumDraw.s.sol) can prove without a fork: the Safe's batch is exactly the three calls, in
/// order, with the bytes written out here by hand (not through the script's own encoders), and every send refuses a chain that is
/// not Ethereum. The rest (the badge, the check, the subscription, one whole day) runs on a fork: bash script/mainnet.sh ethereum check draw.
contract EthereumDrawTest is Test {
    EthereumDraw internal kit;

    address internal constant BADGES = address(0xB4D6E5);
    address internal constant ISSUER = address(0x155);
    address internal constant JAR = address(0x7A2);
    address internal constant CHECK = address(0xC4EC);
    uint256 internal constant SUB = 0xDEADBEEF0001;

    function setUp() public {
        vm.chainId(31337);
        kit = new EthereumDraw();
    }

    function test_safeBatch_isGrantIssuer_thenSetHuman_thenSetSubscriptionPaidInEth() public view {
        EthereumDraw.Call[3] memory c = kit.safeCalls(BADGES, ISSUER, JAR, CHECK, SUB);
        assertEq(c[0].to, BADGES, "call 0 goes to the badges");
        assertEq(c[0].data, abi.encodeWithSignature("grantRole(bytes32,address)", keccak256("ISSUER_ROLE"), ISSUER));
        assertEq(c[1].to, JAR, "call 1 goes to the tip jar");
        assertEq(c[1].data, abi.encodeWithSignature("setHuman(address)", CHECK));
        assertEq(c[2].to, JAR, "call 2 goes to the tip jar");
        assertEq(c[2].data, abi.encodeWithSignature("setSubscription(uint256,bool)", SUB, true));
        for (uint256 i; i < 3; ++i) {
            assertEq(c[i].value, 0, "the Safe sends no ETH");
        }
    }

    function testFuzz_safeBatch_carriesTheGivenAddressesAndId(address b, address i, address j, address h, uint256 sub) public view {
        vm.assume(b != address(0) && i != address(0) && j != address(0) && h != address(0) && sub != 0);
        EthereumDraw.Call[3] memory c = kit.safeCalls(b, i, j, h, sub);
        assertEq(keccak256(c[0].data), keccak256(abi.encodeWithSignature("grantRole(bytes32,address)", keccak256("ISSUER_ROLE"), i)));
        assertEq(keccak256(c[1].data), keccak256(abi.encodeWithSignature("setHuman(address)", h)));
        assertEq(keccak256(c[2].data), keccak256(abi.encodeWithSignature("setSubscription(uint256,bool)", sub, true)));
        assertTrue(c[0].to == b && c[1].to == j && c[2].to == j);
    }

    function test_safeBatch_refusesAZeroAddressOrNoSubscription() public {
        vm.expectRevert(bytes("a zero address"));
        kit.safeCalls(address(0), ISSUER, JAR, CHECK, SUB);
        vm.expectRevert(bytes("a zero address"));
        kit.safeCalls(BADGES, address(0), JAR, CHECK, SUB);
        vm.expectRevert(bytes("a zero address"));
        kit.safeCalls(BADGES, ISSUER, address(0), CHECK, SUB);
        vm.expectRevert(bytes("a zero address"));
        kit.safeCalls(BADGES, ISSUER, JAR, address(0), SUB);
        vm.expectRevert(bytes("no subscription"));
        kit.safeCalls(BADGES, ISSUER, JAR, CHECK, 0);
    }

    function test_everySend_refusesThisTestChain() public {
        _refusedEverywhere();
    }

    /// @dev every chain id but 1 (Unichain Sepolia 1301 and Base 8453 included) is refused before anything is read or sent
    function testFuzz_everySend_refusesEveryChainButEthereum(uint64 id) public {
        vm.assume(id != 1);
        vm.chainId(id);
        _refusedEverywhere();
    }

    function _refusedEverywhere() internal {
        vm.expectRevert(bytes("Ethereum only"));
        kit.human();
        vm.expectRevert(bytes("Ethereum only"));
        kit.newSubscription();
        vm.expectRevert(bytes("Ethereum only"));
        kit.fundSubscription(SUB);
        vm.expectRevert(bytes("Ethereum only"));
        kit.safeBatch();
        vm.expectRevert(bytes("on a fork of Ethereum only (live: newSubscription, then fundSubscription)"));
        kit.subscription();
        vm.expectRevert(bytes("on a fork of Ethereum only"));
        kit.rehearseDraw();
    }

    /// @dev on Ethereum without FORK the fork-only paths still refuse: subscription() would fund an id the chain never gives
    function test_forkOnlyPaths_refuseEthereumWithoutFork() public {
        vm.chainId(1);
        vm.setEnv("FORK", "false");
        vm.expectRevert(bytes("on a fork of Ethereum only (live: newSubscription, then fundSubscription)"));
        kit.subscription();
        vm.expectRevert(bytes("on a fork of Ethereum only"));
        kit.rehearseDraw();
    }
}
