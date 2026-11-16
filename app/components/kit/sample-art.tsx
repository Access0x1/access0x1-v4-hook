// SAMPLE PICTURES, DRAWN IN PLACE: small scenes in inline SVG, filled with the theme's own colours (app/globals.css, .art), so a sample picture
// takes on whichever look the visitor chose and needs no image file and no request. Decoration only: the Picture around it carries the words.

import type { Scene } from "../../lib/sample";

export function SampleArt({ scene }: { scene: Scene }) {
  return (
    <svg className="art" viewBox="0 0 160 100" preserveAspectRatio="xMidYMid slice" aria-hidden="true" focusable="false">
      <rect className="sky" width="160" height="100" />
      {scene === "dawn" && (
        <>
          <circle className="a3" cx="80" cy="56" r="20" />
          <path className="a2" d="M0 100V72Q30 50 62 70T120 66Q145 60 160 72V100Z" />
          <path className="a1" d="M0 100V84Q40 64 80 82T160 78V100Z" />
          <path className="ink" d="M0 100V94Q50 82 100 94T160 92V100Z" />
        </>
      )}
      {scene === "stripes" && (
        <>
          <path className="a1" d="M-10 100 60-10h30L20 100Z" />
          <path className="a2" d="M40 100 110-10h30L70 100Z" />
          <path className="a3" d="M90 100 160-10h30L120 100Z" />
        </>
      )}
      {scene === "dots" &&
        [0, 1, 2].flatMap((row) =>
          [0, 1, 2, 3, 4].map((col) => <circle key={`${row}-${col}`} className={["a1", "a2", "a3"][(row + col) % 3]} cx={22 + col * 29} cy={22 + row * 28} r="10" />),
        )}
      {scene === "waves" && (
        <>
          <path className="a1" d="M0 40Q20 28 40 40T80 40T120 40T160 40V100H0Z" />
          <path className="a2" d="M0 60Q20 48 40 60T80 60T120 60T160 60V100H0Z" />
          <path className="a3" d="M0 80Q20 68 40 80T80 80T120 80T160 80V100H0Z" />
        </>
      )}
      {scene === "blocks" &&
        [36, 58, 44, 72, 52, 66].map((h, i) => <rect key={i} className={["a1", "a2", "a3"][i % 3]} x={10 + i * 24} y={100 - h} width="18" height={h} rx="3" />)}
      {scene === "rings" && (
        <>
          <circle className="a3" cx="80" cy="50" r="44" />
          <circle className="a2" cx="80" cy="50" r="30" />
          <circle className="a1" cx="80" cy="50" r="16" />
          <circle className="sky" cx="80" cy="50" r="6" />
        </>
      )}
      {scene === "hills" && (
        <>
          <circle className="a3" cx="118" cy="30" r="12" />
          <path className="a2" d="M-20 100 50 36 120 100Z" />
          <path className="a1" d="M40 100 112 46 190 100Z" />
        </>
      )}
      {scene === "grid" &&
        [0, 1, 2].flatMap((row) => [0, 1, 2].map((col) => <rect key={`${row}-${col}`} className={["a1", "a2", "a3"][(row * 3 + col) % 3]} x={30 + col * 36} y={10 + row * 29} width="28" height="23" rx="5" />))}
    </svg>
  );
}
