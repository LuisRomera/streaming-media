-- SQLite. Conventions:
-- * Ids are never used again (AUTOINCREMENT): thumbnails and the copies kept by the apps are named after them.
-- * `datetime` is text in UTC, as 2026-01-31T20:15:00.123+00:00, and `timestamp` is a local date
--   without zone, as 2026-01-31T20:15:00. Both sort as text. `date` is 2026-01-31.
-- * Lists and objects are JSON, in `text` columns.
-- * `boolean` columns hold 0 or 1. The API tells them apart by this name, so don't declare them as integer.

CREATE TABLE sessions (
    token_hash  blob PRIMARY KEY,
    created_at  datetime NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%f+00:00','now')),
    expires_at  datetime NOT NULL
) WITHOUT ROWID;
CREATE INDEX sessions_expiry ON sessions (expires_at);

-- Settings changed from the web page. They win over the environment variables.
CREATE TABLE settings (
    key    text PRIMARY KEY,
    value  text NOT NULL
) WITHOUT ROWID;

CREATE TABLE libraries (
    id            integer PRIMARY KEY AUTOINCREMENT,
    name          text NOT NULL,
    kind          text NOT NULL CHECK (kind IN ('movies','shows','documentaries','music','photos')),
    watch         boolean NOT NULL DEFAULT true,
    created_at    datetime NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%f+00:00','now')),
    last_scan_at  datetime
);

CREATE TABLE library_folders (
    id          integer PRIMARY KEY AUTOINCREMENT,
    library_id  integer NOT NULL REFERENCES libraries ON DELETE CASCADE,
    path        text NOT NULL,
    UNIQUE (library_id, path)
);

-- One row per physical media file per library. scan_status:
-- 'pending' = seen but processing not finished, 'ok', 'error'.
CREATE TABLE files (
    id            integer PRIMARY KEY AUTOINCREMENT,
    library_id    integer NOT NULL REFERENCES libraries ON DELETE CASCADE,
    path          text NOT NULL,
    dir           text NOT NULL,
    name          text NOT NULL,
    kind          text NOT NULL CHECK (kind IN ('video','audio','photo')),
    size          integer NOT NULL,
    mtime         datetime NOT NULL,
    scan_gen      integer NOT NULL DEFAULT 0,
    scan_status   text NOT NULL DEFAULT 'pending',
    scan_error    text,
    container     text,
    duration_ms   integer NOT NULL DEFAULT 0,
    streams       text NOT NULL DEFAULT '[]',
    added_at      datetime NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%f+00:00','now')),
    -- Clockwise turn chosen by the user, on top of the orientation stored in the file, which isn't
    -- modified. Thumbnails and photos.width/height already include it.
    rotation      integer NOT NULL DEFAULT 0 CHECK (rotation IN (0, 90, 180, 270)),
    -- SHA-256 of the file, only worked out for photos that may be repeated.
    content_hash  blob,
    -- Last time subtitles were looked up by themselves, to not repeat it whenever the video is opened.
    subtitles_at  datetime,
    -- The opening that repeats in the episodes of a season, in milliseconds. intro_at is when it was
    -- looked for; it has no start or end if there wasn't any.
    intro_at      datetime,
    intro_start   integer,
    intro_end     integer,
    UNIQUE (library_id, path)
);
CREATE INDEX files_path ON files (path);
CREATE INDEX files_dir ON files (dir);
CREATE INDEX files_library_gen ON files (library_id, scan_gen);
CREATE INDEX files_library_size ON files (library_id, scan_status, size);
CREATE INDEX files_size ON files (size);
CREATE INDEX files_rotated ON files (id, rotation) WHERE rotation <> 0;
CREATE INDEX files_content_hash ON files (content_hash) WHERE content_hash IS NOT NULL;
-- What was worked out from the content is no longer true when the file changes.
CREATE TRIGGER files_changed AFTER UPDATE OF size, mtime ON files
WHEN OLD.size <> NEW.size OR OLD.mtime <> NEW.mtime BEGIN
    UPDATE files SET content_hash = NULL, subtitles_at = NULL, intro_at = NULL, intro_start = NULL, intro_end = NULL
    WHERE id = NEW.id;
END;

