//! File operations strictly confined to the configured media roots.
//!
//! Every path coming from a client goes through [`Roots::existing`] (follows symlinks,
//! result must be inside a root) or [`Roots::entry`] (the entry itself, whose *parent*
//! must be inside a root, used for operations that act on a link rather than its target).
use crate::{
    error::{ApiResult, AppError},
    os,
};
use serde::Serialize;
use std::{
    fs, io,
    path::{Component, Path, PathBuf},
    sync::atomic::{AtomicBool, Ordering},
};

/// Prefix of partially uploaded files. Hidden, so the scanner and listings skip it.
pub const UPLOAD_PREFIX: &str = ".smupload-";
/// Folder with what was deleted. Out of reach for clients, except through the trash.
pub const TRASH_DIR: &str = ".smtrash";

#[derive(Debug, Clone)]
pub struct Roots(Vec<PathBuf>);

#[derive(Debug, Serialize)]
pub struct Entry {
    pub name: String,
    pub path: String,
    pub is_dir: bool,
    pub is_symlink: bool,
    pub size: u64,
    pub modified: Option<i64>,
    pub kind: &'static str,
}

impl Roots {
    /// Canonicalises the configured roots; missing ones are reported and ignored.
    pub fn new(paths: &[PathBuf]) -> Self {
        let mut roots = Vec::new();
        for p in paths {
            match os::canonical(p) {
                Ok(c) if c.is_dir() => {
                    if !roots.contains(&c) {
                        roots.push(c)
                    }
                }
                Ok(_) => tracing::warn!("MEDIA_ROOTS entry {p:?} is not a directory; ignored"),
                Err(e) => tracing::warn!("MEDIA_ROOTS entry {p:?} is unavailable ({e}); ignored"),
            }
        }
        Self(roots)
    }

    pub fn list(&self) -> &[PathBuf] {
        &self.0
    }
    pub fn is_root(&self, p: &Path) -> bool {
        self.0.iter().any(|r| r == p)
    }
    fn contains(&self, canonical: &Path) -> bool {
        // Path::starts_with compares whole components, so /media2 is not inside /media.
        self.0.iter().any(|r| canonical.starts_with(r))
    }

    /// Absolute, NUL-free and without any `.`/`..` component.
    fn lexical(raw: &str) -> ApiResult<PathBuf> {
        let p = os::path(raw);
        if raw.contains('\0') || !p.is_absolute() {
            return Err(AppError::bad("Invalid path"));
        }
        if raw
            .split(std::path::is_separator)
            .any(|c| matches!(c, ".." | "." | TRASH_DIR))
        {
            return Err(outside());
        }
        Ok(p.components().collect())
    }

    /// Resolves an existing path, following symlinks.
    pub fn existing(&self, raw: &str) -> ApiResult<PathBuf> {
        let lexical = Self::lexical(raw)?;
        // Checked before touching the disk so that responses don't reveal whether
        // files outside the roots exist.
        if !self.contains(&lexical) {
            return Err(outside());
        }
        let canonical = os::canonical(&lexical)?;
        if !self.contains(&canonical) {
            return Err(outside());
        }
        Ok(canonical)
    }

    pub fn existing_dir(&self, raw: &str) -> ApiResult<PathBuf> {
        let p = self.existing(raw)?;
        if !p.is_dir() {
            return Err(AppError::bad("Not a folder"));
        }
        Ok(p)
    }

    /// Resolves an existing entry without following it if it is a symlink.
    /// Roots themselves are rejected: they may not be renamed, moved or deleted.
    pub fn entry(&self, raw: &str) -> ApiResult<PathBuf> {
        let lexical = Self::lexical(raw)?;
        if self.is_root(&lexical) {
            return Err(AppError::Forbidden("A media root can't be modified".into()));
        }
        let (Some(parent), Some(name)) = (lexical.parent(), lexical.file_name()) else {
            return Err(outside());
        };
        let path = self.existing(&os::text(parent))?.join(name);
        if self.is_root(&path) {
            return Err(AppError::Forbidden("A media root can't be modified".into()));
        }
        fs::symlink_metadata(&path)?;
        Ok(path)
    }

    /// Path for a new entry called `name` inside the existing directory `dir`.
    pub fn child(&self, dir: &str, name: &str) -> ApiResult<PathBuf> {
        validate_name(name)?;
        Ok(self.existing_dir(dir)?.join(name))
    }

