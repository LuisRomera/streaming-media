CREATE EXTENSION IF NOT EXISTS pg_trgm;
CREATE EXTENSION IF NOT EXISTS unaccent;

CREATE TABLE sessions (
    token_hash  bytea PRIMARY KEY,
    created_at  timestamptz NOT NULL DEFAULT now(),
    expires_at  timestamptz NOT NULL
);
CREATE INDEX sessions_expiry ON sessions (expires_at);

CREATE TABLE libraries (
    id            bigserial PRIMARY KEY,
    name          text NOT NULL,
    kind          text NOT NULL CHECK (kind IN ('movies','shows','documentaries','music','photos')),
    watch         boolean NOT NULL DEFAULT true,
    created_at    timestamptz NOT NULL DEFAULT now(),
    last_scan_at  timestamptz
);

CREATE TABLE library_folders (
    id          bigserial PRIMARY KEY,
    library_id  bigint NOT NULL REFERENCES libraries ON DELETE CASCADE,
    path        text NOT NULL,
    UNIQUE (library_id, path)
);

-- One row per physical media file per library. scan_status:
-- 'pending' = seen but processing not finished, 'ok', 'error'.
CREATE TABLE files (
    id           bigserial PRIMARY KEY,
    library_id   bigint NOT NULL REFERENCES libraries ON DELETE CASCADE,
    path         text NOT NULL,
    dir          text NOT NULL,
    name         text NOT NULL,
    kind         text NOT NULL CHECK (kind IN ('video','audio','photo')),
    size         bigint NOT NULL,
    mtime        timestamptz NOT NULL,
    scan_gen     bigint NOT NULL DEFAULT 0,
    scan_status  text NOT NULL DEFAULT 'pending',
    scan_error   text,
    container    text,
    duration_ms  bigint NOT NULL DEFAULT 0,
    streams      jsonb NOT NULL DEFAULT '[]',
    added_at     timestamptz NOT NULL DEFAULT now(),
    UNIQUE (library_id, path)
);
CREATE INDEX files_path_prefix ON files (path text_pattern_ops);
CREATE INDEX files_dir_prefix ON files (dir text_pattern_ops);
CREATE INDEX files_library_gen ON files (library_id, scan_gen);
CREATE INDEX files_path_trgm ON files USING gin (path gin_trgm_ops);

CREATE TABLE photos (
    file_id       bigint PRIMARY KEY REFERENCES files ON DELETE CASCADE,
    library_id    bigint NOT NULL REFERENCES libraries ON DELETE CASCADE,
    taken_at      timestamp NOT NULL,
    taken_day     date GENERATED ALWAYS AS (taken_at::date) STORED,
    is_video      boolean NOT NULL DEFAULT false,
    width         int NOT NULL DEFAULT 0,
    height        int NOT NULL DEFAULT 0,
    placeholder   text,
    camera_make   text,
    camera_model  text,
    lens          text,
    iso           int,
    aperture      real,
    exposure      text,
    focal_length  real,
    latitude      double precision,
    longitude     double precision,
    favorite      boolean NOT NULL DEFAULT false
);
CREATE INDEX photos_timeline ON photos (taken_at DESC, file_id DESC);
CREATE INDEX photos_day ON photos (taken_day DESC);
CREATE INDEX photos_library_timeline ON photos (library_id, taken_at DESC, file_id DESC);
CREATE INDEX photos_favorites ON photos (taken_at DESC, file_id DESC) WHERE favorite;

