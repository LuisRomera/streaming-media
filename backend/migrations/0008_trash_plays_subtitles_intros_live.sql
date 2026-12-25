-- Deleted files that can still be recovered. They are moved to a hidden folder on the same
-- disk; `kept` is what the user had done with them, to put it back.
CREATE TABLE trash (
    id          uuid PRIMARY KEY,
    path        text NOT NULL,
    stored      text NOT NULL,
    is_dir      boolean NOT NULL,
    size        bigint NOT NULL,
    files       bigint NOT NULL,
    kept        jsonb NOT NULL DEFAULT '[]',
    deleted_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX trash_deleted ON trash (deleted_at DESC);

-- One row each time a track is listened to, in any client.
CREATE TABLE plays (
    file_id    bigint NOT NULL REFERENCES tracks ON DELETE CASCADE,
    played_at  timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (file_id, played_at)
);
CREATE INDEX plays_recent ON plays (played_at DESC);

-- Subtitles downloaded from OpenSubtitles, already as WebVTT.
CREATE TABLE subtitles (
    id                bigserial PRIMARY KEY,
    file_id           bigint NOT NULL REFERENCES files ON DELETE CASCADE,
    source_id         bigint NOT NULL,
    language          text NOT NULL,
    release           text,
    hearing_impaired  boolean NOT NULL DEFAULT false,
    content           text NOT NULL,
    created_at        timestamptz NOT NULL DEFAULT now(),
    UNIQUE (file_id, source_id)
);
-- Last time they were looked up by themselves, to not repeat it whenever the video is opened.
ALTER TABLE files ADD COLUMN subtitles_at timestamptz;

-- The opening that repeats in the episodes of a season, in milliseconds. intro_at is when it was
-- looked for; it has no start or end if there wasn't any.
ALTER TABLE files ADD COLUMN intro_at timestamptz;
ALTER TABLE files ADD COLUMN intro_start integer;
ALTER TABLE files ADD COLUMN intro_end integer;

CREATE OR REPLACE FUNCTION files_forget_hash() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    NEW.content_hash := NULL;
    NEW.subtitles_at := NULL;
    NEW.intro_at := NULL;
    NEW.intro_start := NULL;
    NEW.intro_end := NULL;
    RETURN NEW;
END
$$;

-- On the clip of a Live Photo, the photo it belongs to. Such clips aren't shown by themselves.
ALTER TABLE photos ADD COLUMN still_id bigint REFERENCES photos ON DELETE SET NULL;
CREATE INDEX photos_still ON photos (still_id) WHERE still_id IS NOT NULL;
