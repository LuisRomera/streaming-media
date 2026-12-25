-- Date of the original file, for photos and videos that don't carry their own.
ALTER TABLE uploads ADD COLUMN modified timestamptz;
