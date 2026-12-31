# Notes for working on this repository

- `AGENT.md`: original specification. `README.md`: installation and use. `apple/README.md`: apps for iPhone, iPad, Mac, Apple TV and Apple Watch.
- `backend/` is Rust (axum, sqlx), `frontend/` is React and `apple/` is SwiftUI. The three share the HTTP API under `/api`.
- `tv/` is the interface for LG and Samsung (SolidJS), which the server gives in `/tv`: it is built into `frontend/dist/tv`, after the frontend. It imports types and helpers from `frontend/src/lib`. Its browsers are Chromium 68 and 69 (`tv/README.md`).
- `android/` is the app for Android (Kotlin, Compose, Media3), which also uses the API. In televisions it opens `/tv` in a web view, with `tv/launcher` to ask for the address. It needs JDK 17: `./gradlew :app:testDebugUnitTest :app:lintDebug`.
- `remote_url` of `/api/system` is where the server can be reached away from home: `REMOTE_URL`, or its address in Tailscale. The apps of Android and Apple keep it as their second address and change by themselves.
- `desktop/` is the application for Windows, Linux and macOS (Tauri). It has the server inside: `backend` is a library that it starts with `server::run`.
- The server also runs on Windows. Paths are text with `/` in the database and the API: use `os::text` and `os::path` instead of `to_str` and `Path::new`, `os::canonical` instead of `canonicalize`, and `os::command` to run programs (`src/os.rs`). To see if it compiles there: `cargo check --tests --target x86_64-pc-windows-gnu`.

- `/api/vpn` gives the exit nodes of Tailscale, by running its program (`backend/src/vpn.rs`, which `desktop/` also uses to connect and to choose one). Nothing can be changed through the API. Android sends orders to the application of Tailscale (`core/Vpn.kt`); Apple only allows shortcuts (`ServerConfig/Tailscale.swift`).
- `desktop/src/bridge.rs` shares a server of Tailscale with the televisions of the network. Every new command of `desktop/` goes in `generate_handler!`, `build.rs` and `capabilities/setup.json`.

## Database

SQLite, in the file `media.db` of `DATA_DIR` (the volume `data` with Docker). It was PostgreSQL until the change to `0001_init.sql` described below.

**Nothing has to be changed by hand.** The server applies the pending files of `backend/migrations/` when it starts and records them in the table `_sqlx_migrations`. Updating is only:

```bash
docker compose up -d --build
```

Make a copy first. It can be done while the server is running:

```bash
docker compose exec app streaming-media backup /data/backup.db
```

### Migrations

| File | Change | Why |
| --- | --- | --- |
| `0001_init.sql` | All the tables, triggers, search indexes and the thirty radio stations. Sums up the ten migrations that PostgreSQL had | Change to SQLite |
| `0002_radio_images.sql` | New column `radios.image`, the name of a file in `DATA_DIR/artwork`. `NULL`: none yet, and the server looks for the logo if it knows the station (`LOGOS` in `src/api/radios.rs`). Empty: removed on purpose. To undo: `ALTER TABLE radios DROP COLUMN image; DELETE FROM _sqlx_migrations WHERE version = 2;` | Images for the radio stations |
| `0003_edits.sql` | New column `files.edits`: JSON with what the user changed in the details of a photo or song, which wins over the file in each scan (`src/media_processing/edits.rs`). New column `episodes.locked`: TMDB leaves its texts alone. To undo: `DROP INDEX files_edited; ALTER TABLE files DROP COLUMN edits; ALTER TABLE episodes DROP COLUMN locked; DELETE FROM _sqlx_migrations WHERE version = 3;`, and what was edited is lost | Edit the details of any file |

### Update from PostgreSQL

`backend/src/import.rs` copies the data the first time: when `DATABASE_URL` is set and there is no `media.db`. It only reads PostgreSQL, whatever migration it is at (up to 0010), and keeps the ids. The file is called `media.db.importing` until it is complete and checked. If something fails the server doesn't start. Afterwards `DATABASE_URL` is ignored. The commands are in `README.md`.

**Go back to the version with PostgreSQL:** its database wasn't touched, so it is enough to start the last commit that used it (`cf13c3a`) with its own `docker-compose.yml`. What was done after the change is lost there. To repeat the copy, stop the server and delete `media.db`, `media.db-wal` and `media.db-shm`.

### Look inside

There is no console in the image. Work on a copy made with `backup`:

```bash
sqlite3 backup.db "SELECT version, description, success FROM _sqlx_migrations ORDER BY version"
```

### How it is used

- `Db` (`src/db.rs`) has several connections that only read and **a single one that writes**. A query goes to one or the other by itself, by how it starts: `SELECT`, or `WITH` without a change inside, reads.
- While a transaction (`db.begin()`) is open, nothing else can write. Between `begin` and `commit` use only the transaction: asking `app.db` for a change there waits for itself forever. Don't wait for the network or ffmpeg inside.
- `backend/.cargo/config.toml` compiles SQLite without two things that its connections share and that made them wait for each other. Without it (a build started outside `backend/`, or a Docker image that doesn't copy it) searches are several times slower.
- Each row takes a while to reach Rust. For tens of thousands, put them together in the query (`group_concat`, `json_group_array`) and read a single text, as `photos::ids` does.
- For the API, `.try_map(db::object)` turns a row into JSON by the declared type of its columns. Calculated ones that aren't a number or a text need it in their name: `AS "done:bool"`, `AS "list:json"`. Without it a yes/no reaches the apps as 0/1 and they can't read it.
- Dates are text and are compared as text: always write them with `db::utc`, `db::local` or `now!()`.
- Lists as parameters: `IN (SELECT value FROM json_each($1))` with `.bind(db::list(&ids))`.
- Paths are compared by range (`path >= x || '/' AND path < x || '0'`), not with `LIKE`, which ignores case. `lower()` only knows letters without accents.
- Empty values sort first with `ASC` and last with `DESC`, the opposite of PostgreSQL.

### Rules for new migrations

- Add a file with the next number. Never edit one that was already applied: sqlx compares checksums and the server wouldn't start.
- They are embedded in the binary, so build again after adding one.
- Keep them compatible with existing data (new columns with a default or nullable), and add them to the table above, with how to undo them: an older server refuses to start if the database has migrations it doesn't know.
- Declare yes/no columns as `boolean`, and moments as `datetime`. New tables with an id need `AUTOINCREMENT`, because thumbnails and clients keep ids.
- `ALTER TABLE` can add, rename and drop columns, but not change them: that needs a new table and copying the rows.
- A table that is made again loses its triggers, and the ones of the search have to be made again too.
- `cargo test` needs nothing installed: each test makes its own file.
