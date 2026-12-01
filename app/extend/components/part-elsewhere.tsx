// A PAGE OPENED ON A NETWORK THAT DOES NOT HAVE IT (second review of the switch, 2026-12-01): the export holds Verified humans and Pay
// privately for every network once any network has them (next.config.ts), so a load on a network without the part says where it runs, in
// one plain sentence, and offers each network that has it as a link naming that network (?net=). It never says the part is missing, broken
// or coming: it says where it is. Each link names its own network, so it is a plain <a> (a NetA would name this load's network instead).

import { NETWORKS, isTestChain } from "../deployment";
import { withNet, type NetKey } from "../net";
import { PageFrame } from "./frame";
import { at } from "./site";

/** "A", "A and B", "A, B and C". */
const listed = (names: string[]): string => (names.length < 2 ? (names[0] ?? "") : `${names.slice(0, -1).join(", ")} and ${names[names.length - 1]}`);

/** How this load's network is named: the test network as its coins, a main network by its name. */
const hereName = (here: NetKey): string => (here === "test" ? `test coins on ${NETWORKS.test.chainName}` : NETWORKS[here].chainName);

/** The one sentence: the part, the networks it runs on (with real money where none of them is a test network), and this load's network. */
export function elsewhereWords(title: string, here: NetKey, nets: readonly NetKey[]): string {
  const names = nets.map((k) => NETWORKS[k].chainName);
  const real = nets.length > 0 && nets.every((k) => !isTestChain(NETWORKS[k].chainId));
  return `${title} runs on ${listed(names)}${real ? ", with real money" : ""}, not on ${hereName(here)}.`;
}

/** The page: its title, the sentence, and one link per network that has it, each naming that network. */
export function PartElsewhere({ title, path, here, nets }: { title: string; path: string; here: NetKey; nets: readonly NetKey[] }) {
  return (
    <PageFrame title={title} lead={elsewhereWords(title, here, nets)}>
      <ul data-part-elsewhere="true">
        {nets.map((k) => (
          <li key={k}>
            <a href={withNet(at(path), k)} data-net={k}>
              {`${title} on ${NETWORKS[k].chainName}`}
            </a>
          </li>
        ))}
      </ul>
    </PageFrame>
  );
}
