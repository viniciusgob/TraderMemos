import { create } from "zustand";
import { persist } from "zustand/middleware";

export interface HomeCardDef {
  id: string;
  label: string;
}

/** Every Home block, in default order. */
export const HOME_CARDS: HomeCardDef[] = [
  { id: "equity", label: "Equity curve" },
  { id: "performance", label: "Performance" },
  { id: "daily-loss", label: "Daily loss limit" },
  { id: "prop-status", label: "Prop firm status" },
  { id: "annual-goal", label: "Annual P&L goal" },
  { id: "insights", label: "Insights" },
  { id: "accounts", label: "By account" },
  { id: "breakdown", label: "P&L breakdown" },
  { id: "calendar", label: "Calendar" },
  { id: "recent-trades", label: "Recent trades" },
];

/**
 * Blocks that sit side by side when adjacent in the order (wide = 3/5,
 * narrow = 2/5 of the row on desktop). Apart, each takes the full width.
 */
export const HOME_CARD_SPANS: Record<string, "wide" | "narrow"> = {
  equity: "wide",
  performance: "narrow",
  breakdown: "wide",
  calendar: "narrow",
};

const HOME_PAIRS: [string, string][] = [
  ["equity", "performance"],
  ["breakdown", "calendar"],
];

export function isHomePair(a: string | undefined, b: string | undefined): boolean {
  if (!a || !b) return false;
  return HOME_PAIRS.some(([x, y]) => (a === x && b === y) || (a === y && b === x));
}

export function defaultHomeCardIds(): string[] {
  return HOME_CARDS.map((c) => c.id);
}

/** Known ids only, order kept, duplicates dropped; empty/malformed → defaults. */
export function sanitizeHomeCardIds(ids: unknown): string[] {
  if (!Array.isArray(ids)) return defaultHomeCardIds();
  const known = new Set(defaultHomeCardIds());
  const out: string[] = [];
  for (const id of ids) {
    if (typeof id !== "string" || !known.has(id) || out.includes(id)) continue;
    out.push(id);
  }
  return out.length > 0 ? out : defaultHomeCardIds();
}

/** Groups visible ids into rows: adjacent pairs share a row, others stand alone. */
export function homeCardRows(ids: string[]): string[][] {
  const rows: string[][] = [];
  for (let i = 0; i < ids.length; i++) {
    if (isHomePair(ids[i], ids[i + 1])) {
      rows.push([ids[i], ids[i + 1]]);
      i++;
    } else {
      rows.push([ids[i]]);
    }
  }
  return rows;
}

interface HomeLayoutState {
  /** Ordered visible ids; undefined = all blocks, default order. */
  cards?: string[];
  /** Last applied saved view — highlighted in the switcher. */
  activePresetId?: string;
  setCards: (ids: string[]) => void;
  resetCards: () => void;
  applyLayout: (cards: string[] | undefined, presetId?: string) => void;
  setActivePreset: (id?: string) => void;
}

export const useHomeLayout = create<HomeLayoutState>()(
  persist(
    (set) => ({
      cards: undefined,
      setCards: (ids) => set({ cards: sanitizeHomeCardIds(ids) }),
      resetCards: () => set({ cards: undefined }),
      applyLayout: (cards, presetId) =>
        set({
          cards: cards === undefined ? undefined : sanitizeHomeCardIds(cards),
          activePresetId: presetId,
        }),
      setActivePreset: (activePresetId) => set({ activePresetId }),
    }),
    { name: "tm_home_view" },
  ),
);

export function visibleHomeCardIds(cards: string[] | undefined): string[] {
  return cards !== undefined ? sanitizeHomeCardIds(cards) : defaultHomeCardIds();
}