    /// Creates the sub-directories of `relative` below `dir` one at a time, re-checking
    /// each step, and returns the destination file path.
    pub fn prepare_nested(&self, dir: &str, relative: &str) -> ApiResult<PathBuf> {
        let mut current = self.existing_dir(dir)?;
        let parts: Vec<&str> = relative.split('/').collect();
        for p in &parts {
            validate_name(p)?;
        }
        let Some((file, dirs)) = parts.split_last() else {
            return Err(AppError::bad("Missing file name"));
        };
        for d in dirs {
            let next = current.join(d);
            match fs::create_dir(&next) {
                Ok(()) => {}
                Err(e) if e.kind() == io::ErrorKind::AlreadyExists => {}
                Err(e) => return Err(e.into()),
            }
            current = os::canonical(&next)?;
            if !self.contains(&current) || !current.is_dir() {
                return Err(outside());
            }
        }
        Ok(current.join(file))
    }
}

fn outside() -> AppError {
    AppError::Forbidden("Path is outside the allowed media folders".into())
}

pub fn validate_name(name: &str) -> ApiResult<()> {
    let mut comps = Path::new(name).components();
    let single = matches!(
        (comps.next(), comps.next()),
        (Some(Component::Normal(_)), None)
    );
    if !single
        || name.contains(['/', '\0'])
        || !os::allowed_name(name)
        || name.len() > 255
        || name.trim().is_empty()
        || name.starts_with(UPLOAD_PREFIX)
        || name == TRASH_DIR
    {
        return Err(AppError::bad(format!("Invalid name: {name:?}")));
    }
    Ok(())
}

pub fn list_dir(dir: &Path) -> ApiResult<Vec<Entry>> {
    let mut out = Vec::new();
    for entry in fs::read_dir(dir)? {
        let Ok(entry) = entry else { continue };
        let name = entry.file_name().to_string_lossy().into_owned();
        if name.starts_with(UPLOAD_PREFIX) || name == TRASH_DIR {
            continue;
        }
        let Ok(link) = entry.metadata() else { continue };
        let is_symlink = link.is_symlink();
        let meta = if is_symlink {
            fs::metadata(entry.path()).unwrap_or(link)
        } else {
            link
        };
        let is_dir = meta.is_dir();
        out.push(Entry {
            path: os::text(&entry.path()),
            is_dir,
            is_symlink,
            size: if is_dir { 0 } else { meta.len() },
            modified: meta.modified().ok().map(unix_millis),
            kind: if is_dir {
                "folder"
            } else {
                file_kind(Path::new(&name))
            },
            name,
        });
    }
    out.sort_by_cached_key(|e| (!e.is_dir, e.name.to_lowercase()));
    Ok(out)
}

fn unix_millis(t: std::time::SystemTime) -> i64 {
    chrono::DateTime::<chrono::Utc>::from(t).timestamp_millis()
}

pub fn file_kind(name: &Path) -> &'static str {
    use crate::scanner::MediaKind;
    match MediaKind::of(name) {
        Some(MediaKind::Video) => "video",
        Some(MediaKind::Audio) => "audio",
        Some(MediaKind::Photo) => "photo",
        None => match name
            .extension()
            .map(|e| e.to_string_lossy().to_lowercase())
            .as_deref()
        {
            Some("srt" | "vtt" | "ass" | "ssa" | "sub") => "subtitle",
            Some("zip" | "rar" | "7z" | "tar" | "gz" | "xz" | "zst") => "archive",
            Some("txt" | "md" | "pdf" | "nfo" | "doc" | "docx" | "odt") => "document",
            _ => "file",
        },
    }
}

pub fn ensure_free(path: &Path) -> ApiResult<()> {
    if fs::symlink_metadata(path).is_ok() {
        return Err(AppError::Conflict(format!(
            "“{}” already exists in the destination",
            path.file_name().unwrap_or_default().to_string_lossy()
        )));
    }
    Ok(())
}

pub fn delete(path: &Path) -> io::Result<()> {
    if fs::symlink_metadata(path)?.is_dir() {
        fs::remove_dir_all(path)
    } else {
        fs::remove_file(path)
    }
}

