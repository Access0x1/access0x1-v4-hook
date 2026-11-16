import { PageFrame } from "../components/frame";
import { NAV } from "../components/site";

// THE FRONT PAGE: what the pages are for, and the way to each. The exit comes first, in the frame.
export default function Home() {
  return (
    <PageFrame title="Mandate pools" lead="Curated Uniswap v4 pools whose range follows Chainlink's price. See a pool, put money in, take it out, and check what curators may do.">
      <ul className="stack">
        {NAV.map((n) => (
          <li key={n.href}>
            <a href={n.href}>{n.label}</a>
          </li>
        ))}
      </ul>
    </PageFrame>
  );
}
