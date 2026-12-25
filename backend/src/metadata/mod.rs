//! External metadata providers. Everything fetched is stored in the database and on disk,
//! so browsing never depends on them.
pub mod artwork;
pub mod music;
pub mod opensubtitles;
pub mod tmdb;
