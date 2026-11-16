// A QR CODE IN THE PAGE: one picture a phone can read, and under it the words the picture holds. A code is a link nobody can read, so the figure always prints its label and the exact text inside
// it, and the picture says what it is to a screen reader. The code is drawn as ONE svg with ONE path (a run for each stretch of dark squares in a row), inside the four squares of light a scanner
// needs. If the text cannot be made into a code (empty, or longer than a code here holds) nothing is drawn: a plain notice says why. No hooks and nothing fetched, so it renders on the server.
//
// Dark and light are the fixed tokens --qr-dark and --qr-light in app/globals.css: black on white in every look and both colour schemes, because a scanner reads dark on light and nothing else.
// They are the one place a look may not change.

import { QR_QUIET_ZONE, QR_RECOVERY_PERCENT, encodeQr, markUnseen, qrPath, type QrEcc } from "../../lib/qr";
import { Banner } from "./banner";

/** `detail` is false where the page does not want the line about repair under the code (it is about the code, not about what it holds). */
export function Qr({ value, label, ecc = "M", detail = true }: { value: string; label: string; ecc?: QrEcc; detail?: boolean }) {
  const code = encodeQr(value, { ecc });
  if (!code.ok) {
    return (
      <Banner tone="warn" title="No code was made">
        {label ? `${label}: ${code.reason}` : code.reason}
      </Banner>
    );
  }
  const width = code.size + 2 * QR_QUIET_ZONE;
  return (
    <figure className="qr-figure">
      <svg className="qr-code" viewBox={`0 0 ${width} ${width}`} role="img" aria-label={label ? `QR code: ${label}` : "QR code"} focusable="false" shapeRendering="crispEdges">
        <rect className="qr-light" width={width} height={width} />
        <path className="qr-dark" d={qrPath(code.modules)} />
      </svg>
      <figcaption className="qr-caption">
        {label && <strong className="qr-label">{label}</strong>}
        <span>The code holds exactly this:</span>
        {/* left to right whatever the page's direction, and with the characters that draw nothing shown as marks: what is printed is what the code holds, in the order it holds it */}
        <code className="qr-text" dir="ltr">
          {markUnseen(value)}
        </code>
        {detail && (
          <span className="qr-meta muted">
            {code.size} by {code.size} squares. Repair level {code.ecc}: up to about {QR_RECOVERY_PERCENT[code.ecc]}% of what the code holds can be spoiled and it is rebuilt. That does not cover the three big squares in the corners.
          </span>
        )}
      </figcaption>
    </figure>
  );
}
