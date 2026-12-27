import { createEffect, createMemo, createSignal, For, on, onCleanup, onMount, Show, useContext } from "solid-js";
import type { Playback, SubtitleTrack } from "../../frontend/src/lib/types";
import { clock, episodeCode, language } from "../../frontend/src/lib/format";
import { sameLanguage } from "../../frontend/src/lib/subtitles";
import { api, errorText, qs, thumb } from "./api";
import { playsDirectly } from "./direct";
import { focus, focusFirst } from "./focus";
import { Icon } from "./icons";
import { useKeys } from "./keys";
import { music } from "./music";
import { isTV } from "./platform";
import { back, replace } from "./screens";
import { startHls, type HlsSession } from "./stream";
import { Active, Button, Failure, layers, load, Pick, Spinner, toast } from "./ui";

const stored = (key: string) => localStorage.getItem(`player.${key}`);
const store = (key: string, value: string) => localStorage.setItem(`player.${key}`, value);

export function Watch(p: { file: number; start?: number }) {
  const info = load(() => api.get<Playback>(`/files/${p.file}/playback`));
  return (
    <div class="player">
      <Show when={info.data()} fallback={<Show when={info.error()} fallback={<Spinner />}><Failure error={info.error()} retry={info.reload} /></Show>}>
        {(data) => <Player info={data()} start={p.start ?? data().position_ms / 1000} />}
      </Show>
    </div>
  );
}

const trackLabel = (s: { language?: string | null; title: string | null; channels?: number | null }, i: number) => {
  const channels = s.channels ? (({ 1: "Mono", 2: "Stereo", 6: "5.1", 8: "7.1" }) as Record<number, string>)[s.channels] ?? `${s.channels} ch` : null;
  const name = [language(s.language), s.title].filter(Boolean).join(" · ") || `Track ${i + 1}`;
  return [name, channels].filter(Boolean).join(" · ");
};

/** Jumps grow while the arrow is held, to cross a film in a few seconds. */
const jump = (repeats: number) => (repeats < 6 ? 10 : repeats < 20 ? 30 : repeats < 40 ? 60 : 180);

