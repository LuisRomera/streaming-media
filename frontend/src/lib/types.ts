export type Category = "movies" | "shows" | "documentaries";
export type LibraryKind = Category | "music" | "photos";

export interface Job {
  library_id: number;
  phase: string;
  status: "running" | "done" | "error" | "cancelled";
  done: number;
  total: number;
  errors: number;
  current: string;
  message: string | null;
}

export interface Library {
  id: number;
  name: string;
  kind: LibraryKind;
  watch: boolean;
  last_scan_at: string | null;
  folders: string[];
  files: number;
  bytes: number;
  errors: number;
  job: Job | null;
}

export interface TmdbSettings {
  configured: boolean;
  /** Saved from the web page rather than set in the server's environment. */
  saved: boolean;
  hint: string | null;
  language: string;
}

export interface SubtitleSettings {
  configured: boolean;
  saved: boolean;
  hint: string | null;
  /** Account used for a larger daily quota. */
  username: string | null;
  languages: string[];
  auto: boolean;
}

export interface ServerSettings {
  tmdb: TmdbSettings;
  /** Missing in older servers. */
  subtitles?: SubtitleSettings;
}

export interface SystemInfo {
  version: string;
  /** Where it can be reached away from home, such as its address in Tailscale. */
  remote_url: string | null;
  tmdb: boolean;
  music_metadata: boolean;
  ffmpeg: boolean;
  auth_enabled: boolean;
  watch_errors: string[];
  counts: Record<"movies" | "shows" | "documentaries" | "tracks" | "photos" | "bytes", number>;
}

export interface Card {
  id: number;
  kind: "movie" | "show";
  category: Category;
  title: string;
  year: number;
  rating: number;
  poster: string | null;
  match_state: string;
  total: number;
  watched: number;
  thumb_file: number | null;
}

export interface Page<T> {
  items: T[];
  next: string | null;
  total?: number | null;
}

export interface Playable {
  file_id: number;
  position_ms: number;
  duration_ms: number;
  title_id: number;
  title: string;
  kind: "movie" | "show";
  poster: string | null;
  backdrop: string | null;
  season: number | null;
  number: number | null;
  episode: string | null;
  still: string | null;
}

export interface MediaStream {
  index: number;
  kind: string;
  codec: string;
  width: number | null;
  height: number | null;
  hdr: boolean;
  channels: number | null;
  language: string | null;
  title: string | null;
  default: boolean;
}

export interface TitleFile {
  id: number;
  path: string;
  size: number;
  duration_ms: number;
  streams: MediaStream[];
  error: string | null;
  episode_id: number | null;
  quality: string | null;
  position_ms: number;
  watched: boolean;
}

export interface Episode {
  id: number;
  season: number;
  number: number;
  name: string | null;
  overview: string | null;
  still: string | null;
  air_date: string | null;
  runtime: number | null;
  rating: number | null;
}

export interface Title {
  id: number;
  category: Category;
  kind: "movie" | "show";
  parsed_title: string;
  parsed_year: number | null;
  title: string;
  original_title: string | null;
  year: number;
  overview: string | null;
  tagline: string | null;
  runtime: number | null;
  rating: number;
  certification: string | null;
  release_date: string | null;
  genres: string[];
  cast: { name: string; role: string | null; photo: string | null }[];
  poster: string | null;
  backdrop: string | null;
  tmdb_id: number | null;
  match_state: string;
  locked: boolean;
  watchlist: boolean;
  seasons: { number: number; name: string | null; overview: string | null; poster: string | null }[];
  episodes: Episode[];
  files: TitleFile[];
}

export interface SubtitleTrack {
  track: string;
  stream?: number;
  language?: string | null;
  title: string | null;
  codec?: string;
  burn: boolean;
  forced: boolean;
  default: boolean;
  /** Comes from OpenSubtitles, so it can be removed. */
  downloaded?: boolean;
  hearing_impaired?: boolean;
}

/** Subtitles offered by OpenSubtitles. */
export interface FoundSubtitle {
  id: number;
  language: string;
  release: string;
  downloads: number;
  hearing_impaired: boolean;
  trusted: boolean;
  /** Made for exactly this file. */
  exact: boolean;
  automatic: boolean;
}

export interface Playback {
  id: number;
  /** Clockwise turn to show the video with. */
  rotation: number;
  name: string;
  size: number;
  duration_ms: number;
  title: {
    id: number;
    title: string;
    kind: string;
    year: number;
    poster: string | null;
    season: number | null;
    number: number | null;
    episode: string | null;
  } | null;
  mime: string;
  video: MediaStream | null;
  audio: MediaStream[];
  subtitles: SubtitleTrack[];
  /** `auto`: this video has none in the user's languages and they haven't been looked for yet. */
  subtitle_search?: { available: boolean; languages: string[]; auto: boolean };
  intro?: { start_ms: number; end_ms: number } | null;
  position_ms: number;
  watched: boolean;
  previous: number | null;
  next: number | null;
}

export interface Artist {
  id: number;
  name: string;
  image: string | null;
  cover: string | null;
  albums: number;
}

export interface Album {
  id: number;
  title: string;
  year: number;
  genre: string | null;
  cover: string | null;
  artist_id: number;
  artist: string;
}

