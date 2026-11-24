// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {EthereumDraw} from "../script/EthereumDraw.s.sol";

/// What the Ethereum draw kit (script/EthereumDraw.s.sol) can prove without a fork: the Safe's batch is exactly the four calls (three
/// with no pot), in order, with the bytes written out here by hand (not through the script's own encoders); the subscription's floor
/// is the formula with the coordinator's own numbers, and a lane the coordinator never registered is refused; a pot that already
/// names a check is refused; and every send refuses a chain that is not Ethereum. The chain's own state is stood in by mocked calls
/// here; the rest (the badge, the check, the subscription, one whole day, a stop part way and its resume) runs on a fork:
/// bash script/mainnet.sh ethereum check draw.
contract EthereumDrawTest is Test {
    EthereumDraw internal kit;

    address internal constant BADGES = address(0xB4D6E5);
    address internal constant ISSUER = address(0x155);
    address internal constant JAR = address(0x7A2);
    address internal constant CHECK = address(0xC4EC);
    address internal constant POT = address(0x9075);
    address internal constant SAFE = address(0x5AFE5AFE);
    address internal constant CO = address(0xC00D);
    address internal constant DEPLOYER = address(0xDE91);
    bytes32 internal constant KEY_HASH = keccak256("a 200 gwei lane");
    uint256 internal constant SUB = 0xDEADBEEF0001;

    // the bytes, by hand (cast calldata, 2026-11-24)
    bytes internal constant GRANT_ISSUER =
        hex"2f2ff15d114e74f6ea3bd819998f78687bfcb11b140da08e9b7d222fa9c1f1ba1f2aa1220000000000000000000000000000000000000000000000000000000000000155";
    bytes internal constant SET_HUMAN = hex"ca14fcd7000000000000000000000000000000000000000000000000000000000000c4ec";
    bytes internal constant SET_SUBSCRIPTION_IN_ETH =
        hex"083e7cb60000000000000000000000000000000000000000000000000000deadbeef00010000000000000000000000000000000000000000000000000000000000000001";

    function setUp() public {
        vm.chainId(31337);
        kit = new EthereumDraw();
    }

    // ------------------------------------------------------------ the Safe's batch

    function test_safeBatch_withThePot_isGrantIssuer_jarSetHuman_jarSetSubscriptionInEth_potSetHuman() public view {
        EthereumDraw.Call[] memory c = kit.safeCalls(BADGES, ISSUER, JAR, CHECK, SUB, POT);
        assertEq(c.length, 4, "four calls with a pot");
        assertEq(c[0].to, BADGES, "call 0 goes to the badges");
        assertEq(c[0].data, GRANT_ISSUER);
        assertEq(c[1].to, JAR, "call 1 goes to the tip jar");
        assertEq(c[1].data, SET_HUMAN);
        assertEq(c[2].to, JAR, "call 2 goes to the tip jar");
        assertEq(c[2].data, SET_SUBSCRIPTION_IN_ETH);
        assertEq(c[3].to, POT, "call 3 goes to the pot");
        assertEq(c[3].data, SET_HUMAN, "the pot names the same check");
        for (uint256 i; i < 4; ++i) {
            assertEq(c[i].value, 0, "the Safe sends no ETH");
        }
    }

    function test_safeBatch_withNoPot_isTheFirstThreeCalls() public view {
        EthereumDraw.Call[] memory c = kit.safeCalls(BADGES, ISSUER, JAR, CHECK, SUB, address(0));
        assertEq(c.length, 3, "three calls with no pot");
        assertEq(c[0].data, GRANT_ISSUER);
        assertEq(c[1].data, SET_HUMAN);
        assertEq(c[2].data, SET_SUBSCRIPTION_IN_ETH);
        assertTrue(c[0].to == BADGES && c[1].to == JAR && c[2].to == JAR);
    }

    function testFuzz_safeBatch_carriesTheGivenAddressesAndId(address b, address i, address j, address h, uint256 sub, address p)
        public
        view
    {
        vm.assume(b != address(0) && i != address(0) && j != address(0) && h != address(0) && sub != 0 && p != j);
        EthereumDraw.Call[] memory c = kit.safeCalls(b, i, j, h, sub, p);
        assertEq(c.length, p == address(0) ? 3 : 4);
        assertEq(keccak256(c[0].data), keccak256(abi.encodeWithSignature("grantRole(bytes32,address)", keccak256("ISSUER_ROLE"), i)));
        assertEq(keccak256(c[1].data), keccak256(abi.encodeWithSignature("setHuman(address)", h)));
        assertEq(keccak256(c[2].data), keccak256(abi.encodeWithSignature("setSubscription(uint256,bool)", sub, true)));
        assertTrue(c[0].to == b && c[1].to == j && c[2].to == j);
        if (p != address(0)) {
            assertEq(c[3].to, p);
            assertEq(keccak256(c[3].data), keccak256(abi.encodeWithSignature("setHuman(address)", h)));
        }
    }

    function test_safeBatch_refusesAZeroAddressNoSubscriptionOrThePotAsTheJar() public {
        vm.expectRevert(bytes("a zero address"));
        kit.safeCalls(address(0), ISSUER, JAR, CHECK, SUB, POT);
        vm.expectRevert(bytes("a zero address"));
        kit.safeCalls(BADGES, address(0), JAR, CHECK, SUB, POT);
        vm.expectRevert(bytes("a zero address"));
        kit.safeCalls(BADGES, ISSUER, address(0), CHECK, SUB, POT);
        vm.expectRevert(bytes("a zero address"));
        kit.safeCalls(BADGES, ISSUER, JAR, address(0), SUB, POT);
        vm.expectRevert(bytes("no subscription"));
        kit.safeCalls(BADGES, ISSUER, JAR, CHECK, 0, POT);
        vm.expectRevert(bytes("the pot is the tip jar"));
        kit.safeCalls(BADGES, ISSUER, JAR, CHECK, SUB, JAR);
    }

    function test_safeBatch_fromTheChain_printsFourCalls() public {
        _chain();
        _batchEnv();
        _potNames(address(0), SAFE);
        kit.safeBatch();
    }

    function test_safeBatch_refusesAPotThatAlreadyNamesACheck() public {
        _chain();
        _batchEnv();
        _potNames(address(0xC4EC2), SAFE);
        vm.expectRevert(bytes("the pot already names a check"));
        kit.safeBatch();
    }

    function test_safeBatch_refusesAPotOfAnotherSafe() public {
        _chain();
        _batchEnv();
        _potNames(address(0), address(0xBAD5AFE));
        vm.expectRevert(bytes("the pot's Safe is not the jar's Safe"));
        kit.safeBatch();
    }

    // ------------------------------------------------------------ the floor

    /// @dev the coordinator's config read at block 26,487,143 (gasAfterPaymentCalculation 38,900, native premium 24%), the 200 gwei
    ///      lane, the jar's 100,000 callback: (38,900 + 101,660 + 100,000) * 200 gwei * 124 / 100, worked by hand
    function test_fundFloor_handNumbers() public view {
        assertEq(kit.FULFIL_GAS(), 101_660, "the measured fulfilment gas");
        assertEq(kit.fundFloor(38_900, 100_000, 200 gwei, 24), 59_658_880_000_000_000);
        assertEq(kit.fundFloor(37_185, 100_000, 200 gwei, 24), 59_233_560_000_000_000);
        assertEq(kit.fundFloor(38_900, 100_000, 200 gwei, 0), 48_112_000_000_000_000, "no premium: one answer at the lane's max");
    }

    /// @dev the premium is added on the whole cost, never rounded away: floor = cost + cost * premium / 100, and never under one answer
    function testFuzz_fundFloor_isOneAnswerAtTheLanesMaxPlusThePremium(uint32 after_, uint32 cb, uint64 price, uint8 premium) public view {
        uint256 cost = (uint256(after_) + 101_660 + cb) * price;
        uint256 f = kit.fundFloor(after_, cb, price, premium);
        assertEq(f, cost + cost * premium / 100);
        assertGe(f, cost);
    }

    function test_fundFloorOnChain_readsTheCoordinatorsConfigTheLaneAndTheJarsCallback() public {
        _chain();
        assertEq(kit.fundFloorOnChain(), 59_658_880_000_000_000);
    }

    function test_fundFloorOnChain_refusesALaneTheCoordinatorNeverRegistered() public {
        _chain();
        vm.mockCall(CO, abi.encodeWithSignature("s_provingKeys(bytes32)", KEY_HASH), abi.encode(false, uint64(0)));
        vm.expectRevert(bytes("the jar's key hash is not a lane the coordinator registered"));
        kit.fundFloorOnChain();
    }

    function test_checkFund_refusesUnderTheFloor_takesTheFloor() public {
        _chain();
        vm.expectRevert(bytes("FUND_WEI is under the floor (FLOOR_WEI above)"));
        kit.checkFund(59_658_880_000_000_000 - 1);
        vm.expectRevert(bytes("FUND_WEI: the subscription's balance in wei"));
        kit.checkFund(0);
        kit.checkFund(59_658_880_000_000_000);
    }

    // ------------------------------------------------------------ Ethereum only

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
        vm.expectRevert(bytes("Ethereum only"));
        kit.fundFloorOnChain();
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

    // ------------------------------------------------------------ the chain, stood in by mocked calls

    /// @dev every test that touches the environment writes the same values (forge runs tests in parallel, one process environment)
    function _chain() internal {
        vm.chainId(1);
        vm.setEnv("TIPJAR", vm.toString(JAR));
        vm.setEnv("SAFE", vm.toString(SAFE));
        vm.etch(JAR, hex"00");
        vm.etch(CO, hex"00");
        vm.mockCall(JAR, abi.encodeWithSignature("safe()"), abi.encode(SAFE));
        vm.mockCall(JAR, abi.encodeWithSignature("coordinator()"), abi.encode(CO));
        vm.mockCall(JAR, abi.encodeWithSignature("keyHash()"), abi.encode(KEY_HASH));
        vm.mockCall(JAR, abi.encodeWithSignature("CALLBACK_GAS()"), abi.encode(uint32(100_000)));
        vm.mockCall(
            CO,
            abi.encodeWithSignature("s_config()"),
            abi.encode(uint16(3), uint32(2_500_000), false, uint32(0), uint32(38_900), uint32(0), uint32(0), uint8(24), uint8(20))
        );
        vm.mockCall(CO, abi.encodeWithSignature("s_provingKeys(bytes32)", KEY_HASH), abi.encode(true, uint64(200 gwei)));
    }

    function _batchEnv() internal {
        vm.setEnv("BADGES", vm.toString(BADGES));
        vm.setEnv("CHECK", vm.toString(CHECK));
        vm.setEnv("ISSUER", vm.toString(ISSUER));
        vm.setEnv("SUB_ID", vm.toString(SUB));
        vm.setEnv("POT", vm.toString(POT));
        vm.etch(BADGES, hex"00");
        vm.etch(CHECK, hex"00");
        vm.mockCall(BADGES, abi.encodeWithSignature("hasRole(bytes32,address)", bytes32(0), SAFE), abi.encode(true));
        vm.mockCall(CHECK, abi.encodeWithSignature("badges()"), abi.encode(BADGES));
        vm.mockCall(CHECK, abi.encodeWithSignature("credType()"), abi.encode(keccak256("access0x1.human")));
        address[] memory consumers = new address[](1);
        consumers[0] = JAR;
        vm.mockCall(
            CO,
            abi.encodeWithSignature("getSubscription(uint256)", SUB),
            abi.encode(uint96(0), uint96(59_658_880_000_000_000), uint64(0), DEPLOYER, consumers)
        );
    }

    function _potNames(address check, address safe) internal {
        vm.etch(POT, hex"00");
        vm.mockCall(POT, abi.encodeWithSignature("safe()"), abi.encode(safe));
        vm.mockCall(POT, abi.encodeWithSignature("human()"), abi.encode(check));
    }
}