CREATE TABLE photos (
    file_id       integer PRIMARY KEY REFERENCES files ON DELETE CASCADE,
    library_id    integer NOT NULL REFERENCES libraries ON DELETE CASCADE,
    taken_at      timestamp NOT NULL,
    -- Date set by the user. It wins over the file's date and the rules, and survives rescans.
    corrected_at  timestamp,
    -- Filled in by the triggers below.
    sort_at       timestamp NOT NULL DEFAULT '0001-01-01T00:00:00',
    sort_day      date GENERATED ALWAYS AS (substr(sort_at, 1, 10)) VIRTUAL,
    is_video      boolean NOT NULL DEFAULT false,
    width         integer NOT NULL DEFAULT 0,
    height        integer NOT NULL DEFAULT 0,
    placeholder   text,
    camera_make   text,
    camera_model  text,
    lens          text,
    iso           integer,
    aperture      real,
    exposure      text,
    focal_length  real,
    latitude      real,
    longitude     real,
    favorite      boolean NOT NULL DEFAULT false,
    -- On the clip of a Live Photo, the photo it belongs to. Such clips aren't shown by themselves.
    still_id      integer REFERENCES photos ON DELETE SET NULL
);
CREATE INDEX photos_timeline ON photos (sort_at DESC, file_id DESC, is_video) WHERE still_id IS NULL;
CREATE INDEX photos_day ON photos (sort_day DESC, sort_at) WHERE still_id IS NULL;
CREATE INDEX photos_library ON photos (library_id, sort_at DESC, file_id DESC);
CREATE INDEX photos_favorites ON photos (sort_at DESC, file_id DESC) WHERE favorite;
CREATE INDEX photos_taken ON photos (taken_at);
CREATE INDEX photos_still ON photos (still_id) WHERE still_id IS NOT NULL;
-- "On this day" and the map.
CREATE INDEX photos_month_day ON photos (substr(sort_day, 6), sort_at) WHERE still_id IS NULL;
CREATE INDEX photos_place ON photos (latitude, longitude, sort_at)
    WHERE latitude IS NOT NULL AND longitude IS NOT NULL AND still_id IS NULL;

-- Dates that don't say when a photo was taken (a bulk copy, a camera that lost its clock).
-- Photos dated in one of these ranges are treated as undated; taken_at keeps the original.
CREATE TABLE photo_undated_rules (
    id        integer PRIMARY KEY AUTOINCREMENT,
    from_day  date NOT NULL,
    to_day    date NOT NULL,
    CHECK (from_day <= to_day),
    UNIQUE (from_day, to_day)
);
CREATE TABLE photo_settings (
    id              integer PRIMARY KEY DEFAULT 1 CHECK (id = 1),
    -- Whether undated photos are left out of the timeline instead of closing it.
    undated_hidden  boolean NOT NULL DEFAULT false
);
INSERT INTO photo_settings DEFAULT VALUES;

-- Undated photos sort as day 0001-01-01, after everything else, keeping their time.
CREATE TRIGGER photos_sort_insert AFTER INSERT ON photos BEGIN
    UPDATE photos SET sort_at = CASE
        WHEN corrected_at IS NOT NULL THEN corrected_at
        WHEN EXISTS (SELECT 1 FROM photo_undated_rules WHERE substr(NEW.taken_at, 1, 10) BETWEEN from_day AND to_day)
            THEN '0001-01-01' || substr(taken_at, 11)
        ELSE taken_at END WHERE file_id = NEW.file_id;
END;
CREATE TRIGGER photos_sort_update AFTER UPDATE OF taken_at, corrected_at ON photos BEGIN
    UPDATE photos SET sort_at = CASE
        WHEN corrected_at IS NOT NULL THEN corrected_at
        WHEN EXISTS (SELECT 1 FROM photo_undated_rules WHERE substr(NEW.taken_at, 1, 10) BETWEEN from_day AND to_day)
            THEN '0001-01-01' || substr(taken_at, 11)
        ELSE taken_at END WHERE file_id = NEW.file_id;
END;

CREATE TABLE photo_albums (
    id          integer PRIMARY KEY AUTOINCREMENT,
    name        text NOT NULL,
    created_at  datetime NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%f+00:00','now')),
    updated_at  datetime NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%f+00:00','now'))
);
CREATE TABLE photo_album_items (
    album_id  integer NOT NULL REFERENCES photo_albums ON DELETE CASCADE,
    file_id   integer NOT NULL REFERENCES photos ON DELETE CASCADE,
    added_at  datetime NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%f+00:00','now')),
    PRIMARY KEY (album_id, file_id)
) WITHOUT ROWID;
CREATE INDEX photo_album_items_file ON photo_album_items (file_id);

