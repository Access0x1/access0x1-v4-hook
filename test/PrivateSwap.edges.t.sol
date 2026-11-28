// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Mandate} from "../src/Mandate.sol";
import {PrivateSwap, IEligibility} from "../src/helpers/PrivateSwap.sol";

/// A token that keeps 1% of every transfer.
contract KeepsAFee is MockERC20("Fee", "FEE", 18) {
    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        super.transferFrom(from, to, amount);
        balanceOf[to] -= amount / 100;
        return true;
    }
}

/// An eligibility contract that answers two words to everything: a wrong shape, so a no.
contract TwoWords {
    fallback() external {
        assembly {
            mstore(0, 1)
            mstore(0x20, 1)
            return(0, 0x40)
        }
    }
}

/// Restricts nothing, and says every account is eligible.
contract Everyone is IEligibility {
    function restricted(address) external pure returns (bool) {
        return false;
    }

    function eligible(address) external pure returns (bool) {
        return true;
    }
}

/// A wallet contract that seals, runs with ETH, and refuses any ETH sent back to it.
contract RefusesEth {
    function bind(PrivateSwap d, bytes32 tag, uint64 t, uint64 e, bytes calldata sig) external {
        d.bind(tag, t, e, sig);
    }

    function seal(PrivateSwap d, bytes32 c) external {
        d.seal(c);
    }

    function run(PrivateSwap d, PrivateSwap.Order calldata o, bytes32 salt) external payable {
        d.run{value: msg.value}(address(this), o, salt);
    }

    receive() external payable {
        revert("no");
    }
}

