-- Picture of a radio station, by its name in DATA_DIR/artwork. NULL: none yet, and the server looks
-- for the logo of the stations it knows. Empty: removed on purpose, so it doesn't look for it again.
ALTER TABLE radios ADD COLUMN image text;