/// Copies a file or tree. Symlinks are skipped: following them could leave the root.
/// `progress` receives the number of bytes written since the previous call.
pub fn copy(
    from: &Path,
    to: &Path,
    cancel: &AtomicBool,
    progress: &mut dyn FnMut(u64),
) -> io::Result<()> {
    if cancel.load(Ordering::Relaxed) {
        return Err(io::Error::other("cancelled"));
    }
    let meta = fs::symlink_metadata(from)?;
    if meta.is_symlink() {
        return Ok(());
    }
    if meta.is_dir() {
        fs::create_dir(to)?;
        for e in fs::read_dir(from)? {
            let e = e?;
            copy(&e.path(), &to.join(e.file_name()), cancel, progress)?;
        }
    } else {
        let mut src = fs::File::open(from)?;
        let mut dst = fs::File::create_new(to)?;
        // io::copy uses copy_file_range/reflinks on Linux; chunked for progress reports.
        loop {
            let n = io::copy(&mut io::Read::take(&mut src, 64 << 20), &mut dst)?;
            if n == 0 {
                break;
            }
            progress(n);
            if cancel.load(Ordering::Relaxed) {
                return Err(io::Error::other("cancelled"));
            }
        }
        if let Ok(m) = meta.modified() {
            let _ = dst.set_modified(m);
        }
    }
    Ok(())
}

/// Renames, or copies and deletes when source and destination are on different disks.
pub fn relocate(
    from: &Path,
    to: &Path,
    cancel: &AtomicBool,
    progress: &mut dyn FnMut(u64),
) -> io::Result<()> {
    match fs::rename(from, to) {
        Err(e) if e.kind() == io::ErrorKind::CrossesDevices => {
            if has_symlink(from) {
                return Err(io::Error::other(
                    "contains symbolic links, which can't be moved to another disk",
                ));
            }
            if let Err(e) = copy(from, to, cancel, progress) {
                // `to` did not exist before this call, so only our partial copy is removed.
                let _ = delete(to);
                return Err(e);
            }
            delete(from)
        }
        r => r,
    }
}

fn has_symlink(path: &Path) -> bool {
    walkdir::WalkDir::new(path)
        .into_iter()
        .flatten()
        .any(|e| e.path_is_symlink())
}

