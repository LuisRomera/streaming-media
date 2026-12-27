-- What the user has changed in the details of a photo or song: a JSON object with the texts of the
-- form, or null for what was left empty. It wins over what the file says, and survives rescans.
ALTER TABLE files ADD COLUMN edits text;
CREATE INDEX files_edited ON files (id) WHERE edits IS NOT NULL;
-- Edited by hand, so the updates from TMDB leave its texts alone.
ALTER TABLE episodes ADD COLUMN locked boolean NOT NULL DEFAULT false;