-- Links that show one album to people without an account.
CREATE TABLE shares (
    id          integer PRIMARY KEY AUTOINCREMENT,
    token       text NOT NULL UNIQUE,
    album_id    integer NOT NULL REFERENCES photo_albums ON DELETE CASCADE,
    created_at  datetime NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%f+00:00','now')),
    expires_at  datetime NOT NULL
);
CREATE INDEX shares_album ON shares (album_id);

-- Movies, series and documentaries. year/rating are 0 when unknown so that keyset
-- pagination never has to deal with NULL ordering.
CREATE TABLE titles (
    id              integer PRIMARY KEY AUTOINCREMENT,
    library_id      integer NOT NULL REFERENCES libraries ON DELETE CASCADE,
    category        text NOT NULL CHECK (category IN ('movies','shows','documentaries')),
    kind            text NOT NULL CHECK (kind IN ('movie','show')),
    match_key       text NOT NULL,
    parsed_title    text NOT NULL,
    parsed_year     integer,
    title           text NOT NULL,
    sort_title      text NOT NULL,
    original_title  text,
    year            integer NOT NULL DEFAULT 0,
    overview        text,
    tagline         text,
    runtime         integer,
    rating          real NOT NULL DEFAULT 0,
    certification   text,
    release_date    date,
    genres          text NOT NULL DEFAULT '[]',
    cast_members    text NOT NULL DEFAULT '[]',
    poster          text,
    backdrop        text,
    tmdb_id         integer,
    match_state     text NOT NULL DEFAULT 'pending' CHECK (match_state IN ('pending','matched','unmatched')),
    locked          boolean NOT NULL DEFAULT false,
    added_at        datetime NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%f+00:00','now')),
    -- When the user saved it to watch later; NULL when it isn't in the list.
    watchlist_at    datetime,
    UNIQUE (library_id, kind, match_key)
);
CREATE INDEX titles_by_title  ON titles (category, sort_title, id);
CREATE INDEX titles_by_added  ON titles (category, added_at DESC, id DESC);
CREATE INDEX titles_by_year   ON titles (category, year DESC, id DESC);
CREATE INDEX titles_by_rating ON titles (category, rating DESC, id DESC);
CREATE INDEX titles_pending   ON titles (library_id) WHERE match_state = 'pending';
CREATE INDEX titles_watchlist ON titles (watchlist_at DESC) WHERE watchlist_at IS NOT NULL;

CREATE TABLE seasons (
    id        integer PRIMARY KEY AUTOINCREMENT,
    title_id  integer NOT NULL REFERENCES titles ON DELETE CASCADE,
    number    integer NOT NULL,
    name      text,
    overview  text,
    poster    text,
    UNIQUE (title_id, number)
);

CREATE TABLE episodes (
    id         integer PRIMARY KEY AUTOINCREMENT,
    title_id   integer NOT NULL REFERENCES titles ON DELETE CASCADE,
    season     integer NOT NULL,
    number     integer NOT NULL,
    name       text,
    overview   text,
    still      text,
    air_date   date,
    runtime    integer,
    rating     real,
    -- Whether it was already looked up in TMDB, so that the ones added later to a known season are
    -- noticed, and the ones TMDB doesn't have aren't requested in every scan.
    looked_up  boolean NOT NULL DEFAULT false,
    UNIQUE (title_id, season, number)
);

-- episode_id is NULL for movies. One file may hold several episodes, and one
-- movie/episode may have several files (different qualities).
CREATE TABLE title_files (
    id          integer PRIMARY KEY AUTOINCREMENT,
    file_id     integer NOT NULL REFERENCES files ON DELETE CASCADE,
    title_id    integer NOT NULL REFERENCES titles ON DELETE CASCADE,
    episode_id  integer REFERENCES episodes ON DELETE CASCADE,
    quality     text
);
CREATE UNIQUE INDEX title_files_unique ON title_files (file_id, COALESCE(episode_id, 0));
CREATE INDEX title_files_title ON title_files (title_id, episode_id, file_id);
CREATE INDEX title_files_episode ON title_files (episode_id);

CREATE TABLE playback_progress (
    file_id      integer PRIMARY KEY REFERENCES files ON DELETE CASCADE,
    position_ms  integer NOT NULL DEFAULT 0,
    watched      boolean NOT NULL DEFAULT false,
    updated_at   datetime NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%f+00:00','now'))
);
CREATE INDEX progress_continue ON playback_progress (updated_at DESC) WHERE NOT watched AND position_ms > 0;

