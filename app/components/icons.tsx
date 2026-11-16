// THE ICONS, DRAWN IN PLACE: a 24-unit grid, a round 1.75 stroke in the colour of the text around them. No image file, no icon font, no
// request: they ship with the page and take its colour, so every theme, light or dark, gets icons that match. They are decoration (the
// words next to them say the same thing), so a screen reader skips them.

import type { IconName } from "../lib/design";

const PATHS: Record<IconName, string[]> = {
  coin: ["M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18Z", "M14.6 9.3c-.5-.8-1.4-1.3-2.6-1.3-1.5 0-2.6.8-2.6 1.9 0 2.7 5.2 1.3 5.2 4 0 1.2-1.2 2-2.6 2-1.3 0-2.3-.5-2.8-1.4", "M12 6.5V8m0 8v1.5"],
  store: ["M3.5 10 5 4.5h14L20.5 10", "M3.5 10h17", "M4.5 10v9.5h15V10", "M9.5 19.5v-5h5v5"],
  code: ["M8 8l-4 4 4 4", "M16 8l4 4-4 4", "M13.5 5l-3 14"],
  shield: ["M12 3l7 3v5.2c0 4.4-2.9 7.8-7 9.8-4.1-2-7-5.4-7-9.8V6l7-3Z", "M9 12l2.2 2.2L15.2 10"],
  download: ["M12 4v11", "M7.5 10.5 12 15l4.5-4.5", "M5 19.5h14"],
  plus: ["M12 5v14", "M5 12h14"],
  eye: ["M2.5 12S6 5.5 12 5.5 21.5 12 21.5 12 18 18.5 12 18.5 2.5 12 2.5 12Z", "M12 9.2a2.8 2.8 0 1 0 0 5.6 2.8 2.8 0 0 0 0-5.6Z"],
  check: ["M5 12.5l4.5 4.5L19 7.5"],
  alert: ["M12 4 21.5 20h-19L12 4Z", "M12 10v4.2", "M12 17.2v.1"],
  help: ["M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18Z", "M9.6 9.6a2.5 2.5 0 1 1 3.6 2.2c-.7.4-1.2.9-1.2 1.8", "M12 17v.1"],
  copy: ["M9 9h10v10H9V9Z", "M15 9V6a1.5 1.5 0 0 0-1.5-1.5H6A1.5 1.5 0 0 0 4.5 6v7.5A1.5 1.5 0 0 0 6 15h3"],
  arrow: ["M5 12h14", "M13 6l6 6-6 6"],
  image: ["M4 5.5h16v13H4v-13Z", "M4 16l5-5 4 4 3-3 4 4", "M15.5 9.5h.01"],
  video: ["M3.5 6.5h12v11h-12v-11Z", "M15.5 10.5l5-3v9l-5-3"],
  play: ["M8 5.5v13l11-6.5-11-6.5Z"],
  close: ["M6 6l12 12", "M18 6 6 18"],
  left: ["M15 5l-7 7 7 7"],
  right: ["M9 5l7 7-7 7"],
  calendar: ["M4.5 6.5h15v13h-15v-13Z", "M4.5 10.5h15", "M8.5 4v4", "M15.5 4v4"],
  truck: ["M2.5 7h11v9h-11V7Z", "M13.5 10h4l3 3v3h-7v-6Z", "M6.5 16.5a1.7 1.7 0 1 1 0 3.4 1.7 1.7 0 0 1 0-3.4Z", "M16.5 16.5a1.7 1.7 0 1 1 0 3.4 1.7 1.7 0 0 1 0-3.4Z"],
  receipt: ["M6 3.5h12v17l-3-2-3 2-3-2-3 2v-17Z", "M9 8.5h6", "M9 12h6"],
  table: ["M4 5.5h16v13H4v-13Z", "M4 10h16", "M10 10v8.5"],
  steps: ["M5 6.5h6", "M5 12h10", "M5 17.5h14"],
  tag: ["M3.5 11.5v-7h7l10 10-7 7-10-10Z", "M8 8.5h.01"],
  bell: ["M6 16.5V11a6 6 0 1 1 12 0v5.5l1.5 2h-15l1.5-2Z", "M10 20.5a2 2 0 0 0 4 0"],
  form: ["M5 4.5h14v15H5v-15Z", "M8.5 9h7", "M8.5 12.5h7", "M8.5 16h4"],
  share: ["M12 15V4", "M7.5 8.5 12 4l4.5 4.5", "M5 12v7.5h14V12"],
  print: ["M7 9V4.5h10V9", "M5 9h14v7h-3.5", "M5 16h3.5", "M7.5 13.5h9v6h-9v-6Z"],
  user: ["M12 11a3.5 3.5 0 1 0 0-7 3.5 3.5 0 0 0 0 7Z", "M5 20c.8-3.6 3.6-5.5 7-5.5s6.2 1.9 7 5.5"],
  clock: ["M12 3.5a8.5 8.5 0 1 0 0 17 8.5 8.5 0 0 0 0-17Z", "M12 7.5V12l3 2"],
  pin: ["M12 21s6-5.6 6-10.5a6 6 0 1 0-12 0C6 15.4 12 21 12 21Z", "M12 12.6a2.1 2.1 0 1 0 0-4.2 2.1 2.1 0 0 0 0 4.2Z"],
  star: ["M12 4l2.5 5.2 5.6.8-4 4 1 5.6L12 17l-5.1 2.6 1-5.6-4-4 5.6-.8L12 4Z"],
  box: ["M4 8l8-4 8 4v8l-8 4-8-4V8Z", "M4 8l8 4 8-4", "M12 12v8"],
  home: ["M4 11l8-6.5 8 6.5", "M6 9.5V20h12V9.5", "M10 20v-5.5h4V20"],
  chart: ["M4 4v16h16", "M8.5 16v-4", "M12.5 16V8", "M16.5 16v-6"],
  plug: ["M9 3v5", "M15 3v5", "M6.5 8h11v3.5a5.5 5.5 0 0 1-11 0V8Z", "M12 17v4"],
  more: ["M5 12a1 1 0 1 0 2 0 1 1 0 0 0-2 0Z", "M11 12a1 1 0 1 0 2 0 1 1 0 0 0-2 0Z", "M17 12a1 1 0 1 0 2 0 1 1 0 0 0-2 0Z"],
  up: ["M12 19V5", "M6 11l6-6 6 6"],
  down: ["M12 5v14", "M6 13l6 6 6-6"],
  search: ["M11 4a7 7 0 1 0 0 14 7 7 0 0 0 0-14Z", "M16.5 16.5 21 21"],
  info: ["M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18Z", "M12 11v5", "M12 7.8v.1"],
  link: ["M10 14a4 4 0 0 0 5.7 0l3-3a4 4 0 0 0-5.7-5.7l-1 1", "M14 10a4 4 0 0 0-5.7 0l-3 3a4 4 0 0 0 5.7 5.7l1-1"],
  panel: ["M4 5.5h16v13H4v-13Z", "M15 5.5v13"],
  mail: ["M4 6.5h16v11H4v-11Z", "M4 7.5l8 6 8-6"],
  minus: ["M5 12h14"],
  sliders: ["M4 7h8", "M16 7h4", "M12 5v4h4V5h-4Z", "M4 17h4", "M12 17h8", "M8 15v4h4v-4H8Z"],
  qr: ["M4.5 4.5h6v6h-6v-6Z", "M13.5 4.5h6v6h-6v-6Z", "M4.5 13.5h6v6h-6v-6Z", "M7.5 7.5h.01", "M16.5 7.5h.01", "M7.5 16.5h.01", "M14 14h2", "M19 14h.5", "M14 17.5v2", "M17.5 17h2v2.5h-2V17Z"],
};

export function Icon({ name, size = 18 }: { name: IconName; size?: number }) {
  return (
    <svg className="icon" viewBox="0 0 24 24" width={size} height={size} fill="none" stroke="currentColor" strokeWidth="1.75" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true" focusable="false">
      {PATHS[name].map((d) => (
        <path key={d} d={d} />
      ))}
    </svg>
  );
}