export interface Track {
  id: number;
  title: string;
  track_no: number;
  disc_no: number;
  year: number;
  genre: string | null;
  artist_id: number;
  artist: string;
  album_id: number;
  album: string;
  cover: string | null;
  duration_ms: number;
  ext: string | null;
  /** Address of a radio station, which is played live and isn't a file of the library. */
  stream?: string;
}

export interface Radio {
  id: number;
  name: string;
  url: string;
  genre: string | null;
  /** Picture in the server. Without one, a sign with the name is drawn. */
  image: string | null;
}

export interface Playlist {
  id: number;
  name: string;
  /** The one that hearts add to. */
  favorites: boolean;
  tracks: number;
  duration_ms: number;
  cover: string | null;
}

export interface MusicHistory {
  recent: Track[];
  top: Track[];
  albums: Album[];
}

/** Playlist that fills itself. */
export interface Mix {
  id: string;
  name: string;
  tracks: number;
  cover: string | null;
}

export interface TrashItem {
  id: string;
  path: string;
  name: string;
  dir: string;
  is_dir: boolean;
  size: number;
  files: number;
  deleted_at: string;
  expires_at: string;
  kind: string;
}

export interface Trash {
  items: TrashItem[];
  size: number;
  days: number;
}

/** Compact timeline item, see `ITEM` in the backend. */
export interface Photo {
  id: number;
  /** Capture date; null for undated photos. */
  t: string | null;
  w: number;
  h: number;
  p: string | null;
  v: boolean;
  d: number;
  f: boolean;
  /** Clockwise turn; `w` and `h` already include it. */
  r: number;
  /** Clip of a Live Photo. */
  l?: number | null;
}

export interface PhotoFilter {
  album?: number;
  favorite?: boolean;
  dir?: string;
  recursive?: boolean;
  video?: boolean;
  undated?: boolean;
  /** Photos of this day, as 2026-12-25, in earlier years. */
  memories?: string;
  /** South, west, north and east. */
  area?: string;
}

export interface Memory {
  year: number;
  count: number;
  items: Photo[];
}

export interface PhotoMap {
  /** Photos with a location, also outside of the visible area. */
  total: number;
  area: string | null;
  groups: { count: number; latitude: number; longitude: number; area: string; cover: number; rotation: number }[];
}

export interface DuplicateGroup {
  size: number;
  /** The first one is the suggestion to keep. */
  files: {
    id: number;
    name: string;
    path: string;
    dir: string;
    rotation: number;
    is_video: boolean;
    favorite: boolean;
    albums: number;
    taken_at: string | null;
  }[];
}

export interface Duplicates {
  groups: DuplicateGroup[];
  total: number;
  copies: number;
  bytes: number;
  running: { done: number; total: number } | null;
}

export interface VideoCopy {
  id: number;
  name: string;
  path: string;
  size: number;
  duration_ms: number;
  height: number;
  codec: string | null;
  quality: string | null;
  error: string | null;
  watched: boolean;
  title_id: number;
  title: string;
  year: number;
  poster: string | null;
  season: number | null;
  /** Several are separated by hyphens. */
  episode: string | null;
  episode_name: string | null;
}
export interface VideoGroup {
  identical: boolean;
  /** The first one is the suggestion to keep. */
  files: VideoCopy[];
}
export interface VideoDuplicates {
  groups: VideoGroup[];
  total: number;
  copies: number;
  bytes: number;
}

export interface UnknownTitle {
  id: number;
  title: string;
  year: number;
  parsed_title: string;
  parsed_year: number | null;
  files: number;
  file: number | null;
  path: string | null;
}
export interface UnrecognizedVideos {
  /** Whether there is a key to look them up. */
  searchable: boolean;
  /** Still to be looked up. */
  pending: number;
  titles: UnknownTitle[];
  total: number;
  episodes: { id: number; title_id: number; show: string; season: number; number: number; name: string | null; path: string; file: number }[];
  episodes_total: number;
  unreadable: { id: number; name: string; path: string; error: string; title_id: number }[];
}

export interface Share {
  id: number;
  token: string;
  album_id: number;
  created_at: string;
  expires_at: string;
}

export interface UndatedPhotos {
  hidden: boolean;
  total: number;
  rules: { from: string; to: string; photos: number }[];
}

export interface PhotoAlbum {
  id: number;
  name: string;
  count: number;
  start: string | null;
  finish: string | null;
  cover: number | null;
}

export interface Folder {
  path: string;
  name: string;
  count: number;
  cover: number | null;
}

export interface FsEntry {
  name: string;
  path: string;
  is_dir: boolean;
  is_symlink: boolean;
  size: number;
  modified: number | null;
  kind: string;
}

export interface Featured {
  id: number;
  kind: "movie" | "show";
  title: string;
  year: number;
  rating: number;
  runtime: number | null;
  genres: string[];
  overview: string;
  poster: string | null;
  backdrop: string;
  total: number;
  file_id: number | null;
}

export interface Home {
  featured: Featured[];
  continue: Playable[];
  next_up: Playable[];
  movies: Card[];
  shows: Card[];
  documentaries: Card[];
  albums: Album[];
  photos: Photo[];
  watchlist: Card[];
}
