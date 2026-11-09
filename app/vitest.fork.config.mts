import { fileURLToPath } from "node:url";
import { defineConfig } from "vitest/config";

// The fork test: a local anvil fork of Unichain Sepolia, the live kit's pool, nothing signed, no key (see src/lib/earnings.fork.test.ts).
export default defineConfig({
  resolve: { alias: { "@": fileURLToPath(new URL("./src", import.meta.url)) } },
  test: { include: ["src/**/*.fork.test.ts"], exclude: ["node_modules/**"], testTimeout: 300_000, hookTimeout: 120_000, fileParallelism: false },
});
