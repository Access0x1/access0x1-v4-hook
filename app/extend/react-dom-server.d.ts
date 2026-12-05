// react-dom ships no type declarations of its own and the template's package.json (pinned by its tree hash, check A2) names no @types/react-dom,
// so the one server call the hook's tests use is declared here, in extend/, where the hook's own files live.
declare module "react-dom/server" {
  import type { ReactNode } from "react";
  export function renderToStaticMarkup(element: ReactNode): string;
}