-- Subtitles downloaded from OpenSubtitles, already as WebVTT.
CREATE TABLE subtitles (
    id                integer PRIMARY KEY AUTOINCREMENT,
    file_id           integer NOT NULL REFERENCES files ON DELETE CASCADE,
    source_id         integer NOT NULL,
    language          text NOT NULL,
    release           text,
    hearing_impaired  boolean NOT NULL DEFAULT false,
    content           text NOT NULL,
    created_at        datetime NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%f+00:00','now')),
    UNIQUE (file_id, source_id)
);

CREATE TABLE artists (
    id           integer PRIMARY KEY AUTOINCREMENT,
    name         text NOT NULL,
    name_key     text NOT NULL UNIQUE,
    sort_name    text NOT NULL,
    mbid         text,
    bio          text,
    image        text,
    discography  text NOT NULL DEFAULT '[]',
    enriched     boolean NOT NULL DEFAULT false
);
CREATE INDEX artists_by_name ON artists (sort_name, id);
CREATE INDEX artists_pending ON artists (id) WHERE NOT enriched;

CREATE TABLE albums (
    id          integer PRIMARY KEY AUTOINCREMENT,
    artist_id   integer NOT NULL REFERENCES artists ON DELETE CASCADE,
    match_key   text NOT NULL,
    title       text NOT NULL,
    sort_title  text NOT NULL,
    year        integer NOT NULL DEFAULT 0,
    genre       text,
    mbid        text,
    cover       text,
    enriched    boolean NOT NULL DEFAULT false,
    locked      boolean NOT NULL DEFAULT false,
    added_at    datetime NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%f+00:00','now')),
    UNIQUE (artist_id, match_key)
);
CREATE INDEX albums_by_title ON albums (sort_title, id);
CREATE INDEX albums_by_added ON albums (added_at DESC, id DESC);
CREATE INDEX albums_by_year ON albums (year DESC, id DESC);
CREATE INDEX albums_pending ON albums (id) WHERE NOT enriched;

CREATE TABLE tracks (
    file_id     integer PRIMARY KEY REFERENCES files ON DELETE CASCADE,
    album_id    integer NOT NULL REFERENCES albums ON DELETE CASCADE,
    artist_id   integer NOT NULL REFERENCES artists ON DELETE CASCADE,
    title       text NOT NULL,
    sort_title  text NOT NULL,
    track_no    integer NOT NULL DEFAULT 0,
    disc_no     integer NOT NULL DEFAULT 1,
    year        integer NOT NULL DEFAULT 0,
    genre       text
);
CREATE INDEX tracks_album ON tracks (album_id, disc_no, track_no);
CREATE INDEX tracks_artist ON tracks (artist_id);
CREATE INDEX tracks_by_title ON tracks (sort_title, file_id);
CREATE INDEX tracks_genre ON tracks (genre, sort_title, file_id);

CREATE TABLE playlists (
    id          integer PRIMARY KEY AUTOINCREMENT,
    name        text NOT NULL,
    created_at  datetime NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%f+00:00','now')),
    -- The one that the heart of a song adds to. It is made the first time.
    favorites   boolean NOT NULL DEFAULT false
);
CREATE UNIQUE INDEX playlists_favorites ON playlists (favorites) WHERE favorites;
CREATE TABLE playlist_items (
    id           integer PRIMARY KEY AUTOINCREMENT,
    playlist_id  integer NOT NULL REFERENCES playlists ON DELETE CASCADE,
    file_id      integer NOT NULL REFERENCES tracks ON DELETE CASCADE,
    position     integer NOT NULL
);
CREATE INDEX playlist_items_order ON playlist_items (playlist_id, position, id);
CREATE INDEX playlist_items_file ON playlist_items (file_id);

-- One row each time a track is listened to, in any client.
CREATE TABLE plays (
    file_id    integer NOT NULL REFERENCES tracks ON DELETE CASCADE,
    played_at  datetime NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%f+00:00','now')),
    PRIMARY KEY (file_id, played_at)
) WITHOUT ROWID;
CREATE INDEX plays_recent ON plays (played_at DESC);

