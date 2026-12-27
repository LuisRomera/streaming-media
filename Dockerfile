# syntax=docker/dockerfile:1

FROM node:22-alpine AS web
WORKDIR /src
COPY frontend/package.json frontend/package-lock.json ./frontend/
COPY tv/package.json tv/package-lock.json ./tv/
RUN npm ci --prefix frontend --no-audit --no-fund && npm ci --prefix tv --no-audit --no-fund
COPY frontend/ ./frontend/
COPY tv/ ./tv/
# The one for televisions goes inside the other one, in /tv.
RUN npm run build --prefix frontend && npm run build --prefix tv

FROM rust:1-slim-trixie AS server
RUN apt-get update && apt-get install -y --no-install-recommends gcc g++ make pkg-config && rm -rf /var/lib/apt/lists/*
WORKDIR /src
# Dependencies are compiled in their own layer, so code changes rebuild quickly.
COPY backend/Cargo.toml backend/Cargo.lock ./
COPY backend/.cargo ./.cargo
RUN mkdir src && echo 'fn main() {}' > src/main.rs && touch src/lib.rs \
    && cargo build --release --locked && rm -r src
COPY backend/migrations ./migrations
COPY backend/src ./src
RUN touch src/main.rs src/lib.rs && cargo build --release --locked && cp target/release/streaming-media /streaming-media

FROM debian:trixie-slim
# libheif converts iPhone photos; exiftool writes corrected dates; curl is used by the health check.
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl ffmpeg libimage-exiftool-perl libheif-examples libheif-plugin-libde265 tzdata tini \
    && rm -rf /var/lib/apt/lists/* \
    && install -d -m 1777 /data
COPY --from=server /streaming-media /usr/local/bin/streaming-media
COPY --from=web /src/frontend/dist /app/dist
ENV BIND_ADDR=0.0.0.0:8096 DATA_DIR=/data STATIC_DIR=/app/dist MEDIA_ROOTS=/media
USER 1000:1000
WORKDIR /app
VOLUME /data
EXPOSE 8096
HEALTHCHECK --interval=30s --timeout=5s --start-period=30s CMD curl -fsS "http://127.0.0.1:${BIND_ADDR##*:}/api/health" || exit 1
# tini forwards signals and reaps finished ffmpeg processes.
ENTRYPOINT ["tini", "--"]
CMD ["streaming-media"]
