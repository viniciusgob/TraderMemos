import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { preferencesApi, type PreferencesResponse } from "@/lib/api/preferences";
import { sanitizeHomeCardIds } from "./homeCards";
import { preferencesQueryKey } from "./prefsSync";

/** A named Home layout: visible blocks in order (undefined = default set). */
export interface HomeViewPreset {
  id: string;
  name: string;
  cards?: string[];
}

/** One key in the server-side user_preferences blob (synced across devices). */
export const HOME_PRESETS_PREF_KEY = "homeViewPresets";
export const MAX_HOME_PRESETS = 20;
export const MAX_HOME_PRESET_NAME_LENGTH = 60;

/** Defensive parse — the server stores whatever any client sent. */
export function parseHomePresets(raw: unknown): HomeViewPreset[] {
  if (!Array.isArray(raw)) return [];
  const out: HomeViewPreset[] = [];
  const seen = new Set<string>();
  for (const item of raw) {
    if (!item || typeof item !== "object") continue;
    const r = item as Record<string, unknown>;
    if (typeof r.id !== "string" || r.id === "" || seen.has(r.id)) continue;
    if (typeof r.name !== "string" || r.name.trim() === "") continue;
    const preset: HomeViewPreset = {
      id: r.id,
      name: r.name.trim().slice(0, MAX_HOME_PRESET_NAME_LENGTH),
    };
    if (Array.isArray(r.cards)) preset.cards = sanitizeHomeCardIds(r.cards);
    seen.add(r.id);
    out.push(preset);
    if (out.length >= MAX_HOME_PRESETS) break;
  }
  return out;
}

export function captureHomePreset(input: {
  name: string;
  cards: string[] | undefined;
  id?: string;
}): HomeViewPreset {
  const preset: HomeViewPreset = {
    id: input.id ?? crypto.randomUUID(),
    name: input.name.trim().slice(0, MAX_HOME_PRESET_NAME_LENGTH),
  };
  if (input.cards !== undefined) preset.cards = sanitizeHomeCardIds(input.cards);
  return preset;
}

/** Saved Home views, read off the shared preferences query. */
export function useHomePresets(): { presets: HomeViewPreset[]; isLoading: boolean } {
  const q = useQuery({
    queryKey: preferencesQueryKey,
    queryFn: () => preferencesApi.get(),
  });
  return {
    presets: parseHomePresets(q.data?.prefs?.[HOME_PRESETS_PREF_KEY]),
    isLoading: q.isLoading,
  };
}

/** Replace the whole list (explicit save / update / delete). */
export function useSaveHomePresets() {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (presets: HomeViewPreset[]) =>
      preferencesApi.patch({ [HOME_PRESETS_PREF_KEY]: presets }),
    onSuccess: (res: PreferencesResponse) => {
      queryClient.setQueryData(preferencesQueryKey, res);
    },
  });
}
