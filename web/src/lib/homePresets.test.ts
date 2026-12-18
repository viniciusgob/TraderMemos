import { describe, expect, it } from "vite-plus/test";
import { captureHomePreset, parseHomePresets } from "./homePresets";

describe("homePresets", () => {
  it("parses valid presets and drops bad ones", () => {
    const out = parseHomePresets([
      { id: "a", name: " Swing ", cards: ["calendar", "nope", "equity"] },
      { id: "a", name: "dup" },
      { id: "", name: "x" },
      { id: "b", name: "Default" },
      "junk",
    ]);
    expect(out).toEqual([
      { id: "a", name: "Swing", cards: ["calendar", "equity"] },
      { id: "b", name: "Default" },
    ]);
    expect(parseHomePresets(null)).toEqual([]);
  });

  it("captures the current layout", () => {
    const p = captureHomePreset({ name: "Mine", cards: ["recent-trades"], id: "x" });
    expect(p).toEqual({ id: "x", name: "Mine", cards: ["recent-trades"] });
    expect(captureHomePreset({ name: "All", cards: undefined, id: "y" })).toEqual({
      id: "y",
      name: "All",
    });
  });
});