CREATE TABLE photo_albums (
    id          bigserial PRIMARY KEY,
    name        text NOT NULL,
    created_at  timestamptz NOT NULL DEFAULT now(),
    updated_at  timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE photo_album_items (
    album_id  bigint NOT NULL REFERENCES photo_albums ON DELETE CASCADE,
    file_id   bigint NOT NULL REFERENCES photos ON DELETE CASCADE,
    added_at  timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (album_id, file_id)
);
CREATE INDEX photo_album_items_file ON photo_album_items (file_id);

-- Movies, series and documentaries. year/rating are 0 when unknown so that keyset
-- pagination never has to deal with NULL ordering.
CREATE TABLE titles (
    id             bigserial PRIMARY KEY,
    library_id     bigint NOT NULL REFERENCES libraries ON DELETE CASCADE,
    category       text NOT NULL CHECK (category IN ('movies','shows','documentaries')),
    kind           text NOT NULL CHECK (kind IN ('movie','show')),
    match_key      text NOT NULL,
    parsed_title   text NOT NULL,
    parsed_year    int,
    title          text NOT NULL,
    sort_title     text NOT NULL,
    original_title text,
    year           int NOT NULL DEFAULT 0,
    overview       text,
    tagline        text,
    runtime        int,
    rating         real NOT NULL DEFAULT 0,
    certification  text,
    release_date   date,
    genres         text[] NOT NULL DEFAULT '{}',
    cast_members   jsonb NOT NULL DEFAULT '[]',
    poster         text,
    backdrop       text,
    tmdb_id        bigint,
    match_state    text NOT NULL DEFAULT 'pending'
                   CHECK (match_state IN ('pending','matched','unmatched')),
    locked         boolean NOT NULL DEFAULT false,
    added_at       timestamptz NOT NULL DEFAULT now(),
    search         tsvector,
    UNIQUE (library_id, kind, match_key)
);
CREATE INDEX titles_by_title  ON titles (category, sort_title, id);
CREATE INDEX titles_by_added  ON titles (category, added_at DESC, id DESC);
CREATE INDEX titles_by_year   ON titles (category, year DESC, id DESC);
CREATE INDEX titles_by_rating ON titles (category, rating DESC, id DESC);
CREATE INDEX titles_recent    ON titles (added_at DESC, id DESC);
CREATE INDEX titles_pending   ON titles (library_id) WHERE match_state = 'pending';
CREATE INDEX titles_genres    ON titles USING gin (genres);
CREATE INDEX titles_search    ON titles USING gin (search);
-- Typo-tolerant search uses the sort columns: they are lower case and accent-free.
CREATE INDEX titles_trgm      ON titles USING gin (sort_title gin_trgm_ops);

CREATE TABLE seasons (
    id        bigserial PRIMARY KEY,
    title_id  bigint NOT NULL REFERENCES titles ON DELETE CASCADE,
    number    int NOT NULL,
    name      text,
    overview  text,
    poster    text,
    UNIQUE (title_id, number)
);

CREATE TABLE episodes (
    id        bigserial PRIMARY KEY,
    title_id  bigint NOT NULL REFERENCES titles ON DELETE CASCADE,
    season    int NOT NULL,
    number    int NOT NULL,
    name      text,
    overview  text,
    still     text,
    air_date  date,
    runtime   int,
    rating    real,
    UNIQUE (title_id, season, number)
);

-- episode_id is NULL for movies. One file may hold several episodes, and one
-- movie/episode may have several files (different qualities).
CREATE TABLE title_files (
    id          bigserial PRIMARY KEY,
    file_id     bigint NOT NULL REFERENCES files ON DELETE CASCADE,
    title_id    bigint NOT NULL REFERENCES titles ON DELETE CASCADE,
    episode_id  bigint REFERENCES episodes ON DELETE CASCADE,
    quality     text
);
CREATE UNIQUE INDEX title_files_unique ON title_files (file_id, COALESCE(episode_id, 0));
CREATE INDEX title_files_title ON title_files (title_id, episode_id);
CREATE INDEX title_files_episode ON title_files (episode_id);

CREATE TABLE playback_progress (
    file_id      bigint PRIMARY KEY REFERENCES files ON DELETE CASCADE,
    position_ms  bigint NOT NULL DEFAULT 0,
    watched      boolean NOT NULL DEFAULT false,
    updated_at   timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX progress_continue ON playback_progress (updated_at DESC) WHERE NOT watched AND position_ms > 0;
CREATE INDEX progress_recent ON playback_progress (updated_at DESC);

CREATE TABLE artists (
    id           bigserial PRIMARY KEY,
    name         text NOT NULL,
    name_key     text NOT NULL UNIQUE,
    sort_name    text NOT NULL,
    mbid         text,
    bio          text,
    image        text,
    discography  jsonb NOT NULL DEFAULT '[]',
    enriched     boolean NOT NULL DEFAULT false,
    search       tsvector
);
CREATE INDEX artists_by_name ON artists (sort_name, id);
CREATE INDEX artists_search ON artists USING gin (search);
CREATE INDEX artists_trgm ON artists USING gin (sort_name gin_trgm_ops);
CREATE INDEX artists_pending ON artists (id) WHERE NOT enriched;

CREATE TABLE albums (
    id          bigserial PRIMARY KEY,
    artist_id   bigint NOT NULL REFERENCES artists ON DELETE CASCADE,
    match_key   text NOT NULL,
    title       text NOT NULL,
    sort_title  text NOT NULL,
    year        int NOT NULL DEFAULT 0,
    genre       text,
    mbid        text,
    cover       text,
    enriched    boolean NOT NULL DEFAULT false,
    locked      boolean NOT NULL DEFAULT false,
    added_at    timestamptz NOT NULL DEFAULT now(),
    search      tsvector,
    UNIQUE (artist_id, match_key)
);
CREATE INDEX albums_by_title ON albums (sort_title, id);
CREATE INDEX albums_by_added ON albums (added_at DESC, id DESC);
CREATE INDEX albums_search ON albums USING gin (search);
CREATE INDEX albums_trgm ON albums USING gin (sort_title gin_trgm_ops);
CREATE INDEX albums_pending ON albums (id) WHERE NOT enriched;

CREATE TABLE tracks (
    file_id     bigint PRIMARY KEY REFERENCES files ON DELETE CASCADE,
    album_id    bigint NOT NULL REFERENCES albums ON DELETE CASCADE,
    artist_id   bigint NOT NULL REFERENCES artists ON DELETE CASCADE,
    title       text NOT NULL,
    sort_title  text NOT NULL,
    track_no    int NOT NULL DEFAULT 0,
    disc_no     int NOT NULL DEFAULT 1,
    year        int NOT NULL DEFAULT 0,
    genre       text,
    search      tsvector
);
CREATE INDEX tracks_album ON tracks (album_id, disc_no, track_no);
CREATE INDEX tracks_artist ON tracks (artist_id);
CREATE INDEX tracks_by_title ON tracks (sort_title, file_id);
CREATE INDEX tracks_genre ON tracks (genre, sort_title, file_id);
CREATE INDEX tracks_search ON tracks USING gin (search);
CREATE INDEX tracks_trgm ON tracks USING gin (sort_title gin_trgm_ops);

CREATE TABLE playlists (
    id          bigserial PRIMARY KEY,
    name        text NOT NULL,
    created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE playlist_items (
    id           bigserial PRIMARY KEY,
    playlist_id  bigint NOT NULL REFERENCES playlists ON DELETE CASCADE,
    file_id      bigint NOT NULL REFERENCES tracks ON DELETE CASCADE,
    position     int NOT NULL
);
CREATE INDEX playlist_items_order ON playlist_items (playlist_id, position, id);
CREATE INDEX playlist_items_file ON playlist_items (file_id);

CREATE TABLE uploads (
    id          uuid PRIMARY KEY,
    temp_path   text NOT NULL,
    final_path  text NOT NULL,
    size        bigint NOT NULL,
    overwrite   boolean NOT NULL DEFAULT false,
    created_at  timestamptz NOT NULL DEFAULT now()
);

-- Full-text search triggers -------------------------------------------------
CREATE FUNCTION titles_search_update() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    NEW.search :=
        setweight(to_tsvector('simple', unaccent(NEW.title || ' ' || COALESCE(NEW.original_title, ''))), 'A') ||
        setweight(to_tsvector('simple', unaccent(array_to_string(NEW.genres, ' '))), 'C') ||
        setweight(to_tsvector('simple', unaccent(COALESCE(
            (SELECT string_agg(c->>'name', ' ') FROM jsonb_array_elements(NEW.cast_members) c), ''))), 'B') ||
        setweight(to_tsvector('simple', unaccent(COALESCE(NEW.overview, ''))), 'D');
    RETURN NEW;
END $$;
CREATE TRIGGER titles_search_trg BEFORE INSERT OR UPDATE OF title, original_title, genres, cast_members, overview
    ON titles FOR EACH ROW EXECUTE FUNCTION titles_search_update();

CREATE FUNCTION artists_search_update() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    NEW.search := to_tsvector('simple', unaccent(NEW.name));
    RETURN NEW;
END $$;
CREATE TRIGGER artists_search_trg BEFORE INSERT OR UPDATE OF name
    ON artists FOR EACH ROW EXECUTE FUNCTION artists_search_update();

CREATE FUNCTION title_genre_search_update() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    NEW.search := setweight(to_tsvector('simple', unaccent(NEW.title)), 'A') ||
                  setweight(to_tsvector('simple', unaccent(COALESCE(NEW.genre, ''))), 'C');
    RETURN NEW;
END $$;
CREATE TRIGGER albums_search_trg BEFORE INSERT OR UPDATE OF title, genre
    ON albums FOR EACH ROW EXECUTE FUNCTION title_genre_search_update();
CREATE TRIGGER tracks_search_trg BEFORE INSERT OR UPDATE OF title, genre
    ON tracks FOR EACH ROW EXECUTE FUNCTION title_genre_search_update();
