# Price relay workflow (Chainlink CRE)

State: SOURCE ONLY. It was written by hand from the CRE skill's reference patterns (cron trigger, EVM read, signed report, `writeReport`). It has NOT been created with `cre init`, type-checked, simulated or deployed: that needs the network and a CRE login, which this build did not use. Before anything else, scaffold a project with `cre init`, put `main.ts` in it, and run `cre workflow simulate <workflow-dir> --target <target-name>`.

What it does: every minute it reads a Chainlink Data Feed on the chain that has it and the `PriceRelay` (`src/price/PriceRelay.sol`) on the chain that has none. It writes a report `abi.encode(int256 price, uint256 timestamp)` when the heartbeat is due or the price moved by the deviation threshold. The timestamp is the feed's own `updatedAt`.

The relay accepts the report only from the chain's forwarder and only for the workflow id and owner fixed in its constructor, so the relay is deployed AFTER the workflow id is known.

To verify before use, none of it assumed here:
- the forwarder address for the target chain (Chainlink's forwarder directory); simulation uses a different, mock forwarder
- whether CRE serves the target chain at all. If it does not, the fallback is the CCIP mirror (`src/price/PriceMirror.sol`), and where a feed exists on the same chain, anyone can call `poke`
- the layout of the forwarder's metadata that `PriceRelay.onReport` reads (workflow id at byte 0, owner at byte 42), against Chainlink's `ReceiverTemplate`
- every value marked REPLACE in `config.example.json`
