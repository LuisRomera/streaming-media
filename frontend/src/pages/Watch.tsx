import { useQuery } from "@tanstack/react-query";
import {
  ArrowLeft,
  AudioLines,
  Captions,
  Check,
  Loader2,
  Maximize,
  Minimize,
  Pause,
  RotateCwSquare,
  PictureInPicture2,
  Play,
  RotateCcw,
  RotateCw,
  Settings,
  SkipBack,
  SkipForward,
  Search,
  Trash2,
  Volume2,
  VolumeX,
  type LucideIcon,
} from "lucide-react";
import { useCallback, useEffect, useRef, useState, type CSSProperties, type ReactNode } from "react";
import { useNavigate, useParams, useSearchParams } from "react-router";
import { SubtitleSearch } from "../components/SubtitleSearch";
import { Button, cx, Failure, IconButton, menuItem, Spinner } from "../components/ui";
import { api, errorText, qs, queryClient, thumb } from "../lib/api";
import { clock, episodeCode, language } from "../lib/format";
import { music } from "../lib/music";
import { turned } from "../lib/rotation";
import { sameLanguage } from "../lib/subtitles";
import { attempt as attemptTo, toast, toastError } from "../lib/ui";
import { canPlayDirectly, startHls, type HlsSession } from "../lib/stream";
import type { MediaStream, Playback, SubtitleTrack } from "../lib/types";

export function Watch() {
  const id = Number(useParams().id);
  const [params] = useSearchParams();
  const { data, error, refetch } = useQuery({
    queryKey: ["playback", id],
    queryFn: () => api.get<Playback>(`/files/${id}/playback`),
    gcTime: 0,
    staleTime: Infinity,
  });
  if (error)
    return (
      <div className="flex h-full items-center justify-center bg-black">
        <Failure error={error} retry={() => void refetch()} />
      </div>
    );
  if (!data) return <Spinner className="h-full items-center bg-black" />;
  const from = params.get("start");
  return <Player key={id} info={data} start={from !== null ? Number(from) || 0 : data.position_ms / 1000} />;
}

type Mode = "direct" | "hls" | "transcode";

const trackLabel = (s: { language?: string | null; title: string | null; codec?: string; channels?: number | null }, i: number) => {
  const channels = s.channels ? ({ 1: "Mono", 2: "Stereo", 6: "5.1", 8: "7.1" }[s.channels] ?? `${s.channels} ch`) : null;
  const name = [language(s.language), s.title].filter(Boolean).join(" · ") || `Track ${i + 1}`;
  return [name, channels].filter(Boolean).join(" · ");
};

const stored = (key: string) => localStorage.getItem(`player.${key}`);
const store = (key: string, value: string) => localStorage.setItem(`player.${key}`, value);

/** Track in the language chosen last time, else the file's default. */
function preferredAudio(audio: MediaStream[]): MediaStream | undefined {
  const lang = stored("audio");
  return (lang ? audio.find((a) => a.language === lang) : undefined) ?? audio.find((a) => a.default) ?? audio[0];
}