/// Validates a move/copy of `src` into `dest_dir` and returns the new path.
pub fn transfer_target(src: &Path, dest_dir: &Path) -> ApiResult<PathBuf> {
    if dest_dir.starts_with(src) {
        return Err(AppError::bad("A folder can't be placed inside itself"));
    }
    let name = src
        .file_name()
        .ok_or_else(|| AppError::bad("Invalid source"))?;
    let target = dest_dir.join(name);
    ensure_free(&target)?;
    Ok(target)
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Env {
        _tmp: tempfile::TempDir,
        root: PathBuf,
        base: PathBuf,
        roots: Roots,
    }

    fn env() -> Env {
        let tmp = tempfile::tempdir().unwrap();
        let base = os::canonical(tmp.path()).unwrap();
        let root = base.join("media");
        fs::create_dir_all(root.join("movies/sub")).unwrap();
        fs::create_dir_all(base.join("media2")).unwrap();
        fs::write(root.join("movies/a.mkv"), b"abc").unwrap();
        fs::write(base.join("secret.txt"), b"secret").unwrap();
        fs::write(base.join("media2/x.txt"), b"x").unwrap();
        let roots = Roots::new(&[root.clone(), base.join("does-not-exist")]);
        Env {
            _tmp: tmp,
            root,
            base,
            roots,
        }
    }
    fn p(path: PathBuf) -> String {
        os::text(&path)
    }
    /// Windows needs to know in which disk.
    fn system(path: &str) -> String {
        format!("{}{path}", if cfg!(windows) { "C:" } else { "" })
    }
    fn forbidden<T: std::fmt::Debug>(r: ApiResult<T>) {
        assert!(matches!(r, Err(AppError::Forbidden(_))), "{r:?}");
    }

    #[test]
    fn allows_paths_inside() {
        let e = env();
        assert_eq!(e.roots.list().len(), 1);
        assert!(e.roots.existing(&p(e.root.clone())).is_ok());
        assert!(e.roots.existing(&p(e.root.join("movies/a.mkv"))).is_ok());
        assert!(e.roots.entry(&p(e.root.join("movies"))).is_ok());
    }

    #[test]
    fn rejects_traversal() {
        let e = env();
        let r = p(e.root.clone());
        for bad in [
            format!("{r}/../secret.txt"),
            format!("{r}/movies/../../secret.txt"),
            format!("{r}/movies/../movies/a.mkv"),
            format!("{r}/./movies"),
            p(e.base.join("secret.txt")),
            p(e.base.join("missing.txt")),
            format!("{r}/{TRASH_DIR}/x"),
            system("/etc/passwd"),
            system("/"),
        ] {
            forbidden(e.roots.existing(&bad));
            forbidden(e.roots.entry(&bad));
        }
        for bad in ["", "movies/a.mkv", "../secret.txt", "/etc/\0passwd"] {
            assert!(
                matches!(e.roots.existing(bad), Err(AppError::BadRequest(_))),
                "{bad:?}"
            );
        }
    }

    #[test]
    fn rejects_sibling_with_same_prefix() {
        let e = env();
        forbidden(e.roots.existing(&p(e.base.join("media2/x.txt"))));
    }

    #[cfg(unix)]
    #[test]
    fn rejects_symlink_escape() {
        use std::os::unix::fs::symlink;
        let e = env();
        symlink(e.base.join("secret.txt"), e.root.join("link.txt")).unwrap();
        symlink(&e.base, e.root.join("linkdir")).unwrap();
        forbidden(e.roots.existing(&p(e.root.join("link.txt"))));
        forbidden(e.roots.existing(&p(e.root.join("linkdir/secret.txt"))));
        forbidden(e.roots.entry(&p(e.root.join("linkdir/secret.txt"))));
        forbidden(e.roots.child(&p(e.root.join("linkdir")), "new"));
        forbidden(
            e.roots
                .prepare_nested(&p(e.root.clone()), "linkdir/new/file"),
        );
        assert!(!e.base.join("new").exists());
        // Deleting a link removes the link only.
        let link = e.roots.entry(&p(e.root.join("linkdir"))).unwrap();
        delete(&link).unwrap();
        assert!(e.base.join("secret.txt").exists());
    }

    #[test]
    fn protects_roots() {
        let e = env();
        forbidden(e.roots.entry(&p(e.root.clone())));
        forbidden(e.roots.entry(&format!("{}/", p(e.root.clone()))));
    }

    #[test]
    fn validates_names() {
        for bad in [
            "",
            ".",
            "..",
            "a/b",
            "/abs",
            "a\0b",
            "  ",
            "a/",
            ".smupload-x",
            TRASH_DIR,
        ] {
            assert!(validate_name(bad).is_err(), "{bad:?}");
        }
        assert!(validate_name(&"x".repeat(256)).is_err());
        for ok in ["a", ".hidden", "Año 2020", "..a", "a..b"] {
            assert!(validate_name(ok).is_ok(), "{ok:?}");
        }
    }

    #[test]
    fn nested_upload_paths() {
        let e = env();
        let dir = p(e.root.clone());
        let t = e.roots.prepare_nested(&dir, "x/y/z.jpg").unwrap();
        assert_eq!(t, e.root.join("x/y/z.jpg"));
        assert!(e.root.join("x/y").is_dir());
        for bad in ["../z", "x/../../z", "/z", "x//z", ""] {
            assert!(e.roots.prepare_nested(&dir, bad).is_err(), "{bad:?}");
        }
    }

    #[test]
    fn copy_move_delete() {
        let e = env();
        let src = e.root.join("movies");
        #[cfg(unix)]
        std::os::unix::fs::symlink(e.base.join("secret.txt"), src.join("l")).unwrap();
        assert!(transfer_target(&src, &src.join("sub")).is_err());
        assert!(
            transfer_target(&src, &e.root).is_err(),
            "destination exists"
        );

        let never = AtomicBool::new(false);
        let mut bytes = 0;
        let dst = e.root.join("copy");
        copy(&src, &dst, &never, &mut |n| bytes += n).unwrap();
        assert_eq!(bytes, 3);
        assert_eq!(fs::read(dst.join("a.mkv")).unwrap(), b"abc");
        assert!(!dst.join("l").exists(), "symlinks are not copied");
        assert!(
            copy(&src, &dst, &never, &mut |_| ()).is_err(),
            "never overwrites"
        );

        relocate(&dst, &e.root.join("moved"), &never, &mut |_| ()).unwrap();
        assert!(!dst.exists());
        delete(&e.root.join("moved")).unwrap();
        assert!(!e.root.join("moved").exists());
    }
}
