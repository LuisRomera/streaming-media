import { createEffect, createSignal, For, Match, on, onMount, Show, Switch } from "solid-js";
import { render } from "solid-js/web";
import { api, artwork, errorText, setSignedIn, signedIn } from "./api";
import { current, focusFirst, focusSide, inSide, move, refocus } from "./focus";
import { Icon, type IconName } from "./icons";
import { handled } from "./keys";
import { music, player, track } from "./music";
import { exit, keyOf, registerKeys } from "./platform";
import { Watch } from "./player";
import { back, isFull, open, sectionOf, stack, start, top, type Screen, type Section } from "./screens";
import { Active, Button, layers, Layer, Spinner, Toast } from "./ui";
import { AlbumPage, Albums, ArtistPage, Artists, loadFavorites, MixPage, Music, Playing, PlaylistPage, RadioPage, Songs } from "./pages/music";
import { Login, Search, Settings } from "./pages/other";
import { PhotoAlbums, PhotoList, Photos, Viewer } from "./pages/photos";
import { Home, TitlePage, Titles } from "./pages/video";
import "./style.css";

const SECTIONS: [Section, string, IconName][] = [
  ["search", "Search", "search"],
  ["home", "Home", "home"],
  ["movies", "Movies", "movies"],
  ["shows", "TV shows", "shows"],
  ["documentaries", "Documentaries", "documentaries"],
  ["music", "Music", "music"],
  ["radio", "Radio", "radio"],
  ["photos", "Photos", "photos"],
  ["settings", "Settings", "settings"],
];
const go = (s: Section) => start(s === "movies" || s === "shows" || s === "documentaries" ? { page: "titles", category: s } : { page: s });
const [leaving, setLeaving] = createSignal(false);

function Side() {
  return (
    <nav class="side" data-side data-group aria-label="Sections">
      <img src="/icon.svg" alt="" />
      <For each={SECTIONS}>
        {([section, name, icon]) => (
          <button type="button" data-f aria-current={sectionOf(stack()[0]) === section ? "page" : undefined} onClick={() => go(section)}>
            <Icon name={icon} />
            <span>{name}</span>
          </button>
        )}
      </For>
      <Show when={track()}>
        <button type="button" data-f class="now" onClick={() => open({ page: "playing" })}>
          <Show when={track()!.cover} fallback={<Icon name="music" />}><img src={artwork(track()!.cover!)} alt="" /></Show>
          <span>{player.playing ? track()!.title : `Paused: ${track()!.title}`}</span>
        </button>
      </Show>
    </nav>
  );
}

function Page(p: { screen: Screen }) {
  const s = p.screen;
  switch (s.page) {
    case "home": return <Home />;
    case "titles": return <Titles category={s.category} />;
    case "title": return <TitlePage id={s.id} />;
    case "watch": return <Watch file={s.file} start={s.start} />;
    case "music": return <Music />;
    case "albums": return <Albums />;
    case "artists": return <Artists />;
    case "album": return <AlbumPage id={s.id} />;
    case "artist": return <ArtistPage id={s.id} />;
    case "playlist": return <PlaylistPage id={s.id} />;
    case "mix": return <MixPage id={s.id} />;
    case "songs": return <Songs />;
    case "playing": return <Playing />;
    case "radio": return <RadioPage />;
    case "photos": return <Photos />;
    case "photo-albums": return <PhotoAlbums />;
    case "photo-list": return <PhotoList title={s.title} filter={s.filter} />;
    case "viewer": return <Viewer photos={s.photos} index={s.index} />;
    case "search": return <Search />;
    case "settings": return <Settings />;
  }
}

/** The screens below stay as they were, only hidden. */
function Frame(p: { screen: Screen }) {
  let box!: HTMLElement;
  const active = () => top() === p.screen;
  createEffect(on(active, (now) => {
    if (!now) return;
    requestAnimationFrame(() => {
      if (!active() || (inSide() && !isFull(p.screen))) return;
      refocus(box);
    });
  }));
  return (
    <Active.Provider value={active}>
      <main ref={box} data-page hidden={!active()} classList={{ full: isFull(p.screen) }}>
        <Page screen={p.screen} />
      </main>
    </Active.Provider>
  );
}

function App() {
  const [error, setError] = createSignal<string>();
  const check = () => {
    setError(undefined);
    api.get<{ authenticated: boolean }>("/auth/me").then(
      (me) => {
        setSignedIn(me.authenticated);
        if (me.authenticated) loadFavorites();
      },
      (e: unknown) => setError(errorText(e)),
    );
  };
  onMount(check);
  createEffect(() => {
    if (error() || signedIn() === false) requestAnimationFrame(() => focusFirst());
  });
  return (
    <>
      <Switch fallback={<Spinner />}>
        <Match when={error() && signedIn() === null}>
          <div class="notice"><p>{error()}</p><Button label="Try again" icon="restart" first onSelect={check} /></div>
        </Match>
        <Match when={signedIn() === false}><Login onDone={check} /></Match>
        <Match when={signedIn()}>
          <Show when={!isFull(top())}><Side /></Show>
          <For each={stack()}>{(s) => <Frame screen={s} />}</For>
        </Match>
      </Switch>
      <Show when={leaving()}>
        <Layer class="shade" onClose={() => setLeaving(false)}>
          <div class="menu ask">
            <h2>Close Streaming Media?</h2>
            <div class="buttons" data-group>
              <Button label="Close" main first onSelect={exit} />
              <Button label="Stay" onSelect={() => setLeaving(false)} />
            </div>
          </div>
        </Layer>
      </Show>
      <Toast />
    </>
  );
}

function goBack() {
  if (layers.length) return layers[layers.length - 1]();
  if (stack().length > 1) return back();
  if (signedIn() && !inSide() && focusSide()) return;
  if (signedIn() && stack()[0].page !== "home") return go("home");
  setLeaving(true);
}

document.addEventListener("keydown", (e) => {
  const key = keyOf(e);
  if (!key || (e.target as HTMLElement).tagName === "INPUT") return;
  if (handled(key, e)) return e.preventDefault();
  switch (key) {
    case "up":
    case "down":
    case "left":
    case "right":
      e.preventDefault();
      move(key, e.repeat);
      break;
    case "ok":
      // The button with the focus does the rest.
      if (!current()) {
        e.preventDefault();
        focusFirst();
      }
      break;
    case "back":
      e.preventDefault();
      goBack();
      break;
    case "toggle": music.toggle(); break;
    case "play": music.resume(); break;
    case "pause": music.pause(); break;
    case "stop": music.stop(); break;
    case "next": if (track()) music.next(); break;
    case "previous": if (track()) music.previous(); break;
  }
});

registerKeys();
render(() => <App />, document.getElementById("root")!);
