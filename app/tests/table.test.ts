// A TABLE'S LOGIC: the order a press on a header gives, a stable sort that treats numbers as numbers and text as a person reads it, and pages of at
// most five rows.

import { describe, expect, it } from "vitest";

import { PAGE_MAX, ariaSort, nextSort, paginate, rangeWords, sortRows } from "../lib/table";

type Row = { id: string; name: string; amount: bigint | null; n: number };
const rows: Row[] = [
  { id: "a", name: "Order 10", amount: 500n, n: 3 },
  { id: "b", name: "order 9", amount: 20n, n: 3 },
  { id: "c", name: "Order 2", amount: null, n: 1 },
  { id: "d", name: "Zed", amount: 20n, n: 2 },
];
const value = (row: Row, key: string) => (row as unknown as Record<string, string | number | bigint | null>)[key];

describe("nextSort", () => {
  it("goes ascending, descending, none, one press at a time, and starts a new column at ascending", () => {
    const first = nextSort(null, "name");
    expect(first).toEqual({ key: "name", direction: "asc" });
    const second = nextSort(first, "name");
    expect(second).toEqual({ key: "name", direction: "desc" });
    expect(nextSort(second, "name")).toBeNull();
    expect(nextSort(second, "amount")).toEqual({ key: "amount", direction: "asc" });
  });
});

describe("sortRows", () => {
  it("leaves the order alone with no sort, and never changes the list it was given", () => {
    const copy = [...rows];
    expect(sortRows(rows, null, value).map((r) => r.id)).toEqual(["a", "b", "c", "d"]);
    expect(rows).toEqual(copy);
  });

  it("sorts text as a person reads it: case does not matter and Order 9 comes before Order 10", () => {
    expect(sortRows(rows, { key: "name", direction: "asc" }, value).map((r) => r.name)).toEqual(["Order 2", "order 9", "Order 10", "Zed"]);
    expect(sortRows(rows, { key: "name", direction: "desc" }, value).map((r) => r.name)).toEqual(["Zed", "Order 10", "order 9", "Order 2"]);
  });

  it("sorts amounts as numbers, bigints included, and puts a row with nothing last in both directions", () => {
    expect(sortRows(rows, { key: "amount", direction: "asc" }, value).map((r) => r.id)).toEqual(["b", "d", "a", "c"]);
    expect(sortRows(rows, { key: "amount", direction: "desc" }, value).map((r) => r.id)).toEqual(["a", "b", "d", "c"]);
  });

  it("is stable: rows that tie keep the order they came in, in either direction", () => {
    expect(sortRows(rows, { key: "n", direction: "asc" }, value).map((r) => r.id)).toEqual(["c", "d", "a", "b"]);
    expect(sortRows(rows, { key: "n", direction: "desc" }, value).map((r) => r.id)).toEqual(["a", "b", "d", "c"]);
  });
});

describe("paginate", () => {
  const list = Array.from({ length: 12 }, (_, i) => i + 1);

  it("gives at most five rows a page, and says which of how many", () => {
    expect(PAGE_MAX).toBe(5);
    const first = paginate(list, 1);
    expect(first).toMatchObject({ rows: [1, 2, 3, 4, 5], page: 1, pages: 3, from: 1, to: 5, total: 12 });
    expect(paginate(list, 3)).toMatchObject({ rows: [11, 12], page: 3, pages: 3, from: 11, to: 12 });
    expect(rangeWords(first)).toBe("Showing 1–5 of 12");
  });

  it("never gives more than five even when more is asked for, and never fewer than one", () => {
    expect(paginate(list, 1, 50).rows).toHaveLength(5);
    expect(paginate(list, 1, 0).rows).toHaveLength(1);
    expect(paginate(list, 1, 2.9).rows).toHaveLength(2);
  });

  it("takes a page past either end to the nearest one that exists, and a page that is not a number to the first", () => {
    expect(paginate(list, 99).page).toBe(3);
    expect(paginate(list, 0).page).toBe(1);
    expect(paginate(list, -4).page).toBe(1);
    expect(paginate(list, Number.NaN).page).toBe(1);
  });

  it("says there are no rows when there are none, with one empty page", () => {
    const none = paginate([], 1);
    expect(none).toMatchObject({ rows: [], page: 1, pages: 1, from: 0, to: 0, total: 0 });
    expect(rangeWords(none)).toBe("No rows");
  });
});

describe("ariaSort", () => {
  it("names the direction of the sorted column and none for the others", () => {
    expect(ariaSort({ key: "a", direction: "asc" }, "a")).toBe("ascending");
    expect(ariaSort({ key: "a", direction: "desc" }, "a")).toBe("descending");
    expect(ariaSort({ key: "a", direction: "desc" }, "b")).toBe("none");
    expect(ariaSort(null, "a")).toBe("none");
  });
});