function Player({ info, start }: { info: Playback; start: number }) {
  const navigate = useNavigate();
  const root = useRef<HTMLDivElement>(null);
  const video = useRef<HTMLVideoElement>(null);
  const session = useRef<HlsSession | null>(null);
  const attempt = useRef(0);
  /** File position of the element's time zero: HLS sessions start anywhere. */
  const [base, setBase] = useState(0);
  const baseRef = useRef(0);
  const wanted = useRef(start);
  const furthest = useRef(0);

  const defaultAudio = info.audio.find((a) => a.default) ?? info.audio[0];
  const [audio, setAudio] = useState(() => preferredAudio(info.audio)?.index);
  const [subtitle, setSubtitle] = useState<string | null>(() => {
    const lang = stored("subtitle");
    return (lang && lang !== "off" && info.subtitles.find((s) => sameLanguage(s.language ?? s.title, lang) && !s.burn)?.track) || null;
  });
  const [subtitles, setSubtitles] = useState(info.subtitles);
  const [searching, setSearching] = useState(false);
  const [height, setHeight] = useState<number | undefined>();
  const burn = subtitles.find((s) => s.track === subtitle && s.burn)?.stream;
  const [mode, setMode] = useState<Mode>(() => (canPlayDirectly(info) ? "direct" : "hls"));
  const special = audio !== defaultAudio?.index || height !== undefined || burn !== undefined;
  const direct = mode === "direct" && !special;

  const [duration, setDuration] = useState(info.duration_ms / 1000);
  const [time, setTime] = useState(start);
  const [buffered, setBuffered] = useState(0);
  const [playing, setPlaying] = useState(false);
  const [waiting, setWaiting] = useState(true);
  const [failure, setFailure] = useState<string | null>(null);
  const [volume, setVolume] = useState(() => Number(stored("volume") ?? 1));
  const [muted, setMuted] = useState(false);
  const [speed, setSpeed] = useState(1);
  const [ended, setEnded] = useState(false);
  const [fullscreen, setFullscreen] = useState(false);

  useEffect(() => music.pause(), []);

  // Looks for subtitles when the video has none.
  const auto = !!info.subtitle_search?.auto;
  useEffect(() => {
    if (!auto) return;
    let gone = false;
    void api
      .post<{ track: SubtitleTrack | null }>(`/files/${info.id}/subtitles/auto`)
      .then(({ track }) => {
        if (gone || !track) return;
        setSubtitles((all) => [...all.filter((s) => s.track !== track.track), track]);
        if (sameLanguage(track.language, stored("subtitle"))) setSubtitle((s) => s ?? track.track);
        else toast(`Subtitles in ${language(track.language) ?? "your language"} are now available`);
      })
      // Nobody asked for them; searching by hand explains what is wrong.
      .catch(() => undefined);
    return () => {
      gone = true;
    };
  }, [auto, info.id]);
  const removeSubtitles = async (track: string) => {
    if (!(await attemptTo(() => api.delete(`/files/${info.id}/subtitles/${track}`)))) return;
    if (subtitle === track) setSubtitle(null);
    setSubtitles((all) => all.filter((s) => s.track !== track));
  };

  // Loading ------------------------------------------------------------------
  const openAt = useCallback(
    async (at: number) => {
      const el = video.current;
      if (!el) return;
      const turn = ++attempt.current;
      session.current?.destroy();
      session.current = null;
      wanted.current = at;
      furthest.current = 0;
      setFailure(null);
      setWaiting(true);
      setEnded(false);
      if (direct) {
        baseRef.current = 0;
        setBase(0);
        el.src = `/api/files/${info.id}/stream`;
        el.currentTime = at;
      } else {
        el.pause();
        try {
          const s = await startHls(
            el,
            info.id,
            { start: at, audio, height, burn, force_transcode: mode === "transcode" },
            (kind) => {
              if (turn !== attempt.current) return;
              if (kind === "media" && mode !== "transcode") setMode("transcode");
              else setFailure("Playback was interrupted.");
            },
          );
          if (turn !== attempt.current) return s.destroy();
          session.current = s;
          baseRef.current = s.start;
          setBase(s.start);
          setTime(s.start);
          // Copied video starts on the previous keyframe: skip to the requested point.
          if (at - s.start > 1) el.currentTime = at - s.start;
        } catch (e) {
          if (turn === attempt.current) setFailure(errorText(e));
          return;
        }
      }
      void el.play().catch(() => setWaiting(false));
    },
    [direct, info.id, audio, height, burn, mode],
  );
  useEffect(() => {
    void openAt(wanted.current);
  }, [openAt]);
  useEffect(
    () => () => {
      attempt.current++;
      session.current?.destroy();
    },
    [],
  );

  const seek = useCallback(
    (to: number) => {
      const el = video.current;
      if (!el) return;
      to = Math.min(Math.max(to, 0), Math.max(duration - 1, 0));
      wanted.current = to;
      setTime(to);
      setEnded(false);
      const local = to - baseRef.current;
      const end = el.seekable.length ? el.seekable.end(el.seekable.length - 1) : 0;
      // The server keeps about two minutes behind the furthest point.
      if (direct || (session.current && local >= 0 && local < end && local > furthest.current - 90)) {
        el.currentTime = local;
      } else {
        void openAt(to);
      }
    },
    [direct, duration, openAt],
  );

  // Progress -----------------------------------------------------------------
  const report = useCallback(() => {
    const total = duration || info.duration_ms / 1000;
    if (!total || wanted.current < 5) return;
    void api
      .put(
        `/files/${info.id}/progress`,
        { position_ms: Math.round(wanted.current * 1000), duration_ms: Math.round(total * 1000) },
        { keepalive: true },
      )
      .catch(() => undefined);
  }, [duration, info]);
  const reportRef = useRef(report);
  reportRef.current = report;
  useEffect(() => {
    if (!playing) return;
    const t = setInterval(() => reportRef.current(), 10_000);
    return () => clearInterval(t);
  }, [playing]);
  useEffect(() => {
    const leave = () => reportRef.current();
    window.addEventListener("pagehide", leave);
    return () => {
      window.removeEventListener("pagehide", leave);
      leave();
      for (const key of ["home", "title", "titles"]) void queryClient.invalidateQueries({ queryKey: [key] });
    };
  }, []);

  // Controls -----------------------------------------------------------------
  const toggle = useCallback(() => {
    const el = video.current;
    if (!el) return;
    if (el.paused) void el.play().catch(() => undefined);
    else el.pause();
  }, []);
  const changeVolume = (v: number) => {
    setVolume(v);
    setMuted(false);
    store("volume", String(v));
  };
  useEffect(() => {
    if (video.current) {
      video.current.volume = volume;
      video.current.muted = muted;
    }
  }, [volume, muted]);
  useEffect(() => {
    if (video.current) video.current.playbackRate = speed;
  }, [speed, base]);
  // Not in its last second, when it would do nothing useful.
  const inIntro = !!info.intro && time * 1000 >= info.intro.start_ms && time * 1000 < info.intro.end_ms - 1000;
  const toggleFullscreen = useCallback(() => {
    const el = video.current as (HTMLVideoElement & { webkitEnterFullscreen?: () => void }) | null;
    if (document.fullscreenElement) void document.exitFullscreen();
    else if (root.current?.requestFullscreen) void root.current.requestFullscreen().catch(() => undefined);
    else el?.webkitEnterFullscreen?.();
  }, []);
  useEffect(() => {
    const change = () => setFullscreen(!!document.fullscreenElement);
    document.addEventListener("fullscreenchange", change);
    return () => {
      document.removeEventListener("fullscreenchange", change);
      if (document.fullscreenElement) void document.exitFullscreen().catch(() => undefined);
    };
  }, []);

  const episode = (file: number | null) => file !== null && void navigate(`/watch/${file}`, { replace: true });
  const back = () => {
    if (window.history.length > 1 && (window.history.state as { idx?: number } | null)?.idx) void navigate(-1);
    else void navigate(info.title ? `/title/${info.title.id}` : "/");
  };

  useEffect(() => {
    const key = (e: KeyboardEvent) => {
      if (e.ctrlKey || e.metaKey || e.altKey) return;
      const target = e.target as HTMLElement;
      const actions: Record<string, () => void> = {
        k: toggle,
        f: toggleFullscreen,
        m: () => setMuted((v) => !v),
        j: () => seek(wanted.current - 10),
        l: () => seek(wanted.current + 10),
        ArrowLeft: () => seek(wanted.current - 10),
        ArrowRight: () => seek(wanted.current + 10),
        ...(inIntro && info.intro ? { s: () => seek(info.intro!.end_ms / 1000) } : {}),
        ArrowUp: () => setVolume((v) => Math.min(1, v + 0.05)),
        ArrowDown: () => setVolume((v) => Math.max(0, v - 0.05)),
      };
      // Focused controls keep their own keys.
      if (target.closest("input") && e.key.startsWith("Arrow")) return;
      if (e.key === " " && !target.closest("button")) actions[" "] = toggle;
      const run = actions[e.key];
      if (!run) return;
      e.preventDefault();
      wake();
      run();
    };
    window.addEventListener("keydown", key);
    return () => window.removeEventListener("keydown", key);
  });

  const [idle, setIdle] = useState(false);
  const [menu, setMenu] = useState<string | null>(null);
  const timer = useRef<ReturnType<typeof setTimeout>>(undefined);
  const wake = () => {
    setIdle(false);
    clearTimeout(timer.current);
    timer.current = setTimeout(() => setIdle(true), 3000);
  };
  useEffect(() => () => clearTimeout(timer.current), []);
  const visible = !idle || !playing || !!menu;

  // Subtitles are shifted by the server to match the session's clock.
  const textTrack = subtitle !== null && burn === undefined ? subtitle : null;
  useEffect(() => {
    const el = video.current;
    if (!el) return;
    const show = () => [...el.textTracks].forEach((t) => (t.mode = t.kind === "subtitles" ? "showing" : t.mode));
    show();
    el.textTracks.addEventListener("addtrack", show);
    return () => el.textTracks.removeEventListener("addtrack", show);
  }, []);

  const [rotation, setRotation] = useState(info.rotation);
  const turn = async () => {
    const next = (rotation + 90) % 360;
    setRotation(next);
    try {
      await api.put(`/files/${info.id}/rotation`, { rotation: next });
    } catch (e) {
      setRotation(rotation);
      toastError(e);
    }
  };

  const heights = [2160, 1080, 720, 480].filter((h) => h < (info.video?.height ?? 0));
  const t = info.title;
  const heading = t?.title ?? info.name;
  const detail =
    t && t.season !== null && t.number !== null ? `${episodeCode(t.season, t.number)}${t.episode ? ` · ${t.episode}` : ""}` : null;

  return (
    <div
      ref={root}
      className={cx("relative h-full overflow-hidden bg-black", !visible && "cursor-none")}
      style={{ containerType: "size" }}
      onPointerMove={wake}
      onPointerDown={wake}
    >
      <video
        ref={video}
        playsInline
        poster={rotation ? undefined : thumb(info.id, "md")}
        className="absolute inset-0 size-full"
        style={turned(rotation)}
        onClick={(e) => {
          if (menu) setMenu(null);
          else if ((e.nativeEvent as PointerEvent).pointerType !== "touch") toggle();
        }}
        onDoubleClick={toggleFullscreen}
        onPlay={() => setPlaying(true)}
        onPause={() => {
          setPlaying(false);
          reportRef.current();
        }}
        onWaiting={() => setWaiting(true)}
        onPlaying={() => setWaiting(false)}
        onCanPlay={() => setWaiting(false)}
        onLoadedMetadata={(e) => {
          if (direct && Number.isFinite(e.currentTarget.duration)) setDuration(e.currentTarget.duration);
          e.currentTarget.playbackRate = speed;
        }}
        onTimeUpdate={(e) => {
          const el = e.currentTarget;
          if (el.seeking || (!direct && !session.current)) return;
          furthest.current = Math.max(furthest.current, el.currentTime);
          wanted.current = baseRef.current + el.currentTime;
          setTime(wanted.current);
        }}
        onProgress={(e) => {
          const b = e.currentTarget.buffered;
          setBuffered(b.length ? baseRef.current + b.end(b.length - 1) : 0);
        }}
        onEnded={() => {
          wanted.current = duration;
          reportRef.current();
          setEnded(true);
        }}
        onError={() => {
          // The browser announced support but can't decode this file after all.
          if (direct && video.current?.error) setMode("hls");
        }}
      >
        {textTrack !== null && (
          <track
            key={`${textTrack}-${base}`}
            kind="subtitles"
            label="Subtitles"
            default
            src={`/api/files/${info.id}/subtitles/${textTrack}${qs({ offset: base || undefined })}`}
          />
        )}
      </video>

      {waiting && !failure && (
        <Loader2 className="pointer-events-none absolute top-1/2 left-1/2 size-12 -translate-1/2 animate-spin text-white/80" />
      )}
      {failure && (
        <div className="absolute inset-0 flex flex-col items-center justify-center gap-4 bg-black/75 px-6 text-center">
          <p className="max-w-md">{failure}</p>
          <Button variant="primary" onClick={() => void openAt(wanted.current)}>
            Try again
          </Button>
        </div>
      )}
      {ended && info.next !== null && <NextEpisode id={info.next} onPlay={() => episode(info.next)} onCancel={() => setEnded(false)} />}

      {inIntro && info.intro && !failure && (
        <button
          type="button"
          onClick={() => seek(info.intro!.end_ms / 1000)}
          className={cx(
            "fade-in absolute right-4 z-10 inline-flex h-11 items-center gap-2.5 rounded-full bg-white px-6 text-sm font-semibold text-black shadow-2xl transition-[bottom,background-color] hover:bg-white/85 md:right-8",
            visible ? "bottom-32 sm:bottom-28" : "bottom-8",
          )}
        >
          Skip intro <SkipForward size={17} fill="currentColor" />
        </button>
      )}

      <div
        className={cx(
          "absolute inset-x-0 top-0 flex items-center gap-3 bg-linear-to-b from-black/85 to-transparent p-4 pb-16 md:p-6 md:pb-20 transition-opacity",
          !visible && "pointer-events-none opacity-0",
        )}
      >
        <IconButton icon={ArrowLeft} label="Back" onClick={back} />
        <div className="min-w-0">
          <h1 className="display truncate text-lg">{heading}</h1>
          {detail && <p className="truncate text-sm text-soft">{detail}</p>}
        </div>
      </div>

      <div
        className={cx(
          "absolute inset-x-0 bottom-0 bg-linear-to-t from-black/95 via-black/60 to-transparent px-4 pt-24 pb-4 transition-opacity md:px-8 md:pb-6",
          !visible && "pointer-events-none opacity-0",
        )}
      >
        {/* On phones the buttons fill their row, so the time has its own. */}
        <p className="mb-1 text-[13px] tabular-nums sm:hidden">
          {clock(time)} / {clock(duration)}
        </p>
        <SeekBar time={time} duration={duration} buffered={buffered} onSeek={seek} />
        <div className="mt-2 flex items-center gap-1">
          {info.previous !== null && <IconButton icon={SkipBack} label="Previous episode" onClick={() => episode(info.previous)} />}
          <IconButton icon={RotateCcw} label="Back 10 seconds" onClick={() => seek(wanted.current - 10)} />
          <IconButton icon={playing ? Pause : Play} label={playing ? "Pause" : "Play"} size={24} className="mx-1 size-11 text-ink" onClick={toggle} />
          <IconButton icon={RotateCw} label="Forward 10 seconds" onClick={() => seek(wanted.current + 10)} />
          {info.next !== null && <IconButton icon={SkipForward} label="Next episode" onClick={() => episode(info.next)} />}
          <IconButton
            icon={muted || volume === 0 ? VolumeX : Volume2}
            label={muted ? "Unmute" : "Mute"}
            className="max-sm:hidden"
            onClick={() => setMuted(!muted)}
          />
          <input
            type="range"
            aria-label="Volume"
            min={0}
            max={1}
            step={0.01}
            value={muted ? 0 : volume}
            onChange={(e) => changeVolume(Number(e.target.value))}
            className="slider hidden w-24 sm:block"
            style={{ "--fill": `${(muted ? 0 : volume) * 100}%` } as CSSProperties}
          />
          <span className="ml-2 flex-1 truncate text-sm text-soft tabular-nums">
            <span className="max-sm:hidden">
              {clock(time)} / {clock(duration)}
            </span>
          </span>
          {(subtitles.length > 0 || info.subtitle_search?.available) && (
            <Popup id="subtitles" icon={Captions} label="Subtitles" active={subtitle !== null} open={menu} setOpen={setMenu}>
              <Option
                selected={subtitle === null}
                onSelect={() => {
                  setSubtitle(null);
                  store("subtitle", "off");
                }}
              >
                Off
              </Option>
              {subtitles.map((s, i) => (
                <div key={s.track} className="flex items-center">
                  <Option
                    selected={subtitle === s.track}
                    onSelect={() => {
                      setSubtitle(s.track);
                      store("subtitle", s.language ?? s.title ?? "off");
                    }}
                  >
                    {trackLabel(s, i)}
                    {s.forced && " (forced)"}
                  </Option>
                  {s.downloaded && <IconButton icon={Trash2} size={15} label={`Remove ${trackLabel(s, i)}`} onClick={() => void removeSubtitles(s.track)} />}
                </div>
              ))}
              {info.subtitle_search?.available && (
                <button
                  type="button"
                  role="menuitem"
                  className={cx(menuItem, "mt-1 border-t border-line text-soft")}
                  onClick={() => {
                    video.current?.pause();
                    setSearching(true);
                  }}
                >
                  <Search size={15} /> Find more…
                </button>
              )}
            </Popup>
          )}
          {info.audio.length > 1 && (
            <Popup id="audio" icon={AudioLines} label="Audio" open={menu} setOpen={setMenu}>
              {info.audio.map((a, i) => (
                <Option
                  key={a.index}
                  selected={audio === a.index}
                  onSelect={() => {
                    setAudio(a.index);
                    if (a.language) store("audio", a.language);
                  }}
                >
                  {trackLabel(a, i)}
                </Option>
              ))}
            </Popup>
          )}
          <Popup id="settings" icon={Settings} label="Quality and speed" open={menu} setOpen={setMenu}>
            <p className="px-3 pt-1.5 pb-1 text-xs text-faint">Quality</p>
            <Option selected={height === undefined} onSelect={() => setHeight(undefined)}>
              Original{info.video?.height ? ` (${info.video.height}p)` : ""}
            </Option>
            {heights.map((h) => (
              <Option key={h} selected={height === h} onSelect={() => setHeight(h)}>
                {h}p
              </Option>
            ))}
            <p className="px-3 pt-3 pb-1 text-xs text-faint">Speed</p>
            {[0.5, 0.75, 1, 1.25, 1.5, 2].map((s) => (
              <Option key={s} selected={speed === s} onSelect={() => setSpeed(s)}>
                {s === 1 ? "Normal" : `${s}×`}
              </Option>
            ))}
            <p className="border-t border-line px-3 pt-2 pb-1 text-xs text-faint">
              {direct ? "Playing the original file" : session.current?.transcoding ? "Converting video" : "Original video, repackaged"}
            </p>
          </Popup>
          <IconButton icon={RotateCwSquare} label="Rotate" onClick={() => void turn()} />
          {document.pictureInPictureEnabled && (
            <IconButton
              icon={PictureInPicture2}
              label="Picture in picture"
              className="max-md:hidden"
              onClick={() =>
                void (document.pictureInPictureElement
                  ? document.exitPictureInPicture()
                  : video.current?.requestPictureInPicture()
                )?.catch(() => undefined)
              }
            />
          )}
          <IconButton icon={fullscreen ? Minimize : Maximize} label={fullscreen ? "Exit fullscreen" : "Fullscreen"} onClick={toggleFullscreen} />
        </div>
      </div>
      {searching && (
        <SubtitleSearch
          file={info.id}
          languages={info.subtitle_search?.languages ?? []}
          onClose={() => setSearching(false)}
          onPick={(track) => {
            setSearching(false);
            setSubtitles((all) => [...all.filter((s) => s.track !== track.track), track]);
            setSubtitle(track.track);
            if (track.language) store("subtitle", track.language);
            void video.current?.play().catch(() => undefined);
          }}
        />
      )}
    </div>
  );
}

