// OPENING HOURS AND PICTURE UPLOADS: the rules the merchant's Calendar and Media pages are built from, and the next step of an order for the Orders page.

import { describe, expect, it } from "vitest";

import { STEP_ACTION, nextStep } from "../lib/delivery";
import { DEFAULT_HOURS, DISPLAY_ORDER, availabilityFrom, hoursWords, sampleFullDays, slotsFor, validateDay, weekSummary, type WeekHours } from "../lib/hours";
import { ACCEPT_TYPES, MAX_BYTES, MAX_FILES, checkFile, describes, readiness, sizeWords } from "../lib/upload";

describe("validateDay", () => {
  it("accepts a closed day, and an open day that opens before it closes for at least one booking", () => {
    expect(validateDay({ open: false, from: "", to: "" })).toBeNull();
    expect(validateDay({ open: true, from: "09:00", to: "18:00" })).toBeNull();
    expect(validateDay({ open: true, from: "09:00", to: "09:30" })).toBeNull();
  });

  it("says what is wrong in words", () => {
    expect(validateDay({ open: true, from: "", to: "18:00" })).toBe("Set both times.");
    expect(validateDay({ open: true, from: "09:00", to: "9" })).toBe("Set both times.");
    expect(validateDay({ open: true, from: "18:00", to: "09:00" })).toBe("Closing time must be after opening time.");
    expect(validateDay({ open: true, from: "09:00", to: "09:00" })).toBe("Closing time must be after opening time.");
    expect(validateDay({ open: true, from: "09:00", to: "09:20" })).toBe("Be open for at least 30 minutes.");
  });
});

describe("slotsFor", () => {
  it("starts at opening, steps by thirty minutes, and stops when a booking could no longer finish by closing", () => {
    expect(slotsFor({ open: true, from: "09:00", to: "10:30" })).toEqual(["09:00", "09:30", "10:00"]);
    expect(slotsFor({ open: true, from: "09:15", to: "10:00" })).toEqual(["09:15"]);
    expect(slotsFor({ open: true, from: "09:00", to: "18:00" })).toHaveLength(18);
  });

  it("gives nothing for a closed day or a day that does not make sense", () => {
    expect(slotsFor({ open: false, from: "09:00", to: "18:00" })).toEqual([]);
    expect(slotsFor({ open: true, from: "18:00", to: "09:00" })).toEqual([]);
  });

  it("takes another step when it is asked for one", () => {
    expect(slotsFor({ open: true, from: "09:00", to: "11:00" }, 60)).toEqual(["09:00", "10:00"]);
  });
});

describe("availabilityFrom", () => {
  const today = "2026-11-15"; // a Sunday
  const days = availabilityFrom(DEFAULT_HOURS, today, 14);

  it("makes one entry for each day from today, closed on the days the hours are closed", () => {
    expect(Object.keys(days)).toHaveLength(14);
    expect(days["2026-11-15"]?.status).toBe("closed"); // Sunday
    expect(days["2026-11-16"]?.status).toBe("open"); // Monday
    expect(days["2026-11-16"]?.slots[0]).toBe("09:00");
    expect(days["2026-11-21"]?.slots).toHaveLength(8); // Saturday 09:00 to 13:00
  });

  it("marks a fully booked day as full, with no times, and only when it would otherwise be open", () => {
    const withFull = availabilityFrom(DEFAULT_HOURS, today, 14, new Set(["2026-11-17", "2026-11-22"]));
    expect(withFull["2026-11-17"]).toEqual({ status: "full", slots: [] });
    expect(withFull["2026-11-22"]?.status).toBe("closed"); // a Sunday stays closed
  });

  it("follows the hours: opening Sundays opens them in the calendar", () => {
    const sunday = [{ open: true, from: "10:00", to: "12:00" }, ...DEFAULT_HOURS.slice(1)] as unknown as WeekHours;
    expect(availabilityFrom(sunday, today, 2)["2026-11-15"]).toEqual({ status: "open", slots: ["10:00", "10:30", "11:00", "11:30"] });
  });

  it("treats a day with invalid hours as closed, not as open with no times", () => {
    const broken = DEFAULT_HOURS.map((h, i) => (i === 1 ? { open: true, from: "18:00", to: "09:00" } : h)) as unknown as WeekHours;
    expect(availabilityFrom(broken, today, 2)["2026-11-16"]?.status).toBe("closed");
  });

  it("the sample's fully booked days are every seventh date from the 3rd", () => {
    const full = sampleFullDays(today, 45);
    expect([...full].every((d) => Number(d.slice(8)) % 7 === 3)).toBe(true);
    expect(full.size).toBeGreaterThanOrEqual(5);
  });
});

