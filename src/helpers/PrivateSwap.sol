// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {SafeCast} from "@uniswap/v4-core/src/libraries/SafeCast.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {Mandate} from "../Mandate.sol";

/// @notice Who may hold a restricted token (Robinhood Chain's Stock Tokens). An adapter over the token's own rules (gate G-PS1).
interface IEligibility {
    /// @notice True when `token` may only be held by eligible accounts.
    function restricted(address token) external view returns (bool);
    /// @notice True when `account` may hold the restricted tokens.
    function eligible(address account) external view returns (bool);
}

/// @title PrivateSwap
/// @notice Sealed swaps on Mandate pools, for wallets bound to a World ID. A wallet seals a hash of its order; from the next
///         block on, anyone holding the order and its salt runs it. Until it runs nobody can tell the pool, the direction, the
///         amount, the limit or the recipient. Once it runs ALL of it is public: this is not a shielded pool.
///         One private-swap ID (`tag`) per person: a hash of their World ID nullifier for the action "mandate-private", signed
///         to one wallet at a time by the issuer. The guardian (a Safe) may block a tag: that person can then bind, seal or
///         run nothing from any wallet. A block names no one and holds nothing: this contract keeps no money between calls,
///         the person's public swaps and their exit from the pool are untouched.
/// @dev Beside the hook, never in it: Mandate refuses no swap and its address, flags and mask stay as they are (08 part S).
contract PrivateSwap is IUnlockCallback, EIP712, ReentrancyGuardTransient {
    using SafeERC20 for IERC20;

    /// @notice What a seal commits to. `amountIn` is exact input; `minOut` the least `to` must receive.
    struct Order {
        PoolKey key;
        bool zeroForOne;
        uint128 amountIn;
        uint128 minOut;
        address to;
        uint64 deadline;
    }

    /// @notice A wallet's private-swap ID and until when it counts. A wallet keeps its tag for good; a dead binding has
    ///         `expiresAt` 0 (the tag moved to another wallet).
    struct Binding {
        bytes32 tag;
        uint64 expiresAt;
    }

    /// @notice A seal: the block and the time it was made.
    struct Seal {
        uint64 blockNumber;
        uint64 time;
    }

    Mandate public immutable hook;
    IPoolManager public immutable manager;
    /// @notice The signer of bindings: the human badge's issuer, after World ID checked the person.
    address public immutable issuer;
    /// @notice The only account that may block or unblock a tag, and it can do nothing else.
    address public immutable guardian;
    /// @notice Zero where no token is restricted; never zero on Robinhood Chain.
    IEligibility public immutable eligibility;

    uint256 public constant SEAL_LIFE = 1 days;
    uint256 public constant MAX_BINDING = 365 days;
    /// @notice Robinhood Chain, where Stock Tokens live: an eligibility contract is required there.
    uint256 public constant ROBINHOOD_CHAIN = 4663;
    /// @notice Gas for one eligibility answer.
    uint256 public constant READ_GAS = 30_000;
    bytes32 public constant BINDING_TYPEHASH =
        keccak256("PrivateBinding(address wallet,bytes32 tag,uint64 issuedAt,uint64 expiresAt)");

    mapping(address wallet => Binding) public bindingOf;
    mapping(bytes32 tag => address) public walletOf;
    /// @notice The newest binding used per tag: an older signature can never move the tag back.
    mapping(bytes32 tag => uint64) public issuedOf;
    mapping(bytes32 tag => bool) public blocked;
    mapping(bytes32 sealId => Seal) public seals;

    event Bound(address indexed wallet, bytes32 indexed tag, uint64 expiresAt);
    event Sealed(address indexed wallet, bytes32 indexed commitment);
    event Cancelled(address indexed wallet, bytes32 indexed commitment);
    event Ran(address indexed wallet, bytes32 indexed commitment, address runner, uint256 paid, uint256 got);
    event Blocked(bytes32 indexed tag, bytes32 caseRef);
    event Unblocked(bytes32 indexed tag, bytes32 caseRef);

    error BadSetup();
    error EligibilityNeeded();
    error BadTag();
    error BadExpiry();
    error BadSignature();
    error OldBinding();
    error WalletTaken();
    error NotBound();
    error BindingExpired();
    error TagBlocked();
    error AlreadySealed();
    error NoSeal();
    error TooSoon();
    error SealExpired();
    error PastDeadline();
    error NotMandatePool();
    error BadOrder();
    error NotEligible();
    error WrongValue();
    error ShortArrival();
    error TooLittle();
    error RefundFailed();
    error NotGuardian();
    error NotManager();

    constructor(Mandate hook_, address issuer_, address guardian_, IEligibility eligibility_) EIP712("PrivateSwap", "1") {
        if (address(hook_).code.length == 0 || issuer_ == address(0) || guardian_ == address(0)) revert BadSetup();
        if (address(eligibility_) == address(0)) {
            if (block.chainid == ROBINHOOD_CHAIN) revert EligibilityNeeded();
        } else if (address(eligibility_).code.length == 0) {
            revert BadSetup();
        }
        hook = hook_;
        manager = hook_.poolManager();
        issuer = issuer_;
        guardian = guardian_;
        eligibility = eligibility_;
    }

    // ---- the World ID binding ----

    /// @notice Binds the sender to `tag` until `expiresAt`, with the issuer's signature. A tag has one wallet at a time:
    ///         binding it here moves it from the wallet it had. A wallet bound to one tag can never take another.
    function bind(bytes32 tag, uint64 issuedAt, uint64 expiresAt, bytes calldata signature) external {
        if (tag == bytes32(0)) revert BadTag();
        if (blocked[tag]) revert TagBlocked();
        if (expiresAt <= block.timestamp || expiresAt > block.timestamp + MAX_BINDING) revert BadExpiry();
        if (issuedAt > block.timestamp || issuedAt <= issuedOf[tag]) revert OldBinding();
        bytes32 digest =
            _hashTypedDataV4(keccak256(abi.encode(BINDING_TYPEHASH, msg.sender, tag, issuedAt, expiresAt)));
        (address signer, ECDSA.RecoverError err,) = ECDSA.tryRecover(digest, signature);
        if (err != ECDSA.RecoverError.NoError || signer != issuer) revert BadSignature();
        bytes32 had = bindingOf[msg.sender].tag;
        if (had != bytes32(0) && had != tag) revert WalletTaken();
        address old = walletOf[tag];
        if (old != address(0) && old != msg.sender) bindingOf[old].expiresAt = 0;
        bindingOf[msg.sender] = Binding(tag, expiresAt);
        walletOf[tag] = msg.sender;
        issuedOf[tag] = issuedAt;
        emit Bound(msg.sender, tag, expiresAt);
    }

    /// @notice True when `wallet` may seal and run now.
    function canSeal(address wallet) external view returns (bool) {
        Binding memory b = bindingOf[wallet];
        return b.tag != bytes32(0) && b.expiresAt > block.timestamp && !blocked[b.tag];
    }

    function _live(address wallet) private view {
        Binding memory b = bindingOf[wallet];
        if (b.tag == bytes32(0)) revert NotBound();
        if (blocked[b.tag]) revert TagBlocked();
        if (b.expiresAt <= block.timestamp) revert BindingExpired();
    }

    // ---- seal, cancel, run ----

    /// @notice The hash a wallet seals for `order` with its secret `salt`.
    function commitmentOf(Order calldata order, bytes32 salt) public view returns (bytes32) {
        return keccak256(abi.encode(block.chainid, address(this), order, salt));
    }

    /// @notice A seal belongs to the wallet that made it: the same hash sealed by another wallet is another seal.
    function sealIdOf(address wallet, bytes32 commitment) public pure returns (bytes32) {
        return keccak256(abi.encode(wallet, commitment));
    }

    function seal(bytes32 commitment) external {
        _live(msg.sender);
        bytes32 id = sealIdOf(msg.sender, commitment);
        if (seals[id].blockNumber != 0) revert AlreadySealed();
        seals[id] = Seal(uint64(block.number), uint64(block.timestamp));
        emit Sealed(msg.sender, commitment);
    }

    /// @notice Drops one of the sender's seals. Always open, also to a blocked or expired wallet.
    function cancel(bytes32 commitment) external {
        bytes32 id = sealIdOf(msg.sender, commitment);
        if (seals[id].blockNumber == 0) revert NoSeal();
        delete seals[id];
        emit Cancelled(msg.sender, commitment);
    }

    /// @notice Runs `wallet`'s seal of `order`: `order.amountIn` comes from `wallet` (its approval, or the ETH it sends
    ///         itself), the output goes to `order.to`, and what the pool did not use goes back to `wallet`.
    /// @return got what `order.to` received
    function run(address wallet, Order calldata order, bytes32 salt) external payable nonReentrant returns (uint256 got) {
        bytes32 commitment = commitmentOf(order, salt);
        bytes32 id = sealIdOf(wallet, commitment);
        Seal memory s = seals[id];
        if (s.blockNumber == 0) revert NoSeal();
        if (block.number <= s.blockNumber) revert TooSoon();
        if (block.timestamp > uint256(s.time) + SEAL_LIFE) revert SealExpired();
        if (block.timestamp > order.deadline) revert PastDeadline();
        _live(wallet);
        if (address(order.key.hooks) != address(hook)) revert NotMandatePool();
        if (order.amountIn == 0 || order.to == address(0)) revert BadOrder();
        _checkEligible(order.key, wallet, order.to);
        delete seals[id];

        Currency tokenIn = order.zeroForOne ? order.key.currency0 : order.key.currency1;
        if (tokenIn.isAddressZero()) {
            if (msg.sender != wallet || msg.value != order.amountIn) revert WrongValue();
        } else {
            if (msg.value != 0) revert WrongValue();
            IERC20 token = IERC20(Currency.unwrap(tokenIn));
            uint256 before = token.balanceOf(address(this));
            token.safeTransferFrom(wallet, address(this), order.amountIn);
            if (token.balanceOf(address(this)) - before != order.amountIn) revert ShortArrival();
        }

        uint256 paid;
        (paid, got) = abi.decode(manager.unlock(abi.encode(order)), (uint256, uint256));
        if (got < order.minOut) revert TooLittle();
        uint256 back = order.amountIn - paid;
        if (back != 0) {
            if (tokenIn.isAddressZero()) {
                (bool ok,) = wallet.call{value: back}("");
                if (!ok) revert RefundFailed();
            } else {
                IERC20(Currency.unwrap(tokenIn)).safeTransfer(wallet, back);
            }
        }
        emit Ran(wallet, commitment, msg.sender, paid, got);
    }

    /// @dev The swap, inside the PoolManager's unlock: exact input, no price limit of its own (`minOut` is the limit), the
    ///      input paid from what this contract holds for this run, the output taken straight to the recipient.
    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        if (msg.sender != address(manager)) revert NotManager();
        Order memory o = abi.decode(data, (Order));
        BalanceDelta delta = manager.swap(
            o.key,
            SwapParams({
                zeroForOne: o.zeroForOne,
                amountSpecified: -SafeCast.toInt256(uint256(o.amountIn)),
                sqrtPriceLimitX96: o.zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            ""
        );
        (Currency sold, Currency bought) =
            o.zeroForOne ? (o.key.currency0, o.key.currency1) : (o.key.currency1, o.key.currency0);
        int128 soldDelta = o.zeroForOne ? delta.amount0() : delta.amount1();
        int128 boughtDelta = o.zeroForOne ? delta.amount1() : delta.amount0();
        uint256 paid = soldDelta < 0 ? uint256(uint128(-soldDelta)) : 0;
        uint256 got = boughtDelta > 0 ? uint256(uint128(boughtDelta)) : 0;
        if (paid != 0) {
            manager.sync(sold);
            if (sold.isAddressZero()) {
                manager.settle{value: paid}();
            } else {
                IERC20(Currency.unwrap(sold)).safeTransfer(address(manager), paid);
                manager.settle();
            }
        }
        if (got != 0) manager.take(bought, o.to, got);
        return abi.encode(paid, got);
    }

    // ---- Stock Tokens: never a way around who may hold them ----

    function _checkEligible(PoolKey calldata key, address wallet, address to) private view {
        if (address(eligibility) == address(0)) return;
        if (!_restricted(key.currency0) && !_restricted(key.currency1)) return;
        if (!_ask(abi.encodeCall(IEligibility.eligible, (wallet)))) revert NotEligible();
        if (!_ask(abi.encodeCall(IEligibility.eligible, (to)))) revert NotEligible();
    }

    /// @dev Native ETH is never restricted. Any answer but a clean "no" counts as restricted (fail closed).
    function _restricted(Currency c) private view returns (bool) {
        if (c.isAddressZero()) return false;
        (bool answered, uint256 word) = _read(abi.encodeCall(IEligibility.restricted, (Currency.unwrap(c))));
        return !(answered && word == 0);
    }

    /// @dev Only the exact word 1 is a yes.
    function _ask(bytes memory input) private view returns (bool) {
        (bool answered, uint256 word) = _read(input);
        return answered && word == 1;
    }

    /// @dev One capped staticcall; answered only for exactly one word back.
    function _read(bytes memory input) private view returns (bool answered, uint256 word) {
        address target = address(eligibility);
        uint256 gasCap = READ_GAS;
        assembly ("memory-safe") {
            answered := staticcall(gasCap, target, add(input, 0x20), mload(input), 0, 0)
            if answered {
                answered := eq(returndatasize(), 0x20)
                if answered {
                    returndatacopy(0, 0, 0x20)
                    word := mload(0)
                }
            }
        }
    }

    // ---- the guardian ----

    /// @notice Stops `tag` (one person, every wallet) from binding, sealing and running. `caseRef` is a hash of the case
    ///         file, never a name.
    function blockTag(bytes32 tag, bytes32 caseRef) external {
        if (msg.sender != guardian) revert NotGuardian();
        if (tag == bytes32(0)) revert BadTag();
        blocked[tag] = true;
        emit Blocked(tag, caseRef);
    }

    function unblockTag(bytes32 tag, bytes32 caseRef) external {
        if (msg.sender != guardian) revert NotGuardian();
        blocked[tag] = false;
        emit Unblocked(tag, caseRef);
    }
}
