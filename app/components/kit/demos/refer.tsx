// THE DEMO OF BRINGING ANOTHER BUSINESS: what the owner sees (their link, the ways to send it, where each business they brought stands), the states that are easy to get wrong (nobody yet, no address of its
// own yet, another language) and the page a person lands on after following the link. The business is made up: its addresses end in .example, so nothing here goes anywhere.

import { BRAND } from "../../../lib/brand";
import { INVITED_WORDS_EN } from "../../../lib/refer";
import { SAMPLE_BUSINESS, SAMPLE_REFERRED } from "../../../lib/sample";
import { InvitedLanding, ReferCard } from "../refer";

export function ReferDemo() {
  return (
    <>
      <h2 id="rf-owner">What the owner sees</h2>
      <p className="muted">Their own link, the ways to send it, and where each business they brought stands: signed up, partway, or counted. The month is earned when the business brought has paid, never when it signs up.</p>
      <ReferCard id="refer-sample" headingLevel={3} origin={SAMPLE_BUSINESS.origin} slug={SAMPLE_BUSINESS.slug} referred={SAMPLE_REFERRED} />

      <h2 id="rf-states">The states that are easy to get wrong</h2>
      <div className="demo-grid" data-wide>
        <div className="demo-cell">
          <h3>Nobody has come yet</h3>
          <ReferCard id="refer-empty" headingLevel={3} origin={SAMPLE_BUSINESS.origin} slug={SAMPLE_BUSINESS.slug} referred={[]} />
        </div>
        <div className="demo-cell">
          <h3>No address of its own yet</h3>
          <ReferCard id="refer-noslug" headingLevel={3} origin={SAMPLE_BUSINESS.origin} slug="x" referred={[]} />
        </div>
        <div className="demo-cell">
          <h3>In Spanish</h3>
          <ReferCard id="refer-es" headingLevel={3} origin={SAMPLE_BUSINESS.origin} slug={SAMPLE_BUSINESS.slug} referred={SAMPLE_REFERRED} locale="es" />
        </div>
      </div>

      <h2 id="rf-landing">What the person who follows the link sees</h2>
      <p className="muted">One promise and one button. The invitation is kept for them, and the page says nothing about days, fees or prices: those are the plan&apos;s to say.</p>
      <div className="panel">
        <InvitedLanding words={INVITED_WORDS_EN} brand={BRAND.name} code={SAMPLE_BUSINESS.slug} href="/" />
      </div>
    </>
  );
}
