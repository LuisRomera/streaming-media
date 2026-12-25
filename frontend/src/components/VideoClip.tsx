import { useEffect, useRef, type VideoHTMLAttributes } from "react";
import { api, thumb } from "../lib/api";
import { canPlayDirectly, startHls, type HlsSession } from "../lib/stream";
import type { Playback } from "../lib/types";

/** Short video inside the photo viewer: plays the original, or a conversion if needed. */
export function VideoClip({ id, ...rest }: { id: number } & Omit<VideoHTMLAttributes<HTMLVideoElement>, "id">) {
  const ref = useRef<HTMLVideoElement>(null);
  const failed = useRef(rest.onError);
  failed.current = rest.onError;
  useEffect(() => {
    const video = ref.current;
    if (!video) return;
    let stopped = false;
    let session: HlsSession | undefined;
    const giveUp = () => {
      if (!stopped) failed.current?.(new Event("error") as never);
    };
    const convert = async (force: boolean) => {
      if (stopped) return;
      session?.destroy();
      session = undefined;
      try {
        const s = await startHls(video, id, { force_transcode: force }, (kind) =>
          kind === "media" && !force ? void convert(true) : giveUp(),
        );
        if (stopped) return s.destroy();
        session = s;
        await video.play().catch(() => undefined);
      } catch {
        giveUp();
      }
    };
    const direct = () => {
      video.onerror = () => {
        video.onerror = null;
        void convert(false);
      };
      video.src = `/api/files/${id}/stream`;
      void video.play().catch(() => undefined);
    };
    void api
      .get<Playback>(`/files/${id}/playback`)
      .then((info) => {
        if (stopped) return;
        if (canPlayDirectly(info)) direct();
        else void convert(false);
      })
      .catch(giveUp);
    return () => {
      stopped = true;
      video.onerror = null;
      session?.destroy();
      video.removeAttribute("src");
      video.load();
    };
  }, [id]);
  return <video ref={ref} playsInline poster={thumb(id, "lg")} {...rest} onError={undefined} />;
}
