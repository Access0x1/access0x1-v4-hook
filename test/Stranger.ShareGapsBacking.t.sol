// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Access0x1Share} from "src/Access0x1Share.sol";
import {StrangerShareGapsBase} from "./utils/StrangerShareGaps.sol";

/// @title StrangerShareGapsBackingTest
/// @notice Over random sequences of wraps, unwraps, transfers, approvals, `transferFrom`, raw donations and changes of
///         the hook-side approval among three holders, with recipients that include the wrapper, the hook, a deaf
///         contract and the zero address, a model that knows only the rules of the two tokens predicts, for every
///         account, every balance, every allowance, whether each call succeeds, and the one identity that matters:
///         the wrapper holds, in the pool's shares, the token supply plus exactly what was put there by hand. A fourth
///         account takes no part and must not move at all.
contract StrangerShareGapsBackingTest is StrangerShareGapsBase {
    uint256 internal constant MAX = type(uint256).max;

    // recipients: alice 0, bob 1, carol 2, the wrapper 3, the hook 4, a deaf contract 5, the zero address 6
    address[7] internal acct;
    uint256[7] internal erc20; // model: token balances
    uint256[7] internal held; // model: the pool's shares held on the hook
    uint256[9] internal allow; // model: token allowance[owner][spender] among the three holders
    uint256[3] internal hookAllow; // model: hook-side approval each holder gave the wrapper
    uint256 internal supply; // model: token supply
    uint256 internal byHand; // model: shares put in the wrapper without a matching token
    uint256 internal poolSupply;
    Snap internal bystander;

    function setUp() public {
        _gapsSetUp();
        for (uint256 i; i < 3; i++) {
            _approveWrapper(who[i]);
            hookAllow[i] = MAX;
        }
        acct = [alice, bob, carol, address(share), address(hook), address(deaf), address(0)];
        for (uint256 i; i < 7; i++) {
            held[i] = hook.balanceOf(acct[i], sid);
        }
        poolSupply = hook.totalSupply(sid);
        bystander = _snap();
    }

    function _same(uint256 got, uint256 want, string memory what) internal pure {
        assertEq(got, want, what);
    }

    /// @dev After every call: every balance and the identity, against the model.
    function _checkBooks() internal view {
        for (uint256 i; i < 7; i++) {
            _same(share.balanceOf(acct[i]), erc20[i], "a token balance differs from the model");
            _same(hook.balanceOf(acct[i], sid), held[i], "a share balance differs from the model");
        }
        _same(share.totalSupply(), supply, "the supply differs from the model");
        _same(
            hook.balanceOf(address(share), sid),
            share.totalSupply() + byHand,
            "the wrapper does not hold the supply plus what was put there by hand"
        );
    }

    /// @dev At the end: every allowance and nonce against the model, the pool's supply, and the bystander against himself.
    function _checkAll() internal view {
        _checkBooks();
        for (uint256 i; i < 3; i++) {
            _same(hook.allowance(acct[i], address(share), sid), hookAllow[i], "a hook approval differs from the model");
            for (uint256 j; j < 3; j++) {
                _same(share.allowance(acct[i], acct[j]), allow[3 * i + j], "an allowance differs from the model");
            }
            _same(share.nonces(acct[i]), 0, "a nonce moved without a permit");
        }
        _same(hook.totalSupply(sid), poolSupply, "the pool's share supply moved");
        Snap memory now_ = _snap();
        // the bystander: his own cells are exactly as at the start, and so is every allowance to or from him
        _same(now_.erc20[3], bystander.erc20[3], "the bystander's tokens moved");
        _same(now_.held[3], bystander.held[3], "the bystander's shares moved");
        _same(now_.nonce[3], bystander.nonce[3], "the bystander's nonce moved");
        for (uint256 j; j < 4; j++) {
            _same(now_.allow[12 + j], bystander.allow[12 + j], "an allowance from the bystander moved");
            _same(now_.allow[4 * j + 3], bystander.allow[4 * j + 3], "an allowance to the bystander moved");
        }
    }

    function _pick(uint256 raw, uint256 limit) internal pure returns (uint256) {
        if (raw % 5 == 0) return limit; // the whole of it
        return (raw / 5) % (limit + 3); // sometimes beyond it
    }

    function _call(address caller, bytes memory data, address target) internal returns (bool ok) {
        vm.prank(caller);
        (ok,) = target.call(data);
    }

    function _step(uint256 op, uint256 amt) internal {
        uint256 who_ = op % 3;
        address c = acct[who_];
        uint256 kind = (op / 3) % 7;
        uint256 other = (op / 21) % 7; // recipient, including the hostile ones and zero
        uint256 third = (op / 147) % 3; // an owner or a spender among the holders
        if (kind == 0) {
            uint256 a = _pick(amt, held[who_]);
            bool want = a <= held[who_] && a <= hookAllow[who_] && other != 6;
            bool ok = _call(c, abi.encodeCall(Access0x1Share.wrap, (a, acct[other])), address(share));
            assertEq(ok, want, "wrap succeeded or failed against the model");
            if (ok) {
                held[who_] -= a;
                held[3] += a;
                erc20[other] += a;
                supply += a;
                if (hookAllow[who_] != MAX) hookAllow[who_] -= a;
            }
        } else if (kind == 1) {
            uint256 a = _pick(amt, erc20[who_]);
            bool want = a <= erc20[who_] && other != 6;
            bool ok = _call(c, abi.encodeCall(Access0x1Share.unwrap, (a, acct[other])), address(share));
            assertEq(ok, want, "unwrap succeeded or failed against the model");
            if (ok) {
                erc20[who_] -= a;
                supply -= a;
                held[3] -= a;
                held[other] += a;
                if (other == 3) byHand += a; // shares sent back into the wrapper: a surplus, by the caller's own hand
            }
        } else if (kind == 2) {
            uint256 a = _pick(amt, erc20[who_]);
            bool want = a <= erc20[who_] && other != 6;
            bool ok = _call(c, abi.encodeCall(share.transfer, (acct[other], a)), address(share));
            assertEq(ok, want, "transfer succeeded or failed against the model");
            if (ok) {
                erc20[who_] -= a;
                erc20[other] += a;
            }
        } else if (kind == 3) {
            uint256 v = amt % 4 == 0 ? MAX : amt % 4 == 1 ? 0 : (amt / 4) % (2e20);
            bool ok = _call(c, abi.encodeCall(share.approve, (acct[third], v)), address(share));
            assertTrue(ok, "an approve to a real spender failed");
            allow[3 * who_ + third] = v;
        } else if (kind == 4) {
            // the caller spends the allowance `third` gave him
            uint256 a = _pick(amt, erc20[third]);
            uint256 have = allow[3 * third + who_];
            bool want = (have == MAX || a <= have) && a <= erc20[third] && other != 6;
            bool ok = _call(c, abi.encodeCall(share.transferFrom, (acct[third], acct[other], a)), address(share));
            assertEq(ok, want, "transferFrom succeeded or failed against the model");
            if (ok) {
                if (have != MAX) allow[3 * third + who_] = have - a;
                erc20[third] -= a;
                erc20[other] += a;
            }
        } else if (kind == 5) {
            // a donation: shares sent straight to the wrapper by the plain ERC-6909 transfer
            uint256 a = _pick(amt, held[who_]);
            bool ok = _call(c, abi.encodeCall(hook.transfer, (address(share), sid, a)), address(hook));
            assertEq(ok, a <= held[who_], "a donation succeeded or failed against the model");
            if (ok) {
                held[who_] -= a;
                held[3] += a;
                byHand += a;
            }
        } else {
            // the holder changes the hook-side approval he gave the wrapper: none, a small one, or all
            uint256 v = amt % 3 == 0 ? 0 : amt % 3 == 1 ? (amt / 3) % 3e20 : MAX;
            assertTrue(_call(c, abi.encodeCall(hook.approve, (address(share), sid, v)), address(hook)));
            hookAllow[who_] = v;
        }
        _checkBooks();
    }

    /// @notice The model above is exact for every account after every call, the wrapper always holds the supply plus
    ///         exactly what was put there by hand, and the account that takes no part never changes.
    function testFuzz_stranger_S10_theBackingIdentityHoldsAndNoUninvolvedAccountMoves(
        uint256[8] memory ops,
        uint256[8] memory amounts
    ) public {
        _checkAll();
        for (uint256 i; i < 8; i++) {
            _step(ops[i], amounts[i]);
        }
        _checkAll();
    }
}
