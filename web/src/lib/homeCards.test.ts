import { describe, expect, it } from "vite-plus/test";
import { defaultHomeCardIds, homeCardRows, sanitizeHomeCardIds } from "./homeCards";

describe("homeCards", () => {
  it("pairs equity/performance and breakdown/calendar by default", () => {
    const rows = homeCardRows(defaultHomeCardIds());
    expect(rows[0]).toEqual(["equity", "performance"]);
    expect(rows).toContainEqual(["breakdown", "calendar"]);
    expect(rows.at(-1)).toEqual(["recent-trades"]);
  });

  it("keeps pairs in either order and splits non-adjacent ones", () => {
    expect(homeCardRows(["calendar", "breakdown"])).toEqual([["calendar", "breakdown"]]);
    expect(homeCardRows(["equity", "annual-goal", "performance"])).toEqual([
      ["equity"],
      ["annual-goal"],
      ["performance"],
    ]);
  });

  it("sanitizes unknown, duplicate and empty lists", () => {
    expect(sanitizeHomeCardIds(["calendar", "nope", "calendar"])).toEqual(["calendar"]);
    expect(sanitizeHomeCardIds([])).toEqual(defaultHomeCardIds());
    expect(sanitizeHomeCardIds("x")).toEqual(defaultHomeCardIds());
  });
});
