// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Vm} from "forge-std/Vm.sol";
import {Fixture} from "./utils/Fixture.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {Store} from "../src/libraries/Store.sol";
import {IPayeeRegistry, IMsgSender} from "../src/libraries/Receipts.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

contract Registry is IPayeeRegistry {
    mapping(address => bool) public holds;

    function set(address who, bool yes) external {
        holds[who] = yes;
    }
}

/// Hostile registries: each one tries to stop or bend a swap.
contract Reverts {
    fallback() external {
        revert("no");
    }
}

contract BurnsGas {
    fallback() external {
        while (true) {}
    }
}

contract HugeAnswer {
    fallback() external {
        assembly {
            return(0, 1000000)
        }
    }
}

contract SaysTwo {
    fallback() external {
        assembly {
            mstore(0, 2)
            return(0, 32)
        }
    }
}

/// One word whose bits above the address's 160 are set: an answer that is not an address, at the right length.
contract SaysTooWide {
    fallback() external {
        assembly {
            mstore(0, or(shl(160, 1), 1))
            return(0, 32)
        }
    }
}

/// Two swaps in ONE transaction (a test's calls are separate transactions for transient storage).
contract Twice {
    function run(PoolSwapTest r, PoolKey calldata k, SwapParams calldata p, bytes calldata d1, bytes calldata d2)
        external
        returns (BalanceDelta a, BalanceDelta b)
    {
        PoolSwapTest.TestSettings memory s = PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false});
        a = r.swap(k, p, s, d1);
        b = r.swap(k, p, s, d2);
    }
}

