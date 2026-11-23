// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {Store} from "../src/libraries/Store.sol";
import {StrategyRegistry} from "../src/helpers/StrategyRegistry.sol";

/// A verifier with a mood: 0 no, 1 yes, 2 revert, 3 burn gas, 4 answers 2, 5 answers 33 bytes, 6 answers nothing,
/// 7 says yes only after spending far more than the 30,000-gas allowance.
contract Verifier {
    uint8 public mood = 1;

    function set(uint8 m) external {
        mood = m;
    }

    function allowed(address) external view returns (bool) {
        uint8 m = mood;
        if (m == 1) return true;
        if (m == 2) revert("no");
        if (m == 3) while (true) {}
        if (m == 4) {
            assembly {
                mstore(0, 2)
                return(0, 32)
            }
        }
        if (m == 5) {
            assembly {
                mstore(0, 1)
                mstore(32, 0)
                return(0, 33)
            }
        }
        if (m == 6) {
            assembly {
                return(0, 0)
            }
        }
        if (m == 7) {
            uint256 x;
            for (uint256 i; i < 2000; ++i) x = uint256(keccak256(abi.encode(x, i)));
            return x != 0 || x == 0;
        }
        return false;
    }
}

/// M8, the gate, from the outside: who may put money IN, asked about the account that will HOLD the shares, and
/// never asked by anything that takes money out. A gated or close-only pool takes liquidity only through JOIN.
contract MandateGateTest is Fixture {
    using PoolIdLibrary for PoolKey;

    PoolModifyLiquidityTest lp;

    function setUp() public override {
        super.setUp();
        lp = new PoolModifyLiquidityTest(manager);
    }

    // ---- a small Merkle tree, built the way OpenZeppelin's MerkleProof checks it ----

    function _leaf(address a) internal pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode(a))));
    }

    function _pair(bytes32 x, bytes32 y) internal pure returns (bytes32) {
        return x < y ? keccak256(abi.encode(x, y)) : keccak256(abi.encode(y, x));
    }

    /// A root over alice and bob, and each one's proof (the other's leaf).
    function _two() internal view returns (bytes32 root, bytes32[] memory forAlice, bytes32[] memory forBob) {
        root = _pair(_leaf(alice), _leaf(bob));
        forAlice = new bytes32[](1);
        forAlice[0] = _leaf(bob);
        forBob = new bytes32[](1);
        forBob[0] = _leaf(alice);
    }

    function _openList(bytes32 root) internal {
        Store.Settings memory s = _settings();
        s.gate = 1;
        s.gateRoot = root;
        _openPool(key, s, 1200);
    }

    function _openVerifier(address v) internal {
        Store.Settings memory s = _settings();
        s.gate = 2;
        s.gateVerifier = v;
        _openPool(key, s, 1200);
    }

    function _joinTo(address payer, address holder, uint256 shares) internal {
        vm.prank(payer);
        hook.join(key, shares, type(uint256).max, type(uint256).max, holder, block.timestamp);
    }

    function _outside(PoolKey memory k) internal {
        token0.mint(address(this), 1e30);
        token1.mint(address(this), 1e30);
        token0.approve(address(lp), type(uint256).max);
        token1.approve(address(lp), type(uint256).max);
        lp.modifyLiquidity(k, ModifyLiquidityParams(-600, 600, 1e18, 0), "");
    }

    // ---- OPEN ----

    function test_open_refusesEveryGateThatDoesNotFitItsKind() public {
        Verifier v = new Verifier();
        Store.Settings memory s = _settings();
        uint8[7] memory kinds = [3, 1, 1, 2, 2, 0, 0];
        bytes32[7] memory roots = [bytes32(0), bytes32(0), bytes32(uint256(1)), bytes32(0), bytes32(uint256(1)), bytes32(uint256(1)), bytes32(0)];
        address[7] memory vs = [address(0), address(0), address(v), makeAddr("eoa"), address(v), address(0), address(v)];
        for (uint256 i; i < 7; ++i) {
            (s.gate, s.gateRoot, s.gateVerifier) = (kinds[i], roots[i], vs[i]);
            vm.prank(curator);
            vm.expectRevert(IMandate.BadGate.selector);
            hook.open(key, s, 1200);
        }
        assertEq(hook.settingsOf(id).curator, address(0));
    }

    // ---- LIST ----

    function test_list_onlyAnAdmittedHolderJoins_andAnyoneMaySendTheProof() public {
        (bytes32 root, bytes32[] memory forAlice,) = _two();
        _openList(root);
        _fund(alice);
        vm.prank(alice);
        vm.expectRevert(IMandate.NotAllowed.selector);
        hook.join(key, 1e18, type(uint256).max, type(uint256).max, alice, block.timestamp);

        vm.expectEmit(true, true, false, false, address(hook));
        emit IMandate.Admitted(id, alice);
        vm.prank(stranger);
        hook.admit(key, alice, forAlice);
        assertTrue(hook.admittedOf(id, alice));
        assertFalse(hook.admittedOf(id, stranger));
        _join(alice, 1e18);
        assertGt(_shares(alice), 0);
    }

    function test_list_refusesAWrongProof_aZeroElement_aNodeProof_andAnUnlistedAccount() public {
        // four accounts, so the tree has inner nodes
        address carol = makeAddr("carol");
        address dave = makeAddr("dave");
        bytes32 left = _pair(_leaf(alice), _leaf(bob));
        bytes32 right = _pair(_leaf(carol), _leaf(dave));
        _openList(_pair(left, right));

        bytes32[] memory p = new bytes32[](2);
        (p[0], p[1]) = (_leaf(bob), right);
        // alice's proof does not admit bob or a stranger
        vm.expectRevert(IMandate.BadProof.selector);
        hook.admit(key, bob, p);
        vm.expectRevert(IMandate.BadProof.selector);
        hook.admit(key, stranger, p);
        // a proof that stops at a node (the node is not a leaf of anyone)
        bytes32[] memory short = new bytes32[](1);
        short[0] = right;
        vm.expectRevert(IMandate.BadProof.selector);
        hook.admit(key, alice, short);
        // a zero element is refused even where it would not matter
        bytes32[] memory z = new bytes32[](3);
        (z[0], z[1], z[2]) = (_leaf(bob), right, bytes32(0));
        vm.expectRevert(IMandate.BadProof.selector);
        hook.admit(key, alice, z);
        // the right proof works, twice, harmlessly
        hook.admit(key, alice, p);
        hook.admit(key, alice, p);
        assertTrue(hook.admittedOf(id, alice));
        assertFalse(hook.admittedOf(id, bob));
    }

    function test_list_refusesAZeroSibling_evenWhereTheTreeWasPaddedWithZero() public {
        // three accounts, the odd one padded with a zero: carol's proof is valid to MerkleProof, and still refused
        address carol = makeAddr("carol");
        bytes32 left = _pair(_leaf(alice), _leaf(bob));
        _openList(_pair(left, _pair(_leaf(carol), bytes32(0))));
        bytes32[] memory forCarol = new bytes32[](2);
        (forCarol[0], forCarol[1]) = (bytes32(0), left);
        vm.expectRevert(IMandate.BadProof.selector);
        hook.admit(key, carol, forCarol);
        assertFalse(hook.admittedOf(id, carol));
    }

    function test_admit_refusesAPoolWithoutAList_andAnUnknownPool() public {
        bytes32[] memory none = new bytes32[](0);
        vm.expectRevert(IMandate.UnknownPool.selector);
        hook.admit(key, alice, none);
        _open();
        vm.expectRevert(IMandate.BadGate.selector);
        hook.admit(key, alice, none);
    }

    function testFuzz_list_admitsExactlyTheListedAccounts(address who) public {
        vm.assume(who != alice && who != bob);
        (bytes32 root, bytes32[] memory forAlice, bytes32[] memory forBob) = _two();
        _openList(root);
        vm.expectRevert(IMandate.BadProof.selector);
        hook.admit(key, who, forAlice);
        vm.expectRevert(IMandate.BadProof.selector);
        hook.admit(key, who, forBob);
        hook.admit(key, bob, forBob);
        assertTrue(hook.admittedOf(id, bob));
        assertFalse(hook.admittedOf(id, who));
    }

    // ---- who is asked: the holder, never the payer (D2) ----

    function test_theGateAsksTheHolder_notThePayer() public {
        (bytes32 root, bytes32[] memory forAlice,) = _two();
        _openList(root);
        hook.admit(key, alice, forAlice);
        _fund(alice);
        _fund(stranger);
        // an admitted payer cannot buy shares for someone who is not
        vm.prank(alice);
        vm.expectRevert(IMandate.NotAllowed.selector);
        hook.join(key, 1e18, type(uint256).max, type(uint256).max, stranger, block.timestamp);
        // anyone may pay for an admitted holder
        _joinTo(stranger, alice, 1e18);
        assertGt(_shares(alice), 0);
        assertEq(_shares(stranger), 0);
    }

    function test_switch_intoAGatedPool_asksTheHolder() public {
        _open();
        PoolKey memory other = _keyWith(FEE, 10);
        (bytes32 root, bytes32[] memory forAlice,) = _two();
        Store.Settings memory s = _settings();
        (s.gate, s.gateRoot) = (1, root);
        _openPool(other, s, 1200);
        _fund(stranger);
        _join(stranger, 1e18);
        vm.prank(stranger);
        vm.expectRevert(IMandate.NotAllowed.selector);
        hook.switchPool(key, other, 5e17, 1e17, 0, 0, block.timestamp);
        // alice, admitted there, may switch in
        _fund(alice);
        _join(alice, 1e18);
        hook.admit(other, alice, forAlice);
        vm.prank(alice);
        hook.switchPool(key, other, 5e17, 1e17, 0, 0, block.timestamp);
        assertGt(hook.balanceOf(alice, uint256(bytes32(abi.encode(other.toId())))), 0);
    }

    // ---- VERIFIER ----

    function test_verifier_onlyTheExactYesLetsMoneyIn() public {
        Verifier v = new Verifier();
        _openVerifier(address(v));
        _fund(alice);
        uint8[6] memory nos = [0, 2, 3, 4, 5, 6];
        for (uint256 i; i < 6; ++i) {
            v.set(nos[i]);
            vm.prank(alice);
            vm.expectRevert(IMandate.NotAllowed.selector);
            hook.join(key, 1e18, type(uint256).max, type(uint256).max, alice, block.timestamp);
        }
        v.set(1);
        _join(alice, 1e18);
        assertGt(_shares(alice), 0);
    }

    function test_verifier_aYesThatNeedsMoreThanItsAllowanceIsANo() public {
        Verifier v = new Verifier();
        _openVerifier(address(v));
        _fund(alice);
        v.set(7);
        assertTrue(v.allowed(alice)); // given all the gas, it says yes
        vm.prank(alice);
        vm.expectRevert(IMandate.NotAllowed.selector);
        hook.join(key, 1e18, type(uint256).max, type(uint256).max, alice, block.timestamp);
    }

    function test_verifier_revokedAfterJoining_stopsTheNextDeposit_andNothingOnTheWayOut() public {
        Verifier v = new Verifier();
        _openVerifier(address(v));
        _fund(alice);
        _join(alice, 1e18);
        v.set(2); // the credential registry now reverts
        vm.prank(alice);
        vm.expectRevert(IMandate.NotAllowed.selector);
        hook.join(key, 1e17, type(uint256).max, type(uint256).max, alice, block.timestamp);
        // a share transfer is not gated, and every way out still works
        uint256 shareId = uint256(bytes32(abi.encode(id)));
        vm.prank(alice);
        hook.transfer(bob, shareId, 1e17);
        _exit(alice, 5e17);
        _exit(bob, 1e17);
        vm.warp(block.timestamp + 30 days); // with no live price at all
        _exit(alice, _shares(alice));
        assertEq(_shares(alice), 0);
        assertEq(_shares(bob), 0);
    }

    // ---- outside liquidity ----

    function test_outsideLiquidity_refusedInAGatedPool_acceptedInAnOpenOne() public {
        (bytes32 root,,) = _two();
        _openList(root);
        vm.expectRevert();
        this.addOutside(key);

        PoolKey memory other = _keyWith(FEE, 10);
        _openPool(other, _settings(), 1200);
        _outside(other); // an ungated pool still takes it
    }

    function test_outsideLiquidity_refusedOnceThePoolIsCloseOnly() public {
        address safe = makeAddr("safe");
        address[] memory first = new address[](1);
        first[0] = curator;
        StrategyRegistry registry = new StrategyRegistry(safe, first);
        Store.Settings memory s = _settings();
        s.registry = address(registry);
        _openPool(key, s, 1200);
        _outside(key); // listed: accepted
        vm.prank(safe);
        registry.propose(curator, false);
        vm.warp(block.timestamp + 48 hours);
        registry.execute(curator, false);
        vm.expectRevert();
        this.addOutside(key);
    }

    /// External so a revert inside the PoolManager's wrapped error can be expected around it.
    function addOutside(PoolKey memory k) external {
        _outside(k);
    }

    function test_theHookSaysWhyOutsideLiquidityIsRefused() public {
        (bytes32 root,,) = _two();
        _openList(root);
        vm.prank(address(manager));
        vm.expectRevert(IMandate.OutsideLiquidity.selector);
        hook.beforeAddLiquidity(address(lp), key, ModifyLiquidityParams(-600, 600, 1e18, 0), "");
    }
}
