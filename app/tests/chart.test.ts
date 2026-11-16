// A CHART'S LOGIC: round axis numbers, scales, the paths, the sentence that says what the chart shows, and which point a pointer is nearest to.

import { describe, expect, it } from "vitest";

import { areaPath, layout, linePath, nearest, niceMax, scale, summary, ticks } from "../lib/chart";

describe("niceMax", () => {
  it("rounds up to 1, 2, 5 or 10 times a power of ten", () => {
    expect([0.3, 1, 1.01, 2, 3, 5, 5.01, 7, 10, 11, 99, 100, 101, 460, 1240.5].map(niceMax)).toEqual([0.5, 1, 2, 2, 5, 5, 10, 10, 10, 20, 100, 100, 200, 500, 2000]);
  });

  it("gives a chart of nothing, or of nonsense, a top of 1", () => {
    expect([0, -4, Number.NaN, Number.POSITIVE_INFINITY].map(niceMax)).toEqual([1, 1, 1, 1]);
  });
});

describe("ticks", () => {
  it("runs from nothing to the nice top in equal steps", () => {
    expect(ticks(460)).toEqual([0, 125, 250, 375, 500]);
    expect(ticks(7, 5)).toEqual([0, 2, 4, 6, 8, 10].slice(0, 6).map((n) => (n * 10) / 10)); // 10 / 5 = 2 apart
    expect(ticks(0)).toEqual([0, 0.25, 0.5, 0.75, 1]);
  });

  it("always has at least one step", () => {
    expect(ticks(10, 0)).toEqual([0, 10]);
  });
});

describe("scale", () => {
  it("is a straight line between the ranges, and can run backwards (a y axis does)", () => {
    const x = scale([0, 10], [0, 100]);
    expect([x(0), x(5), x(10)]).toEqual([0, 50, 100]);
    const y = scale([0, 500], [160, 0]);
    expect([y(0), y(250), y(500)]).toEqual([160, 80, 0]);
  });

  it("puts everything at the start when the domain has no width, rather than dividing by zero", () => {
    expect(scale([3, 3], [10, 90])(3)).toBe(10);
  });
});

describe("paths", () => {
  const pts = [
    { x: 0, y: 10 },
    { x: 50, y: 4.5 },
    { x: 100, y: 0 },
  ];

  it("a line goes through every point in order, with two decimals at most", () => {
    expect(linePath(pts)).toBe("M0,10 L50,4.5 L100,0");
    expect(linePath([{ x: 1 / 3, y: 2 / 3 }, { x: 2, y: 2 }])).toBe("M0.33,0.67 L2,2");
  });

  it("a single point is a dot (a zero-length line), and no points are nothing", () => {
    expect(linePath([{ x: 5, y: 6 }])).toBe("M5,6 L5,6");
    expect(linePath([])).toBe("");
    expect(areaPath([], 10)).toBe("");
  });

  it("an area is the line, down to the baseline at both ends, closed", () => {
    expect(areaPath(pts, 20)).toBe("M0,10 L50,4.5 L100,0 L100,20 L0,20 Z");
  });
});

describe("layout", () => {
  it("spreads the values evenly across the width, the top number at the top", () => {
    const p = layout([0, 5, 10], 200, 100, 10);
    expect(p).toEqual([
      { x: 0, y: 100 },
      { x: 100, y: 50 },
      { x: 200, y: 0 },
    ]);
  });

  it("keeps a margin, and puts a single value in the middle", () => {
    expect(layout([4], 200, 100, 8, 10)).toEqual([{ x: 100, y: 50 }]);
    expect(layout([0, 8], 200, 100, 8, 10)).toEqual([
      { x: 10, y: 90 },
      { x: 190, y: 10 },
    ]);
  });
});

describe("summary", () => {
  const show = (n: number) => `$${n}`;

  it("says the highest, the lowest and the total", () => {
    expect(summary([3, 9, 0, 5], ["Mon", "Tue", "Wed", "Thu"], show)).toBe("Highest $9 on Tue, lowest $0 on Wed, $17 in all.");
  });

  it("names the first of equal highs and lows (the earliest day)", () => {
    expect(summary([4, 4, 1, 1], ["a", "b", "c", "d"], show)).toBe("Highest $4 on a, lowest $1 on c, $10 in all.");
  });

  it("says there is nothing to show for no values or all zeros, rather than a chart of nothing described as a trend", () => {
    expect(summary([], [], show)).toBe("Nothing to show yet.");
    expect(summary([0, 0, 0], ["a", "b", "c"], show)).toBe("Nothing to show yet.");
  });
});

describe("nearest", () => {
  it("is the index of the point nearest to a place, and never outside the list", () => {
    expect(nearest(0, 5, 400)).toBe(0);
    expect(nearest(100, 5, 400)).toBe(1);
    expect(nearest(130, 5, 400)).toBe(1);
    expect(nearest(160, 5, 400)).toBe(2);
    expect(nearest(400, 5, 400)).toBe(4);
    expect(nearest(900, 5, 400)).toBe(4);
    expect(nearest(-50, 5, 400)).toBe(0);
    expect(nearest(10, 1, 400)).toBe(0);
    expect(nearest(10, 0, 400)).toBe(0);
  });
});