CREATE TABLE uploads (
    id          text PRIMARY KEY,
    temp_path   text NOT NULL,
    final_path  text NOT NULL,
    size        integer NOT NULL,
    overwrite   boolean NOT NULL DEFAULT false,
    created_at  datetime NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%f+00:00','now')),
    -- Date of the original file, for photos and videos that don't carry their own.
    modified    datetime
) WITHOUT ROWID;

-- Deleted files that can still be recovered. They are moved to a hidden folder on the same
-- disk; `kept` is what the user had done with them, to put it back.
CREATE TABLE trash (
    id          text PRIMARY KEY,
    path        text NOT NULL,
    stored      text NOT NULL,
    is_dir      boolean NOT NULL,
    size        integer NOT NULL,
    files       integer NOT NULL,
    kept        text NOT NULL DEFAULT '[]',
    deleted_at  datetime NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%f+00:00','now'))
) WITHOUT ROWID;
CREATE INDEX trash_deleted ON trash (deleted_at DESC);

-- Radio stations that broadcast on the internet. The clients play them from their own address, not
-- through this server. It must be https: Apple devices don't open others.
CREATE TABLE radios (
    id          integer PRIMARY KEY AUTOINCREMENT,
    name        text NOT NULL,
    url         text NOT NULL UNIQUE,
    genre       text,
    position    integer NOT NULL DEFAULT 0,
    created_at  datetime NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%f+00:00','now'))
);

-- Search --------------------------------------------------------------------
-- `_words` finds whole words and how they start, without accents. `_grams` has every three letters of
-- the sort columns, to forgive typos: the server measures how alike they are (see src/search.rs).
-- The names are also stored with the letters that aren't an accent changed, to find Mø with "mo".

CREATE VIRTUAL TABLE titles_words USING fts5(title, people, genres, overview, content='', contentless_delete=1, detail=column,
    tokenize='unicode61 remove_diacritics 2', prefix='1 2 3');
CREATE VIRTUAL TABLE titles_grams USING fts5(name, content='', contentless_delete=1, detail=none, tokenize='trigram');
CREATE TRIGGER titles_search_insert AFTER INSERT ON titles BEGIN
    INSERT INTO titles_words (rowid, title, people, genres, overview) VALUES (NEW.id, NEW.title || ' ' || COALESCE(NEW.original_title, '') || ' ' || NEW.sort_title || ' ' ||
        replace(replace(replace(replace(replace(replace(replace(replace(replace(replace(replace(NEW.title || ' ' || COALESCE(NEW.original_title, ''), 'Ø', 'O'), 'ø', 'o'), 'Æ', 'AE'), 'æ', 'ae'), 'Œ', 'OE'), 'œ', 'oe'), 'Ł', 'L'), 'ł', 'l'), 'Đ', 'D'), 'đ', 'd'), 'ß', 'ss'),
        (SELECT group_concat(value ->> 'name', ' ') FROM json_each(NEW.cast_members)),
        (SELECT group_concat(value, ' ') FROM json_each(NEW.genres)), NEW.overview);
    INSERT INTO titles_grams (rowid, name) VALUES (NEW.id, ' ' || replace(NEW.sort_title, ' ', '  ') || ' ');
END;
CREATE TRIGGER titles_search_update AFTER UPDATE OF title, sort_title, original_title, genres, cast_members, overview ON titles BEGIN
    DELETE FROM titles_words WHERE rowid = OLD.id;
    DELETE FROM titles_grams WHERE rowid = OLD.id;
    INSERT INTO titles_words (rowid, title, people, genres, overview) VALUES (NEW.id, NEW.title || ' ' || COALESCE(NEW.original_title, '') || ' ' || NEW.sort_title || ' ' ||
        replace(replace(replace(replace(replace(replace(replace(replace(replace(replace(replace(NEW.title || ' ' || COALESCE(NEW.original_title, ''), 'Ø', 'O'), 'ø', 'o'), 'Æ', 'AE'), 'æ', 'ae'), 'Œ', 'OE'), 'œ', 'oe'), 'Ł', 'L'), 'ł', 'l'), 'Đ', 'D'), 'đ', 'd'), 'ß', 'ss'),
        (SELECT group_concat(value ->> 'name', ' ') FROM json_each(NEW.cast_members)),
        (SELECT group_concat(value, ' ') FROM json_each(NEW.genres)), NEW.overview);
    INSERT INTO titles_grams (rowid, name) VALUES (NEW.id, ' ' || replace(NEW.sort_title, ' ', '  ') || ' ');
