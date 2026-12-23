# Project Objective
Build a complete, self-hosted, high-performance media server from start to finish in a single autonomous run. It must combine a Plex-style experience (movies, TV shows, documentaries, and music), a Google Photos-style photo manager, and an integrated server file and folder manager.

Top priorities are **raw speed**, **low resource consumption**, and a **modern, clean, responsive interface**.

---

## Autonomous Execution Mode (Mandatory)
- **Build the entire application in one pass without stopping to ask questions or request approval.**
- If environment details are missing (media paths, PostgreSQL credentials, or a TMDB API key), provide sensible defaults in `.env.example`. Ensure the application boots and works cleanly even without `TMDB_API_KEY` set (displaying local files and allowing metadata rescans once the key is added).
- **Continuous self-verification:** Compile, lint, and test as you go (`cargo check`, `cargo clippy`, `cargo test`, `npm run build`). Fix every compiler warning, type error, or failing test yourself before moving on.
- Do not leave stubs, empty handlers, or `TODO` placeholders. Implement the full working logic end-to-end.

---

## Tech Stack & Architecture

### Backend (Rust)
- **HTTP Framework:** `axum` on `tokio` (fully asynchronous, high concurrency).
- **Database:** Connects to an existing PostgreSQL instance in Docker (configured via `DATABASE_URL` in `.env`) using `sqlx` with embedded migrations (`sqlx::migrate!`) that run automatically on startup.
  - Design the schema for speed: composite indexes, cursor-based (*keyset*) pagination to handle hundreds of thousands of files without slowdown, and native PostgreSQL full-text search (`tsvector` + `pg_trgm`).
  - Use an in-memory Rust cache (`moka`) for hot queries, sessions, metadata, and thumbnail lookups. If you include an optional cache service in Docker (such as Valkey/Redis), make it strictly optional with automatic fallback to in-memory caching so startup works out of the box.
- **Media Processing:**
  - **Photos:** Fast, parallel generation of multi-resolution WebP thumbnails and lightweight inline previews (*blurhash* or tiny base64 placeholders) using `image` and `fast_image_resize`. Extract EXIF metadata (original capture date, camera model, GPS coordinates, dimensions, auto-orientation).
  - **Video & Audio:** Use `ffmpeg` and `ffprobe` to extract duration, codecs, audio/subtitle tracks, and embedded artwork. Support native **Direct Play** with HTTP `Range` headers (byte-range streaming) for instant seeking, plus on-demand HLS transcoding via FFmpeg when the browser cannot play the source codec or container.
- **Background Indexing:** Concurrent directory scanner (`walkdir` with semaphore-bounded async tasks) and real-time filesystem watcher (`notify`) that never block HTTP requests.

### Frontend
- **Stack:** React + TypeScript + Vite + Tailwind CSS.
- **Design:** Modern, minimalist dark mode by default, clear sidebar navigation, restrained color palette, no heavy visual clutter. Fully responsive across desktop and mobile.
- **UI Performance:** Mandatory virtualized scrolling (`@tanstack/react-virtual`) for large photo grids and media catalogs, lazy image loading, and smart prefetching of the next item in fullscreen viewers.
- Configure the Rust backend to serve the compiled frontend static bundle (`dist/`) directly so the entire app can run as a single container.

---

## Functional Requirements

### 1. Photos Module (Google Photos Experience)
- **Ultra-Fast Chronological Timeline:** Automatically group photos by day, month, and year using EXIF capture date (falling back to file modification time). Include an interactive right-edge date scrubber (years/months) to jump instantly to any point across tens of thousands of photos.
- **Albums & Folder Browsing:** Support both **logical albums** (user-created albums and favorites) and **physical server directory** browsing.
- **Multi-Select & Bulk Actions:** Fast selection (click and Shift+click) to add items to albums, download, or launch playback.
- **Video / Slideshow Mode:**
  - Allow selecting an entire album, a physical photo folder, or a manual selection of photos and playing them in fullscreen **video/slideshow mode**.
  - Built-in controls: duration/speed per photo, smooth transitions, optional subtle pan/zoom motion, chronological or shuffle order, looping, and an optional background music picker drawing tracks from the local music library.
