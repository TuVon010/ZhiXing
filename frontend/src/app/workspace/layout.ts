import { useEffect, useState, useSyncExternalStore } from "react";

export const layoutModes = ["auto", "desktop", "mobile"] as const;
export type LayoutMode = typeof layoutModes[number];

const key = "zhixing.webLayout";
const narrow = "(max-width: 767px)";
const systemMobile = () => window.matchMedia(narrow).matches;

function watchScreen(update: () => void) {
  const query = window.matchMedia(narrow);
  query.addEventListener("change", update);
  return () => query.removeEventListener("change", update);
}

export function useWebLayout() {
  const [mode, setMode] = useState<LayoutMode>(() => {
    try {
      const value = window.localStorage.getItem(key);
      if (value === "desktop" || value === "mobile") return value;
    } catch { /* Layout switching still works in this tab. */ }
    return "auto";
  });
  useEffect(() => {
    try { window.localStorage.setItem(key, mode); } catch { /* Preference cannot be saved on this browser. */ }
  }, [mode]);
  const compact = useSyncExternalStore(watchScreen, systemMobile, () => false);
  return { mode, setMode, mobile: mode === "auto" ? compact : mode === "mobile" };
}

/** Safari can leave a date/text input focused after dismissing the keyboard. Use
 * the actual visible viewport, so focus alone never removes navigation. */
export function useSoftKeyboard(enabled: boolean) {
  const [open, setOpen] = useState(false);
  useEffect(() => {
    const viewport = window.visualViewport;
    if (!enabled || !viewport) { setOpen(false); return; }
    function update() {
      const active = document.activeElement;
      const editing = active instanceof HTMLElement && active.matches('input:not([type="checkbox"]):not([type="radio"]), textarea');
      setOpen(!!(editing && viewport && viewport.scale === 1 && window.innerHeight - viewport.height > 130));
    }
    viewport.addEventListener("resize", update);
    document.addEventListener("focusin", update);
    document.addEventListener("focusout", update);
    update();
    return () => {
      viewport.removeEventListener("resize", update);
      document.removeEventListener("focusin", update);
      document.removeEventListener("focusout", update);
    };
  }, [enabled]);
  return enabled && open;
}