END;
CREATE TRIGGER titles_search_delete AFTER DELETE ON titles BEGIN
    DELETE FROM titles_words WHERE rowid = OLD.id;
    DELETE FROM titles_grams WHERE rowid = OLD.id;
END;

CREATE VIRTUAL TABLE artists_words USING fts5(title, content='', contentless_delete=1, detail=column,
    tokenize='unicode61 remove_diacritics 2', prefix='1 2 3');
CREATE VIRTUAL TABLE artists_grams USING fts5(name, content='', contentless_delete=1, detail=none, tokenize='trigram');
CREATE TRIGGER artists_search_insert AFTER INSERT ON artists BEGIN
    INSERT INTO artists_words (rowid, title) VALUES (NEW.id, NEW.name || ' ' || NEW.sort_name || ' ' ||
        replace(replace(replace(replace(replace(replace(replace(replace(replace(replace(replace(NEW.name, 'Ø', 'O'), 'ø', 'o'), 'Æ', 'AE'), 'æ', 'ae'), 'Œ', 'OE'), 'œ', 'oe'), 'Ł', 'L'), 'ł', 'l'), 'Đ', 'D'), 'đ', 'd'), 'ß', 'ss'));
    INSERT INTO artists_grams (rowid, name) VALUES (NEW.id, ' ' || replace(NEW.sort_name, ' ', '  ') || ' ');
END;
CREATE TRIGGER artists_search_update AFTER UPDATE OF name, sort_name ON artists BEGIN
    DELETE FROM artists_words WHERE rowid = OLD.id;
    DELETE FROM artists_grams WHERE rowid = OLD.id;
    INSERT INTO artists_words (rowid, title) VALUES (NEW.id, NEW.name || ' ' || NEW.sort_name || ' ' ||
        replace(replace(replace(replace(replace(replace(replace(replace(replace(replace(replace(NEW.name, 'Ø', 'O'), 'ø', 'o'), 'Æ', 'AE'), 'æ', 'ae'), 'Œ', 'OE'), 'œ', 'oe'), 'Ł', 'L'), 'ł', 'l'), 'Đ', 'D'), 'đ', 'd'), 'ß', 'ss'));
    INSERT INTO artists_grams (rowid, name) VALUES (NEW.id, ' ' || replace(NEW.sort_name, ' ', '  ') || ' ');
END;
CREATE TRIGGER artists_search_delete AFTER DELETE ON artists BEGIN
    DELETE FROM artists_words WHERE rowid = OLD.id;
    DELETE FROM artists_grams WHERE rowid = OLD.id;
END;

CREATE VIRTUAL TABLE albums_words USING fts5(title, genres, content='', contentless_delete=1, detail=column,
    tokenize='unicode61 remove_diacritics 2', prefix='1 2 3');
CREATE VIRTUAL TABLE albums_grams USING fts5(name, content='', contentless_delete=1, detail=none, tokenize='trigram');
CREATE TRIGGER albums_search_insert AFTER INSERT ON albums BEGIN
    INSERT INTO albums_words (rowid, title, genres) VALUES (NEW.id, NEW.title || ' ' || NEW.sort_title || ' ' ||
        replace(replace(replace(replace(replace(replace(replace(replace(replace(replace(replace(NEW.title, 'Ø', 'O'), 'ø', 'o'), 'Æ', 'AE'), 'æ', 'ae'), 'Œ', 'OE'), 'œ', 'oe'), 'Ł', 'L'), 'ł', 'l'), 'Đ', 'D'), 'đ', 'd'), 'ß', 'ss'), NEW.genre);
    INSERT INTO albums_grams (rowid, name) VALUES (NEW.id, ' ' || replace(NEW.sort_title, ' ', '  ') || ' ');
END;
CREATE TRIGGER albums_search_update AFTER UPDATE OF title, sort_title, genre ON albums BEGIN
    DELETE FROM albums_words WHERE rowid = OLD.id;
    DELETE FROM albums_grams WHERE rowid = OLD.id;
    INSERT INTO albums_words (rowid, title, genres) VALUES (NEW.id, NEW.title || ' ' || NEW.sort_title || ' ' ||
        replace(replace(replace(replace(replace(replace(replace(replace(replace(replace(replace(NEW.title, 'Ø', 'O'), 'ø', 'o'), 'Æ', 'AE'), 'æ', 'ae'), 'Œ', 'OE'), 'œ', 'oe'), 'Ł', 'L'), 'ł', 'l'), 'Đ', 'D'), 'đ', 'd'), 'ß', 'ss'), NEW.genre);
    INSERT INTO albums_grams (rowid, name) VALUES (NEW.id, ' ' || replace(NEW.sort_title, ' ', '  ') || ' ');
