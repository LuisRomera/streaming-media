# Notes for working on this repository

- `AGENT.md`: original specification. `README.md`: installation and use. `apple/README.md`: apps for iPhone, iPad, Mac, Apple TV and Apple Watch.
- `backend/` is Rust (axum, sqlx), `frontend/` is React and `apple/` is SwiftUI. The three share the HTTP API under `/api`.

## PostgreSQL

**Nothing has to be changed by hand.** The server applies the pending files of `backend/migrations/` when it starts and records them in the table `_sqlx_migrations`. Updating is only:

```bash
docker compose --profile with-db up -d --build   # without the profile if PostgreSQL is your own
```

Make a copy first. With the bundled database:

```bash
docker compose exec -T postgres sh -c 'pg_dump -U "$POSTGRES_USER" "$POSTGRES_DB"' > backup.sql
```

### Migrations

| File | Change | Why |
| --- | --- | --- |
| `0001_init.sql` | All the initial tables. Extensions `pg_trgm` and `unaccent` | |
| `0002_undated_photos.sql` | Photos without a reliable date | |
| `0003_settings.sql` | Settings saved from the web | |
| `0004_episode_lookup.sql` | `episodes.looked_up boolean NOT NULL DEFAULT false`; set to `true` where there already is a plot, date or image | Look up in TMDB the episodes added later to a known season |
| `0005_rotation.sql` | `files.rotation smallint NOT NULL DEFAULT 0`, only 0, 90, 180 or 270 | Turn chosen by the user for photos and videos |
| `0006_upload_date.sql` | `uploads.modified timestamptz`, may be null | Keep the date of the original file, for photo backup |
| `0007_watchlist_shares_duplicates.sql` | `titles.watchlist_at timestamptz` and `files.content_hash bytea`, both may be null; trigger `files_changed` with the function `files_forget_hash`; table `shares`; indexes `photos_month_day` and `photos_place` | My List, duplicate photos, links to albums, "On this day" and the map |
| `0008_trash_plays_subtitles_intros_live.sql` | Tables `trash`, `plays` and `subtitles`; `files.subtitles_at`, `files.intro_at`, `files.intro_start` and `files.intro_end`, all may be null; `photos.still_id bigint`, may be null, with the index `photos_still`; `files_forget_hash()` also clears the new columns of `files` when a file changes | Trash, play history, subtitles from OpenSubtitles, Skip Intro and Live Photos |
| `0009_radios.sql` | Table `radios`, with thirty stations already in it | Radio stations in Music |
| `0010_favorite_songs.sql` | `playlists.favorites boolean NOT NULL DEFAULT false`; unique index `playlists_favorites`, so that only one has it | The heart of the songs, which adds them to the playlist Favorites |

0004 to 0006 arrive together with the Apple apps, 0007 later with My List, the map, duplicates and links, 0008 with the trash and the rest of its row, 0009 with the radio, and 0010 with the favorite songs. None of them deletes existing data. After updating, the next full scan looks up the pending episodes if there is a TMDB key, and joins each Live Photo with its clip. The intros are looked for in the background, one season at a time.

The database user must own the tables (or be allowed to alter them), which is so when the same user created them.

### Check that they were applied

```sql
SELECT version, description, success FROM _sqlx_migrations ORDER BY version;  -- up to 10, all true
```

With the bundled database, open the console with `docker compose exec postgres psql -U media media`.

### Go back to the previous version

An older server refuses to start if the database has migrations it doesn't know. Restore the copy, or stop the server and undo them.

To the version before 0010. The playlist Favorites stays as a normal one:

```sql
BEGIN;
ALTER TABLE playlists DROP COLUMN favorites;
DELETE FROM _sqlx_migrations WHERE version = 10;
COMMIT;
```

To the version before 0009, undo 0010 first. **This loses the stations that were added or edited:**

```sql
BEGIN;
DROP TABLE radios;
DELETE FROM _sqlx_migrations WHERE version = 9;
COMMIT;
```

To the version before 0008, undo 0010 and 0009 first. **This loses the play history and the downloaded subtitles.** Restore or empty the trash first: the older version doesn't know it, and what it holds stays in the hidden folder `.smtrash` of each media folder.

```sql
BEGIN;
DROP TABLE trash, plays, subtitles;
DROP INDEX photos_still;
ALTER TABLE photos DROP COLUMN still_id;
CREATE OR REPLACE FUNCTION files_forget_hash() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    NEW.content_hash := NULL;
    RETURN NEW;
END
$$;
ALTER TABLE files DROP COLUMN subtitles_at, DROP COLUMN intro_at, DROP COLUMN intro_start, DROP COLUMN intro_end;
DELETE FROM _sqlx_migrations WHERE version = 8;
COMMIT;
```

To the one before 0007, undo 0010, 0009 and 0008 first. **This loses My List and the links to albums:**

```sql
BEGIN;
DROP TABLE shares;
DROP INDEX photos_month_day, photos_place;
DROP TRIGGER files_changed ON files;
DROP FUNCTION files_forget_hash();
ALTER TABLE files DROP COLUMN content_hash;
ALTER TABLE titles DROP COLUMN watchlist_at;
DELETE FROM _sqlx_migrations WHERE version = 7;
COMMIT;
```

To the one before the Apple apps, undo 0010, 0009, 0008 and 0007 first and then 0004 to 0006. **This also loses the saved rotations:**

```sql
BEGIN;
ALTER TABLE uploads DROP COLUMN modified;
ALTER TABLE files DROP COLUMN rotation;
ALTER TABLE episodes DROP COLUMN looked_up;
DELETE FROM _sqlx_migrations WHERE version IN (4, 5, 6);
COMMIT;
```

Photos that were turned keep their turned thumbnails until they are made again.

### Rules for new migrations

- Add a file with the next number. Never edit one that was already applied: sqlx compares checksums and the server wouldn't start.
- They are embedded in the binary, so build again after adding one.
- Keep them compatible with existing data (new columns with a default or nullable), and add them to the table above.
- Tests need a PostgreSQL user that can create databases: `TEST_DATABASE_URL=postgres://... cargo test`. Without that variable the database tests are skipped without failing.
