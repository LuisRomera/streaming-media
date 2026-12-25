-- Clockwise turn chosen by the user, on top of the orientation stored in the file, which isn't
-- modified. Thumbnails and photos.width/height already include it.
ALTER TABLE files ADD COLUMN rotation smallint NOT NULL DEFAULT 0
    CHECK (rotation IN (0, 90, 180, 270));