END;
CREATE TRIGGER albums_search_delete AFTER DELETE ON albums BEGIN
    DELETE FROM albums_words WHERE rowid = OLD.id;
    DELETE FROM albums_grams WHERE rowid = OLD.id;
END;

CREATE VIRTUAL TABLE tracks_words USING fts5(title, genres, content='', contentless_delete=1, detail=column,
    tokenize='unicode61 remove_diacritics 2', prefix='1 2 3');
CREATE VIRTUAL TABLE tracks_grams USING fts5(name, content='', contentless_delete=1, detail=none, tokenize='trigram');
CREATE TRIGGER tracks_search_insert AFTER INSERT ON tracks BEGIN
    INSERT INTO tracks_words (rowid, title, genres) VALUES (NEW.file_id, NEW.title || ' ' || NEW.sort_title || ' ' ||
        replace(replace(replace(replace(replace(replace(replace(replace(replace(replace(replace(NEW.title, 'Ø', 'O'), 'ø', 'o'), 'Æ', 'AE'), 'æ', 'ae'), 'Œ', 'OE'), 'œ', 'oe'), 'Ł', 'L'), 'ł', 'l'), 'Đ', 'D'), 'đ', 'd'), 'ß', 'ss'), NEW.genre);
    INSERT INTO tracks_grams (rowid, name) VALUES (NEW.file_id, ' ' || replace(NEW.sort_title, ' ', '  ') || ' ');
END;
CREATE TRIGGER tracks_search_update AFTER UPDATE OF title, sort_title, genre ON tracks BEGIN
    DELETE FROM tracks_words WHERE rowid = OLD.file_id;
    DELETE FROM tracks_grams WHERE rowid = OLD.file_id;
    INSERT INTO tracks_words (rowid, title, genres) VALUES (NEW.file_id, NEW.title || ' ' || NEW.sort_title || ' ' ||
        replace(replace(replace(replace(replace(replace(replace(replace(replace(replace(replace(NEW.title, 'Ø', 'O'), 'ø', 'o'), 'Æ', 'AE'), 'æ', 'ae'), 'Œ', 'OE'), 'œ', 'oe'), 'Ł', 'L'), 'ł', 'l'), 'Đ', 'D'), 'đ', 'd'), 'ß', 'ss'), NEW.genre);
    INSERT INTO tracks_grams (rowid, name) VALUES (NEW.file_id, ' ' || replace(NEW.sort_title, ' ', '  ') || ' ');
END;
CREATE TRIGGER tracks_search_delete AFTER DELETE ON tracks BEGIN
    DELETE FROM tracks_words WHERE rowid = OLD.file_id;
    DELETE FROM tracks_grams WHERE rowid = OLD.file_id;
END;

-- Paths of photos and their videos, from the folder of their library on.
CREATE VIRTUAL TABLE photo_paths USING fts5(path, content='', contentless_delete=1, tokenize='trigram');
CREATE TRIGGER photo_paths_insert AFTER INSERT ON photos BEGIN
    INSERT INTO photo_paths (rowid, path) SELECT f.id, substr(f.path, length(l.path) + 2) FROM files f
        JOIN library_folders l ON l.library_id = f.library_id AND substr(f.path, 1, length(l.path) + 1) = l.path || '/'
        WHERE f.id = NEW.file_id LIMIT 1;
END;
CREATE TRIGGER photo_paths_update AFTER UPDATE OF path ON files WHEN EXISTS (SELECT 1 FROM photos WHERE file_id = NEW.id) BEGIN
    DELETE FROM photo_paths WHERE rowid = NEW.id;
    INSERT INTO photo_paths (rowid, path) SELECT NEW.id, substr(NEW.path, length(l.path) + 2) FROM library_folders l
        WHERE l.library_id = NEW.library_id AND substr(NEW.path, 1, length(l.path) + 1) = l.path || '/' LIMIT 1;
END;
CREATE TRIGGER photo_paths_delete AFTER DELETE ON photos BEGIN
    DELETE FROM photo_paths WHERE rowid = OLD.file_id;
