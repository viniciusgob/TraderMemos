import { Bookmark, Check, ChevronDown } from "lucide-react";
import { useState } from "react";
import { cn } from "@/lib/cn";
import { useHomeLayout } from "@/lib/homeCards";
import {
  captureHomePreset,
  MAX_HOME_PRESET_NAME_LENGTH,
  MAX_HOME_PRESETS,
  useHomePresets,
  useSaveHomePresets,
  type HomeViewPreset,
} from "@/lib/homePresets";
import { filterChipClass } from "./field-styles";
import { Modal } from "./Modal";
import { Button } from "./ui/button";
import { Input } from "./ui/input";
import { Menu, MenuItem, MenuPopup, MenuSeparator, MenuTrigger } from "./ui/menu";

/** Saved Home layouts — apply, save, update and delete named card layouts. */
export function HomePresetsMenu() {
  const { presets } = useHomePresets();
  const save = useSaveHomePresets();
  const activePresetId = useHomeLayout((s) => s.activePresetId);
  const setActivePreset = useHomeLayout((s) => s.setActivePreset);
  const applyLayout = useHomeLayout((s) => s.applyLayout);
  const [saveOpen, setSaveOpen] = useState(false);
  const [name, setName] = useState("");

  const active = presets.find((p) => p.id === activePresetId);

  const capture = (presetName: string, id?: string): HomeViewPreset =>
    captureHomePreset({ name: presetName, id, cards: useHomeLayout.getState().cards });

  const saveNew = () => {
    const trimmed = name.trim();
    if (!trimmed || presets.length >= MAX_HOME_PRESETS) return;
    const preset = capture(trimmed);
    save.mutate([...presets, preset], {
      onSuccess: () => setActivePreset(preset.id),
    });
    setSaveOpen(false);
    setName("");
  };

  const updateActive = () => {
    if (!active) return;
    save.mutate(presets.map((p) => (p.id === active.id ? capture(p.name, p.id) : p)));
  };

  const deleteActive = () => {
    if (!active) return;
    save.mutate(
      presets.filter((p) => p.id !== active.id),
      { onSuccess: () => setActivePreset(undefined) },
    );
  };

  return (
    <>
      <Menu>
        <MenuTrigger
          aria-label="Saved views"
          className={cn(filterChipClass, "cursor-pointer", active && "bg-accent")}
        >
          <Bookmark size={14} strokeWidth={1.75} className="shrink-0 text-muted-foreground" />
          <span className="max-w-32 truncate">{active ? active.name : "Presets"}</span>
          <ChevronDown size={12} strokeWidth={1.75} className="shrink-0 text-muted-foreground" />
        </MenuTrigger>
        <MenuPopup align="end" className="w-56">
          {presets.length > 0 ? (
            presets.map((p) => (
              <MenuItem key={p.id} onClick={() => applyLayout(p.cards, p.id)}>
                <span className="flex size-4 shrink-0 items-center justify-center" aria-hidden>
                  {p.id === activePresetId && <Check size={14} strokeWidth={2} />}
                </span>
                <span className="min-w-0 flex-1 truncate">{p.name}</span>
              </MenuItem>
            ))
          ) : (
            <p className="px-2 py-1.5 text-xs text-muted-foreground">
              No saved views yet — arrange the cards, then save it here.
            </p>
          )}
          <MenuSeparator />
          <MenuItem
            disabled={presets.length >= MAX_HOME_PRESETS}
            onClick={() => {
              setName("");
              setSaveOpen(true);
            }}
          >
            {presets.length >= MAX_HOME_PRESETS
              ? `Save (limit of ${MAX_HOME_PRESETS} reached)`
              : "Save current view…"}
          </MenuItem>
          {active && (
            <>
              <MenuItem onClick={updateActive}>Update “{active.name}”</MenuItem>
              <MenuItem variant="destructive" onClick={deleteActive}>
                Delete “{active.name}”
              </MenuItem>
            </>
          )}
        </MenuPopup>
      </Menu>

      <Modal
        open={saveOpen}
        onOpenChange={setSaveOpen}
        title="Save view"
        className="max-w-sm"
        footer={
          <>
            <Button type="button" variant="outline" onClick={() => setSaveOpen(false)}>
              Cancel
            </Button>
            <Button type="button" onClick={saveNew} disabled={!name.trim()}>
              Save
            </Button>
          </>
        }
      >
        <form
          onSubmit={(e) => {
            e.preventDefault();
            saveNew();
          }}
          className="flex flex-col gap-2"
        >
          <Input
            autoFocus
            value={name}
            maxLength={MAX_HOME_PRESET_NAME_LENGTH}
            onChange={(e) => setName(e.target.value)}
            placeholder="e.g. Day review"
            aria-label="Preset name"
          />
          <p className="text-xs text-muted-foreground">Saves the visible cards and their order.</p>
        </form>
      </Modal>
    </>
  );
}
