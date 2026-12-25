-- Whether an episode was already looked up in TMDB, so that the ones added later to a known
-- season are noticed, and the ones TMDB doesn't have aren't requested in every scan.
ALTER TABLE episodes ADD COLUMN looked_up boolean NOT NULL DEFAULT false;
UPDATE episodes SET looked_up = true
WHERE overview IS NOT NULL OR air_date IS NOT NULL OR still IS NOT NULL;
