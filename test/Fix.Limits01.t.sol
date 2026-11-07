// LIMITS-01 (Medium): a one-unit order beside a victim's in the same epoch takes every fee the victim earned when
// the victim cancels. Not compiled (.txt). To run: copy to test/FixLimits01.t.sol and run
//   forge test --match-path test/FixLimits01.t.sol -vv
// It fails on main 0623cf8 with: "a one-thousand-wei order took the fees the owner earned".
//
// Why: Access0x1Limits._leave pays a leaving order its principal only and keeps the epoch's fees in the epoch while any
// other order is in it; _lastOut pays ALL of the epoch's kept fees to whoever leaves last. An order of any size counts
// as "another order", so a stranger who places 1,000 wei (it pays 1,000 wei) before the victim cancels, and cancels
// last, is paid every fee the victim earned.
pragma solidity 0.8.38;

import {StrangerBooksRoutedBase} from "test/utils/StrangerBooks.sol";

contract FixLimits01 is StrangerBooksRoutedBase {
    function test_finding_aDustOrderTakesTheFeesAnOwnerForfeitsOnCancel() public {
        _put(alice, S, true, 1e18);
        // Swaps through the bucket and back: the bucket earns fees for alice's liquidity in both currencies.
        for (uint256 i; i < 3; i++) {
            _swapTo(false, _sqrt(100));
            _swapTo(true, _sqrt(30));
        }
        uint256 snap = vm.snapshotState();
        uint256 a0 = _bal(currency0, alice);
        uint256 a1 = _bal(currency1, alice);
        vm.prank(alice);
        book.cancel(key, S, true);
        uint256 solo0 = _bal(currency0, alice) - a0;
        uint256 solo1 = _bal(currency1, alice) - a1;
        vm.revertToState(snap);

        // The same, with a stranger's 1,000 wei order in alice's epoch first.
        _put(mallory, S, true, 1000);
        a0 = _bal(currency0, alice);
        a1 = _bal(currency1, alice);
        vm.prank(alice);
        book.cancel(key, S, true);
        uint256 with0 = _bal(currency0, alice) - a0;
        uint256 with1 = _bal(currency1, alice) - a1;
        uint256 m0 = _bal(currency0, mallory);
        uint256 m1 = _bal(currency1, mallory);
        vm.prank(mallory);
        book.cancel(key, S, true);
        uint256 took0 = _bal(currency0, mallory) - m0;
        uint256 took1 = _bal(currency1, mallory) - m1;

        // Measured on the unfixed code: alice alone is paid 1006021062537171710 currency0 and 6069421798689486 currency1.
        // With the dust order beside her she is paid 999999999999999999 currency0 and 0 currency1. The stranger, who
        // paid 1000 wei, is paid 6021062537172710 currency0 and 6069421798689486 currency1: exactly alice's fees.
        // The bucket did earn fees in currency1 (the reproduction first asserted the owner got none of them with a stranger
        // beside her, which was the defect).
        assertGt(solo1, 1e12, "setup: the bucket earned no fees");
        assertLe(took0, 1000, "a one-thousand-wei order took the fees the owner earned (currency0)");
        assertLe(took1, 1000, "a one-thousand-wei order took the fees the owner earned (currency1)");
        assertGe(with0 + 1000, solo0, "the owner lost its fees (currency0)");
        assertGe(with1 + 1000, solo1, "the owner lost its fees (currency1)");
    }
}
