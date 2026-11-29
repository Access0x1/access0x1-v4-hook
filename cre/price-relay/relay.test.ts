// The price relay's decision and report encoding, without the CRE host.
import { describe, expect, test } from 'bun:test';
import { decodeAbiParameters, parseAbiParameters } from 'viem';
import { decide, reportPayload } from './relay';

const r = { roundId: 5n, answer: 300_000_000_000n, updatedAt: 1_000n };
describe('decide', () => {
  test('no answer', () => {
    expect(decide({ ...r, roundId: 0n }, { price: 0n, at: 0n }, 2_000n, 3600n, 50n)).toBe('feed has no answer');
    expect(decide({ ...r, answer: 0n }, { price: 0n, at: 0n }, 2_000n, 3600n, 50n)).toBe('feed has no answer');
  });
  test('relay already holds this round', () => {
    expect(decide(r, { price: r.answer, at: 1_000n }, 2_000n, 3600n, 50n)).toBe('relay is up to date');
  });
  test('heartbeat due', () => {
    expect(decide(r, { price: r.answer, at: 999n }, 999n + 3600n, 3600n, 50n)).toBe('write');
  });
  test('deviation at exactly the threshold writes, just under does not', () => {
    const last = { price: 300_000_000_000n, at: 999n };
    expect(decide({ ...r, answer: 301_500_000_000n }, last, 1_000n, 3600n, 50n)).toBe('write'); // +0.50%
    expect(decide({ ...r, answer: 301_499_999_999n }, last, 1_000n, 3600n, 50n)).toBe('no heartbeat due and no deviation');
  });
  test('an empty relay always takes the first price', () => {
    expect(decide(r, { price: 0n, at: 0n }, 1_000n, 3600n, 50n)).toBe('write');
  });
});

describe('reportPayload', () => {
  test('is abi.encode(int256 price, uint256 timestamp), the feed time', () => {
    const [p, t] = decodeAbiParameters(parseAbiParameters('int256 price, uint256 timestamp'), reportPayload(123n, 456n));
    expect(p).toBe(123n);
    expect(t).toBe(456n);
  });
});
