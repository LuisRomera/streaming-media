import type HlsType from "hls.js";
import { api } from "./api";
import type { Playback } from "./types";

export interface HlsOptions {
  start?: number;
  audio?: number;
  height?: number;
  burn?: number;
  force_transcode?: boolean;
}

export interface HlsSession {
  id: string;
  /** Position in the file of the session's time zero. */
  start: number;
  transcoding: boolean;
  destroy: () => void;
}

/** Lets the server replace this tab's conversion when seeking starts another one. */
const PLAYER = Array.from(crypto.getRandomValues(new Uint32Array(4)), (n) => n.toString(36)).join("");
let requests = 0;

const HEVC = 'video/mp4; codecs="hvc1.1.6.L120.B0"';

/** Whether the browser plays the original file by itself. */
export function canPlayDirectly(info: Playback): boolean {
  return document.createElement("video").canPlayType(info.mime) !== "";
}

/** Starts a conversion on the server and attaches it to a video element. */
export async function startHls(
  video: HTMLVideoElement,
  fileId: number,
  options: HlsOptions,
  onError: (kind: "gone" | "media") => void,
): Promise<HlsSession> {
  const order = ++requests;
  const { default: Hls } = await import("hls.js");
  const hevc = typeof MediaSource !== "undefined" && MediaSource.isTypeSupported(HEVC);
  const session = await api.post<{ id: string; url: string; start: number; transcoding: boolean }>(
    `/files/${fileId}/hls`,
    { ...options, hevc, player: PLAYER, order },
  );
  const ping = setInterval(() => void api.post(`/hls/${session.id}`).catch(() => undefined), 25_000);
  let hls: HlsType | undefined;
  let recovered = false;
  if (Hls.isSupported()) {
    // The playlist grows while the server converts, but it isn't a live stream.
    hls = new Hls({ startPosition: 0, backBufferLength: 60, maxBufferLength: 40 });
    hls.on(Hls.Events.ERROR, (_, data) => {
      if (!data.fatal) return;
      if (data.type === Hls.ErrorTypes.MEDIA_ERROR && !recovered) {
        recovered = true;
        hls?.recoverMediaError();
      } else {
        onError(data.type === Hls.ErrorTypes.MEDIA_ERROR ? "media" : "gone");
      }
    });
    hls.loadSource(session.url);
    hls.attachMedia(video);
  } else {
    video.src = session.url;
  }
  return {
    id: session.id,
    start: session.start,
    transcoding: session.transcoding,
    destroy: () => {
      clearInterval(ping);
      hls?.destroy();
      void api.delete(`/hls/${session.id}`, undefined, { keepalive: true }).catch(() => undefined);
    },
  };
}
