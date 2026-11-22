// IS THIS THE HOOK? The record check, shown bit by bit: the address's low 14 bits, what the hook's getHookPermissions() returned, and the
// mask the design fixed (0x28C8). A mismatch would fail silently in v4 (the callbacks would not fire), so it is shown in words, never only colour.

import type { Address } from "viem";
import { checkHook, type Permissions } from "../record";
import type { Reading } from "../lens";
import { Source } from "./frame";

const yes = (v: boolean | null) => (v === null ? "not read" : v ? "on" : "off");

/** A callback's name with a break chance before each capital, so a phone wraps afterRemoveLiquidityReturnDelta at its words, not inside one. */
const breakable = (name: string) => name.split(/(?=[A-Z])/).flatMap((part, i) => (i === 0 ? [part] : [<wbr key={i} />, part]));

export function HookCheck({ address, permissions, sample }: { address: Address | null; permissions: Reading<Permissions> | null; sample: boolean }) {
  const c = checkHook(address, permissions?.value ?? null);
  return (
    <div className="panel stack">
      <h2>Is this the hook?</h2>
      <p>
        <span className="chip" data-state={c.ok ? "ok" : address && permissions ? "bad" : "unknown"}>
          {c.ok ? "Checked" : address && permissions ? "Mismatch" : "Not checked"}
        </span>{" "}
        {c.says}
      </p>
      <div className="table-scroll">
        <table>
          <caption className="sr-only">Each of the 14 callback bits: in the design&apos;s mask, in the address, and declared by the hook</caption>
          <thead>
            <tr>
              <th scope="col">Callback and its bit</th>
              <th scope="col">
                Design {c.mask}, address{c.address ? ` ${c.address}` : ""}, hook declares{c.declared ? ` ${c.declared}` : ""}
              </th>
            </tr>
          </thead>
          <tbody>
            {c.rows.map((r) => (
              <tr key={r.name}>
                <th scope="row">
                  {breakable(r.name)}
                  <span className="cell-note">{r.bit}</span>
                </th>
                <td className="bits">
                  {r.inMask ? "on" : "off"} · {yes(r.inAddress)} · {yes(r.declared)}
                  {r.inAddress !== null && r.declared !== null && !r.agrees ? " (they differ)" : ""}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {permissions ? <Source r={permissions} /> : <Source sample={sample} />}
    </div>
  );
}