function Player(p: { info: Playback; start: number }) {
  const info = p.info;
  const active = useContext(Active);
  let video!: HTMLVideoElement;
  let line!: HTMLButtonElement;
  let session: HlsSession | null = null;
  let turn = 0;
  /** File position of the element's time zero: conversions start anywhere. */
  let base = 0;
  let wanted = p.start;
  let furthest = 0;

  const initial = info.audio.find((a) => a.default) ?? info.audio[0];
  const chosen = info.audio.find((a) => a.language && a.language === stored("audio")) ?? initial;
  const [audio, setAudio] = createSignal(chosen?.index);
  const [subtitles, setSubtitles] = createSignal<SubtitleTrack[]>(info.subtitles);
  const [subtitle, setSubtitle] = createSignal<string | null>(
    (() => {
      const lang = stored("subtitle");
      return (lang && lang !== "off" && info.subtitles.find((s) => sameLanguage(s.language ?? s.title, lang) && !s.burn)?.track) || null;
    })(),
  );
  const [height, setHeight] = createSignal<number>();
  const [mode, setMode] = createSignal<"direct" | "hls" | "transcode">(playsDirectly(info, initial, document.createElement("video"), isTV) ? "direct" : "hls");
  const burn = createMemo(() => subtitles().find((s) => s.track === subtitle() && s.burn)?.stream);
  const direct = createMemo(() => mode() === "direct" && audio() === initial?.index && height() === undefined && burn() === undefined);

  const [duration, setDuration] = createSignal(info.duration_ms / 1000);
  const [time, setTime] = createSignal(p.start);
  /** Where the arrows have got to, before jumping there. */
  const [target, setTarget] = createSignal<number | null>(null);
  const [playing, setPlaying] = createSignal(false);
  const [waiting, setWaiting] = createSignal(true);
  const [failure, setFailure] = createSignal<string | null>(null);
  const [speed, setSpeed] = createSignal(1);
  const [shift, setShift] = createSignal(0);
  const [caption, setCaption] = createSignal<string[]>([]);
  const [controls, setControls] = createSignal(true);
  const [countdown, setCountdown] = createSignal<number | null>(null);

  music.pause();

  // Loading -------------------------------------------------------------------
  const openAt = async (at: number) => {
    const mine = ++turn;
    session?.destroy();
    session = null;
    wanted = at;
    furthest = 0;
    setTime(at);
    setFailure(null);
    setWaiting(true);
    setCountdown(null);
    if (direct()) {
      base = 0;
      setShift(0);
      video.src = `/api/files/${info.id}/stream`;
      video.currentTime = at;
    } else {
      video.pause();
      try {
        const s = await startHls(video, info.id, { start: at, audio: audio(), height: height(), burn: burn(), force_transcode: mode() === "transcode" }, (kind) => {
          if (mine !== turn) return;
          if (kind === "media" && mode() !== "transcode") setMode("transcode");
          else setFailure("Playback was interrupted.");
        });
        if (mine !== turn) return s.destroy();
        session = s;
        base = s.start;
        setShift(s.start);
        // Copied video starts on the previous keyframe: skip to the requested point.
        if (at - s.start > 1) video.currentTime = at - s.start;
      } catch (e) {
        if (mine === turn) setFailure(errorText(e));
        return;
      }
    }
    void video.play().catch(() => setWaiting(false));
  };
  onMount(() => createEffect(on([direct, audio, height, burn, mode], () => void openAt(wanted))));

  const seek = (to: number) => {
    to = Math.min(Math.max(to, 0), Math.max(duration() - 1, 0));
    wanted = to;
    setTime(to);
    setCountdown(null);
    const local = to - base;
    const end = video.seekable.length ? video.seekable.end(video.seekable.length - 1) : 0;
    // The server keeps about two minutes behind the furthest point.
    if (direct() || (session && local >= 0 && local < end && local > furthest - 90)) {
      video.currentTime = local;
      if (video.paused && !failure()) void video.play().catch(() => undefined);
    } else void openAt(to);
  };

  // Progress ------------------------------------------------------------------
  const report = () => {
    if (!duration() || wanted < 5) return;
    void api
      .put(`/files/${info.id}/progress`, { position_ms: Math.round(wanted * 1000), duration_ms: Math.round(duration() * 1000) }, { keepalive: true })
      .catch(() => undefined);
  };
  const reporting = setInterval(() => playing() && report(), 10_000);
  // The TV may stop the application at any moment after leaving it.
  let left = false;
  const hidden = () => {
    if (document.hidden) {
      left = true;
      report();
      video.pause();
      session?.destroy();
      session = null;
      turn++;
      video.removeAttribute("src");
      video.load();
    } else if (left) {
      left = false;
      void openAt(wanted);
    }
  };
  document.addEventListener("visibilitychange", hidden);
  onCleanup(() => {
    clearInterval(reporting);
    clearTimeout(idle);
    clearTimeout(landing);
    clearInterval(counting);
    document.removeEventListener("visibilitychange", hidden);
    report();
    turn++;
    session?.destroy();
    // Frees the decoder: TVs only have one.
    video.pause();
    video.removeAttribute("src");
    video.load();
  });

  // Subtitles -----------------------------------------------------------------
  if (info.subtitle_search?.auto) {
    void api
      .post<{ track: SubtitleTrack | null }>(`/files/${info.id}/subtitles/auto`)
      .then(({ track }) => {
        if (!track) return;
        setSubtitles((all) => [...all.filter((s) => s.track !== track.track), track]);
        if (sameLanguage(track.language, stored("subtitle"))) setSubtitle((s) => s ?? track.track);
        else toast(`Subtitles in ${language(track.language) ?? "your language"} are now available`);
      })
      .catch(() => undefined);
  }
  const text = createMemo(() => (subtitle() !== null && burn() === undefined ? { track: subtitle()!, offset: shift() } : null), null, {
    equals: (a, b) => a?.track === b?.track && a?.offset === b?.offset,
  });
  /** Drawn by the page: each TV places and sizes its own in a different way. */
  const cues = (el: HTMLTrackElement) => {
    el.track.mode = "hidden";
    el.track.oncuechange = () => setCaption(Array.from(el.track.activeCues ?? []).flatMap((c) => ((c as VTTCue).getCueAsHTML().textContent ?? "").split("\n")).filter(Boolean));
    onCleanup(() => setCaption([]));
  };

  // Controls ------------------------------------------------------------------
  let idle: ReturnType<typeof setTimeout>;
  let landing: ReturnType<typeof setTimeout>;
  let counting: ReturnType<typeof setInterval>;
  const wake = () => {
    setControls(true);
    clearTimeout(idle);
    idle = setTimeout(() => playing() && target() === null && !layers.length && setControls(false), 4500);
  };
  createEffect(() => {
    if (playing()) wake();
    else setControls(true);
  });
  const inIntro = () => !!info.intro && time() * 1000 >= info.intro.start_ms && time() * 1000 < info.intro.end_ms - 1000;
  const skipIntro = () => info.intro && seek(info.intro.end_ms / 1000);
  createEffect(on(controls, (shown) => shown && requestAnimationFrame(() => focus(line, false))));

  const toggle = () => {
    if (video.paused) void video.play().catch(() => undefined);
    else video.pause();
  };
  const step = (sign: number, repeats: number) => {
    wake();
    const to = Math.min(Math.max((target() ?? time()) + sign * jump(repeats), 0), Math.max(duration() - 1, 0));
    setTarget(to);
    clearTimeout(landing);
    landing = setTimeout(land, 600);
  };
  const land = () => {
    clearTimeout(landing);
    const to = target();
    setTarget(null);
    if (to !== null) seek(to);
    wake();
  };
  const episode = (file: number | null) => file !== null && replace({ page: "watch", file, start: undefined });
  let repeats = 0;
  useKeys((key, e) => {
    repeats = e.repeat ? repeats + 1 : 0;
    const shown = controls();
    const onLine = document.activeElement === line;
    switch (key) {
      case "back":
        if (countdown() !== null) back();
        else if (target() !== null) {
          clearTimeout(landing);
          setTarget(null);
        } else if (shown && playing()) setControls(false);
        else back();
        return true;
      case "play":
        void video.play().catch(() => undefined);
        return true;
      case "pause":
        video.pause();
        return true;
      case "toggle":
        toggle();
        return true;
      case "stop":
        back();
        return true;
      case "forward":
      case "rewind":
        step(key === "forward" ? 1 : -1, repeats);
        return true;
      case "next":
        episode(info.next);
        return true;
      case "previous":
        episode(info.previous);
        return true;
      case "left":
      case "right":
        if (countdown() !== null || (shown && !onLine)) return wake(), false;
        step(key === "right" ? 1 : -1, repeats);
        return true;
      case "ok":
        if (countdown() !== null) return false;
        if (!shown) {
          e.preventDefault();
          if (inIntro()) skipIntro();
          else toggle(), wake();
          return true;
        }
        wake();
        return false;
      default:
        if (countdown() !== null) return false;
        if (!shown) return wake(), true;
        wake();
        return false;
    }
  });

  const ended = () => {
    wanted = duration();
    report();
    if (info.next === null) return back();
    setCountdown(10);
    requestAnimationFrame(() => focusFirst(video.parentElement!.querySelector(".upnext")!));
    clearInterval(counting);
    counting = setInterval(() => {
      if (!active() || document.hidden) return;
      const n = countdown();
      if (n === null) clearInterval(counting);
      else if (n <= 1) {
        clearInterval(counting);
        episode(info.next);
      } else setCountdown(n - 1);
    }, 1000);
  };

  const turned = () => {
    const sideways = info.rotation % 180 !== 0;
    return info.rotation
      ? { width: sideways ? "100vh" : "100vw", height: sideways ? "100vw" : "100vh", transform: `translate(-50%, -50%) rotate(${info.rotation}deg)`, top: "50%", left: "50%" }
      : undefined;
  };
  const t = info.title;
  const detail = t && t.season !== null && t.number !== null ? [episodeCode(t.season, t.number), t.episode].filter(Boolean).join(" · ") : null;
  const heights = [2160, 1080, 720, 480].filter((h) => h < (info.video?.height ?? 0));
  const position = () => target() ?? time();

  return (
    <div class="stage" onMouseMove={wake}>
      <video
        ref={video}
        style={turned()}
        poster={info.rotation ? undefined : thumb(info.id, "md")}
        onClick={toggle}
        onPlay={() => setPlaying(true)}
        onPause={() => {
          setPlaying(false);
          report();
        }}
        onWaiting={() => setWaiting(true)}
        onPlaying={() => setWaiting(false)}
        onCanPlay={() => setWaiting(false)}
        onLoadedMetadata={() => {
          if (direct() && Number.isFinite(video.duration)) setDuration(video.duration);
          video.playbackRate = speed();
        }}
        onTimeUpdate={() => {
          if (video.seeking || (!direct() && !session) || left) return;
          furthest = Math.max(furthest, video.currentTime);
          wanted = base + video.currentTime;
          setTime(wanted);
        }}
        onEnded={ended}
        onError={() => video.getAttribute("src") && direct() && setMode("hls")}
      >
        <Show when={text()} keyed>
          {(s) => <track ref={(el) => queueMicrotask(() => cues(el))} kind="subtitles" src={`/api/files/${info.id}/subtitles/${s.track}${qs({ offset: s.offset || undefined })}`} />}
        </Show>
      </video>
      <Show when={waiting() && !failure()}><Spinner /></Show>
      <div class="captions" classList={{ raised: controls() }}>
        <For each={caption()}>{(l) => <div><span>{l}</span></div>}</For>
      </div>

      <Show when={failure()}><div class="veil"><Failure error={new Error(failure()!)} retry={() => void openAt(wanted)} /></div></Show>

      <Show when={inIntro() && !controls()}>
        <div class="skip"><span>Press OK to skip the intro</span></div>
      </Show>

      <Show when={countdown() === null && !failure()}>
        <div class="controls" classList={{ shown: controls() }}>
          <div class="heading">
            <h1>{t?.title ?? info.name}</h1>
            <Show when={detail}><p>{detail}</p></Show>
          </div>
          <div class="timeline">
            <span>{clock(position())}</span>
            <button ref={line} type="button" data-f aria-label="Position" onClick={(e) => {
              // With the pointer it goes to that point; with the remote it pauses.
              if (e.detail) {
                const b = line.getBoundingClientRect();
                seek(((e.clientX - b.left) / b.width) * duration());
              } else if (target() !== null) land();
              else toggle();
            }}>
              <i style={{ width: `${duration() ? Math.min((position() / duration()) * 100, 100) : 0}%` }}><b /></i>
            </button>
            <span>-{clock(duration() - position())}</span>
          </div>
          <div class="buttons" data-group>
            <Show when={inIntro()}><Button label="Skip intro" icon="next" main onSelect={() => skipIntro()} /></Show>
            <Button label={playing() ? "Pause" : "Play"} icon={playing() ? "pause" : "play"} only first onSelect={toggle} />
            <Show when={info.previous !== null}><Button label="Previous episode" icon="previous" only onSelect={() => episode(info.previous)} /></Show>
            <Show when={info.next !== null}><Button label="Next episode" icon="next" only onSelect={() => episode(info.next)} /></Show>
            <Button label="From the beginning" icon="restart" only onSelect={() => seek(0)} />
            <Pick
              title="Subtitles"
              label="Subtitles"
              icon="subtitles"
              choices={() => [
                { label: "Off", chosen: subtitle() === null, onSelect: () => (setSubtitle(null), store("subtitle", "off")) },
                ...subtitles().map((s, i) => ({
                  label: trackLabel(s, i),
                  detail: [s.forced && "Forced", s.burn && "Drawn on the picture"].filter(Boolean).join(" · ") || undefined,
                  chosen: subtitle() === s.track,
                  onSelect: () => {
                    setSubtitle(s.track);
                    const lang = s.language ?? s.title;
                    if (lang) store("subtitle", lang);
                  },
                })),
              ]}
            />
            <Show when={info.audio.length > 1}>
              <Pick
                title="Audio"
                label="Audio"
                icon="audio"
                choices={() => info.audio.map((a, i) => ({
                  label: trackLabel(a, i),
                  detail: a.codec.toUpperCase(),
                  chosen: audio() === a.index,
                  onSelect: () => {
                    setAudio(a.index);
                    if (a.language) store("audio", a.language);
                  },
                }))}
              />
            </Show>
            <Pick
              title="Quality"
              label="Quality"
              icon="quality"
              choices={() => [
                { label: "Original", detail: info.video?.height ? `${info.video.height}p` : undefined, chosen: height() === undefined, onSelect: () => setHeight(undefined) },
                ...heights.map((h) => ({ label: `${h}p`, chosen: height() === h, onSelect: () => setHeight(h) })),
              ]}
            />
            <Pick
              title="Speed"
              label={speed() === 1 ? "Speed" : `${speed()}×`}
              choices={() => [0.75, 1, 1.25, 1.5, 2].map((s) => ({
                label: s === 1 ? "Normal" : `${s}×`,
                chosen: speed() === s,
                onSelect: () => {
                  setSpeed(s);
                  video.playbackRate = s;
                },
              }))}
            />
          </div>
        </div>
      </Show>

      <Show when={countdown() !== null}>
        <div class="veil">
          <div class="upnext" data-group>
            <p>Next episode in {countdown()}</p>
            <Button label="Play now" icon="play" main first onSelect={() => episode(info.next)} />
            <Button label="Watch again" icon="restart" onSelect={() => seek(0)} />
            <Button label="Close" onSelect={back} />
          </div>
        </div>
      </Show>
      <Show when={!playing() && !waiting() && countdown() === null && !failure()}><div class="paused"><Icon name="pause" /></div></Show>
    </div>
  );
}
