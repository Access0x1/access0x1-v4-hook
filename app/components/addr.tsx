// A LONG HEX VALUE, CHUNKED (Miller): the first six and last four characters, the whole value in the title and one press away (Copy).
// Where the whole value IS the proof (the verify page), the page prints it in full instead of using this.

import { shortHex } from "../lib/design";
import { CopyButton } from "./copy-button";

export function Addr({ value, copy = true }: { value: string; copy?: boolean }) {
  return (
    <span className="addr">
      <code title={value}>{shortHex(value)}</code>
      {copy && <CopyButton text={value} />}
    </span>
  );
}
