import { createEffect, createSignal, For, on, Show, type JSX } from "solid-js";
import type { Album, Artist, Mix, MusicHistory, Page, Playlist, Radio, Track } from "../../../frontend/src/lib/types";
import { clock, count, runtime } from "../../../frontend/src/lib/format";
import { asTrack } from "../../../frontend/src/lib/radio";
import { api, artwork } from "../api";
import { useKeys } from "../keys";
import { length, music, player, time, track } from "../music";
import { open } from "../screens";
import { AlbumTile, ArtistTile, attempt, Button, Empty, Failure, Grid, load, pages, Picture, Ready, settle, Shelf, Spinner, Tile, trackDetail } from "../ui";
import type { IconName } from "../icons";

// Favorites are the same in every screen.
const [favorites, setFavorites] = createSignal(new Set<number>());
export const loadFavorites = () => void api.get<number[]>("/music/favorites").then((ids) => setFavorites(new Set(ids))).catch(() => undefined);
const toggleFavorite = async (id: number) => {
  const favorite = !favorites().has(id);
  if (await attempt(() => api.post("/music/favorites", { tracks: [id], favorite }), favorite ? "Added to Favorites" : "Removed from Favorites")) loadFavorites();
};

const listen = (tracks: Track[], index = 0, shuffled = false) => {
  music.play(tracks, index, shuffled);
  open({ page: "playing" });
};

export function Music() {
  const history = load(() => api.get<MusicHistory>("/music/history"), true);
  const mixes = load(() => api.get<Mix[]>("/music/mixes"), true);
  const playlists = load(() => api.get<Playlist[]>("/music/playlists"), true);
  const albums = load(() => api.get<Page<Album>>("/music/albums", { sort: "added", limit: 30 }), true);
  return (
    <>
      <header class="top">
        <h1>Music</h1>
        <div class="buttons" data-group>
          <Button label="Albums" icon="album" first onSelect={() => open({ page: "albums" })} />
          <Button label="Artists" icon="person" onSelect={() => open({ page: "artists" })} />
          <Button label="Songs" icon="music" onSelect={() => open({ page: "songs" })} />
          <Button label="Radio" icon="radio" onSelect={() => open({ page: "radio" })} />
        </div>
      </header>
      <Ready of={albums}>
        {(a) => (
          <Show when={a().items.length} fallback={<Empty title="No music yet">Add your music folder in the web page of the server.</Empty>}>
            <Shelf title="For you" items={mixes.data()}>
              {(m) => <Tile shape="square" icon="music" image={m.cover && artwork(m.cover)} title={m.name} detail={count(m.tracks, "track")} onSelect={() => open({ page: "mix", id: m.id })} />}
            </Shelf>
            <Shelf title="Playlists" items={playlists.data()}>
              {(l) => <Tile shape="square" icon={l.favorites ? "heart" : "music"} image={l.cover && artwork(l.cover)} title={l.name} detail={count(l.tracks, "track")} onSelect={() => open({ page: "playlist", id: l.id })} />}
            </Shelf>
            <Shelf title="Albums you play" items={history.data()?.albums}>{(x) => <AlbumTile item={x} />}</Shelf>
            <Shelf title="Recently added" items={a().items}>{(x) => <AlbumTile item={x} />}</Shelf>
          </Show>
        )}
      </Ready>
    </>
  );
}

function Listing<T>(p: { title: string; list: ReturnType<typeof pages<T>>; columns: number; height: number; children: (item: T, i: number) => JSX.Element; actions?: JSX.Element }) {
  createEffect(on(p.list.ready, (r) => r && requestAnimationFrame(settle)));
  return (
    <>
      <header class="top">
        <h1>{p.title}<Show when={p.list.total()}><small>{p.list.total()!.toLocaleString()}</small></Show></h1>
        {p.actions}
      </header>
      <Show when={p.list.ready()} fallback={<Show when={p.list.error()} fallback={<Spinner />}><Failure error={p.list.error()} retry={p.list.reload} /></Show>}>
        <Show when={p.list.items().length} fallback={<Empty title="Nothing here yet" />}>
          <Grid groups={[["", p.list.items().length]]} columns={p.columns} height={p.height} onRange={(_, to) => to > p.list.items().length - 40 && p.list.more()}>
            {(i) => p.children(p.list.items()[i], i)}
          </Grid>
        </Show>
      </Show>
    </>
  );
}
export const Albums = () => (
  <Listing title="Albums" columns={7} height={330} list={pages<Album>((cursor) => api.get("/music/albums", { sort: "title", limit: 100, cursor }))}>
    {(a) => <AlbumTile item={a} />}
  </Listing>
);
export const Artists = () => (
  <Listing title="Artists" columns={7} height={300} list={pages<Artist>((cursor) => api.get("/music/artists", { limit: 100, cursor }))}>
    {(a) => <ArtistTile item={a} />}
  </Listing>
);
export function Songs() {
  const list = pages<Track>((cursor) => api.get("/music/tracks", { limit: 200, cursor }));
  return (
    <Listing title="Songs" columns={1} height={92} list={list} actions={<div class="buttons" data-group><Button label="Shuffle" icon="shuffle" first onSelect={() => listen(list.items(), 0, true)} /></div>}>
      {(t, i) => <Row track={t} index={i} cover onSelect={() => listen(list.items(), i)} />}
    </Listing>
  );
}

