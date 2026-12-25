-- The playlist that the heart of a song adds to. It is made the first time.
ALTER TABLE playlists ADD COLUMN favorites boolean NOT NULL DEFAULT false;
CREATE UNIQUE INDEX playlists_favorites ON playlists (favorites) WHERE favorites;
