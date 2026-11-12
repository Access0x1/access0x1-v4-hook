// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Ownable, Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IERC1271} from "@openzeppelin/contracts/interfaces/IERC1271.sol";
import {SignatureChecker} from "@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Access0x1V4Hook} from "./Access0x1V4Hook.sol";
import {Access0x1Compass} from "./Access0x1Compass.sol";

/// @title CuratorSplit
/// @notice What: a pool's curator that is a contract, so the curator's pay goes to up to eight accounts by fixed shares
///         with no manual step. The hook pays its curator in pool shares (ERC-6909), as the performance fee vests; this
///         contract is that curator, holds what vests to it, and `release` hands the whole balance of a pool's shares to
///         the recipients by basis points. Anyone may call `release` or `checkpointAndRelease`; the money can only ever
///         go to the current recipients.
/// @dev Why a separate contract: the hook is immutable and has no split, and its curator is fixed when a pool opens.
///      So the split must exist first and open the pool itself (`openPool`, owner only): the hook accepts a pool's rules
///      only from their curator. Signed ranges work as for a Safe curator: `isValidSignature` asks the owner (a Safe in
///      production, through its own ERC-1271 and SafeMessage) about the very hash the hook asks it, so the owners sign
///      exactly what they sign for a pool the Safe curates directly.
///      How it is bounded: the only calls it makes are to its own hook (openPool, openPoolCow, checkpoint, transfer), to the owner's
///      ERC-1271 (a staticcall), and an owner-only rescue of an ERC-20 sent here by mistake (never the hook's shares).
///      No ETH (no receive, nothing payable), no arbitrary call, no delegatecall, no upgrade, no selfdestruct, and the
///      owner cannot be renounced (setSplit and the signature both need one).
///      Rules, stated once:
///      - The split in force at the moment of `release` applies to the whole balance released; a `setSplit` acts on
///        every share released after it, including shares that vested here before it but were not released yet. An
///        owner who wants the old split paid first calls `release` in the same transaction, before `setSplit`.
///      - Rounding: recipient i gets floor(balance * bps[i] / 10,000); the first recipient also gets what the floors
///        leave (at most one share per other recipient), so the payouts sum to the balance exactly.
///      - A zero balance is a no-op: nothing moves, nothing is emitted, the call does not revert (so a keeper's
///        `checkpointAndRelease` keeps its checkpoint even when nothing has vested yet).
///      - Shares anyone sends here are paid out by the same rule as the fee: a gift goes to the recipients, it changes
///        nothing else.
contract CuratorSplit is Ownable2Step, ReentrancyGuardTransient, IERC1271 {
    using PoolIdLibrary for PoolKey;
    using SafeERC20 for IERC20;

    /// @notice At most this many recipients: release's gas stays bounded (each is one ERC-6909 transfer).
    uint256 public constant MAX_RECIPIENTS = 8;
    /// @notice Basis points in a whole: the recipients' shares sum to exactly this.
    uint256 public constant TOTAL_BPS = 10_000;

    /// @notice The hook whose pools this contract curates. Fixed: a split serves one hook (one mode).
    Access0x1V4Hook public immutable hook;

    struct Recipient {
        address account;
        uint16 bps;
    }

    Recipient[] internal _split;
    /// @notice How many times the split was set, the constructor's included. A watcher can tell two splits apart.
    uint256 public version;

    event SplitSet(uint256 indexed version, address[] recipients, uint16[] bps);
    event Released(PoolId indexed id, address[] recipients, uint256[] amounts);
    event Rescued(address indexed token, address indexed to, uint256 amount);

    error AddressZero();
    error BadLength();
    error LengthMismatch();
    error ZeroBps();
    error Duplicate(address account);
    error NotAllowedRecipient(address account);
    error BadSum(uint256 sum);
    error WrongHook();
    error NotThisCurator();
    error NoRenounce();
    error CannotRescueShares();

    /// @param hook_ the hook whose pools this split will curate.
    /// @param owner_ who may set the split, open pools and sign ranges (the Treasury Safe in production).
    constructor(Access0x1V4Hook hook_, address owner_, address[] memory recipients, uint16[] memory bps)
        Ownable(owner_)
    {
        if (address(hook_) == address(0)) revert AddressZero();
        hook = hook_;
        _setSplit(recipients, bps);
    }

    // ── the split ────────────────────────────────────────────────────────────────────────────

    /// @notice What: replaces the recipients and their basis points, for every share released after this call.
    /// @dev 1 to 8 recipients, none the zero address, this contract or the hook, no duplicate, no zero share, summing
    ///      to exactly 10,000.
    function setSplit(address[] calldata recipients, uint16[] calldata bps) external onlyOwner {
        _setSplit(recipients, bps);
    }

    /// @notice The recipients and their basis points, in payout order (the first takes the rounding remainder).
    function split() external view returns (address[] memory recipients, uint16[] memory bps) {
        uint256 n = _split.length;
        recipients = new address[](n);
        bps = new uint16[](n);
        for (uint256 i; i < n; i++) {
            (recipients[i], bps[i]) = (_split[i].account, _split[i].bps);
        }
    }

    function _setSplit(address[] memory recipients, uint16[] memory bps) internal {
        uint256 n = recipients.length;
        if (n == 0 || n > MAX_RECIPIENTS) revert BadLength();
        if (bps.length != n) revert LengthMismatch();
        uint256 sum = 0;
        // Each refusal names the entry that failed; the list is at most eight long.
        for (uint256 i; i < n; i++) {
            address a = recipients[i];
            // forge-lint: disable-next-line(require-revert-in-loop)
            if (a == address(0)) revert AddressZero();
            // forge-lint: disable-next-line(require-revert-in-loop)
            if (a == address(this) || a == address(hook)) revert NotAllowedRecipient(a);
            // forge-lint: disable-next-line(require-revert-in-loop)
            if (bps[i] == 0) revert ZeroBps();
            for (uint256 j; j < i; j++) {
                // forge-lint: disable-next-line(require-revert-in-loop)
                if (recipients[j] == a) revert Duplicate(a);
            }
            sum += bps[i];
        }
        if (sum != TOTAL_BPS) revert BadSum(sum);
        delete _split;
        for (uint256 i; i < n; i++) {
            _split.push(Recipient(recipients[i], bps[i]));
        }
        emit SplitSet(++version, recipients, bps);
    }

    // ── paying out ───────────────────────────────────────────────────────────────────────────

    /// @notice What: hands this contract's whole balance of pool `id`'s shares to the recipients by basis points.
    ///         Anyone may call it. A zero balance is a no-op.
    function release(PoolId id) external nonReentrant returns (address[] memory recipients, uint256[] memory amounts) {
        return _release(id);
    }

    /// @notice What: one call that crystallises the pool's fee, vests what is due to this curator, and pays it out.
    ///         Anyone may call it; it reverts as the hook's checkpoint does (NoPrice on a stale price).
    function checkpointAndRelease(PoolKey calldata key)
        external
        nonReentrant
        returns (address[] memory recipients, uint256[] memory amounts)
    {
        if (address(key.hooks) != address(hook)) revert WrongHook();
        hook.checkpoint(key);
        return _release(key.toId());
    }

    /// @notice What the next `release` of pool `id` would pay each recipient, at today's split.
    function preview(PoolId id) public view returns (address[] memory recipients, uint256[] memory amounts) {
        uint256 balance = hook.balanceOf(address(this), uint256(PoolId.unwrap(id)));
        uint256 n = _split.length;
        recipients = new address[](n);
        amounts = new uint256[](n);
        uint256 paid = 0;
        for (uint256 i = 1; i < n; i++) {
            recipients[i] = _split[i].account;
            amounts[i] = balance * _split[i].bps / TOTAL_BPS;
            paid += amounts[i];
        }
        recipients[0] = _split[0].account;
        // The first recipient's floor share plus every other floor's remainder: the payouts sum to the balance.
        amounts[0] = balance - paid;
    }

    function _release(PoolId id) internal returns (address[] memory recipients, uint256[] memory amounts) {
        (recipients, amounts) = preview(id);
        if (amounts[0] == 0) {
            // amounts[0] >= balance * bps[0] / 10,000 and bps[0] > 0, so it is zero only when the balance is zero.
            return (recipients, amounts);
        }
        uint256 sid = uint256(PoolId.unwrap(id));
        for (uint256 i; i < recipients.length; i++) {
            // A recipient's floor share of a dust balance can be zero: nothing to send. The call is to the hook alone,
            // at most eight times, and the hook's transfer returns true or reverts.
            // forge-lint: disable-next-line(calls-loop,unused-return)
            if (amounts[i] != 0) hook.transfer(recipients[i], sid, amounts[i]);
        }
        emit Released(id, recipients, amounts);
    }

    // ── the curator's own acts ───────────────────────────────────────────────────────────────

    /// @notice What: opens a pool on the hook with this contract as its curator (the hook takes a pool's rules only from
    ///         their curator). Owner only. Everything else about the pool is the hook's rule, fixed for ever.
    function openPool(
        PoolKey calldata key,
        Access0x1V4Hook.Rules calldata rules,
        Access0x1Compass.Bounds calldata bounds
    ) external nonReentrant onlyOwner returns (PoolId) {
        if (address(key.hooks) != address(hook)) revert WrongHook();
        if (rules.curator != address(this)) revert NotThisCurator();
        return hook.openPool(key, rules, bounds);
    }

    /// @notice What: the same as `openPool`, for a pool that runs in the hook's CoW mode (the mode is fixed when the pool
    ///         opens). Owner only.
    function openPoolCow(
        PoolKey calldata key,
        Access0x1V4Hook.Rules calldata rules,
        Access0x1Compass.Bounds calldata bounds
    ) external nonReentrant onlyOwner returns (PoolId) {
        if (address(key.hooks) != address(hook)) revert WrongHook();
        if (rules.curator != address(this)) revert NotThisCurator();
        return hook.openPoolCow(key, rules, bounds);
    }

    /// @notice ERC-1271: this curator approves `hash` exactly when its owner does. An owner with code (a Safe) is asked
    ///         by its own `isValidSignature`; an owner without code must have signed `hash` with its key.
    /// @dev The owner's approval is all this contract's signature means. It holds no ERC-20 and grants no allowance, so a
    ///      hash the owner signed for any other purpose moves nothing through it; the hook's range digest names the hook
    ///      and the pool, so a range signed for one pool is never a range for another.
    function isValidSignature(bytes32 hash, bytes calldata signature) external view returns (bytes4) {
        return SignatureChecker.isValidSignatureNowCalldata(owner(), hash, signature)
            ? IERC1271.isValidSignature.selector
            : bytes4(0xffffffff);
    }

    /// @notice What: sends an ERC-20 that reached this contract by mistake to `to`. Owner only. Never the hook's shares:
    ///         those leave only by `release`.
    function rescue(IERC20 token, address to, uint256 amount) external nonReentrant onlyOwner {
        if (address(token) == address(hook)) revert CannotRescueShares();
        if (to == address(0)) revert AddressZero();
        token.safeTransfer(to, amount);
        emit Rescued(address(token), to, amount);
    }

    /// @notice The owner cannot be renounced: the split and the signature both need one. Ownership moves in two steps
    ///         (transferOwnership, then acceptOwnership by the new owner).
    function renounceOwnership() public view override onlyOwner {
        revert NoRenounce();
    }
}
