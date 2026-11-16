export function claimPage(rec: {
  chainId: number;
  name: string;
  rpc: string;
  explorer: string;
  lanes: { address: string };
  usdc: { address: string };
}): string;
