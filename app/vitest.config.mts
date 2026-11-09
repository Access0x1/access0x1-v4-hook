import { fileURLToPath } from "node:url";
import { defineConfig } from "vitest/config";

// `npm test` runs the offline tests. The fork test (src/lib/earnings.fork.test.ts) needs anvil and a built hook repo: `npm run test:fork`.
export default defineConfig({
  resolve: { alias: { "@": fileURLToPath(new URL("./src", import.meta.url)) } },
  test: { include: ["src/**/*.test.{ts,tsx}"], exclude: ["node_modules/**", "src/**/*.fork.test.ts"] },
});
