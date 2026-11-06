// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {IV3PositionManager, IWETH9} from "./interfaces/IV3PositionManager.sol";
import {Access0x1V4Hook} from "./Access0x1V4Hook.sol";
import {Access0x1V4Lens} from "./Access0x1V4Lens.sol";

/// @title Access0x1Migrate
/// @notice What: liquidity comes back to Uniswap in one call. A position held as a v3-style NFT (Uniswap v3,
///         PancakeSwap v3, SushiSwap v3: the same position manager ABI) is taken apart (principal and the fees it
///         earned), and everything it held buys shares of a curated pool on Access0x1V4Hook, for the same pair. WETH
///         becomes native ETH when the pool holds ETH. The most shares the two amounts allow are bought, the dust of
///         each token goes to the holder, the NFT is burned.
///         One signature: `positionManager.safeTransferFrom(holder, this, tokenId, abi.encode(Plan))`; the whole move
///         runs inside that transfer. Two for a wallet that cannot: approve this contract for the NFT, then `migrate`.
/// @dev Why: an LP on another venue, or on a plain v3 pool, should not need a withdrawal, two approvals and a deposit
///      to come to a curated Uniswap v4 pool. This contract is immutable, holds nothing between calls and has no role.
///      A pool gated by a credential refuses it, as it refuses any address without the credential.
contract Access0x1Migrate is IERC721Receiver, ReentrancyGuardTransient {
    using SafeERC20 for IERC20;
    using CurrencyLibrary for Currency;
    using PoolIdLibrary for PoolKey;

    Access0x1V4Lens public immutable lens;

    struct Plan {
        Access0x1V4Hook hook;
        PoolKey key;
        uint256 minShares; // the move reverts below this: the holder's protection against a price moved against it
        uint256 deadline;
        address to; // who gets the shares and the dust; address(0) = the holder
    }

    error AddressZero();
    error Expired();
    error NotTheOwner();
    error PairMismatch(address token0, address token1);
    error TooFewShares(uint256 shares, uint256 minShares);

    event Migrated(
        address indexed positionManager,
        uint256 indexed tokenId,
        PoolId indexed id,
        address to,
        uint256 shares,
        uint256 amount0,
        uint256 amount1,
        uint256 back0,
        uint256 back1
    );

    constructor(Access0x1V4Lens lens_) {
        if (address(lens_) == address(0)) revert AddressZero();
        lens = lens_;
    }

    /// @dev WETH unwraps here, and the hook's ETH refund lands here; both leave in the same call.
    receive() external payable {}

    /// @notice What: the one-signature way. The holder sends the NFT here with the plan as the transfer's data; the
    ///         position manager calls this, and the move runs before the transfer returns.
    function onERC721Received(address, address from, uint256 tokenId, bytes calldata data)
        external
        nonReentrant
        returns (bytes4)
    {
        Plan memory p = abi.decode(data, (Plan));
        if (p.to == address(0)) p.to = from;
        _migrate(IV3PositionManager(msg.sender), tokenId, p);
        return this.onERC721Received.selector;
    }

    /// @notice What: the two-step way: the holder approved this contract for the NFT (or for all its NFTs) and calls.
    function migrate(IV3PositionManager positionManager, uint256 tokenId, Plan calldata plan) external nonReentrant {
        if (positionManager.ownerOf(tokenId) != msg.sender) revert NotTheOwner();
        positionManager.transferFrom(msg.sender, address(this), tokenId);
        Plan memory p = plan;
        if (p.to == address(0)) p.to = msg.sender;
        _migrate(positionManager, tokenId, p);
    }

    // ── internals ────────────────────────────────────────────────────────────────────────────

    function _migrate(IV3PositionManager pm, uint256 tokenId, Plan memory p) internal {
        if (block.timestamp > p.deadline) revert Expired();
        (uint256 a0, uint256 a1) = _takeOut(pm, tokenId, p.key);
        (uint256 shares, uint256 used0, uint256 used1) = _putIn(p, a0, a1);
        emit Migrated(address(pm), tokenId, p.key.toId(), p.to, shares, used0, used1, a0 - used0, a1 - used1);
    }

    /// @dev Everything the position holds, principal and fees, comes here as the pool's pair; the NFT is burned.
    function _takeOut(IV3PositionManager pm, uint256 tokenId, PoolKey memory key)
        internal
        returns (uint256 a0, uint256 a1)
    {
        (,, address t0, address t1,,,, uint128 liquidity,,,,) = pm.positions(tokenId);
        if (liquidity > 0) {
            pm.decreaseLiquidity(IV3PositionManager.DecreaseLiquidityParams(tokenId, liquidity, 0, 0, block.timestamp));
        }
        (a0, a1) =
            pm.collect(IV3PositionManager.CollectParams(tokenId, address(this), type(uint128).max, type(uint128).max));
        pm.burn(tokenId);
        if (_matchPair(pm, key, t0, t1, a0, a1)) (a0, a1) = (a1, a0); // WETH was v3's token1: the pool holds ETH first
    }

    /// @dev The most shares the two amounts buy, to `to`; the dust of each token follows them.
    function _putIn(Plan memory p, uint256 a0, uint256 a1)
        internal
        returns (uint256 shares, uint256 used0, uint256 used1)
    {
        uint256 sid = uint256(PoolId.unwrap(p.key.toId()));
        p.hook.checkpoint(p.key);
        shares = lens.sharesFor(p.hook, p.key.toId(), a0, a1);
        if (shares < p.minShares || shares == 0) revert TooFewShares(shares, p.minShares);
        uint256 value;
        if (p.key.currency0.isAddressZero()) value = a0;
        else IERC20(Currency.unwrap(p.key.currency0)).forceApprove(address(p.hook), a0);
        IERC20(Currency.unwrap(p.key.currency1)).forceApprove(address(p.hook), a1);
        (used0, used1) = p.hook.deposit{value: value}(p.key, shares, a0, a1);
        if (!p.key.currency0.isAddressZero()) {
            IERC20(Currency.unwrap(p.key.currency0)).forceApprove(address(p.hook), 0);
        }
        IERC20(Currency.unwrap(p.key.currency1)).forceApprove(address(p.hook), 0);
        p.hook.transfer(p.to, sid, p.hook.balanceOf(address(this), sid));
        _giveBack(p.key.currency0, p.to);
        _giveBack(p.key.currency1, p.to);
    }

    function _giveBack(Currency c, address to) internal {
        uint256 bal = c.balanceOfSelf();
        if (bal > 0) c.transfer(to, bal);
    }

    /// @dev The pool's pair must be the position's pair; WETH on the v3 side becomes native ETH on the pool's side.
    function _matchPair(IV3PositionManager pm, PoolKey memory key, address t0, address t1, uint256 a0, uint256 a1)
        internal
        returns (bool swapped)
    {
        address c0 = Currency.unwrap(key.currency0);
        address c1 = Currency.unwrap(key.currency1);
        if (c0 == t0 && c1 == t1) return false;
        // A v3 pair sorts WETH by address; ETH (address zero) is always the pool's currency0. So WETH/x in v3 becomes
        // ETH/x in the pool when x is the other token, whichever side WETH sat on.
        address weth = pm.WETH9();
        if (c0 == address(0)) {
            if (t0 == weth && c1 == t1) {
                IWETH9(weth).withdraw(a0);
                return false;
            }
            if (t1 == weth && c1 == t0) {
                IWETH9(weth).withdraw(a1);
                return true;
            }
        }
        revert PairMismatch(t0, t1);
    }
}
