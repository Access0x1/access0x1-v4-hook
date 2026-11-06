import { Address, BigInt, Bytes, ethereum } from "@graphprotocol/graph-ts";
// Both data sources (routed hook, CoW hook) share one ABI, so the handlers take the event classes of the first.
import {
  PoolOpened,
  Deposited,
  Withdrawn,
  Moved,
  FeesCollected,
  PerformanceFee as PerformanceFeeEvent,
  Clawback as ClawbackEvent,
  Vested,
  Migrated,
  Transfer,
  Waiting,
  Matched,
  Closed,
  LimitPlaced as LimitPlacedEvent,
  LimitCancelled as LimitCancelledEvent,
  LimitFilled as LimitFilledEvent,
  LimitTaken as LimitTakenEvent,
} from "../generated/Hook/Access0x1V4Hook";
import {
  Pool,
  Curator,
  Move,
  FeeCollection,
  PerformanceFee,
  Clawback,
  Vest,
  Migration,
  Deposit,
  Withdrawal,
  ShareBalance,
  CowWaiting,
  CowMatched,
  CowClosed,
  LimitPlaced,
  LimitCancelled,
  LimitFilled,
  LimitTaken,
} from "../generated/schema";

const ZERO = BigInt.zero();
const ZERO_ADDRESS = Address.zero();

/** txHash ++ logIndex: unique per log. */
export function eventId(event: ethereum.Event): Bytes {
  return event.transaction.hash.concatI32(event.logIndex.toI32());
}

/** ERC-6909 share id is uint256(PoolId): turn it back into the 32 big-endian bytes the PoolId events carry. */
export function poolIdOfShareId(shareId: BigInt): Bytes {
  const little = changetype<Bytes>(Bytes.fromBigInt(shareId));
  const out = new Bytes(32);
  const n = little.length < 32 ? little.length : 32;
  for (let i = 0; i < n; i++) {
    out[31 - i] = little[i];
  }
  return out;
}

function newPool(id: Bytes, curator: Bytes, strategy: Bytes, hook: Bytes, event: ethereum.Event): Pool {
  const pool = new Pool(id);
  pool.curator = curator;
  pool.curatorEntity = curator;
  pool.strategy = strategy;
  pool.hook = hook;
  pool.openedAt = event.block.timestamp;
  pool.openedAtBlock = event.block.number;
  pool.openedTx = event.transaction.hash;
  pool.moves = 0;
  pool.intentMoves = 0;
  pool.fees0 = ZERO;
  pool.fees1 = ZERO;
  pool.feeCollections = 0;
  pool.performanceFeeShares = ZERO;
  pool.clawbackShares = ZERO;
  pool.vestedShares = ZERO;
  pool.totalShares = ZERO;
  pool.deposits = 0;
  pool.withdrawals = 0;
  return pool;
}

export function handlePoolOpened(event: PoolOpened): void {
  const id = event.params.id;
  const curatorAddress = event.params.curator;
  let curator = Curator.load(curatorAddress);
  if (curator == null) {
    curator = new Curator(curatorAddress);
    curator.poolCount = 0;
    curator.moves = 0;
    curator.intentMoves = 0;
    curator.firstPoolAt = event.block.timestamp;
  }
  curator.poolCount = curator.poolCount + 1;
  curator.save();

  // A pool opens once; if a reorg-free replay ever delivers it twice, keep the first.
  if (Pool.load(id) != null) return;
  newPool(id, curatorAddress, event.params.strategy, event.address, event).save();
}

export function handleMoved(event: Moved): void {
  const pool = Pool.load(event.params.id);
  if (pool == null) return;
  const move = new Move(eventId(event));
  move.pool = pool.id;
  move.curator = pool.curator;
  move.lower = event.params.lower;
  move.upper = event.params.upper;
  move.byIntent = event.params.byIntent;
  move.block = event.block.number;
  move.timestamp = event.block.timestamp;
  move.tx = event.transaction.hash;
  move.save();

  pool.moves = pool.moves + 1;
  if (event.params.byIntent) pool.intentMoves = pool.intentMoves + 1;
  pool.lastMove = move.id;
  pool.save();

  const curator = Curator.load(pool.curator);
  if (curator != null) {
    curator.moves = curator.moves + 1;
    if (event.params.byIntent) curator.intentMoves = curator.intentMoves + 1;
    curator.save();
  }
}