function SeekBar({
  time,
  duration,
  buffered,
  onSeek,
}: {
  time: number;
  duration: number;
  buffered: number;
  onSeek: (t: number) => void;
}) {
  // Seeks on release: each step while dragging could start a conversion.
  const [drag, setDrag] = useState<number | null>(null);
  const [hover, setHover] = useState<number | null>(null);
  const max = duration || 1;
  const value = drag ?? time;
  const at = drag ?? hover;
  const finish = () => {
    if (drag !== null) onSeek(drag);
    setDrag(null);
  };
  return (
    <div
      className="group relative flex h-5 items-center"
      onPointerMove={(e) => {
        const r = e.currentTarget.getBoundingClientRect();
        setHover(Math.min(1, Math.max(0, (e.clientX - r.left) / r.width)) * max);
      }}
      onPointerLeave={() => setHover(null)}
    >
      <div className="relative h-1 w-full overflow-hidden rounded-full bg-white/25 transition-[height] group-hover:h-1.5">
        <div className="absolute inset-y-0 bg-white/25" style={{ width: `${(buffered / max) * 100}%` }} />
        <div className="absolute inset-y-0 bg-accent" style={{ width: `${(value / max) * 100}%` }} />
      </div>
      <input
        type="range"
        aria-label="Position"
        aria-valuetext={clock(value)}
        min={0}
        max={max}
        step={1}
        value={Math.min(value, max)}
        onChange={(e) => setDrag(Number(e.target.value))}
        onPointerUp={finish}
        onKeyUp={finish}
        onBlur={finish}
        className="absolute inset-0 w-full cursor-pointer opacity-0"
      />
      {at !== null && (
        <span
          className="pointer-events-none absolute bottom-7 -translate-x-1/2 rounded-full bg-raised px-3 py-1 text-[13px] tabular-nums"
          style={{ left: `${(at / max) * 100}%` }}
        >
          {clock(at)}
        </span>
      )}
    </div>
  );
}

