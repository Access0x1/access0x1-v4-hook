import type { Metadata } from "next";
import "../../app/globals.css";
import "../theme.css";
import "../look.css";
import { EXIT_HREF } from "../components/frame";
import { ReadsBadge } from "../components/reads-badge";
import { SiteMenu } from "../components/site-menu";
import { FooterWords } from "../components/footer-words";
import { NetA } from "../components/net-link";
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
            <NetA className="brand" href={at("/")}>
              <span className="brand-mark" aria-hidden="true" />
              Mandate
            </NetA>
            <SiteMenu links={[...NAV, { href: EXIT_HREF, label: "Withdraw my money", exit: true }]} />
          </div>
        </header>
        {/* a page that reads a pool draws this chip in its own header, with the network it reads (components/frame.tsx), and this one is
            then hidden (extend/look.css .site-reads): one chip on every page, and a page with nothing to press holds no button of its own */}
        <div className="site-reads">
          <ReadsBadge />
        </div>
        <main id="main" tabIndex={-1}>
          {children}
        </main>
        <footer>
          <p>
            <FooterWords /> Built on GitHat&apos;s immutable template (MIT). Found a problem? See SECURITY.md in the repository.
          </p>
        </footer>
      </body>
    </html>
  );
}