/// M16: a swap that names a payee leaves one receipt; nothing about receipts can refuse a swap.
contract MandateReceiptsTest is Fixture {
    using PoolIdLibrary for PoolKey;

    bytes32 constant RECEIPT = keccak256("Receipt(bytes32,bytes32,address,bytes32,address,address,int128,int128)");
    bytes32 constant REFUSED = keccak256("ReceiptRefused(bytes32,address,uint8)");

    address swapper = makeAddr("swapper");
    address payee = makeAddr("payee");
    Registry registry;

    function setUp() public override {
        super.setUp();
        registry = new Registry();
        _fund(alice);
        _fundSwapper(swapper);
    }

    function _openWith(uint8 rule, address reg, uint40 start, uint40 end, address via) internal {
        Store.Settings memory s = _settings();
        (s.receipts, s.payeeRegistry, s.windowStart, s.windowEnd, s.router) = (rule, reg, start, end, via);
        _openPool(key, s, 1200);
        _join(alice, 1e18);
    }

    function _pay(bool zeroForOne, uint256 amountIn, bytes memory data) internal returns (BalanceDelta d) {
        vm.prank(swapper);
        d = router.swap(key, _params(zeroForOne, amountIn), _plain(), data);
    }

    function _data(address to, bytes32 ref) internal pure returns (bytes memory) {
        return abi.encode(bytes32(uint256(uint160(to))), ref);
    }

    struct Seen {
        uint256 receipts;
        uint256 refused;
        uint8 reason;
        address payee;
        bytes32 ref;
        address payer;
        int128 amount0;
        int128 amount1;
    }

    function _seen() internal view returns (Seen memory s) {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(hook)) continue;
            if (logs[i].topics[0] == RECEIPT) {
                s.receipts++;
                s.payee = address(uint160(uint256(logs[i].topics[3])));
                (s.ref, s.payer,, s.amount0, s.amount1) = abi.decode(logs[i].data, (bytes32, address, address, int128, int128));
            } else if (logs[i].topics[0] == REFUSED) {
                s.refused++;
                s.reason = abi.decode(logs[i].data, (uint8));
            }
        }
    }

    // ---- WHAT A RECEIPT SAYS ----

    function testFuzz_receipt_amountsAreTheSwapsOwn(bool zeroForOne, uint256 amountIn, bytes32 ref) public {
        _openWith(1, address(0), 0, 0, address(0));
        amountIn = bound(amountIn, 1e6, 1e16);
        vm.recordLogs();
        BalanceDelta d = _pay(zeroForOne, amountIn, _data(payee, ref));
        Seen memory s = _seen();
        assertEq(s.receipts, 1);
        assertEq(s.payee, payee);
        assertEq(s.ref, ref);
        assertEq(s.payer, address(0)); // no router named: no payer, never from hookData
        assertEq(s.amount0, d.amount0());
        assertEq(s.amount1, d.amount1());
    }

    function test_receipt_whenAWaitingSwapFillsPartOfIt_carriesTheSwappersWholeDelta() public {
        _openWith(1, address(0), 0, 0, address(0));
        address bob = makeAddr("bob");
        _fund(bob);
        vm.prank(bob);
        hook.park(key, false, 1e15, 0, 0);
        vm.recordLogs();
        BalanceDelta d = _pay(true, 3e15, _data(payee, "order-1")); // more than the wait: the pool fills the rest
        Vm.Log[] memory logs = vm.getRecordedLogs();
        uint256 matched;
        int128 r0;
        int128 r1;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].topics[0] == IMandate.HookSwap.selector) matched++;
            if (logs[i].topics[0] == RECEIPT) (,,, r0, r1) = abi.decode(logs[i].data, (bytes32, address, address, int128, int128));
        }
        assertEq(matched, 1, "the wait filled part of the swap");
        assertEq(r0, d.amount0());
        assertEq(r1, d.amount1());
    }

    /// Two swaps in one transaction: the first is partly filled by a wait, the second is not. The second receipt
    /// must not carry the first one's matched part (the transient record is rewritten on every swap).
    function test_receipt_theNextSwapInTheSameTransaction_doesNotCarryTheMatch() public {
        _openWith(1, address(0), 0, 0, address(0));
        address bob = makeAddr("bob");
        _fund(bob);
        vm.prank(bob);
        hook.park(key, false, 1e15, 0, 0);
        Twice twice = new Twice();
        _fundSwapper(address(twice));
        vm.recordLogs();
        (BalanceDelta a, BalanceDelta b) = twice.run(router, key, _params(true, 3e15), _data(payee, "one"), _data(payee, "two"));
        Vm.Log[] memory logs = vm.getRecordedLogs();
        int128[2] memory got;
        uint256 n;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].topics[0] == RECEIPT) (,,,, got[n++]) = abi.decode(logs[i].data, (bytes32, address, address, int128, int128));
        }
        assertEq(n, 2);
        assertEq(got[0], a.amount1());
        assertEq(got[1], b.amount1());
    }

    /// The registry's read is capped at READ_GAS (30,000): a registry that burns everything it is given costs the
    /// swapper at most that much more than a registry that answers no at once. (A swap cannot be made to fail this
    /// way at all: each call above keeps 1/64 of its gas, EIP-150; the cap is about what the swapper pays.)
    function test_aGasBurningRegistry_costsTheSwapperAtMostTheCap() public {
        _openWith(2, address(registry), 0, 0, address(0)); // answers no
        uint256 calm = _gasOfASwap();
        key = _keyWith(FEE, 10);
        id = key.toId();
        _openWith(2, address(new BurnsGas()), 0, 0, address(0));
        uint256 burnt = _gasOfASwap();
        assertLt(burnt, calm + 30_000 + 5_000);
    }

    function _gasOfASwap() internal returns (uint256 used) {
        vm.roll(block.number + 1);
        vm.prank(swapper);
        uint256 before = gasleft();
        router.swap(key, _params(true, 1e9), _plain(), _data(payee, bytes32(block.number)));
        used = before - gasleft();
    }

    function test_receipt_aRouterThePoolDidNotName_givesNoPayer() public {
        PoolSwapTest named = new PoolSwapTest(manager);
        _openWith(1, address(0), 0, 0, address(named));
        vm.mockCall(address(named), abi.encodeCall(IMsgSender.msgSender, ()), abi.encode(makeAddr("shopper")));
        vm.recordLogs();
        _pay(true, 1e9, _data(payee, "a")); // through the fixture's router, not the named one
        Seen memory s = _seen();
        assertEq(s.receipts, 1);
        assertEq(s.payer, address(0));
    }

    function test_receipt_namesThePayerTheRouterReports_onlyForTheNamedRouter() public {
        address shopper = makeAddr("shopper");
        _openWith(1, address(0), 0, 0, address(router));
        vm.mockCall(address(router), abi.encodeCall(IMsgSender.msgSender, ()), abi.encode(shopper));
        vm.recordLogs();
        _pay(true, 1e9, _data(payee, "a"));
        assertEq(_seen().payer, shopper);
    }

    function test_aRegistryAnsweringAWordWiderThanAnAddress_givesNoReceipt() public {
        _openWith(2, address(new SaysTooWide()), 0, 0, address(0));
        vm.recordLogs();
        BalanceDelta d = _pay(true, 1e9, _data(payee, "a"));
        Seen memory s = _seen();
        assertEq(s.receipts, 0);
        assertEq(s.reason, 2);
        assertLt(d.amount0(), 0);
    }

    function test_aNamedRouterThatCannotSayWhoPaid_leavesAReceiptWithNoPayer() public {
        address shopper = makeAddr("shopper");
        _openWith(1, address(0), 0, 0, address(router));
        bytes memory ask = abi.encodeCall(IMsgSender.msgSender, ());
        bytes[3] memory answers = [
            abi.encode((uint256(1) << 160) | uint256(uint160(shopper))), // wider than an address
            abi.encodePacked(shopper), // 20 bytes, not one word
            abi.encode(shopper, shopper) // two words
        ];
        for (uint256 i; i < answers.length; ++i) {
            vm.mockCall(address(router), ask, answers[i]);
            vm.recordLogs();
            _pay(true, 1e9, _data(payee, bytes32(i)));
            Seen memory s = _seen();
            assertEq(s.receipts, 1);
            assertEq(s.payer, address(0));
        }
        vm.mockCallRevert(address(router), ask, "no");
        vm.recordLogs();
        _pay(true, 1e9, _data(payee, "r"));
        assertEq(_seen().receipts, 1);
        assertEq(_seen().payer, address(0));
    }

    // ---- WHEN THERE IS NONE ----

    function test_noHookData_orReceiptsOff_leavesNothing() public {
        _openWith(0, address(0), 0, 0, address(0));
        vm.recordLogs();
        _pay(true, 1e9, "");
        _pay(true, 1e9, _data(payee, "a"));
        Seen memory s = _seen();
        assertEq(s.receipts + s.refused, 0);
    }

    function test_malformedData_isRefused_andTheSwapGoesThrough() public {
        _openWith(1, address(0), 0, 0, address(0));
        bytes[3] memory bad = [
            bytes.concat(_data(payee, "a"), hex"00"),
            abi.encodePacked(bytes31(0)),
            abi.encode(bytes32(uint256(uint160(payee)) | (uint256(1) << 160)), bytes32("a")) // a dirty payee
        ];
        for (uint256 i; i < bad.length; ++i) {
            vm.recordLogs();
            BalanceDelta d = _pay(true, 1e9, bad[i]);
            Seen memory s = _seen();
            assertEq(s.receipts, 0);
            assertEq(s.refused, 1);
            assertEq(s.reason, 1);
            assertLt(d.amount0(), 0); // the swap happened
        }
    }

    function test_aRepeatedOrder_leavesOneReceipt_anotherOrderLeavesItsOwn() public {
        _openWith(1, address(0), 0, 0, address(0));
        vm.recordLogs();
        _pay(true, 1e9, _data(payee, "same"));
        _pay(true, 1e9, _data(payee, "same"));
        Seen memory s = _seen();
        assertEq(s.receipts, 1);
        assertEq(s.refused, 1);
        assertEq(s.reason, 3);
        vm.recordLogs();
        _pay(true, 1e9, _data(payee, "other"));
        assertEq(_seen().receipts, 1);
    }

    // ---- THE PAYEE RULES ----

    function test_credential_onlyAHolderGetsAReceipt() public {
        _openWith(2, address(registry), 0, 0, address(0));
        vm.recordLogs();
        _pay(true, 1e9, _data(payee, "a"));
        Seen memory s = _seen();
        assertEq(s.receipts, 0);
        assertEq(s.reason, 2);
        registry.set(payee, true);
        vm.recordLogs();
        _pay(true, 1e9, _data(payee, "a"));
        assertEq(_seen().receipts, 1);
    }

    function test_hostileRegistries_cannotStopASwap_andGiveNoReceipt() public {
        address[4] memory hostile =
            [address(new Reverts()), address(new BurnsGas()), address(new HugeAnswer()), address(new SaysTwo())];
        for (uint256 i; i < hostile.length; ++i) {
            key = _keyWith(FEE, int24(int256(10 + i * 10)));
            id = key.toId();
            _openWith(2, hostile[i], 0, 0, address(0));
            vm.recordLogs();
            BalanceDelta d = _pay(true, 1e9, _data(payee, "a"));
            Seen memory s = _seen();
            assertEq(s.receipts, 0);
            assertEq(s.reason, 2);
            assertLt(d.amount0(), 0);
        }
    }

    function test_window_opensAtItsFirstSecond_andClosesAtItsEnd() public {
        uint40 start = uint40(block.timestamp + 100);
        uint40 end = start + 1000;
        _openWith(3, address(0), start, end, address(0));
        uint40[4] memory times = [start - 1, start, end - 1, end];
        bool[4] memory yes = [false, true, true, false];
        for (uint256 i; i < 4; ++i) {
            vm.warp(times[i]);
            _chainlinkAt(0); // keep the price fresh at each time
            vm.recordLogs();
            _pay(true, 1e9, _data(payee, bytes32(i)));
            assertEq(_seen().receipts, yes[i] ? 1 : 0);
        }
    }

    // ---- OPEN ----

    function test_open_settingsThatDoNotHangTogether_revert() public {
        uint40 t = uint40(block.timestamp);
        // [rule, registry, start, end, router]
        address eoa = makeAddr("eoa");
        _expectBad(4, address(0), 0, 0, address(0)); // no such rule
        _expectBad(2, address(0), 0, 0, address(0)); // a credential rule with no registry
        _expectBad(2, eoa, 0, 0, address(0)); // a registry with no code
        _expectBad(1, address(registry), 0, 0, address(0)); // a registry the rule does not use
        _expectBad(3, address(0), t, t, address(0)); // an empty window
        _expectBad(1, address(0), 0, t, address(0)); // a window the rule does not use
        _expectBad(0, address(0), 0, 0, address(router)); // a router with receipts off
        _expectBad(1, address(0), 0, 0, eoa); // a router with no code
    }

    function _expectBad(uint8 rule, address reg, uint40 start, uint40 end, address via) internal {
        Store.Settings memory s = _settings();
        (s.receipts, s.payeeRegistry, s.windowStart, s.windowEnd, s.router) = (rule, reg, start, end, via);
        vm.prank(curator);
        vm.expectRevert(IMandate.BadReceipts.selector);
        hook.open(key, s, 1200);
    }
}