export function handleFeesCollected(event: FeesCollected): void {
  const pool = Pool.load(event.params.id);
  if (pool == null) return;
  const row = new FeeCollection(eventId(event));
  row.pool = pool.id;
  row.amount0 = event.params.amount0;
  row.amount1 = event.params.amount1;
  row.block = event.block.number;
  row.timestamp = event.block.timestamp;
  row.tx = event.transaction.hash;
  row.save();
  pool.fees0 = pool.fees0.plus(event.params.amount0);
  pool.fees1 = pool.fees1.plus(event.params.amount1);
  pool.feeCollections = pool.feeCollections + 1;
  pool.save();
}

export function handlePerformanceFee(event: PerformanceFeeEvent): void {
  const pool = Pool.load(event.params.id);
  if (pool == null) return;
  const row = new PerformanceFee(eventId(event));
  row.pool = pool.id;
  row.shares = event.params.shares;
  row.ratio = event.params.ratio;
  row.block = event.block.number;
  row.timestamp = event.block.timestamp;
  row.tx = event.transaction.hash;
  row.save();
  pool.performanceFeeShares = pool.performanceFeeShares.plus(event.params.shares);
  pool.save();
}

export function handleClawback(event: ClawbackEvent): void {
  const pool = Pool.load(event.params.id);
  if (pool == null) return;
  const row = new Clawback(eventId(event));
  row.pool = pool.id;
  row.shares = event.params.shares;
  row.ratio = event.params.ratio;
  row.block = event.block.number;
  row.timestamp = event.block.timestamp;
  row.tx = event.transaction.hash;
  row.save();
  pool.clawbackShares = pool.clawbackShares.plus(event.params.shares);
  pool.save();
}

export function handleVested(event: Vested): void {
  const pool = Pool.load(event.params.id);
  if (pool == null) return;
  const row = new Vest(eventId(event));
  row.pool = pool.id;
  row.curator = event.params.curator;
  row.shares = event.params.shares;
  row.block = event.block.number;
  row.timestamp = event.block.timestamp;
  row.tx = event.transaction.hash;
  row.save();
  pool.vestedShares = pool.vestedShares.plus(event.params.shares);
  pool.save();
}

export function handleMigrated(event: Migrated): void {
  // Both pools must exist for the relations; they do, a migration moves shares between two opened pools.
  if (Pool.load(event.params.from) == null || Pool.load(event.params.to) == null) return;
  const row = new Migration(eventId(event));
  row.fromPool = event.params.from;
  row.toPool = event.params.to;
  row.owner = event.params.owner;
  row.sharesIn = event.params.sharesIn;
  row.sharesOut = event.params.sharesOut;
  row.block = event.block.number;
  row.timestamp = event.block.timestamp;
  row.tx = event.transaction.hash;
  row.save();
}

export function handleDeposited(event: Deposited): void {
  const pool = Pool.load(event.params.id);
  if (pool == null) return;
  const row = new Deposit(eventId(event));
  row.pool = pool.id;
  row.owner = event.params.owner;
  row.shares = event.params.shares;
  row.amount0 = event.params.amount0;
  row.amount1 = event.params.amount1;
  row.block = event.block.number;
  row.timestamp = event.block.timestamp;
  row.tx = event.transaction.hash;
  row.save();
  pool.deposits = pool.deposits + 1;
  pool.save();
}

export function handleWithdrawn(event: Withdrawn): void {
  const pool = Pool.load(event.params.id);
  if (pool == null) return;
  const row = new Withdrawal(eventId(event));
  row.pool = pool.id;
  row.owner = event.params.owner;
  row.shares = event.params.shares;
  row.amount0 = event.params.amount0;
  row.amount1 = event.params.amount1;
  row.block = event.block.number;
  row.timestamp = event.block.timestamp;
  row.tx = event.transaction.hash;
  row.save();
  pool.withdrawals = pool.withdrawals + 1;
  pool.save();
}

function bump(pool: Bytes, holder: Address, delta: BigInt, block: BigInt): void {
  const id = pool.concat(holder);
  let row = ShareBalance.load(id);
  if (row == null) {
    row = new ShareBalance(id);
    row.pool = pool;
    row.holder = holder;
    row.balance = ZERO;
  }
  row.balance = row.balance.plus(delta);
  row.updatedAtBlock = block;
  row.save();
}

/**
 * Share balances come ONLY from ERC-6909 Transfer, so Deposited / Withdrawn / Migrated (which also mint and burn)
 * are never counted twice. A mint is a Transfer from zero, a burn a Transfer to zero.
 */
