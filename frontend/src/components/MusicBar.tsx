import {
  ChevronDown,
  ListMusic,
  Pause,
  Play,
  Repeat,
  Repeat1,
  Shuffle,
  SkipBack,
  SkipForward,
  Trash2,
  Volume2,
  VolumeX,
} from "lucide-react";
import { useEffect, useRef, useState, type CSSProperties } from "react";
import { Link, useLocation } from "react-router";
import { artwork } from "../lib/api";
import { clock, count } from "../lib/format";
import { currentTrack, music, useMusic } from "../lib/music";
import type { Track } from "../lib/types";
import { ScrollContext } from "./scroll";
import { Cover, Live } from "./station";
import { FavoriteButton } from "./FavoriteButton";
import { TrackRowQueue } from "./TrackRowQueue";
import { Button, cx, IconButton } from "./ui";

function Slider({ label, value, max, step, onChange, className }: {
  label: string;
  value: number;
  max: number;
  step: number;
  onChange: (v: number) => void;
  className?: string;
}) {
  const at = Math.min(value, max);
  return (
    <input
      type="range"
      aria-label={label}
      min={0}
      max={max}
      step={step}
      value={at}
      onChange={(e) => onChange(Number(e.target.value))}
      className={cx("slider", className)}
      style={{ "--fill": `${(at / max) * 100}%` } as CSSProperties}
    />
  );
}

function PlayPause({ large }: { large?: boolean }) {
  const playing = useMusic((s) => s.playing);
  const Icon = playing ? Pause : Play;
  return (
    <button
      type="button"
      onClick={music.toggle}
      aria-label={playing ? "Pause" : "Play"}
      className={cx("flex shrink-0 items-center justify-center rounded-full bg-ink text-bg transition hover:bg-white active:scale-95", large ? "size-14" : "size-10")}
    >
      <Icon size={large ? 22 : 17} fill="currentColor" className={cx(!playing && "ml-0.5")} />
    </button>
  );
}

function Volume({ className }: { className?: string }) {
  const { muted, volume } = useMusic();
  return (
    <div className={cx("items-center gap-1", className)}>
      <IconButton icon={muted || volume === 0 ? VolumeX : Volume2} label={muted ? "Unmute" : "Mute"} onClick={music.toggleMute} />
      <Slider label="Volume" value={muted ? 0 : volume} max={1} step={0.01} onChange={music.setVolume} className="w-24" />
    </div>
  );
}

/** Persistent player. It lives in the layout, so navigation never interrupts it. */
export function MusicBar() {
  const s = useMusic();
  const [open, setOpen] = useState(false);
  const { pathname } = useLocation();
  useEffect(() => setOpen(false), [pathname]);
  const track = currentTrack(s);
  if (!track) return null;
  const RepeatIcon = s.repeat === "one" ? Repeat1 : Repeat;
  return (
    <>
      {open && <NowPlaying track={track} onClose={() => setOpen(false)} />}
      <section aria-label="Music player" className="shrink-0">
        <div className="glass relative flex h-16 items-center gap-2 overflow-hidden rounded-[1.4rem] pr-3 pl-2.5 md:gap-5">
          <button
            type="button"
            aria-label="Open the player"
            onClick={() => setOpen(true)}
            className="flex min-w-0 flex-1 items-center gap-3 rounded-xl text-left"
          >
            <Cover track={track} className="size-11 shrink-0 rounded-xl" />
            <span className="min-w-0">
              <span className="block truncate text-sm font-medium">{track.title}</span>
              <span className="block truncate text-xs text-soft">{track.artist}</span>
            </span>
          </button>
          <div className="flex items-center gap-1">
            <FavoriteButton track={track} size={18} />
            <IconButton icon={Shuffle} label="Shuffle" size={17} active={s.shuffled} onClick={music.toggleShuffle} className="max-md:hidden" />
            <IconButton icon={SkipBack} label="Previous" onClick={music.previous} className="max-sm:hidden" />
            <PlayPause />
            <IconButton icon={SkipForward} label="Next" onClick={() => music.next()} />
            <IconButton icon={RepeatIcon} label={`Repeat: ${s.repeat}`} size={17} active={s.repeat !== "off"} onClick={music.cycleRepeat} className="max-md:hidden" />
          </div>
          <div className="hidden flex-1 items-center justify-end gap-2 md:flex">
            <span className="hidden text-xs whitespace-nowrap text-soft tabular-nums xl:block">
              {track.stream ? <Live /> : `${clock(s.time)} / ${clock(s.duration)}`}
            </span>
            <Volume className="flex" />
            <IconButton icon={ListMusic} label="Queue" onClick={() => setOpen(true)} />
          </div>
          {!track.stream && (
            <>
              <div className="pointer-events-none absolute inset-x-0 bottom-0 h-[3px] bg-ink/10">
                <div className="h-full bg-accent" style={{ width: `${(s.time / (s.duration || 1)) * 100}%` }} />
              </div>
              <input
                type="range"
                aria-label="Position"
                min={0}
                max={s.duration || 1}
                step={0.1}
                value={Math.min(s.time, s.duration || 1)}
                onChange={(e) => music.seek(Number(e.target.value))}
                className="absolute inset-x-0 bottom-0 h-2.5 w-full cursor-pointer opacity-0"
              />
            </>
          )}
        </div>
      </section>
    </>
  );
}

