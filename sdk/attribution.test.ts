// Run: node --experimental-strip-types sdk/attribution.test.ts   (or: bun sdk/attribution.test.ts)
import assert from 'node:assert/strict'
import { appendSuffix, decodeSuffix, encodeSuffix, ERC_MARKER } from './attribution.ts'

// The draft's own example: txData||"baseapp"||7||0||marker
assert.equal(encodeSuffix(['baseapp']), '62617365617070' + '07' + '00' + ERC_MARKER)
// Two codes: "baseapp,morpho" is 14 bytes
assert.equal(encodeSuffix(['baseapp', 'morpho']), '626173656170702c6d6f7270686f' + '0e' + '00' + ERC_MARKER)

const call = '0xa9059cbb' + '00'.repeat(64)
const withSuffix = appendSuffix(call, ['bc_ib8t0623'])
assert.ok(withSuffix.startsWith(call), 'the call itself is unchanged')
assert.equal(withSuffix.slice(-32), ERC_MARKER, 'the last 16 bytes are the marker')
assert.deepEqual(decodeSuffix(withSuffix), { codes: ['bc_ib8t0623'], txData: call })
assert.deepEqual(decodeSuffix(appendSuffix(call, ['a', 'b_2']))?.codes, ['a', 'b_2'])
assert.equal(decodeSuffix(call), null, 'no marker, no attribution')
assert.equal(decodeSuffix('0x' + '01' + '01' + ERC_MARKER), null, 'another schema is not read')
assert.equal(decodeSuffix('0x' + 'ff' + '00' + ERC_MARKER), null, 'a length longer than the data')
assert.throws(() => encodeSuffix(['a,b']), /comma/)
assert.throws(() => encodeSuffix(['é']), /ASCII/)
assert.throws(() => encodeSuffix([]), /at least one/)
assert.throws(() => encodeSuffix(['x'.repeat(256)]), /255/)
console.log('attribution: 13 assertions passed')
