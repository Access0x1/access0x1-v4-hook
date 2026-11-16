# The subgraph this kit reads (optional)

The Sales pages can read weeks of payments from an index of the router's `PaymentReceived` events instead of searching the chain (a public node will only
search a short range of blocks, which on a two-second chain is a few hours). This folder holds the schema they read, `schema.graphql`. It holds no
deployment: deploying a subgraph needs the owner's own account and key, and nothing here asks for either.

To turn it on, deploy a subgraph with that schema for the router the kit records (kit.record.json), then set one secret on the server, never in a file
that is committed and never in the browser:

    KIT_GRAPH_URL    the subgraph's query address, with its key in it

The page then shows where each number came from and how far the index has read. An index is a derived view: it can lag the chain, and a row it gives is
checked (the amounts must add up) and links to its receipt, which is read from the chain. A receipt is never read from the index.