describe("weekSummary", () => {
  it("groups runs of days with the same hours, Monday first, and says which are closed", () => {
    expect(weekSummary(DEFAULT_HOURS)).toBe("Mon–Fri 09:00–18:00; Sat 09:00–13:00; closed Sun");
    expect(DISPLAY_ORDER).toEqual([1, 2, 3, 4, 5, 6, 0]);
  });

  it("says two days with 'and', and a week with no hours says so", () => {
    const some = DEFAULT_HOURS.map((h, i) => (i === 2 || i === 4 ? { ...h, open: false } : h)) as unknown as WeekHours;
    expect(weekSummary(some)).toContain("closed Tue, Thu, Sun");
    const none = DEFAULT_HOURS.map((h) => ({ ...h, open: false })) as unknown as WeekHours;
    expect(weekSummary(none)).toBe("closed Mon–Sun");
  });

  it("names the hours of a date", () => {
    expect(hoursWords(DEFAULT_HOURS, "2026-11-16")).toBe("Open 09:00–18:00");
    expect(hoursWords(DEFAULT_HOURS, "2026-11-15")).toBe("Closed on Sundays");
  });
});

describe("checkFile", () => {
  const file = (over: Partial<{ name: string; type: string; size: number }> = {}) => ({ name: "shop.jpg", type: "image/jpeg", size: 200_000, ...over });

  it("takes a picture of a type it knows, within the size and the count", () => {
    for (const type of ACCEPT_TYPES) expect(checkFile(file({ type }), 0)).toEqual({ ok: true });
    expect(checkFile(file({ size: MAX_BYTES }), MAX_FILES - 1)).toEqual({ ok: true });
  });

  it("says why in words when it does not", () => {
    expect(checkFile(file({ type: "image/svg+xml", name: "logo.svg" }), 0)).toEqual({ ok: false, reason: "logo.svg is not a picture this page takes (JPEG, PNG, WebP or AVIF)." });
    expect(checkFile(file({ type: "application/pdf", name: "menu.pdf" }), 0).ok).toBe(false);
    expect(checkFile(file({ size: 0 }), 0)).toEqual({ ok: false, reason: "shop.jpg is empty." });
    expect(checkFile(file({ size: MAX_BYTES + 1 }), 0)).toEqual({ ok: false, reason: "shop.jpg is 5 MB; the most is 5 MB." });
    expect(checkFile(file({ size: 7_300_000 }), 0)).toEqual({ ok: false, reason: "shop.jpg is 7 MB; the most is 5 MB." });
    expect(checkFile(file(), MAX_FILES)).toEqual({ ok: false, reason: "At most 12 pictures at a time." });
  });
});

describe("sizeWords", () => {
  it("is bytes, kilobytes or megabytes with at most one decimal", () => {
    expect([0, 999, 1024, 840_000, 1_048_576, 4_400_000, 5_242_880].map(sizeWords)).toEqual(["0 B", "999 B", "1 KB", "820 KB", "1 MB", "4.2 MB", "5 MB"]);
  });
});

describe("describes and readiness", () => {
  it("wants a description for someone who cannot see the picture: not short, and not the filename", () => {
    expect(describes("A barber chair by a window", "IMG_2041.jpg")).toBe(true);
    expect(describes("chair", "IMG_2041.jpg")).toBe(false);
    expect(describes("   ", "IMG_2041.jpg")).toBe(false);
    expect(describes("IMG 2041", "IMG_2041.jpg")).toBe(false);
    expect(describes("shop-front", "shop-front.png")).toBe(false);
  });

  it("is ready only when there is something to publish and every picture is described", () => {
    expect(readiness([])).toEqual({ ready: false, missing: 0 });
    expect(readiness([{ alt: "A barber chair by a window", name: "a.jpg" }, { alt: "", name: "b.jpg" }])).toEqual({ ready: false, missing: 1 });
    expect(readiness([{ alt: "A barber chair by a window", name: "a.jpg" }])).toEqual({ ready: true, missing: 0 });
  });
});

describe("the next step of an order", () => {
  it("is the one after the furthest that happened, and nothing once it is delivered", () => {
    expect(nextStep([])).toBe("placed");
    expect(nextStep([{ step: "placed", at: "2026-11-15T10:00:00.000Z" }])).toBe("preparing");
    expect(nextStep([{ step: "placed", at: "x" }, { step: "on-the-way", at: "y" }])).toBe("delivered");
    expect(nextStep([{ step: "delivered", at: "z" }])).toBeNull();
    expect(Object.keys(STEP_ACTION)).toEqual(["placed", "preparing", "on-the-way", "delivered"]);
  });
});
