import { defineConfig, globalIgnores } from "eslint/config";
import nextVitals from "eslint-config-next/core-web-vitals";
import nextTs from "eslint-config-next/typescript";
import jsxA11y from "eslint-plugin-jsx-a11y";

const eslintConfig = defineConfig([
  ...nextVitals,
  ...nextTs,
  // Accessibility: eslint-config-next turns on 6 jsx-a11y rules; this is the
  // plugin's full recommended set (the plugin itself is registered above).
  // e2e/a11y.test.ts runs axe on the rendered pages for what lint cannot see.
  {
    files: ["**/*.{jsx,tsx}"],
    rules: {
      ...jsxA11y.flatConfigs.recommended.rules,
      // shadcn's <Label> is a label: check its uses (htmlFor or a nested control).
      "jsx-a11y/label-has-associated-control": ["error", { labelComponents: ["Label"], assert: "either" }],
    },
  },
  // One caching model: Cache Components (AGENTS.md, Caching). The previous
  // model's APIs still build under it: unstable_cache and fetch cache options
  // add a second cache that persists across deployments, and noStore() does
  // nothing. Refused here with the replacement. The segment configs already
  // fail `next build`; linting them gives the answer sooner (measured 16.3.7).
  {
    files: ["**/*.{ts,tsx,js,jsx,mjs}"],
    rules: {
      "no-restricted-imports": [
        "error",
        {
          paths: [
            {
              name: "next/cache",
              importNames: ["unstable_cache"],
              message: 'Previous caching model. Put "use cache" + cacheLife() + cacheTag() in the function instead (lib/posts.ts; AGENTS.md, Caching).',
            },
            {
              name: "next/cache",
              importNames: ["unstable_noStore"],
              message: "Not needed: nothing is cached without \"use cache\". Before reading the time or a random value in a component, `await io()` (next/cache) inside <Suspense>; connection() only where the work must wait for a real request.",
            },
          ],
        },
      ],
      "no-restricted-syntax": [
        "error",
        {
          selector: "CallExpression[callee.name='fetch'] > ObjectExpression > Property[key.name='next']",
          message: 'fetch next.revalidate/tags is the previous caching model. Call fetch inside a "use cache" function with cacheLife()/cacheTag().',
        },
        {
          selector: "CallExpression[callee.name='fetch'] > ObjectExpression > Property[key.name='cache'][value.value='force-cache']",
          message: 'fetch cache: "force-cache" is the previous caching model on the server. Call fetch inside a "use cache" function. (Browser code meaning the HTTP cache: disable this line.)',
        },
        {
          selector: "ExportNamedDeclaration > VariableDeclaration > VariableDeclarator[id.name=/^(dynamic|revalidate|fetchCache|dynamicParams)$/]",
          message: "Route segment config from the previous caching model: next build refuses it under Cache Components. revalidate -> cacheLife(); dynamic -> <Suspense> or \"use cache\"; dynamicParams -> notFound() for unknown params.",
        },
        {
          selector: "ExportNamedDeclaration > VariableDeclaration > VariableDeclarator[id.name='runtime'][init.value='edge']",
          message: "GitHat runs one Node.js server: the Edge runtime has no Node APIs (no pg, no sharp, no node:crypto) and nothing to gain here. Remove it (AGENTS.md, Deploying).",
        },
        {
          selector: "ExportNamedDeclaration > VariableDeclaration > VariableDeclarator[id.name=/^(preferredRegion|maxDuration)$/]",
          message: "A hosting-platform hint (Vercel regions and function durations): a GitHat server ignores it, so it only misleads. Remove it (AGENTS.md, Deploying).",
        },
        {
          selector: "ExportNamedDeclaration VariableDeclarator[id.name='config'] Property[key.name='runtime'][value.value='edge']",
          message: "proxy.ts runs on Node.js here (the Next 16 default); the Edge runtime has no Node APIs. Remove runtime: 'edge'.",
        },
      ],
    },
  },
  // Override default ignores of eslint-config-next.
  globalIgnores([
    // Default ignores of eslint-config-next:
    ".next/**",
    ".next-smoke/**",
    "out/**",
    "build/**",
    "next-env.d.ts",
    // Playwright output (generated report bundles, traces):
    "test-results/**",
    "playwright-report/**",
    "blob-report/**",
  ]),
]);

export default eslintConfig;
