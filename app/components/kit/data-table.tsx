"use client";

// A DATA TABLE: sortable columns, pages of five rows, a row that can be chosen, and a layout that turns each row into a card on a phone. It is a
// real <table> (a screen reader reads rows and columns, and says which column is sorted), the header is a button that sorts, and the logic
// (the order a press gives, a stable sort, the five rows of a page) is lib/table.ts, tested on its own. The page under the table says which rows
// are shown and has Previous and Next, and says so politely when it changes.
//
// A row is chosen with its own button (the first column's content is passed in as `cell`, so the caller decides what the button says), and the
// chosen row is marked in words (aria-current) and by a bar at its start, never by colour alone.

import { useMemo, useState, type ReactNode } from "react";
import { PAGE_MAX, ariaSort, nextSort, paginate, rangeWords, sortRows, type Cell, type Sort } from "../../lib/table";
import { Icon } from "../icons";

export type Column<T> = {
  key: string;
  label: string;
  align?: "start" | "end";
  /** Sortable columns say what to sort by (default: not sortable). */
  value?: (row: T) => Cell;
  cell: (row: T) => ReactNode;
};

export type DataTableProps<T> = {
  /** What the table is, said once for a screen reader and over the table for everyone. */
  caption: string;
  columns: readonly Column<T>[];
  rows: readonly T[];
  rowId: (row: T) => string;
  pageSize?: number;
  initialSort?: Sort;
  selectedId?: string | null;
  onSelect?: (id: string | null) => void;
  /** The words of the button that chooses a row ("View payment P-1042"). Required when rows can be chosen. */
  pickLabel?: (row: T) => string;
  empty?: ReactNode;
  hideCaption?: boolean;
};

export function DataTable<T>({ caption, columns, rows, rowId, pageSize = PAGE_MAX, initialSort = null, selectedId = null, onSelect, pickLabel, empty, hideCaption = false }: DataTableProps<T>) {
  const [sort, setSort] = useState<Sort>(initialSort);
  const [page, setPage] = useState(1);
  const byKey = useMemo(() => new Map(columns.map((c) => [c.key, c])), [columns]);
  const ordered = useMemo(() => sortRows(rows, sort, (row, key) => byKey.get(key)?.value?.(row)), [rows, sort, byKey]);
  const slice = paginate(ordered, page, pageSize);

  if (rows.length === 0) {
    return (
      <div className="empty" role="status">
        <span className="tile">
          <Icon name="table" size={26} />
        </span>
        {empty ?? <p className="muted">Nothing here yet.</p>}
      </div>
    );
  }

  return (
    <div className="dt">
      <div className="table-scroll">
        <table className="dt-table" role="table">
          <caption className={hideCaption ? "sr-only" : undefined}>{caption}</caption>
          <thead role="rowgroup">
            <tr role="row">
              {columns.map((column) => (
                <th key={column.key} scope="col" role="columnheader" data-align={column.align} aria-sort={column.value ? ariaSort(sort, column.key) : undefined}>
                  {column.value ? (
                    <button type="button" className="ghost th-sort" onClick={() => { setSort(nextSort(sort, column.key)); setPage(1); }}>
                      {column.label}
                      <Icon name={sort?.key === column.key && sort.direction === "desc" ? "down" : "up"} size={14} />
                    </button>
                  ) : (
                    column.label
                  )}
                </th>
              ))}
              {onSelect && (
                <th scope="col" role="columnheader" className="dt-pick-head">
                  <span className="sr-only">Details</span>
                </th>
              )}
            </tr>
          </thead>
          <tbody role="rowgroup">
            {slice.rows.map((row) => {
              const id = rowId(row);
              const chosen = selectedId === id;
              return (
                <tr key={id} role="row" aria-current={chosen ? "true" : undefined} data-selected={chosen ? "true" : undefined}>
                  {columns.map((column) => (
                    <td key={column.key} role="cell" data-label={column.label} data-align={column.align}>
                      {column.cell(row)}
                    </td>
                  ))}
                  {onSelect && (
                    <td className="dt-pick" role="cell" data-label="Details">
                      <button type="button" className="ghost" aria-pressed={chosen} aria-label={pickLabel?.(row) ?? `View ${id}`} onClick={() => onSelect(chosen ? null : id)}>
                        <Icon name="panel" size={18} />
                        <span className="dt-pick-text">{chosen ? "Shown" : "View"}</span>
                      </button>
                    </td>
                  )}
                </tr>
              );
            })}
          </tbody>
        </table>
      </div>
      <Pager slice={slice} label={caption} onPage={setPage} />
    </div>
  );
}

/** Previous and Next with the words that say which rows are shown. The words are announced politely when the page changes. */
export function Pager({ slice, label, onPage }: { slice: { page: number; pages: number; from: number; to: number; total: number }; label: string; onPage: (page: number) => void }) {
  return (
    <nav className="pager" aria-label={`Pages of ${label}`}>
      <p className="muted" aria-live="polite">
        {rangeWords(slice)}
      </p>
      {slice.pages > 1 && (
        <div className="pager-buttons">
          <button type="button" disabled={slice.page <= 1} onClick={() => onPage(slice.page - 1)}>
            <Icon name="left" size={16} />
            Previous
          </button>
          <span className="pager-where">
            Page {slice.page} of {slice.pages}
          </span>
          <button type="button" disabled={slice.page >= slice.pages} onClick={() => onPage(slice.page + 1)}>
            Next
            <Icon name="right" size={16} />
          </button>
        </div>
      )}
    </nav>
  );
}