END;

INSERT INTO radios (position, name, genre, url) VALUES
    (1, 'RockFM', 'Rock', 'https://rockfm-cope-rrcast.flumotion.com/cope/rockfm.mp3'),
    (2, 'LOS40', 'Hits', 'https://playerservices.streamtheworld.com/api/livestream-redirect/LOS40.mp3'),
    (3, 'LOS40 Classic', 'Classic hits', 'https://playerservices.streamtheworld.com/api/livestream-redirect/LOS40_CLASSIC.mp3'),
    (4, 'Cadena 100', 'Hits', 'https://cadena100-streamers-mp3.flumotion.com/cope/cadena100.mp3'),
    (5, 'KISS FM', 'Classic hits', 'https://bbkissfm.kissfmradio.cires21.com/bbkissfm.mp3'),
    (6, 'Europa FM', 'Hits', 'https://playerservices.streamtheworld.com/api/livestream-redirect/EFMAAC.aac'),
    (7, 'Melodía FM', 'Classic hits', 'https://playerservices.streamtheworld.com/api/livestream-redirect/MELODIA_FMAAC.aac'),
    (8, 'Hit FM', 'Hits', 'https://hitfm.kissfmradio.cires21.com/hitfm.mp3'),
    (9, 'MegaStarFM', 'Hits', 'https://megastar-cope-rrcast.flumotion.com/cope/megastar.mp3'),
    (10, 'Cadena Dial', 'Spanish pop', 'https://playerservices.streamtheworld.com/api/livestream-redirect/CADENADIAL.mp3'),
    (11, 'Radiolé', 'Flamenco and copla', 'https://playerservices.streamtheworld.com/api/livestream-redirect/RADIOLE.mp3'),
    (12, 'Canal Fiesta', 'Spanish pop', 'https://rtva-live-radio.flumotion.com/rtva/cfr.mp3'),
    (13, 'LOS40 Urban', 'Urban', 'https://playerservices.streamtheworld.com/api/livestream-redirect/LOS40_URBAN.mp3'),
    (14, 'LOS40 Dance', 'Dance', 'https://playerservices.streamtheworld.com/api/livestream-redirect/LOS40_DANCE.mp3'),
    (15, 'Flaix FM', 'Dance', 'https://stream.flaixfm.cat/icecast'),
    (16, 'Flaixbac', 'Hits', 'https://stream.flaixbac.cat/icecast'),
    (17, 'RAC105', 'Hits', 'https://playerservices.streamtheworld.com/api/livestream-redirect/RAC105.mp3'),
    (18, 'Café del Mar', 'Chill out', 'https://streams.radio.co/se1a320b47/listen'),
    (19, 'Ibiza Sonica', 'Electronic', 'https://ibizasonica.streaming-pro.com:8000/ibizasonica'),
    (20, 'Radio 3', 'Alternative', 'https://dispatcher.rndfnk.com/crtve/rner3/main/mp3/high'),
    (21, 'Radio Clásica', 'Classical', 'https://dispatcher.rndfnk.com/crtve/rnerc/main/mp3/high'),
    (22, 'RNE', 'News and talk', 'https://dispatcher.rndfnk.com/crtve/rne1/mad/mp3/high'),
    (23, 'Radio 5', 'News and talk', 'https://dispatcher.rndfnk.com/crtve/rne5/mad/mp3/high'),
    (24, 'Cadena SER', 'News and talk', 'https://playerservices.streamtheworld.com/api/livestream-redirect/CADENASER.mp3'),
    (25, 'COPE', 'News and talk', 'https://net1-cope-rrcast.flumotion.com/cope/net1.mp3'),
    (26, 'Onda Cero', 'News and talk', 'https://playerservices.streamtheworld.com/api/livestream-redirect/OCAAC.aac'),
    (27, 'esRadio', 'News and talk', 'https://libertaddigital-radio-live1.flumotion.com/libertaddigital/ld-live1-med.aac'),
    (28, 'RAC1', 'News and talk', 'https://playerservices.streamtheworld.com/api/livestream-redirect/RAC_1.mp3'),
    (29, 'Catalunya Ràdio', 'News and talk', 'https://shoutcast.ccma.cat/ccma/catalunyaradioHD.mp3'),
    (30, 'Radio Marca', 'Sports', 'https://playerservices.streamtheworld.com/api/livestream-redirect/RADIOMARCA_NACIONAL.mp3');
