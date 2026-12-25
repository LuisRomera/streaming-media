-- Dates that don't say when a photo was taken (a bulk copy, a camera that lost its clock).
-- Photos dated in one of these ranges are treated as undated; taken_at keeps the original.
CREATE TABLE photo_undated_rules (
    id       bigserial PRIMARY KEY,
    from_day date NOT NULL,
    to_day   date NOT NULL,
    CHECK (from_day <= to_day),
    UNIQUE (from_day, to_day)
);

CREATE TABLE photo_settings (
    id             boolean PRIMARY KEY DEFAULT true CHECK (id),
    -- Whether undated photos are left out of the timeline instead of closing it.
    undated_hidden boolean NOT NULL DEFAULT false
);
INSERT INTO photo_settings DEFAULT VALUES;

-- Undated photos sort as day 0001-01-01, after everything else, keeping their time.
CREATE FUNCTION photo_sort_at(taken timestamp) RETURNS timestamp LANGUAGE sql STABLE AS $$
    SELECT CASE WHEN EXISTS (
        SELECT 1 FROM photo_undated_rules WHERE taken::date BETWEEN from_day AND to_day
    ) THEN date '0001-01-01' + taken::time ELSE taken END
$$;

DROP INDEX photos_timeline, photos_day, photos_library_timeline, photos_favorites;
ALTER TABLE photos DROP COLUMN taken_day;
-- Date set by the user. It wins over the file's date and the rules, and survives rescans.
ALTER TABLE photos ADD COLUMN corrected_at timestamp;
ALTER TABLE photos ADD COLUMN sort_at timestamp;
UPDATE photos SET sort_at = taken_at;
ALTER TABLE photos ALTER COLUMN sort_at SET NOT NULL;
ALTER TABLE photos ADD COLUMN sort_day date GENERATED ALWAYS AS (sort_at::date) STORED;

CREATE INDEX photos_timeline ON photos (sort_at DESC, file_id DESC);
CREATE INDEX photos_day ON photos (sort_day DESC);
CREATE INDEX photos_library_timeline ON photos (library_id, sort_at DESC, file_id DESC);
CREATE INDEX photos_favorites ON photos (sort_at DESC, file_id DESC) WHERE favorite;
CREATE INDEX photos_taken ON photos (taken_at);

CREATE FUNCTION photos_set_sort_at() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    NEW.sort_at := COALESCE(NEW.corrected_at, photo_sort_at(NEW.taken_at));
    RETURN NEW;
END
$$;
CREATE TRIGGER photos_sort_at BEFORE INSERT OR UPDATE OF taken_at, corrected_at ON photos
    FOR EACH ROW EXECUTE FUNCTION photos_set_sort_at();
