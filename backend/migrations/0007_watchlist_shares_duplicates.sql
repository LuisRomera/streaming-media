-- When the user saved a title to watch later; NULL when it isn't in the list.
ALTER TABLE titles ADD COLUMN watchlist_at timestamptz;
CREATE INDEX titles_watchlist ON titles (watchlist_at DESC) WHERE watchlist_at IS NOT NULL;

-- SHA-256 of the file, only worked out for photos that may be repeated.
ALTER TABLE files ADD COLUMN content_hash bytea;
CREATE INDEX files_content_hash ON files (content_hash) WHERE content_hash IS NOT NULL;
CREATE FUNCTION files_forget_hash() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    NEW.content_hash := NULL;
    RETURN NEW;
END
$$;
CREATE TRIGGER files_changed BEFORE UPDATE OF size, mtime ON files FOR EACH ROW
    WHEN (OLD.size <> NEW.size OR OLD.mtime <> NEW.mtime) EXECUTE FUNCTION files_forget_hash();

-- Links that show one album to people without an account.
CREATE TABLE shares (
    id          bigserial PRIMARY KEY,
    token       text NOT NULL UNIQUE,
    album_id    bigint NOT NULL REFERENCES photo_albums ON DELETE CASCADE,
    created_at  timestamptz NOT NULL DEFAULT now(),
    expires_at  timestamptz NOT NULL
);
CREATE INDEX shares_album ON shares (album_id);

-- "On this day" and the map.
CREATE INDEX photos_month_day ON photos ((EXTRACT(MONTH FROM sort_day) * 100 + EXTRACT(DAY FROM sort_day)));
CREATE INDEX photos_place ON photos (latitude, longitude) WHERE latitude IS NOT NULL AND longitude IS NOT NULL;