/** Full-screen player: the cover on one side, the queue on the other (or behind a button on phones). */
function NowPlaying({ track, onClose }: { track: Track; onClose: () => void }) {
  const s = useMusic();
  const [list, setList] = useState(false);
  const scroll = useRef<HTMLDivElement>(null);
  const root = useRef<HTMLDivElement>(null);
  const close = useRef(onClose);
  close.current = onClose;
  useEffect(() => {
    const before = document.activeElement as HTMLElement | null;
    root.current?.focus();
    const key = (e: KeyboardEvent) => e.key === "Escape" && !document.querySelector("dialog[open]") && close.current();
    window.addEventListener("keydown", key);
    return () => {
      window.removeEventListener("keydown", key);
      before?.focus?.({ preventScroll: true });
    };
  }, []);
  const cover = track.cover && artwork(track.cover);
  return (
    <div
      ref={root}
      tabIndex={-1}
      role="dialog"
      aria-label="Now playing"
      className="fade-in fixed inset-0 isolate z-38 flex flex-col overflow-hidden bg-bg outline-none"
    >
      {cover && <img src={cover} alt="" className="absolute inset-0 -z-20 size-full scale-125 object-cover blur-3xl saturate-150" />}
      <div className="absolute inset-0 -z-10 bg-linear-to-b from-bg/45 to-bg/85" />
      <div className="flex items-center justify-between px-3 pt-3 lg:px-8 lg:pt-6">
        <IconButton icon={ChevronDown} size={26} label="Close the player" onClick={onClose} />
        <div className="flex items-center gap-1">
          <FavoriteButton track={track} size={24} />
          <IconButton icon={ListMusic} label="Queue" active={list} onClick={() => setList(!list)} className="lg:hidden" />
        </div>
      </div>
      <div className="flex min-h-0 flex-1 lg:gap-16 lg:px-[6vw] lg:pb-10">
        <div className={cx("min-w-0 flex-1 flex-col items-center justify-center gap-7 px-7 pb-8 lg:flex lg:px-0", list ? "hidden" : "flex")}>
          <Cover
            track={track}
            className="aspect-square w-full max-w-[min(26rem,46dvh)] rounded-3xl shadow-2xl shadow-black/60"
          />
          <div className="w-full max-w-md text-center">
            <h2 className="display line-clamp-2 text-[28px]">{track.title}</h2>
            {track.stream ? (
              <>
                <p className="mt-1.5 text-sm text-soft">{track.artist}</p>
                <p className="mt-6 mb-2 flex justify-center">
                  <Live />
                </p>
              </>
            ) : (
              <>
                <p className="mt-1.5 text-sm text-soft">
                  <Link to={`/music/artist/${track.artist_id}`} onClick={onClose} className="hover:text-ink">
                    {track.artist}
                  </Link>
                  {" · "}
                  <Link to={`/music/album/${track.album_id}`} onClick={onClose} className="hover:text-ink">
                    {track.album}
                  </Link>
                </p>
                <Slider label="Position" value={s.time} max={s.duration || 1} step={0.1} onChange={music.seek} className="mt-6 w-full" />
                <div className="mt-1.5 flex justify-between text-[13px] text-soft tabular-nums">
                  <span>{clock(s.time)}</span>
                  <span>{clock(s.duration)}</span>
                </div>
              </>
            )}
            <div className="mt-2 flex items-center justify-center gap-3">
              <IconButton icon={Shuffle} label="Shuffle" active={s.shuffled} onClick={music.toggleShuffle} />
              <IconButton icon={SkipBack} label="Previous" size={26} className="size-12 text-ink!" onClick={music.previous} />
              <PlayPause large />
              <IconButton icon={SkipForward} label="Next" size={26} className="size-12 text-ink!" onClick={() => music.next()} />
              <IconButton
                icon={s.repeat === "one" ? Repeat1 : Repeat}
                label={`Repeat: ${s.repeat}`}
                active={s.repeat !== "off"}
                onClick={music.cycleRepeat}
              />
            </div>
          </div>
        </div>
        <section
          aria-label="Queue"
          className={cx("min-h-0 w-full flex-col lg:flex lg:max-w-md lg:rounded-3xl lg:bg-black/25 lg:ring-1 lg:ring-ink/8", list ? "flex" : "hidden")}
        >
          <div className="flex items-center justify-between py-4 pr-4 pl-6">
            <div>
              <h3 className="display text-lg">Queue</h3>
              <p className="mt-1 text-[13px] text-soft">
                {s.index + 1} of {count(s.queue.length, track.stream ? "station" : "track")}
              </p>
            </div>
            <Button
              variant="ghost"
              icon={Trash2}
              onClick={() => {
                music.clear();
                onClose();
              }}
            >
              Clear
            </Button>
          </div>
          <div ref={scroll} className="min-h-0 flex-1 overflow-y-auto px-3 pb-4">
            <ScrollContext value={scroll}>
              <TrackRowQueue queue={s.queue} index={s.index} />
            </ScrollContext>
          </div>
        </section>
      </div>
    </div>
  );
}