export function handleTransfer(event: Transfer): void {
  const poolId = poolIdOfShareId(event.params.id);
  const pool = Pool.load(poolId);
  if (pool == null) return; // an id that is not a pool of this hook
  const amount = event.params.amount;
  if (event.params.sender == ZERO_ADDRESS) {
    pool.totalShares = pool.totalShares.plus(amount);
    pool.save();
  } else {
    bump(poolId, event.params.sender, amount.neg(), event.block.number);
  }
  if (event.params.receiver == ZERO_ADDRESS) {
    pool.totalShares = pool.totalShares.minus(amount);
    pool.save();
  } else {
    bump(poolId, event.params.receiver, amount, event.block.number);
  }
}

export function handleWaiting(event: Waiting): void {
  if (Pool.load(event.params.poolId) == null) return;
  const row = new CowWaiting(eventId(event));
  row.orderId = event.params.orderId;
  row.owner = event.params.owner;
  row.pool = event.params.poolId;
  row.sellsCurrency0 = event.params.sellsCurrency0;
  row.limitTick = event.params.limitTick;
  row.epoch = event.params.epoch;
  row.amount = event.params.amount;
  row.expiry = event.params.expiry;
  row.block = event.block.number;
  row.timestamp = event.block.timestamp;
  row.tx = event.transaction.hash;
  row.save();
}

export function handleMatched(event: Matched): void {
  if (Pool.load(event.params.poolId) == null) return;
  const row = new CowMatched(eventId(event));
  row.pool = event.params.poolId;
  row.sellsCurrency0 = event.params.sellsCurrency0;
  row.limitTick = event.params.limitTick;
  row.epoch = event.params.epoch;
  row.makersSold = event.params.makersSold;
  row.makersGot = event.params.makersGot;
  row.block = event.block.number;
  row.timestamp = event.block.timestamp;
  row.tx = event.transaction.hash;
  row.save();
}

export function handleClosed(event: Closed): void {
  const row = new CowClosed(eventId(event));
  row.orderId = event.params.orderId;
  row.owner = event.params.owner;
  row.returned = event.params.returned;
  row.proceeds = event.params.proceeds;
  row.soldNow = event.params.soldNow;
  row.gotNow = event.params.gotNow;
  row.block = event.block.number;
  row.timestamp = event.block.timestamp;
  row.tx = event.transaction.hash;
  row.save();
}

export function handleLimitPlaced(event: LimitPlacedEvent): void {
  if (Pool.load(event.params.poolId) == null) return;
  const row = new LimitPlaced(eventId(event));
  row.pool = event.params.poolId;
  row.owner = event.params.owner;
  row.zeroForOne = event.params.zeroForOne;
  row.tickLower = event.params.tickLower;
  row.epoch = event.params.epoch;
  row.liquidity = event.params.liquidity;
  row.paid = event.params.paid;
  row.block = event.block.number;
  row.timestamp = event.block.timestamp;
  row.tx = event.transaction.hash;
  row.save();
}

export function handleLimitCancelled(event: LimitCancelledEvent): void {
  if (Pool.load(event.params.poolId) == null) return;
  const row = new LimitCancelled(eventId(event));
  row.pool = event.params.poolId;
  row.owner = event.params.owner;
  row.zeroForOne = event.params.zeroForOne;
  row.tickLower = event.params.tickLower;
  row.epoch = event.params.epoch;
  row.liquidity = event.params.liquidity;
  row.amount0 = event.params.amount0;
  row.amount1 = event.params.amount1;
  row.block = event.block.number;
  row.timestamp = event.block.timestamp;
  row.tx = event.transaction.hash;
  row.save();
}

export function handleLimitFilled(event: LimitFilledEvent): void {
  if (Pool.load(event.params.poolId) == null) return;
  const row = new LimitFilled(eventId(event));
  row.pool = event.params.poolId;
  row.zeroForOne = event.params.zeroForOne;
  row.tickLower = event.params.tickLower;
  row.epoch = event.params.epoch;
  row.amount0 = event.params.amount0;
  row.amount1 = event.params.amount1;
  row.block = event.block.number;
  row.timestamp = event.block.timestamp;
  row.tx = event.transaction.hash;
  row.save();
}

export function handleLimitTaken(event: LimitTakenEvent): void {
  if (Pool.load(event.params.poolId) == null) return;
  const row = new LimitTaken(eventId(event));
  row.pool = event.params.poolId;
  row.owner = event.params.owner;
  row.zeroForOne = event.params.zeroForOne;
  row.tickLower = event.params.tickLower;
  row.epoch = event.params.epoch;
  row.amount0 = event.params.amount0;
  row.amount1 = event.params.amount1;
  row.block = event.block.number;
  row.timestamp = event.block.timestamp;
  row.tx = event.transaction.hash;
  row.save();
}
