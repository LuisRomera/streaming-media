import { createEffect, createSignal, onCleanup, Show } from "solid-js";
import type { Album, Artist, Card, Photo, SystemInfo, Track } from "../../../frontend/src/lib/types";
import { bytes, count } from "../../../frontend/src/lib/format";
import { api, artwork, errorText, setSignedIn, thumb } from "../api";
import { Icon } from "../icons";
import { music } from "../music";
import { fixedSource } from "../photos";
import { exit, hasVpn, isTV, showVpn } from "../platform";
import { open, start } from "../screens";
import { AlbumTile, ArtistTile, attempt, Button, Empty, load, PosterTile, Ready, Shelf, TextField, Tile } from "../ui";

interface Results {
  titles: Card[];
  artists: Artist[];
  albums: Album[];
  tracks: Track[];
  photos: Photo[];
}
export function Search() {
  const [text, setText] = createSignal("");
  const [found, setFound] = createSignal<Results>();
  const [error, setError] = createSignal<string>();
  createEffect(() => {
    const q = text().trim();
    if (!q) return void setFound(undefined);
    let gone = false;
    const t = setTimeout(() => {
      api.get<Results>("/search", { q }).then(
        (r) => !gone && (setFound(r), setError(undefined)),
        (e: unknown) => !gone && setError(errorText(e)),
      );
    }, 350);
    onCleanup(() => {
      gone = true;
      clearTimeout(t);
    });
  });
  return (
    <>
      <header class="top"><h1>Search</h1></header>
      <TextField label="Movies, shows, music, photos…" value={text()} first onInput={setText} />
      <Show when={error()}><p class="error">{error()}</p></Show>
      <Show when={found()}>
        {(r) => (
          <Show when={Object.values(r()).some((l) => (l as unknown[]).length)} fallback={<Empty title={`No results for “${text().trim()}”`}>Check the spelling or try fewer words.</Empty>}>
            <Shelf title="Movies and shows" items={r().titles}>{(t) => <PosterTile item={t} />}</Shelf>
            <Shelf title="Artists" items={r().artists}>{(a) => <ArtistTile item={a} />}</Shelf>
            <Shelf title="Albums" items={r().albums}>{(a) => <AlbumTile item={a} />}</Shelf>
            <Shelf title="Songs" items={r().tracks}>
              {(t, i) => <Tile shape="square" icon="music" image={t.cover && artwork(t.cover)} title={t.title} detail={t.artist} onSelect={() => { music.play(r().tracks, i()); open({ page: "playing" }); }} />}
            </Shelf>
            <Shelf title="Photos" items={r().photos}>
              {(x, i) => <Tile shape="square" title="" image={thumb(x.id, "sm", x.r)} badge={x.v ? <Icon name="play" /> : undefined} onSelect={() => open({ page: "viewer", photos: fixedSource(r().photos), index: i() })} />}
            </Shelf>
          </Show>
        )}
      </Show>
    </>
  );
}

export function Settings() {
  const info = load(() => api.get<SystemInfo>("/system"));
  return (
    <>
      <header class="top"><h1>Settings</h1></header>
      <Ready of={info}>
        {(s) => (
          <div class="about-server">
            <dl>
              <dt>Server</dt><dd>{window.location.host}</dd>
              <dt>Version</dt><dd>{s().version}</dd>
              <dt>Library</dt>
              <dd>{[count(s().counts.movies, "movie"), count(s().counts.shows, "show"), count(s().counts.tracks, "song"), count(s().counts.photos, "photo")].join(" · ")}</dd>
              <dt>Size</dt><dd>{bytes(s().counts.bytes)}</dd>
            </dl>
            <div class="buttons" data-group>
              <Show when={s().auth_enabled}>
                <Button label="Sign out" onSelect={() => void attempt(() => api.post("/auth/logout")).then((ok) => { if (ok) { music.stop(); setSignedIn(false); start({ page: "home" }); } })} />
              </Show>
              <Show when={hasVpn}><Button label="VPN" onSelect={() => void showVpn(() => api.get("/vpn"))} /></Show>
              <Show when={isTV}><Button label="Close" onSelect={exit} /></Show>
            </div>
            <Show when={isTV}><p>To use another server, close the application and, when it opens again, press any button while it says “Connecting”.</p></Show>
            <p>Everything else, such as libraries, uploads and the password, is in the web page: open {window.location.origin} in a computer or a phone.</p>
          </div>
        )}
      </Ready>
    </>
  );
}

export function Login(p: { onDone: () => void }) {
  const [password, setPassword] = createSignal("");
  const [error, setError] = createSignal<string>();
  const [busy, setBusy] = createSignal(false);
  const send = async () => {
    if (!password() || busy()) return;
    setBusy(true);
    try {
      await api.post("/auth/login", { password: password() });
      p.onDone();
    } catch (e) {
      setError(errorText(e));
    }
    setBusy(false);
  };
  return (
    <div class="login" data-page>
      <img src="/icon.svg" alt="" />
      <h1>Streaming Media</h1>
      <TextField label="Password" password first value={password()} onInput={setPassword} onDone={() => void send()} />
      <Show when={error()}><p class="error">{error()}</p></Show>
      <Button label={busy() ? "Signing in…" : "Sign in"} main disabled={!password() || busy()} onSelect={() => void send()} />
    </div>
  );
}
