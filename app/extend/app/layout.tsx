import type { Metadata } from "next";
import "../../app/globals.css";
import "../theme.css";
import "../look.css";
import { EXIT_HREF } from "../components/frame";
import { ReadsBadge } from "../components/reads-badge";
import { SiteMenu } from "../components/site-menu";
import { FooterWords } from "../components/footer-words";
import { NetA, NetMain, NetReady } from "../components/net-link";
import { CONTENT_POLICY, NAV, NAV_BY_NET, at } from "../components/site";
import { NETS, NET_DEFAULT_SCRIPT, NET_MAIN_SCRIPT, NET_WAIT_SCRIPT, NET_WAIT_WORDS } from "../net";

export const metadata: Metadata = {
  title: { default: "Access0x1 Hook", template: "%s · Access0x1 Hook" },
  description: "Curated Uniswap v4 pools on the Access0x1 Hook: the range, the fee, your shares, and the exit.",
};

const EXIT = { href: EXIT_HREF, label: "Withdraw my money", exit: true };
const MENU_BY_NET = Object.fromEntries(NETS.map((k) => [k, [...NAV_BY_NET[k], EXIT]]));

export default function MandateLayout({ children }: { children: React.ReactNode }) {
  return (
    // the head script may set data-net-wait on <html> before React reads it (net.ts NET_WAIT_SCRIPT): an attribute React did not write
    <html lang="en" data-theme="ledger" suppressHydrationWarning>
      <head>
        <meta httpEquiv="Content-Security-Policy" content={CONTENT_POLICY} />
        {/* BEFORE ANYTHING IS SHOWN: an address naming a main network hides this page, built as the test network, until it has drawn
            with that network (net-link.tsx NetReady); a test load is left as it is */}
        {/* the script as a text child: React 19 writes a <script>'s text as it is (no raw-HTML door: extend/tests/gates.test.ts) */}
        <script>{NET_WAIT_SCRIPT}</script>
        <script>{NET_DEFAULT_SCRIPT}</script>
      </head>
      <body>
        <p className="net-wait-note" role="status">
          {NET_WAIT_WORDS}
        </p>
        <NetReady />
        <a className="skip" href="#main">
          Skip to content
        </a>
        <header className="site-bar">
          <div className="site-bar-inner">
            <NetA className="brand" href={at("/")}>
              <span className="brand-mark" aria-hidden="true" />
              Access0x1 Hook
            </NetA>
            <SiteMenu links={[...NAV, EXIT]} byNet={MENU_BY_NET} />
          </div>
        </header>
        {/* a page that reads a pool draws this chip in its own header, with the network it reads (components/frame.tsx), and this one is
            then hidden (extend/look.css .site-reads): one chip on every page, and a page with nothing to press holds no button of its own */}
        <div className="site-reads">
          <ReadsBadge />
        </div>
        <NetMain>{children}</NetMain>
        {/* right after </main> and before the page's own script: on an address naming a main network (the head script's wait is set) the
            built page, which is the test network's, is taken out of <main>, so the browser's first draw (NetMain: empty) agrees with it */}
        <script>{NET_MAIN_SCRIPT}</script>
        <footer>
          <p>
            <FooterWords /> The hook&apos;s contract is named Mandate: that is the name the explorers show, and the name your wallet shows when
            you sign. Built on GitHat&apos;s immutable template (MIT). Found a problem? See SECURITY.md in the repository.
          </p>
        </footer>
      </body>
    </html>
  );
}