- **Fullscreen Lightbox Viewer:** Instant keyboard and touch navigation, zoom, slide-out EXIF details panel, and inline playback for short mobile videos mixed into the same timeline.

### 2. Movies, TV Shows, Documentaries & Music (Plex Experience)
- **Automatic Recognition & Metadata Fetching:**
  - Smart parser for filenames and folder structures (title, release year, season/episode `S01E01`, resolution/quality).
  - **Movies, TV Shows & Documentaries:** Integrate with the **TMDB API** (`TMDB_API_KEY` and `TMDB_LANGUAGE` configurable in `.env`) to fetch synopses, posters, backdrops, cast, genres, ratings, and season/episode metadata.
  - **Music:** Read embedded audio tags (`lofty` for MP3, FLAC, M4A, OGG, WAV) enriched with **MusicBrainz** and **Cover Art Archive** for album artwork, artist bios, and discographies.
  - Cache all downloaded metadata and artwork locally (database + local disk) so browsing is instantaneous and independent of external APIs.
  - Include a **"Fix Match"** tool and manual metadata editor in the UI for fixing misidentified items.
- **Video Player:**
  - Modern player supporting audio track switching, external subtitles (`.srt` converted on the fly to `.vtt`) and embedded subtitles, playback speed, fullscreen, and automatic playback progress tracking (**"Continue Watching"** shelf and watched/unwatched status).
- **Music Player:**
  - Persistent bottom playback bar that keeps playing seamlessly while navigating anywhere in the app.
  - Views by artists, albums, genres, folders, and user playlists, plus an editable playback queue.

### 3. Server Folder & File Manager
- Full web-based file explorer strictly confined to directories whitelisted in `MEDIA_ROOTS`, using canonical path resolution and strict protection against path traversal (covered by unit tests).
- Supported operations:
  - Browse directories with file sizes, modification timestamps, and file types.
  - Create folders, rename, move, copy, and delete files or directories (with confirmation dialogs).
  - Drag-and-drop file and folder uploads with progress bars and chunked upload support for large media files.
  - **Library Management Panel:** Assign server folders to library types (Movies, TV Shows, Documentaries, Music, Photos), toggle real-time folder watching, and trigger manual rescans or thumbnail/metadata regeneration with live progress updates via SSE or WebSockets.

---

## Required Structure & Deliverables
Structure the repository as a clean monorepo (`backend/` and `frontend/`) containing:
1. **Modular Rust Backend** (`config`, `db`, `api`, `scanner`, `metadata`, `media_processing`, `file_manager`, `streaming`, `events`) with no `.unwrap()` calls in production request paths.
2. **PostgreSQL SQL Migrations** with all performance indexes and full-text search triggers configured.
3. **Complete Frontend** wired to all live backend endpoints.
4. **Automated Tests** covering file manager path-traversal security, media filename parsing, core database queries/migrations, and the production frontend build.
5. **Docker Deployment:** Multi-stage `Dockerfile` (building the frontend and the release Rust binary with `ffmpeg` installed) and a `docker-compose.yml` configured to attach to an existing PostgreSQL container in Docker (plus an optional `postgres` service under `profiles: ["with-db"]` for standalone testing).
6. **`.env.example` and `README.md`** with clear, exact commands to connect to an existing Docker PostgreSQL database and launch the server quickly.

---

## Internal Execution Order
Follow this sequence uninterrupted until everything compiles, passes tests, and is ready to run:
1. Set up the monorepo layout, `.env.example`, and the PostgreSQL schema/migrations with indexes.
2. Build the complete Rust backend: database layer, secure file manager, library management, concurrent scanner, EXIF/thumbnail pipeline, TMDB/MusicBrainz metadata clients, `Range` + HLS streaming, and SSE progress events.
3. Build the complete React + TypeScript + Tailwind frontend: dashboard, movie/TV/documentary libraries, Google Photos-style module (virtualized timeline, date scrubber, albums/folders, slideshow/video mode), persistent music player, and file/library manager.
4. Add `Dockerfile`, `docker-compose.yml`, and `README.md`.
5. Run all verification steps (`cargo test`, `cargo clippy`, `cargo build --release`, `npm run build`), resolve any issues, and finish with a concise summary of what was built and how to start it.
