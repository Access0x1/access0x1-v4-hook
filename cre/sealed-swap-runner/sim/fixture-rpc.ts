// A local JSON-RPC fixture for simulating the sealed swap runner while PrivateSwap is deployed nowhere.
// Listens on 127.0.0.1 only and answers the three calls the workflow makes: eth_chainId, the head block, and
// PrivateSwap.seals(sealId). Every request body is appended to the file argv[2], so a run can be checked for
// what left the enclave.
//
//   bun sim/fixture-rpc.ts <requests.jsonl> <chainId> <head> <headTime> <sealBlock> <sealTime> [port]
import { encodeAbiParameters, numberToHex } from 'viem';

const [out, chainId, head, headTime, sealBlock, sealTime, port] = process.argv.slice(2);
if (!sealTime) throw new Error('usage: bun sim/fixture-rpc.ts <out> <chainId> <head> <headTime> <sealBlock> <sealTime> [port]');
const lines: string[] = [];

Bun.serve({
  hostname: '127.0.0.1',
  port: Number(port ?? 8790),
  async fetch(req) {
    const body = await req.text();
    lines.push(body);
    await Bun.write(out, `${lines.join('\n')}\n`);
    const calls = JSON.parse(body) as Array<{ id: number; method: string }>;
    const reply = calls.map((c) => {
      if (c.method === 'eth_chainId') return { jsonrpc: '2.0', id: c.id, result: numberToHex(Number(chainId)) };
      if (c.method === 'eth_getBlockByNumber')
        return { jsonrpc: '2.0', id: c.id, result: { number: numberToHex(BigInt(head)), timestamp: numberToHex(BigInt(headTime)) } };
      if (c.method === 'eth_call')
        return { jsonrpc: '2.0', id: c.id, result: encodeAbiParameters([{ type: 'uint64' }, { type: 'uint64' }], [BigInt(sealBlock), BigInt(sealTime)]) };
      return { jsonrpc: '2.0', id: c.id, error: { code: -32601, message: 'not in the fixture' } };
    });
    return new Response(JSON.stringify(reply), { headers: { 'content-type': 'application/json' } });
  },
});
console.log('fixture rpc on 127.0.0.1');
