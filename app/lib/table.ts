// A TABLE, AS PURE FUNCTIONS: which way it is sorted, the rows in that order, and the slice of them on one page. The component
// (components/kit/data-table.tsx) only draws what these decide.
//
//   - A sort goes from none to ascending to descending and back to none, one press at a time, and pressing another column starts it at ascending.
//   - Sorting is stable (rows that tie keep the order they came in), numbers and amounts sort as numbers, text sorts as a person would
//     (case does not matter, and "Order 9" comes before "Order 10"), and a row with nothing in the column goes last either way.
//   - A page holds at most five rows (Miller: a group is read in chunks), so a long table is pages of five.

export type Direction = "asc" | "desc";
export type Sort = { key: string; direction: Direction } | null;
export type Cell = string | number | bigint | null | undefined;

export const PAGE_MAX = 5;

/** The sort after pressing a column's header. */
export function nextSort(current: Sort, key: string): Sort {
  if (!current || current.key !== key) return { key, direction: "asc" };
  return current.direction === "asc" ? { key, direction: "desc" } : null;
}

const collator = new Intl.Collator("en", { numeric: true, sensitivity: "base" });

function compare(a: Cell, b: Cell): number {
  if (typeof a === "number" || typeof a === "bigint") {
    if (typeof b === "number" || typeof b === "bigint") return a < b ? -1 : a > b ? 1 : 0;
  }
  return collator.compare(String(a), String(b));
}

/** The rows in the order of `sort`, as a new list. `value` says what is in a row's column. */
export function sortRows<T>(rows: readonly T[], sort: Sort, value: (row: T, key: string) => Cell): T[] {
  const list = rows.map((row, index) => ({ row, index }));
  if (!sort) return list.map((item) => item.row);
  const sign = sort.direction === "asc" ? 1 : -1;
  list.sort((x, y) => {
    const a = value(x.row, sort.key);
    const b = value(y.row, sort.key);
    const aEmpty = a === null || a === undefined || a === "";
    const bEmpty = b === null || b === undefined || b === "";
    if (aEmpty || bEmpty) return aEmpty && bEmpty ? x.index - y.index : aEmpty ? 1 : -1; // empty goes last in both directions
    return compare(a, b) * sign || x.index - y.index;
  });
  return list.map((item) => item.row);
}

export type Slice<T> = { rows: T[]; page: number; pages: number; from: number; to: number; total: number };

/** One page of rows (1-based), at most `size` of them and never more than five. A page past either end is the nearest one that exists. */
export function paginate<T>(rows: readonly T[], page: number, size = PAGE_MAX): Slice<T> {
  const each = Math.max(1, Math.min(PAGE_MAX, Math.floor(size)));
  const pages = Math.max(1, Math.ceil(rows.length / each));
  const here = Math.min(pages, Math.max(1, Math.floor(Number.isFinite(page) ? page : 1)));
  const start = (here - 1) * each;
  const slice = rows.slice(start, start + each);
  return { rows: slice, page: here, pages, from: slice.length === 0 ? 0 : start + 1, to: start + slice.length, total: rows.length };
}

/** "Showing 6–10 of 23", or "No rows" when there are none. */
export const rangeWords = (slice: Pick<Slice<unknown>, "from" | "to" | "total">): string => (slice.total === 0 ? "No rows" : `Showing ${slice.from}–${slice.to} of ${slice.total}`);

/** The aria-sort value of a column. */
export const ariaSort = (sort: Sort, key: string): "ascending" | "descending" | "none" => (sort?.key === key ? (sort.direction === "asc" ? "ascending" : "descending") : "none");
