import { assert, describe, test, clearStore, beforeEach, newMockEvent } from "matchstick-as/assembly/index";
import { Address, BigInt, Bytes, ethereum } from "@graphprotocol/graph-ts";
import { PoolOpened, Moved, Transfer } from "../generated/Hook/Access0x1V4Hook";
import { handlePoolOpened, handleMoved, handleTransfer, poolIdOfShareId } from "../src/mapping";

const HOOK = Address.fromString("0xFD1600C94658C1cBe3DDba293aafbb01b2A8E8C0");
const CURATOR = Address.fromString("0x00000000000000000000000000000000000000c1");
const STRATEGY = Address.fromString("0xeB8e14d976daBb6B951B18bA352E5bb49bA32364");
const POOL = Bytes.fromHexString("0x1111111111111111111111111111111111111111111111111111111111111111");

function opened(): PoolOpened {
  const e = changetype<PoolOpened>(newMockEvent());
  e.address = HOOK;
  e.parameters = new Array<ethereum.EventParam>();
  e.parameters.push(new ethereum.EventParam("id", ethereum.Value.fromFixedBytes(POOL)));
  e.parameters.push(new ethereum.EventParam("curator", ethereum.Value.fromAddress(CURATOR)));
  e.parameters.push(new ethereum.EventParam("strategy", ethereum.Value.fromAddress(STRATEGY)));
  return e;
}

function moved(byIntent: boolean, logIndex: i32): Moved {
  const e = changetype<Moved>(newMockEvent());
  e.address = HOOK;
  e.logIndex = e.logIndex.plus(ethereum.Value.fromI32(logIndex).toBigInt());
  e.parameters = new Array<ethereum.EventParam>();
  e.parameters.push(new ethereum.EventParam("id", ethereum.Value.fromFixedBytes(POOL)));
  e.parameters.push(new ethereum.EventParam("lower", ethereum.Value.fromI32(-600)));
  e.parameters.push(new ethereum.EventParam("upper", ethereum.Value.fromI32(600)));
  e.parameters.push(new ethereum.EventParam("byIntent", ethereum.Value.fromBoolean(byIntent)));
  return e;
}

describe("PoolOpened and Moved", () => {
  beforeEach(() => {
    clearStore();
  });

  test("PoolOpened creates the Pool and the Curator", () => {
    handlePoolOpened(opened());
    assert.entityCount("Pool", 1);
    assert.entityCount("Curator", 1);
    assert.fieldEquals("Pool", POOL.toHexString(), "curator", CURATOR.toHexString());
    assert.fieldEquals("Pool", POOL.toHexString(), "strategy", STRATEGY.toHexString());
    assert.fieldEquals("Pool", POOL.toHexString(), "hook", HOOK.toHexString());
    assert.fieldEquals("Pool", POOL.toHexString(), "moves", "0");
    assert.fieldEquals("Curator", CURATOR.toHexString(), "poolCount", "1");
  });

  test("Moved counts per pool and per curator, and tells intent moves apart", () => {
    handlePoolOpened(opened());
    handleMoved(moved(false, 1));
    handleMoved(moved(true, 2));
    assert.entityCount("Move", 2);
    assert.fieldEquals("Pool", POOL.toHexString(), "moves", "2");
    assert.fieldEquals("Pool", POOL.toHexString(), "intentMoves", "1");
    assert.fieldEquals("Curator", CURATOR.toHexString(), "moves", "2");
    assert.fieldEquals("Curator", CURATOR.toHexString(), "intentMoves", "1");
  });

  test("Moved on an unknown pool writes nothing", () => {
    handleMoved(moved(false, 1));
    assert.entityCount("Move", 0);
  });
});

describe("Transfer", () => {
  beforeEach(() => {
    clearStore();
  });

  test("share id turns back into the 32-byte PoolId", () => {
    const shareId = BigInt.fromUnsignedBytes(changetype<Bytes>(Bytes.fromHexString("0x1111111111111111111111111111111111111111111111111111111111111111").reverse()));
    assert.bytesEquals(POOL, poolIdOfShareId(shareId));
  });

  test("mint then transfer keeps balances and total shares", () => {
    handlePoolOpened(opened());
    const shareId = BigInt.fromUnsignedBytes(changetype<Bytes>(Bytes.fromHexString("0x1111111111111111111111111111111111111111111111111111111111111111").reverse()));
    const alice = Address.fromString("0x00000000000000000000000000000000000000a1");
    const bob = Address.fromString("0x00000000000000000000000000000000000000b2");
    handleTransfer(transfer(Address.zero(), alice, shareId, 100, 1));
    handleTransfer(transfer(alice, bob, shareId, 30, 2));
    handleTransfer(transfer(bob, Address.zero(), shareId, 10, 3));
    assert.fieldEquals("ShareBalance", POOL.concat(alice).toHexString(), "balance", "70");
    assert.fieldEquals("ShareBalance", POOL.concat(bob).toHexString(), "balance", "20");
    assert.fieldEquals("Pool", POOL.toHexString(), "totalShares", "90");
  });
});

function transfer(from: Address, to: Address, id: BigInt, amount: i32, logIndex: i32): Transfer {
  const e = changetype<Transfer>(newMockEvent());
  e.address = HOOK;
  e.logIndex = BigInt.fromI32(logIndex);
  e.parameters = new Array<ethereum.EventParam>();
  e.parameters.push(new ethereum.EventParam("caller", ethereum.Value.fromAddress(from)));
  e.parameters.push(new ethereum.EventParam("sender", ethereum.Value.fromAddress(from)));
  e.parameters.push(new ethereum.EventParam("receiver", ethereum.Value.fromAddress(to)));
  e.parameters.push(new ethereum.EventParam("id", ethereum.Value.fromUnsignedBigInt(id)));
  e.parameters.push(new ethereum.EventParam("amount", ethereum.Value.fromI32(amount)));
  return e;
}