const Row = (p: { track: Track; index: number; cover?: boolean; onSelect: () => void }) => (
  <button type="button" data-f class="song" classList={{ current: track()?.id === p.track.id }} onClick={() => p.onSelect()}>
    <Show when={p.cover} fallback={<span class="number">{p.track.track_no || p.index + 1}</span>}>
      <Picture src={p.track.cover && artwork(p.track.cover)} icon="music" />
    </Show>
    <span class="name">{p.track.title}</span>
    <span class="detail">{p.cover ? trackDetail(p.track) : p.track.artist}</span>
    <Show when={favorites().has(p.track.id)}><span class="loved">♥</span></Show>
    <span class="time">{clock(p.track.duration_ms / 1000)}</span>
  </button>
);

/** An album, a playlist or a mix. */
function List(p: { image: string | null; icon: IconName; title: string; detail: string; tracks: Track[]; cover?: boolean; actions?: JSX.Element }) {
  const total = () => p.tracks.reduce((n, t) => n + t.duration_ms, 0) / 1000;
  return (
    <>
      <section class="hero list" data-anchor>
        <Picture src={p.image && artwork(p.image)} icon={p.icon} />
        <div>
          <h1 classList={{ long: p.title.length > 30 }}>{p.title}</h1>
          <p class="facts"><span>{p.detail}</span><span>{count(p.tracks.length, "track")}</span><Show when={total() > 0}><span>{runtime(total())}</span></Show></p>
          <div class="buttons" data-group>
            <Show when={p.tracks.length}>
              <Button label="Play" icon="play" main first onSelect={() => listen(p.tracks)} />
              <Button label="Shuffle" icon="shuffle" onSelect={() => listen(p.tracks, 0, true)} />
            </Show>
            {p.actions}
          </div>
        </div>
      </section>
      <Show when={p.tracks.length} fallback={<Empty title="Nothing here yet" />}>
        <Grid groups={[["", p.tracks.length]]} columns={1} height={92}>
          {(i) => <Show when={p.tracks[i]}><Row track={p.tracks[i]} index={i} cover={p.cover} onSelect={() => listen(p.tracks, i)} /></Show>}
        </Grid>
      </Show>
    </>
  );
}
export function AlbumPage(p: { id: number }) {
  const album = load(() => api.get<Album & { tracks: Track[] }>(`/music/albums/${p.id}`));
  return (
    <Ready of={album}>
      {(a) => (
        <List
          image={a().cover}
          icon="album"
          title={a().title}
          detail={[a().artist, a().year > 0 && a().year, a().genre].filter(Boolean).join(" · ")}
          tracks={a().tracks}
          actions={<Button label="Artist" icon="person" onSelect={() => open({ page: "artist", id: a().artist_id })} />}
        />
      )}
    </Ready>
  );
}
export function PlaylistPage(p: { id: number }) {
  const list = load(() => api.get<{ name: string; tracks: Track[] }>(`/music/playlists/${p.id}`), true);
  return <Ready of={list}>{(l) => <List image={l().tracks.find((t) => t.cover)?.cover ?? null} icon="music" title={l().name} detail="Playlist" tracks={l().tracks} cover />}</Ready>;
}
export function MixPage(p: { id: string }) {
  const list = load(() => api.get<{ name: string; tracks: Track[] }>(`/music/mixes/${p.id}`));
  return <Ready of={list}>{(l) => <List image={l().tracks.find((t) => t.cover)?.cover ?? null} icon="music" title={l().name} detail="For you" tracks={l().tracks} cover />}</Ready>;
}
export function ArtistPage(p: { id: number }) {
  const artist = load(() => api.get<{ name: string; bio: string | null; image: string | null; albums: Album[]; tracks: Track[] }>(`/music/artists/${p.id}`));
  return (
    <Ready of={artist}>
      {(a) => (
        <>
          <section class="hero list" data-anchor>
            <Picture src={a().image && artwork(a().image!)} icon="person" class="round" />
            <div>
              <h1>{a().name}</h1>
              <p class="overview">{a().bio}</p>
              <div class="buttons" data-group>
                <Show when={a().tracks.length}>
                  <Button label="Play" icon="play" main first onSelect={() => listen(a().tracks)} />
                  <Button label="Shuffle" icon="shuffle" onSelect={() => listen(a().tracks, 0, true)} />
                </Show>
              </div>
            </div>
          </section>
          <Shelf title="Albums" items={a().albums}>{(x) => <AlbumTile item={x} />}</Shelf>
          <Show when={a().tracks.length}>
            <h2 class="heading">Songs</h2>
            <Grid groups={[["", a().tracks.length]]} columns={1} height={92}>{(i) => <Row track={a().tracks[i]} index={i} cover onSelect={() => listen(a().tracks, i)} />}</Grid>
          </Show>
        </>
      )}
    </Ready>
  );
}