/// The refusals and edges the black-box tests do not reach (each found unrun by script/coverage.sh on 2026-11-22).
contract PrivateSwapEdgesTest is Fixture {
    using PoolIdLibrary for PoolKey;

    PrivateSwap desk;
    uint256 constant ISSUER_KEY = 0xA11CE;
    address safe = makeAddr("safe");
    address payee = makeAddr("payee");
    bytes32 constant TAG = keccak256("person-one");
    bytes32 constant SALT = keccak256("salt");

    function setUp() public override {
        super.setUp();
        _open();
        _fund(alice);
        _join(alice, 1e18);
        desk = new PrivateSwap(hook, vm.addr(ISSUER_KEY), safe, IEligibility(address(0)));
        token0.mint(bob, 1e30);
        token1.mint(bob, 1e30);
        vm.startPrank(bob);
        token0.approve(address(desk), type(uint256).max);
        token1.approve(address(desk), type(uint256).max);
        vm.stopPrank();
        vm.roll(100);
    }

    function _sig(PrivateSwap d, address wallet, bytes32 tag, uint64 t, uint64 e) internal view returns (bytes memory) {
        bytes32 domain = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256("PrivateSwap"),
                keccak256("1"),
                block.chainid,
                address(d)
            )
        );
        bytes32 s = keccak256(
            abi.encode(keccak256("PrivateBinding(address wallet,bytes32 tag,uint64 issuedAt,uint64 expiresAt)"), wallet, tag, t, e)
        );
        (uint8 v, bytes32 r, bytes32 ss) = vm.sign(ISSUER_KEY, keccak256(abi.encodePacked("\x19\x01", domain, s)));
        return abi.encodePacked(r, ss, v);
    }

    function _bind(PrivateSwap d, address wallet) internal {
        uint64 t = uint64(block.timestamp);
        bytes memory sig = _sig(d, wallet, TAG, t, t + 1 days);
        vm.prank(wallet);
        d.bind(TAG, t, t + 1 days, sig);
    }

    function _order(PoolKey memory k, bool zeroForOne, uint128 amountIn) internal view returns (PrivateSwap.Order memory) {
        return PrivateSwap.Order(k, zeroForOne, amountIn, 0, payee, uint64(block.timestamp + 1 hours));
    }

    function _sealAs(PrivateSwap d, address wallet, PrivateSwap.Order memory o) internal returns (bytes32 c) {
        c = d.commitmentOf(o, SALT);
        vm.prank(wallet);
        d.seal(c);
    }

    /// The desk keeps no money between calls (src/helpers/PrivateSwap.sol:33): after every call, refused or not, it holds
    /// neither of the pool's tokens and no native ETH.
    function _holdsNothing(PrivateSwap d) internal view {
        assertEq(token0.balanceOf(address(d)), 0, "token0 stayed in the desk");
        assertEq(token1.balanceOf(address(d)), 0, "token1 stayed in the desk");
        assertEq(address(d).balance, 0, "ETH stayed in the desk");
    }

    /// The same, and none of a third coin the test moved either.
    function _holdsNothing(PrivateSwap d, MockERC20 extra) internal view {
        assertEq(extra.balanceOf(address(d)), 0, "the extra token stayed in the desk");
        _holdsNothing(d);
    }

    // ---- the constructor ----

    function test_constructor_refusesAHookWithoutCode_aZeroIssuerOrGuardian_andAnEligibilityWithoutCode() public {
        address me = address(this);
        vm.expectRevert(PrivateSwap.BadSetup.selector);
        new PrivateSwap(Mandate(makeAddr("nothing")), me, safe, IEligibility(address(0)));
        vm.expectRevert(PrivateSwap.BadSetup.selector);
        new PrivateSwap(hook, address(0), safe, IEligibility(address(0)));
        vm.expectRevert(PrivateSwap.BadSetup.selector);
        new PrivateSwap(hook, me, address(0), IEligibility(address(0)));
        vm.expectRevert(PrivateSwap.BadSetup.selector);
        new PrivateSwap(hook, me, safe, IEligibility(makeAddr("no code")));
        _holdsNothing(desk);
    }

    // ---- the hash, tied to the app side ----

    /// The same vector as the fleet swap-pay package (private.test.ts), whose expected hash came from
    /// cast abi-encode, then cast keccak: one hash, three independent computations.
    /// Its hook is the earlier Unichain Sepolia test deployment's (replaced 2026-11-28, docs/ON-CHAIN.md): kept, the vector is shared.
    function test_commitmentOf_isTheOneTheAppsComputeAndCastComputes() public {
        vm.chainId(1301);
        address at = 0x00000000000000000000000000000000000D35c0;
        vm.etch(at, address(desk).code);
        PoolKey memory k = PoolKey(
            Currency.wrap(address(0)),
            Currency.wrap(0x31d0220469e10c4E71834a79b1f276d740d3768F),
            0x800000,
            20,
            IHooks(0x2a66693F77B68fefAF8C4d4f5646FEa3618968C8)
        );
        PrivateSwap.Order memory o = PrivateSwap.Order(k, true, 1e15, 2e6, 0x1111111111111111111111111111111111111111, 1_800_003_600);
        assertEq(PrivateSwap(at).commitmentOf(o, bytes32(uint256(7))), 0xc3ab06681ec1256f5f172e45e9134a5bafb9c124fee7575b1b227ab08d50d7f8);
        assertEq(PrivateSwap(at).commitmentOf(o, bytes32(uint256(7))), keccak256(abi.encode(uint256(1301), at, o, bytes32(uint256(7)))));
        _holdsNothing(PrivateSwap(at));
        _holdsNothing(desk);
    }

    // ---- bind, seal, cancel, block ----

    function test_aZeroTag_isRefusedEverywhere() public {
        uint64 t = uint64(block.timestamp);
        vm.expectRevert(PrivateSwap.BadTag.selector);
        desk.bind(bytes32(0), t, t + 1 days, "");
        vm.prank(safe);
        vm.expectRevert(PrivateSwap.BadTag.selector);
        desk.blockTag(bytes32(0), bytes32(0));
        _holdsNothing(desk);
    }

    function test_theSameSealTwice_andCancellingNothing_areRefused() public {
        _bind(desk, bob);
        vm.prank(bob);
        desk.seal(keccak256("c"));
        vm.prank(bob);
        vm.expectRevert(PrivateSwap.AlreadySealed.selector);
        desk.seal(keccak256("c"));
        vm.prank(bob);
        vm.expectRevert(PrivateSwap.NoSeal.selector);
        desk.cancel(keccak256("never"));
        _holdsNothing(desk);
    }

    // ---- run's refusals ----

    function test_run_pastTheOrdersDeadline_isRefused() public {
        _bind(desk, bob);
        PrivateSwap.Order memory o = _order(key, true, 1e9);
        o.deadline = uint64(block.timestamp + 10);
        _sealAs(desk, bob, o);
        vm.roll(block.number + 1);
        vm.warp(block.timestamp + 11);
        vm.expectRevert(PrivateSwap.PastDeadline.selector);
        desk.run(bob, o, SALT);
        _holdsNothing(desk);
    }

    function test_run_ofNothing_orToNobody_isRefused() public {
        _bind(desk, bob);
        PrivateSwap.Order memory zero = _order(key, true, 0);
        PrivateSwap.Order memory nobody = _order(key, true, 1e9);
        nobody.to = address(0);
        _sealAs(desk, bob, zero);
        _sealAs(desk, bob, nobody);
        vm.roll(block.number + 1);
        vm.expectRevert(PrivateSwap.BadOrder.selector);
        desk.run(bob, zero, SALT);
        vm.expectRevert(PrivateSwap.BadOrder.selector);
        desk.run(bob, nobody, SALT);
        _holdsNothing(desk);
    }

    function test_run_withEthForATokenIn_isRefused() public {
        _bind(desk, bob);
        PrivateSwap.Order memory o = _order(key, true, 1e9);
        _sealAs(desk, bob, o);
        vm.roll(block.number + 1);
        vm.deal(bob, 1 ether);
        vm.prank(bob);
        vm.expectRevert(PrivateSwap.WrongValue.selector);
        desk.run{value: 1}(bob, o, SALT);
        _holdsNothing(desk);
    }

    function test_run_withATokenThatKeepsAFee_isRefused() public {
        KeepsAFee fee = new KeepsAFee();
        (address a, address b) = address(fee) < address(token1) ? (address(fee), address(token1)) : (address(token1), address(fee));
        PoolKey memory k = PoolKey(Currency.wrap(a), Currency.wrap(b), FEE, SPACING, IHooks(address(hook)));
        _openPool(k, _settings(), 1200);
        fee.mint(bob, 1e30);
        vm.prank(bob);
        fee.approve(address(desk), type(uint256).max);
        _bind(desk, bob);
        PrivateSwap.Order memory o = _order(k, a == address(fee), 1e9);
        _sealAs(desk, bob, o);
        vm.roll(block.number + 1);
        vm.expectRevert(PrivateSwap.ShortArrival.selector);
        desk.run(bob, o, SALT);
        _holdsNothing(desk, fee);
    }

    function test_unlockCallback_fromAnyoneButThePoolManager_isRefused() public {
        vm.expectRevert(PrivateSwap.NotManager.selector);
        desk.unlockCallback("");
        _holdsNothing(desk);
    }

    // ---- eligibility answers in the wrong shape ----

    function test_anEligibilityThatAnswersTwoWords_isANo() public {
        PrivateSwap d = new PrivateSwap(hook, vm.addr(ISSUER_KEY), safe, IEligibility(address(new TwoWords())));
        vm.startPrank(bob);
        token0.approve(address(d), type(uint256).max);
        vm.stopPrank();
        _bind(d, bob);
        PrivateSwap.Order memory o = _order(key, true, 1e9);
        _sealAs(d, bob, o);
        vm.roll(block.number + 1);
        vm.expectRevert(PrivateSwap.NotEligible.selector);
        d.run(bob, o, SALT);
        _holdsNothing(d);
    }

    // ---- G14: fuzzed amounts, ERC-20 either way, the desk keeps nothing ----

    /// Any amount either way, up to far more than the range holds (the swap then stops at the price limit and the rest
    /// goes back): the wallet pays exactly what the pool used, the recipient gets what the run returned, the desk keeps nothing.
    function testFuzz_tokenRun_anyAmountEitherWay_theDeskKeepsNothing(uint128 amountIn, bool zeroForOne) public {
        amountIn = uint128(bound(amountIn, 1, 1e30));
        _bind(desk, bob);
        PrivateSwap.Order memory o = _order(key, zeroForOne, amountIn);
        _sealAs(desk, bob, o);
        vm.roll(block.number + 1);
        (MockERC20 tin, MockERC20 tout) = zeroForOne ? (token0, token1) : (token1, token0);
        uint256 inBefore = tin.balanceOf(bob);
        uint256 poolBefore = tin.balanceOf(address(manager));
        uint256 got = desk.run(bob, o, SALT);
        uint256 spent = inBefore - tin.balanceOf(bob);
        assertLe(spent, amountIn, "the wallet paid more than amountIn");
        assertEq(tin.balanceOf(address(manager)) - poolBefore, spent, "the wallet paid other than what the pool took");
        assertEq(tout.balanceOf(payee), got, "the recipient was not paid what the run returned");
        _holdsNothing(desk);
    }
}

