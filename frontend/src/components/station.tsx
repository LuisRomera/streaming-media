import { Music2 } from "lucide-react";
import { useState } from "react";
import { artwork } from "../lib/api";
import { hue } from "../lib/radio";
import type { Track } from "../lib/types";
import { cx, Picture } from "./ui";

/** Picture of a radio station, by its address. Without one, or if it can't be loaded, its sign. */
export function StationTile({ name, image, className }: { name: string; image?: string | null; className?: string }) {
  const [failed, setFailed] = useState<string | null>(null);
  if (!image || failed === image) return <Sign name={name} className={className} />;
  return (
    <div className={cx("overflow-hidden bg-raised", className)}>
      <img src={image} alt={name} decoding="async" draggable={false} onError={() => setFailed(image)} className="size-full object-cover" />
    </div>
  );
}

/** The name of a station on its own colour. It grows with the box it is in. */
function Sign({ name, className }: { name: string; className?: string }) {
  const h = hue(name);
  const words = name.split(/\s+/).filter(Boolean).slice(0, 3);
  // Each word takes one line, and the longest one fills the width.
  const size = Math.min(30, 118 / Math.max(3, ...words.map((w) => w.length)), 72 / words.length);
  return (
    <div
      role="img"
      aria-label={name}
      className={cx("@container relative overflow-hidden", className)}
      style={{ background: `linear-gradient(145deg, hsl(${h} 72% 46%), hsl(${(h + 38) % 360} 78% 24%))` }}
    >
      <svg viewBox="0 0 100 100" aria-hidden className="absolute inset-0 size-full text-white/18" fill="none" stroke="currentColor" strokeWidth="5">
        {[16, 32, 48, 64].map((r) => (
          <circle key={r} cx="100" cy="0" r={r} />
        ))}
      </svg>
      <span
        className="absolute bottom-[7cqw] left-[8cqw] leading-[0.98] font-extrabold tracking-tight text-white"
        style={{ fontSize: `${size}cqw` }}
      >
        {words.map((w, i) => (
          <span key={i} className="block">
            {w}
          </span>
        ))}
      </span>
    </div>
  );
}

/** Cover of what is playing, or the sign of its station. */
export const Cover = ({ track, className }: { track: Track; className?: string }) =>
  track.stream ? (
    <StationTile name={track.title} image={track.cover && artwork(track.cover)} className={className} />
  ) : (
    <Picture src={track.cover && artwork(track.cover)} icon={Music2} className={className} />
  );

export const Live = () => (
  <span className="inline-flex items-center gap-1.5 text-[11px] font-semibold tracking-wider text-soft">
    <span className="size-2 rounded-full bg-[#ff5d5d]" />
    LIVE
  </span>
);