export function RadioPage() {
  const list = load(() => api.get<Radio[]>("/music/radios"));
  return (
    <>
      <header class="top"><h1>Radio</h1></header>
      <Ready of={list}>
        {(all) => (
          <Show when={all().length} fallback={<Empty title="No stations">Add them in the web page of the server, under Music.</Empty>}>
            <Grid groups={[["", all().length]]} columns={7} height={330}>
              {(i) => <Tile shape="square" image={all()[i].image && artwork(all()[i].image!)} sign={all()[i].name} title={all()[i].name} detail={all()[i].genre} onSelect={() => listen(all().map(asTrack), i)} />}
            </Grid>
          </Show>
        )}
      </Ready>
    </>
  );
}

export function Playing() {
  useKeys((key) => {
    if (key === "forward" || key === "rewind") return music.seek(time() + (key === "forward" ? 10 : -10)), true;
    return false;
  });
  const live = () => !!track()?.stream;
  return (
    <Show when={track()} fallback={<Empty title="Nothing is playing" />}>
      {(t) => (
        <div class="playing">
          <Show when={t().cover}><img class="glow" src={artwork(t().cover!)} alt="" /></Show>
          <Picture src={t().cover && artwork(t().cover!)} name={live() ? t().title : undefined} icon="music" />
          <div class="what">
            <h1 classList={{ long: t().title.length > 26 }}>{t().title}</h1>
            <p>{live() ? t().artist : trackDetail(t())}</p>
            <Show when={!live()} fallback={<p class="live">Live</p>}>
              <div class="timeline">
                <span>{clock(time())}</span>
                <span class="line"><i style={{ width: `${length() ? Math.min((time() / length()) * 100, 100) : 0}%` }} /></span>
                <span>{clock(length())}</span>
              </div>
            </Show>
            <div class="buttons" data-group>
              <Button label="Previous" icon="previous" only onSelect={() => music.previous()} />
              <Button label={player.playing ? "Pause" : "Play"} icon={player.playing ? "pause" : "play"} only main first onSelect={() => music.toggle()} />
              <Button label="Next" icon="next" only onSelect={() => music.next()} />
              <Show when={!live()}>
                <Button label="Shuffle" icon="shuffle" only active={player.shuffled} onSelect={() => music.toggleShuffle()} />
                <Button label={player.repeat === "one" ? "Repeat this song" : "Repeat"} icon="repeat" only={player.repeat !== "one"} active={player.repeat !== "off"} onSelect={() => music.cycleRepeat()} />
                <Button label="Favorite" icon="heart" only filled={favorites().has(t().id)} active={favorites().has(t().id)} onSelect={() => void toggleFavorite(t().id)} />
              </Show>
            </div>
            <div class="queue" data-group data-row-down>
              <For each={player.queue.slice(player.index + 1, player.index + 5)}>
                {(next, i) => (
                  <button type="button" data-f class="song" onClick={() => music.jump(player.index + 1 + i())}>
                    <span class="name">{next.title}</span>
                    <span class="detail">{next.artist}</span>
                  </button>
                )}
              </For>
            </div>
          </div>
        </div>
      )}
    </Show>
  );
}