/** Rendered inside the player, because only its own children are visible in fullscreen. */
function Popup({
  id,
  icon,
  label,
  active,
  open,
  setOpen,
  children,
}: {
  id: string;
  icon: LucideIcon;
  label: string;
  active?: boolean;
  open: string | null;
  setOpen: (v: string | null) => void;
  children: ReactNode;
}) {
  return (
    <div className="static sm:relative">
      <IconButton icon={icon} label={label} active={active} aria-expanded={open === id} onClick={() => setOpen(open === id ? null : id)} />
      {open === id && (
        <div
          role="menu"
          className="absolute right-2 bottom-14 max-h-[55dvh] w-max max-w-[80vw] min-w-44 overflow-y-auto menu-in glass rounded-2xl p-1.5 sm:right-0 sm:bottom-13 sm:max-w-80"
          onClick={(e) => (e.target as HTMLElement).closest("button") && setOpen(null)}
        >
          {children}
        </div>
      )}
    </div>
  );
}

function Option({ selected, onSelect, children }: { selected: boolean; onSelect: () => void; children: ReactNode }) {
  return (
    <button
      type="button"
      role="menuitemradio"
      aria-checked={selected}
      onClick={onSelect}
      className={cx(menuItem, "justify-between", selected && "font-medium text-accent")}
    >
      <span>{children}</span>
      <Check size={15} className={cx("shrink-0", !selected && "invisible")} />
    </button>
  );
}

function NextEpisode({ id, onPlay, onCancel }: { id: number; onPlay: () => void; onCancel: () => void }) {
  const [left, setLeft] = useState(8);
  const play = useRef(onPlay);
  play.current = onPlay;
  useEffect(() => {
    if (left <= 0) return play.current();
    const t = setTimeout(() => setLeft(left - 1), 1000);
    return () => clearTimeout(t);
  }, [left]);
  return (
    <div className="absolute right-4 bottom-28 w-80 glass rounded-3xl p-5 md:right-8">
      <img src={thumb(id, "md")} alt="" className="mb-3 aspect-video w-full rounded-xl bg-panel object-cover" />
      <p className="mb-3 font-medium">Next episode in {left} s</p>
      <div className="flex gap-2">
        <Button variant="primary" icon={Play} onClick={onPlay}>
          Play now
        </Button>
        <Button variant="ghost" onClick={onCancel}>
          Cancel
        </Button>
      </div>
    </div>
  );
}
