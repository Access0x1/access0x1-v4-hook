// THE ONE READ CLIENT: every page that reads the chain on the server reads it through this, so there is one network, one address for it (the
// recorded one, or NEXT_PUBLIC_RPC_URL when an app overrides it), one timeout and one retry. A slow chain is answered "unreadable" in four
// seconds, never left hanging, and the page that asked says so.

import { createPublicClient, http } from "viem";
import { chain, rpcUrl } from "./chain";

export const readClient = () => createPublicClient({ chain, transport: http(rpcUrl, { timeout: 4000, retryCount: 1 }) });
