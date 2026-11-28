// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {FeeBook} from "./FeeBook.sol";

/// @title Store
/// @notice The hook's one storage slot. The hook and every library reach the same layout through
///         `store()`, so a library that runs by DELEGATECALL reads and writes the hook's own state.
library Store {
    /// @notice A pool's settings: chosen once, when it opens, and never changed.
    /// @param curator the only account that may open the pool and steer its range
    /// @param feeCapBps the curator's fee, as basis points of the gain above the high-water mark (at most 2,000)
    /// @param vestPeriod the seconds over which a curator fee is released
    /// @param maxAge the oldest a Chainlink price may be, in seconds, and still count as live
    /// @param source the price source that answers for this pair (on the hook's approved list)
    /// @param widthMin the narrowest the range may be, in ticks
    /// @param widthMax the widest the range may be, in ticks
    /// @param offsetMax how far the range's centre may be from Chainlink's tick
    /// @param capacity the most shares the pool may ever have
    /// @param feeBase the swap fee when calm and on Chainlink's price, in pips (changing-fee pools only)
    /// @param feeCap the most a swap can ever pay, in pips, at most 10,000 (1%); zero means the pool has a fixed fee
    /// @param gapSlope pips added per tick between the pool's price and Chainlink's
    /// @param moveSlope pips added per tick Chainlink's price moved since the hook last looked
    /// @param flow which swaps pay the gap term: 0 every swap, 1 only a swap that moves the pool away from
    ///        Chainlink's price, 2 only a swap that moves it back toward it (changing-fee pools only)
    /// @param receipts 0 off, 1 a receipt for any payee, 2 only for a payee that holds `payeeRegistry`'s credential,
    ///        3 only inside [windowStart, windowEnd)
    /// @param payeeRegistry the credential registry of rule 2 (zero otherwise)
    /// @param windowStart the first second of rule 3's window (zero otherwise)
    /// @param windowEnd the first second after rule 3's window (zero otherwise)
    /// @param router the router whose msgSender() is a receipt's payer; zero means receipts carry no payer
    /// @param shareBps the slice of every swap fee the range collects that goes to the pool's named recipients, in basis
    ///        points (0 off, at most 3,000); the rest stays with the providers
    /// @param standing 1 lets a provider's signed standing order (EXIT_BELOW / EXIT_ABOVE) be run by anyone; 0 off
    struct Settings {
        address curator;
        uint16 feeCapBps;
        uint32 vestPeriod;
        uint32 maxAge;
        address source;
        int24 widthMin;
        int24 widthMax;
        int24 offsetMax;
        uint128 capacity;
        uint24 feeBase;
        uint24 feeCap;
        uint24 gapSlope;
        uint24 moveSlope;
        uint8 flow;
        uint8 receipts;
        address payeeRegistry;
        uint40 windowStart;
        uint40 windowEnd;
        address router;
        uint8 standing;
        uint16 shareBps;
        address registry;
        address plugin;
        uint8 gate;
        bytes32 gateRoot;
        address gateVerifier;
    }

    /// @notice A pool's book: the numbers that change.
    /// @param lower the range's lower tick
    /// @param upper the range's upper tick
    /// @param lookedBlock the last block whose first swap asked the rule whether to move the range
    /// @param movedBlock the last block in which the range moved (at most one move per block)
    /// @param nonce the curator's signing number: a signed range names it, and it is used once
    /// @param lastRefTick Chainlink's tick when the hook last looked (for the fee's move term)
    /// @param moveTicks the running move of Chainlink's price the fee still charges: every swap pays it while it is owed
    /// @param moveBlock the last block in which the running move grew; it stays owed MOVE_BLOCKS blocks from there
    ///        (fix round D10), so a dust swap in the block of a move cannot take it from the swaps behind it
    /// @dev The first slot holds lower to moveBlock, 256 bits: the block numbers and the nonce are 40 bits each (2^40
    ///      blocks is 8,700 years at four blocks a second; 2^40 signed widths, at most one a block), so moveBlock took
    ///      no new slot (fix round S11).
    /// @param idle0 token0 that does not fit the range, held as claims on the PoolManager
    /// @param idle1 the same for token1
    /// @param hold0 the hold basket: the token0 the providers would hold had nothing been done
    /// @param hold1 the same for token1
    /// @dev idle0/idle1 share one slot and hold0/hold1 another (every join, exit and re-centre writes both of a pair):
    /// 3 slots after the packed first one instead of 4. A write at or above 2^128 reverts (SafeCast), as v4's own
    /// amounts are 128-bit.
    /// @param marks the curator-fee marks (FeeBook)
    struct Book {
        int24 lower;
        int24 upper;
        uint40 lookedBlock;
        uint40 movedBlock;
        uint40 nonce;
        int24 lastRefTick;
        uint24 moveTicks;
        uint40 moveBlock;
        uint128 idle0;
        uint128 idle1;
        uint128 hold0;
        uint128 hold1;
        FeeBook.Marks marks;
    }

    /// @notice Limit orders of one pool, tick, direction and epoch (Orders).
    /// @param filled true once a swap crossed the bucket and afterSwap took it out
    /// @param liquidity the liquidity of all orders in the bucket
    /// @param amount0 what the bucket turned into, set when it is filled
    /// @param sizes each owner's liquidity in the bucket
    struct Bucket {
        bool filled;
        uint128 liquidity;
        uint256 amount0;
        uint256 amount1;
        mapping(address owner => uint128) sizes;
        // audit A2: the swap fees the bucket's shared position earned, per unit of liquidity (x 2^128, rounded down),
        // and each owner's reading of it from when it last placed
        uint256 growth0;
        uint256 growth1;
        mapping(address owner => uint256) kept0;
        mapping(address owner => uint256) kept1;
    }

    /// @notice A waiting swap (Waits).
    /// @param left the parked token still waiting
    /// @param got the other token the fills gave
    /// @param limit the worst Chainlink price the owner accepts, as sqrtPriceX96 (0: none): a wait selling token0 is
    ///        filled only at or above it, one selling token1 only at or below it
    /// @param expiry the last second the wait may be filled (0: none); what is left is the owner's to take back
    /// @dev Ordered for packing: owner and zeroForOne share a slot, left and got share one (a fill writes both). The
    ///      limit and the expiry were appended (2026-11-20) and share a fourth slot: the first three never moved.
    struct Wait {
        address owner;
        bool zeroForOne;
        PoolId pool;
        uint128 left;
        uint128 got;
        uint160 limit;
        uint40 expiry;
    }

    /// @notice The people who share a pool's released curator fee besides the curator (FeeSplit).
    /// @param to the recipients, at most eight
    /// @param bps each one's share of the released fee, in basis points; the curator keeps the rest
    struct Split {
        address[] to;
        uint16[] bps;
    }

    /// @notice The lists a pool may name at OPEN, beside its settings: the curator-fee split and the swap-fee
    ///         share. Either may be empty.
    struct Lists {
        address[] splitTo;
        uint16[] splitBps;
        address[] shareTo;
        uint16[] shareBps;
    }

    /// @notice What the hook owes one recipient of a pool's swap-fee share, in each currency.
    struct Owed {
        uint256 amount0;
        uint256 amount1;
    }

    struct Layout {
        mapping(PoolId => Settings) settings;
        mapping(PoolId => Book) book;
        // ---- the share ledger ----
        mapping(uint256 id => uint256) totalSupply;
        mapping(address owner => mapping(uint256 id => uint256)) balanceOf;
        mapping(address owner => mapping(address spender => mapping(uint256 id => uint256))) allowance;
        mapping(address owner => mapping(address operator => bool)) isOperator;
        // ---- limit orders (appended: the layout above never moves) ----
        mapping(bytes32 slot => uint256) orderEpoch;
        mapping(bytes32 bucket => Bucket) buckets;
        // ---- waiting swaps (appended) ----
        uint256 waitCount;
        mapping(uint256 number => Wait) waits;
        mapping(bytes32 queue => mapping(uint256 => uint256)) waitQueue;
        mapping(bytes32 queue => uint256) waitHead;
        mapping(bytes32 queue => uint256) waitTail;
        // ---- the fee split (appended) ----
        mapping(PoolId => Split) splits;
        // the receipts already written, by id = keccak256(pool, payee, orderRef, payer)
        mapping(bytes32 receiptId => bool) receipts;
        // each owner's order epoch (cancel or a transfer out raises it) and the orders already run
        mapping(address owner => uint64) standingEpoch;
        mapping(bytes32 orderHash => bool) standingUsed;
        // each pool's swap-fee share list (its bps divide the slice) and what each recipient is owed
        mapping(PoolId => Split) shares;
        mapping(PoolId => mapping(address recipient => Owed)) owed;
        // the accounts a LIST gate has admitted, per pool
        mapping(PoolId => mapping(address account => bool)) admitted;
    }

    /// @dev keccak256(abi.encode(uint256(keccak256("mandate.store")) - 1)) & ~bytes32(uint256(0xff)) (ERC-7201)
    bytes32 internal constant SLOT = 0x3acd032230c714e0bd8b91b2215121d0e171997db5f2bfe7840bbd50b08f1c00;

    function store() internal pure returns (Layout storage s) {
        bytes32 slot = SLOT;
        assembly ("memory-safe") {
            s.slot := slot
        }
    }
}
