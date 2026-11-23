// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IMandate} from "../interfaces/IMandate.sol";

/// @title Pay
/// @notice The one way money comes into the PoolManager for the hook: sync, pay, settle, with nothing in between,
///         and what arrived is measured (a token that keeps a fee on transfer is refused).
/// @dev Native ETH (address(0)) is paid from the ETH the caller sent with the verb, which the hook holds for the length
///      of the call; the hook's entry point checks afterwards that it spent no more than that and returns the rest.
library Pay {
    function pull(IPoolManager manager, Currency currency, address payer, uint256 amount) internal {
        if (amount == 0) return;
        manager.sync(currency);
        uint256 paid;
        if (currency.isAddressZero()) {
            paid = manager.settle{value: amount}();
        } else {
            SafeERC20.safeTransferFrom(IERC20(Currency.unwrap(currency)), payer, address(manager), amount);
            paid = manager.settle();
        }
        if (paid != amount) revert IMandate.ShortPayment();
    }
}
