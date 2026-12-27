/** What changes between a TV of LG, one of Samsung, and a browser. */
interface TizenApp {
  application: { getCurrentApplication: () => { exit: () => void } };
  tvinputdevice?: { registerKey: (name: string) => void };
}
const tizen = (window as unknown as { tizen?: TizenApp }).tizen;
const agent = navigator.userAgent;

export const isTizen = !!tizen || /Tizen/.test(agent);
export const isWebOS = /Web0S|webOS/.test(agent);
export const isTV = isTizen || isWebOS;

export type Key =
  | "up" | "down" | "left" | "right" | "ok" | "back"
  | "play" | "pause" | "toggle" | "stop" | "forward" | "rewind" | "next" | "previous";

const CODES: Record<number, Key> = {
  37: "left", 38: "up", 39: "right", 40: "down", 13: "ok",
  461: "back", 10009: "back", 27: "back",
  415: "play", 19: "pause", 10252: "toggle", 179: "toggle", 413: "stop",
  417: "forward", 412: "rewind",
  10233: "next", 176: "next", 10232: "previous", 177: "previous",
};
export const keyOf = (e: KeyboardEvent): Key | undefined => CODES[e.keyCode];

/** On Samsung, the media keys only reach the applications that ask for them. */
export function registerKeys() {
  for (const name of ["MediaPlay", "MediaPause", "MediaPlayPause", "MediaStop", "MediaFastForward", "MediaRewind", "MediaTrackNext", "MediaTrackPrevious"]) {
    try {
      tizen?.tvinputdevice?.registerKey(name);
    } catch {
      // Not every remote has every key.
    }
  }
}

/** The application for Android TV can connect Tailscale. Those of LG and Samsung have no VPN. */
const television = (window as { television?: { vpn?: (nodes: string) => void } }).television;
export const hasVpn = !!television?.vpn;
export async function showVpn(nodes: () => Promise<{ nodes: unknown[] }>) {
  const list = await nodes().then((v) => v.nodes, () => []);
  television?.vpn?.(JSON.stringify(list));
}

export function exit() {
  try {
    if (tizen) return tizen.application.getCurrentApplication().exit();
  } catch {
    // The page may not be allowed to; closing the window does the same.
  }
  window.close();
}
