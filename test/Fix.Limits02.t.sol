// LIMITS-02 (Low): an order that joins an epoch after swaps have earned it fees takes its liquidity share of those
// fees when the bucket fills. Not compiled (.txt). To run: copy to test/FixLimits02.t.sol and run
//   forge test --match-path test/FixLimits02.t.sol -vv
// It fails on main 0623cf8 with: "the joiner took currency0 fees earned before it came".
//
// Why: placing into a bucket makes the PoolManager hand out the fees the bucket's earlier liquidity had earned;
// Access0x1Limits._join keeps them in the epoch (_retain) AFTER adding the new liquidity to the epoch, and the fill
// (_cut) shares everything the epoch holds by liquidity. The interface says an order never shares proceeds earned
// before it came; fees are not mentioned. The amount is bounded by the fees the bucket earned (0.3% of the volume that
// crossed it), and the joiner must hold an order of its own size until the price passes the bucket.
pragma solidity 0.8.38;

import {StrangerBooksRoutedBase} from "test/utils/StrangerBooks.sol";
import {Access0x1Limits} from "src/Access0x1Limits.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

contract FixLimits02 is StrangerBooksRoutedBase {
    function test_finding_aLateJoinerTakesNoneOfTheFeesEarnedBeforeItCame() public {
        _put(alice, S, true, 1e18);
        for (uint256 i; i < 3; i++) {
            _swapTo(false, _sqrt(100));
            _swapTo(true, _sqrt(30));
        }
        _put(mallory, S, true, 1e18);
        uint128 malSize = lens.limitSize(hook, id, true, S, 0, mallory);
        _swapTo(false, _sqrt(3 * S));
        uint256 m0 = _bal(currency0, mallory);
        uint256 m1 = _bal(currency1, mallory);
        vm.prank(mallory);
        book.take(key, S, true, 0);
        uint256 principalProceeds = uint256(malSize) * (uint256(_sqrt(2 * S)) - _sqrt(S)) / Q96;
        // Measured on the unfixed code: the joiner is paid 3010531268585855 currency0 that nothing but alice's liquidity earned.
        assertEq(_bal(currency0, mallory) - m0, 0, "the joiner took currency0 fees earned before it came");
        // Currency1 is what the joiner buys: its principal plus the pool fee its own liquidity earned on the one swap that
        // crossed the bucket after it came (the swapper pays principal / (1 - fee) in all), and nothing earned before.
        assertLe(
            _bal(currency1, mallory) - m1,
            principalProceeds * 1e6 / (1e6 - FEE) + 2,
            "the joiner took currency1 fees earned before it came"
        );
    }
}
