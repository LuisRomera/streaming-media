import type HlsType from "hls.js";
import { api } from "./api";

export interface HlsOptions {
  start?: number;
  audio?: number;
  height?: number;
  burn?: number;
  force_transcode?: boolean;
}
export interface HlsSession {
  /** Position in the file of the session's time zero. */
  start: number;
  destroy: () => void;
}

/** Lets the server replace this player's conversion when seeking starts another one. */
const PLAYER = Array.from(crypto.getRandomValues(new Uint32Array(4)), (n) => n.toString(36)).join("");
let requests = 0;

export async function startHls(video: HTMLVideoElement, file: number, options: HlsOptions, onError: (kind: "gone" | "media") => void): Promise<HlsSession> {
  const order = ++requests;
  const { default: Hls } = await import("hls.js");
  const hevc = typeof MediaSource !== "undefined" && MediaSource.isTypeSupported('video/mp4; codecs="hvc1.1.6.L120.B0"');
  const s = await api.post<{ id: string; url: string; start: number }>(`/files/${file}/hls`, { ...options, hevc, player: PLAYER, order });
  const ping = setInterval(() => void api.post(`/hls/${s.id}`).catch(() => undefined), 25_000);
  let hls: HlsType | undefined;
  let recovered = false;
  if (Hls.isSupported()) {
    // TVs have little memory: less is kept than in a computer.
    hls = new Hls({ startPosition: 0, backBufferLength: 20, maxBufferLength: 30, maxBufferSize: 40 << 20 });
    hls.on(Hls.Events.ERROR, (_, data) => {
      if (!data.fatal) return;
      if (data.type === Hls.ErrorTypes.MEDIA_ERROR && !recovered) {
        recovered = true;
        hls?.recoverMediaError();
      } else onError(data.type === Hls.ErrorTypes.MEDIA_ERROR ? "media" : "gone");
    });
    hls.loadSource(s.url);
    hls.attachMedia(video);
  } else video.src = s.url;
  return {
    start: s.start,
    destroy: () => {
      clearInterval(ping);
      hls?.destroy();
      void api.delete(`/hls/${s.id}`, { keepalive: true }).catch(() => undefined);
    },
  };
}
