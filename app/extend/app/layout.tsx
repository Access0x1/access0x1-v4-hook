import type { Metadata } from "next";
import "../../app/globals.css";
import "../theme.css";
import { EXIT_HREF } from "../components/frame";
import { CONTENT_POLICY, NAV, at } from "../components/site";

export const metadata: Metadata = {
  title: { default: "Mandate", template: "%s · Mandate" },
  description: "Curated Uniswap v4 pools on the Mandate hook: the range, the fee, your shares, and the exit.",
};

export default function MandateLayout({ children }: { children: React.ReactNode }) {
  return (
    <html lang="en" data-theme="ledger">
      <head>
        <meta httpEquiv="Content-Security-Policy" content={CONTENT_POLICY} />
      </head>
      <body>
        <a className="skip" href="#main">
          Skip to content
        </a>
        <header className="site-bar">
          <div className="site-bar-inner">
            <a className="brand" href={at("/")}>
              <span className="brand-mark" aria-hidden="true" />
              Mandate
            </a>
            <nav aria-label="Pages">
              {NAV.map((n) => (
                <a key={n.href} href={n.href}>
                  {n.label}
                </a>
              ))}
              <a href={EXIT_HREF} data-exit-link="true">
                Withdraw my money
              </a>
            </nav>
          </div>
        </header>
        <main id="main" tabIndex={-1}>
          {children}
        </main>
        <footer>
          <p>
            Pages built on GitHat&apos;s immutable template (MIT). Testnet only: Unichain Sepolia. Every number is read from the chain or marked Sample. Report a problem: see SECURITY.md in the
            repository.
          </p>
        </footer>
      </body>
    </html>
  );
}