/// Native ETH edges: ETH is never a restricted token, the part of the ETH the pool does not use goes back to the wallet, and a
/// wallet that refuses it makes the whole run revert.
contract PrivateSwapNativeEdgesTest is Fixture {
    using PoolIdLibrary for PoolKey;

    uint256 constant ISSUER_KEY = 0xA11CE;
    address safe = makeAddr("safe");
    address payee = makeAddr("payee");
    bytes32 constant TAG = keccak256("person-one");
    bytes32 constant SALT = keccak256("salt");

    function setUp() public override {
        super.setUp();
        key.currency0 = Currency.wrap(address(0));
        key.currency1 = Currency.wrap(address(token1));
        id = key.toId();
        _open();
        vm.deal(alice, 1e30);
        token1.mint(alice, 1e36);
        vm.prank(alice);
        token1.approve(address(hook), type(uint256).max);
        vm.prank(alice);
        hook.join{value: 1e24}(key, 1e18, 1e24, type(uint256).max, alice, block.timestamp);
        vm.roll(100);
    }

    function _sig(PrivateSwap d, address wallet, uint64 t, uint64 e) internal view returns (bytes memory) {
        bytes32 domain = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256("PrivateSwap"),
                keccak256("1"),
                block.chainid,
                address(d)
            )
        );
        bytes32 s = keccak256(
            abi.encode(keccak256("PrivateBinding(address wallet,bytes32 tag,uint64 issuedAt,uint64 expiresAt)"), wallet, TAG, t, e)
        );
        (uint8 v, bytes32 r, bytes32 ss) = vm.sign(ISSUER_KEY, keccak256(abi.encodePacked("\x19\x01", domain, s)));
        return abi.encodePacked(r, ss, v);
    }

    /// The desk keeps no money between calls (src/helpers/PrivateSwap.sol:33): no native ETH, none of the pool's token,
    /// and none of the fixture's other token.
    function _holdsNothing(PrivateSwap d) internal view {
        assertEq(address(d).balance, 0, "ETH stayed in the desk");
        assertEq(token1.balanceOf(address(d)), 0, "token1 stayed in the desk");
        assertEq(token0.balanceOf(address(d)), 0, "token0 stayed in the desk");
    }

    function test_ethIsNeverRestricted_andWhatThePoolDidNotUse_comesBack() public {
        PrivateSwap d = new PrivateSwap(hook, vm.addr(ISSUER_KEY), safe, IEligibility(address(new Everyone())));
        uint64 t = uint64(block.timestamp);
        bytes memory sig = _sig(d, bob, t, t + 1 days);
        vm.prank(bob);
        d.bind(TAG, t, t + 1 days, sig);
        // far more ETH than the range can take: the swap stops at the price limit and the rest comes back
        uint128 huge = 1e30;
        PrivateSwap.Order memory o = PrivateSwap.Order(key, true, huge, 0, payee, uint64(block.timestamp + 1 hours));
        bytes32 c = d.commitmentOf(o, SALT);
        vm.prank(bob);
        d.seal(c);
        vm.roll(block.number + 1);
        vm.deal(bob, huge);
        vm.prank(bob);
        uint256 got = d.run{value: huge}(bob, o, SALT);
        assertGt(got, 0);
        assertGt(bob.balance, 0); // the unused ETH came back
        assertLt(bob.balance, huge);
        assertEq(address(d).balance, 0);
        _holdsNothing(d);
    }

    function test_aWalletThatRefusesItsRefund_makesTheRunRevert() public {
        PrivateSwap d = new PrivateSwap(hook, vm.addr(ISSUER_KEY), safe, IEligibility(address(0)));
        RefusesEth w = new RefusesEth();
        uint64 t = uint64(block.timestamp);
        w.bind(d, TAG, t, t + 1 days, _sig(d, address(w), t, t + 1 days));
        uint128 huge = 1e30;
        PrivateSwap.Order memory o = PrivateSwap.Order(key, true, huge, 0, payee, uint64(block.timestamp + 1 hours));
        w.seal(d, d.commitmentOf(o, SALT));
        vm.roll(block.number + 1);
        vm.deal(address(this), huge);
        vm.expectRevert(PrivateSwap.RefundFailed.selector);
        w.run{value: huge}(d, o, SALT);
        _holdsNothing(d);
    }

    // ---- G14: fuzzed amounts, native ETH either way, the desk keeps nothing ----

    /// Any amount, ETH in or the token in, up to far more than the range holds: the wallet pays exactly what the pool used
    /// (the rest comes back, in ETH by call), the recipient gets what the run returned, the desk keeps nothing.
    function testFuzz_ethPool_anyAmountEitherWay_theDeskKeepsNothing(uint128 amountIn, bool ethIn) public {
        amountIn = uint128(bound(amountIn, 1, 1e30));
        PrivateSwap d = new PrivateSwap(hook, vm.addr(ISSUER_KEY), safe, IEligibility(address(0)));
        uint64 t = uint64(block.timestamp);
        bytes memory sig = _sig(d, bob, t, t + 1 days);
        vm.prank(bob);
        d.bind(TAG, t, t + 1 days, sig);
        vm.deal(bob, 1e30);
        token1.mint(bob, 1e30);
        vm.prank(bob);
        token1.approve(address(d), type(uint256).max);
        PrivateSwap.Order memory o = PrivateSwap.Order(key, ethIn, amountIn, 0, payee, uint64(block.timestamp + 1 hours));
        bytes32 c = d.commitmentOf(o, SALT);
        vm.prank(bob);
        d.seal(c);
        vm.roll(block.number + 1);
        uint256 eth = bob.balance;
        uint256 tok = token1.balanceOf(bob);
        uint256 poolEth = address(manager).balance;
        uint256 poolTok = token1.balanceOf(address(manager));
        uint256 got;
        vm.prank(bob);
        if (ethIn) got = d.run{value: amountIn}(bob, o, SALT);
        else got = d.run(bob, o, SALT);
        if (ethIn) {
            assertLe(eth - bob.balance, amountIn, "the wallet paid more than amountIn in ETH");
            assertEq(address(manager).balance - poolEth, eth - bob.balance, "the wallet paid other than what the pool took");
            assertEq(token1.balanceOf(payee), got, "the recipient was not paid what the run returned");
        } else {
            assertLe(tok - token1.balanceOf(bob), amountIn, "the wallet paid more than amountIn of the token");
            assertEq(token1.balanceOf(address(manager)) - poolTok, tok - token1.balanceOf(bob), "the wallet paid other than what the pool took");
            assertEq(payee.balance, got, "the recipient was not paid what the run returned");
        }
        _holdsNothing(d);
    }
}
