// ERC-8021 transaction attribution: a data suffix appended to the END of a transaction's calldata.
// Contracts ignore it; indexers read it off chain. No dependencies.
//
// Written from the ERC-8021 draft text (ethereum/ERCs pull request 1209, commit 457532f, not merged when
// read on 2026-11-16, so the layout may still change). Schema 0 only:
//
//   txData || codes || codesLength (1 byte) || schemaId 0x00 (1 byte) || ercMarker (16 bytes: 0x8021 x 8)
//
// `codes` is 7-bit ASCII, several codes joined by a comma (0x2C); a code must not contain a comma.
// Schema 0 means the chain's canonical code registry. Schemas 1 (custom registry) and 2 (CBOR) are not built.

export const ERC_MARKER = '80218021802180218021802180218021'
const SCHEMA_0 = '00'

const strip = (hex: string): string => {
  const h = hex.startsWith('0x') ? hex.slice(2) : hex
  if (h.length % 2 !== 0 || !/^[0-9a-fA-F]*$/.test(h)) throw new Error('not hex bytes')
  return h.toLowerCase()
}

/** The Schema 0 suffix for one or more codes, as hex without 0x. */
export function encodeSuffix(codes: string[]): string {
  if (codes.length === 0) throw new Error('at least one code')
  for (const code of codes) {
    if (code.length === 0) throw new Error('empty code')
    for (let i = 0; i < code.length; i++) {
      const c = code.charCodeAt(i)
      if (c > 0x7f) throw new Error(`code is not 7-bit ASCII: ${code}`)
      if (c === 0x2c) throw new Error(`a code must not contain a comma: ${code}`)
    }
  }
  const joined = codes.join(',')
  if (joined.length > 0xff) throw new Error('codes are longer than 255 bytes')
  let hex = ''
  for (let i = 0; i < joined.length; i++) hex += joined.charCodeAt(i).toString(16).padStart(2, '0')
  return hex + joined.length.toString(16).padStart(2, '0') + SCHEMA_0 + ERC_MARKER
}

/** calldata + suffix. The call itself is unchanged: the callee never reads the extra bytes. */
export function appendSuffix(calldata: string, codes: string[]): string {
  return '0x' + strip(calldata) + encodeSuffix(codes)
}

/** Reads a Schema 0 suffix from the end of calldata. null when there is no marker or another schema. */
export function decodeSuffix(calldata: string): { codes: string[]; txData: string } | null {
  const h = strip(calldata)
  if (h.length < 36 || h.slice(-32) !== ERC_MARKER) return null // the last 16 bytes are the marker
  if (h.slice(-34, -32) !== SCHEMA_0) return null
  const length = parseInt(h.slice(-36, -34), 16)
  const start = h.length - 36 - length * 2
  if (start < 0 || length === 0) return null
  let joined = ''
  for (let i = start; i < h.length - 36; i += 2) {
    const c = parseInt(h.slice(i, i + 2), 16)
    if (c > 0x7f) return null
    joined += String.fromCharCode(c)
  }
  const codes = joined.split(',')
  if (codes.some((c) => c.length === 0)) return null
  return { codes, txData: '0x' + h.slice(0, start) }
}
