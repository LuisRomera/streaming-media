import { create } from "zustand";

export type Slide = [id: number, isVideo: boolean, rotation: number];
export type Transition = "fade" | "push" | "zoom" | "none";

export interface SlideshowSettings {
  seconds: number;
  transition: Transition;
  motion: boolean;
  /** Oldest first; the timeline itself is newest first. */
  order: "oldest" | "newest" | "shuffle";
  loop: boolean;
}

const KEY = "slideshow";
const defaults: SlideshowSettings = { seconds: 5, transition: "fade", motion: true, order: "oldest", loop: true };
const load = (): SlideshowSettings => {
  try {
    return { ...defaults, ...(JSON.parse(localStorage.getItem(KEY) ?? "{}") as Partial<SlideshowSettings>) };
  } catch {
    return defaults;
  }
};

export const useSlideshow = create<{ slides: Slide[] | null; settings: SlideshowSettings }>(() => ({
  slides: null,
  settings: load(),
}));

/** `slides` in timeline order (newest first). */
export function startSlideshow(slides: Slide[]) {
  if (!slides.length) return;
  // Requested here because browsers only allow it right after a click. It may be refused.
  void document.documentElement.requestFullscreen?.().catch(() => undefined);
  useSlideshow.setState({ slides });
}

export function stopSlideshow() {
  useSlideshow.setState({ slides: null });
  if (document.fullscreenElement) void document.exitFullscreen().catch(() => undefined);
}

export function changeSettings(change: Partial<SlideshowSettings>) {
  const settings = { ...useSlideshow.getState().settings, ...change };
  useSlideshow.setState({ settings });
  localStorage.setItem(KEY, JSON.stringify(settings));
}
