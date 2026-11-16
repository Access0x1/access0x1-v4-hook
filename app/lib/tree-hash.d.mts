export const EXCLUDED_TOP: Set<string>;
export const EXCLUDED_ROOT_FILES: Set<string>;
export function sha256Hex(data: string | Uint8Array): string;
export function listFiles(root: string): string[];
export function manifest(root: string): [string, string][];
export function manifestText(entries: [string, string][]): string;
export function treeHash(root: string): { treeHash: string; files: number; manifest: Record<string, string> };
export function diffManifest(
  expected: Record<string, string>,
  actual: Record<string, string>,
): { changed: string[]; missing: string[]; added: string[] };
