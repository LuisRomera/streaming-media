//! What changes between Linux, macOS and Windows.
//!
//! In the database, the API and the clients paths are always text with `/`, also on Windows
//! (`C:/Users/Ann/Films`), because queries and clients compare and split them. Go from one to the
//! other with [`text`] and [`path`] instead of `to_str` and `Path::new`.
use std::{
    borrow::Cow,
    fs::File,
    io::{self, Read, Seek, SeekFrom},
    path::{Path, PathBuf},
};

/// A path as the database and the clients know it.
pub fn text(p: &Path) -> String {
    slashes(p.to_string_lossy()).into_owned()
}
/// The same, or nothing if its name isn't valid text.
pub fn utf8(p: &Path) -> Option<String> {
    p.to_str().map(|s| slashes(s.into()).into_owned())
}
fn slashes(s: Cow<'_, str>) -> Cow<'_, str> {
    if cfg!(windows) {
        // Without the last one, `D:/`, what is inside would be looked for in `D://`.
        let s = s.replace('\\', "/");
        match s.strip_suffix('/') {
            Some(drive) if drive.ends_with(':') => drive.to_string().into(),
            _ => s.into(),
        }
    } else {
        s
    }
}
/// The opposite of [`text`].
pub fn path(text: &str) -> PathBuf {
    if cfg!(windows) && text.ends_with(':') {
        // `D:` alone is wherever the program was in that disk.
        format!("{text}/").into()
    } else {
        text.into()
    }
}

/// Follows links. On Windows the result is a normal path, such as `C:\...` or `\\nas\films`,
/// instead of `\\?\C:\...` or `\\?\UNC\nas\films`, which don't admit `/`.
pub fn canonical(p: &Path) -> io::Result<PathBuf> {
    let p = dunce::canonicalize(p)?;
    if cfg!(windows) {
        if let Some(share) = p.to_str().and_then(|s| s.strip_prefix(r"\\?\UNC\")) {
            return Ok(format!(r"\\{share}").into());
        }
    }
    Ok(p)
}

/// Names that Windows doesn't admit, or changes without saying so.
pub fn allowed_name(name: &str) -> bool {
    if !cfg!(windows) {
        return true;
    }
    let stem = name.split('.').next().unwrap_or_default().trim_end();
    let device = ["CON", "PRN", "AUX", "NUL"]
        .iter()
        .any(|d| stem.eq_ignore_ascii_case(d))
        || (stem.len() == 4
            && stem.is_char_boundary(3)
            && ["COM", "LPT"]
                .iter()
                .any(|d| stem[..3].eq_ignore_ascii_case(d))
            && stem.ends_with(|c: char| c.is_ascii_digit()));
    !device
        && !name.contains(['<', '>', ':', '"', '\\', '|', '?', '*'])
        && !name.contains(|c: char| c.is_control())
        && !name.ends_with(['.', ' '])
}

pub fn read_exact_at(mut file: &File, buf: &mut [u8], at: u64) -> io::Result<()> {
    file.seek(SeekFrom::Start(at))?;
    file.read_exact(buf)
}

/// A program that runs without showing a terminal window.
pub fn command(program: impl AsRef<std::ffi::OsStr>) -> std::process::Command {
    #[allow(unused_mut)]
    let mut c = std::process::Command::new(program);
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        c.creation_flags(windows_sys::Win32::System::Threading::CREATE_NO_WINDOW);
    }
    c
}

pub use system::{can_write, private, space, suspend};

#[cfg(unix)]
mod system {
    use nix::{
        sys::signal::{kill, Signal},
        unistd::{access, AccessFlags, Pid},
    };
    use std::{fs::OpenOptions, os::unix::fs::OpenOptionsExt, path::Path};

    /// Free and total bytes of its disk. Block counts are 32 bits wide on macOS and 64 on Linux.
    #[allow(clippy::unnecessary_cast)]
    pub fn space(p: &Path) -> Option<(u64, u64)> {
        let s = nix::sys::statvfs::statvfs(p).ok()?;
        let unit = s.fragment_size() as u64;
        Some((s.blocks_available() as u64 * unit, s.blocks() as u64 * unit))
    }
    pub fn can_write(p: &Path) -> bool {
        access(p, AccessFlags::W_OK).is_ok()
    }
    /// For a new file that only its owner can read.
    pub fn private(options: &mut OpenOptions) -> &mut OpenOptions {
        options.mode(0o600)
    }
    /// Stops a program for a while, or lets it go on. Returns whether it could.
    pub fn suspend(child: &tokio::process::Child, stop: bool) -> bool {
        let signal = if stop {
            Signal::SIGSTOP
        } else {
            Signal::SIGCONT
        };
        child
            .id()
            .is_some_and(|p| kill(Pid::from_raw(p as i32), signal).is_ok())
    }
}

#[cfg(windows)]
mod system {
    use std::{
        fs::OpenOptions,
        os::windows::{ffi::OsStrExt, fs::OpenOptionsExt},
        path::Path,
    };
    use windows_sys::Win32::{
        Foundation::HANDLE,
        Storage::FileSystem::{
            GetDiskFreeSpaceExW, FILE_ADD_FILE, FILE_APPEND_DATA, FILE_FLAG_BACKUP_SEMANTICS,
        },
    };

    #[link(name = "ntdll")]
    extern "system" {
        fn NtSuspendProcess(process: HANDLE) -> i32;
        fn NtResumeProcess(process: HANDLE) -> i32;
    }

    /// Free and total bytes of its disk.
    pub fn space(p: &Path) -> Option<(u64, u64)> {
        let wide: Vec<u16> = p.as_os_str().encode_wide().chain([0]).collect();
        let (mut free, mut total) = (0u64, 0u64);
        // SAFETY: the name ends in zero and the numbers outlive the call.
        let ok = unsafe {
            GetDiskFreeSpaceExW(wide.as_ptr(), &mut free, &mut total, std::ptr::null_mut())
        };
        (ok != 0).then_some((free, total))
    }
    /// Asks for the permission without using it. The read-only mark of a folder means nothing here.
    pub fn can_write(p: &Path) -> bool {
        let access = if p.is_dir() {
            FILE_ADD_FILE
        } else {
            FILE_APPEND_DATA
        };
        OpenOptions::new()
            .access_mode(access)
            .custom_flags(FILE_FLAG_BACKUP_SEMANTICS)
            .open(p)
            .is_ok()
    }
    /// The folder of each user is already closed to the others.
    pub fn private(options: &mut OpenOptions) -> &mut OpenOptions {
        options
    }
    /// Stops a program for a while, or lets it go on. Returns whether it could.
    pub fn suspend(child: &tokio::process::Child, stop: bool) -> bool {
        child.raw_handle().is_some_and(|h| {
            // SAFETY: the handle belongs to `child`, which is alive during the call.
            let status = unsafe {
                if stop {
                    NtSuspendProcess(h as HANDLE)
                } else {
                    NtResumeProcess(h as HANDLE)
                }
            };
            status >= 0
        })
    }
}

/// Address of this computer in Tailscale, if it is connected.
pub fn tailscale() -> Option<std::net::Ipv4Addr> {
    // Nothing is sent: it only asks which of its addresses would be used to reach Tailscale's own.
    let socket = std::net::UdpSocket::bind("0.0.0.0:0").ok()?;
    socket.connect("100.100.100.100:53").ok()?;
    match socket.local_addr().ok()?.ip() {
        std::net::IpAddr::V4(ip) if in_tailscale(ip) => Some(ip),
        _ => None,
    }
}

/// The range that it uses, 100.64.0.0/10.
fn in_tailscale(ip: std::net::Ipv4Addr) -> bool {
    let [a, b, ..] = ip.octets();
    a == 100 && (64..128).contains(&b)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn paths_are_text_with_slashes() {
        if cfg!(windows) {
            assert_eq!(text(Path::new(r"C:\Films\A.mkv")), "C:/Films/A.mkv");
            assert_eq!(text(&path("C:/Films").join("A.mkv")), "C:/Films/A.mkv");
            assert_eq!(text(Path::new(r"D:\")), "D:");
            assert!(path("D:").is_absolute());
            assert_eq!(text(&path("D:").join("A.mkv")), "D:/A.mkv");
            assert_eq!(text(Path::new(r"\\nas\films\A.mkv")), "//nas/films/A.mkv");
            assert!(path("//nas/films/A.mkv").starts_with(r"\\nas\films"));
        } else {
            // There a backslash is one more letter.
            assert_eq!(text(Path::new(r"/films/a\b.mkv")), r"/films/a\b.mkv");
            assert_eq!(text(&path("/films").join("A.mkv")), "/films/A.mkv");
        }
    }

    #[test]
    fn names_depend_on_the_system() {
        for name in [
            "CON",
            "nul.txt",
            "com1.jpg",
            "a:b",
            "what?.mkv",
            "end.",
            r"a\b",
        ] {
            assert_eq!(allowed_name(name), !cfg!(windows), "{name}");
        }
        for name in ["Console.mkv", "comb.jpg", "a (2).jpg", ".hidden", "Año.mp3"] {
            assert!(allowed_name(name), "{name}");
        }
    }

    #[test]
    fn knows_what_can_be_written() {
        let d = tempfile::tempdir().unwrap();
        assert!(can_write(d.path()));
        assert!(!can_write(&d.path().join("missing")));
        assert!(space(d.path()).is_some_and(|(free, total)| free <= total && total > 0));
    }

    #[test]
    fn knows_the_addresses_of_tailscale() {
        for (ip, is) in [
            ("100.64.0.1", true),
            ("100.127.255.254", true),
            ("100.128.0.1", false),
            ("100.63.0.1", false),
            ("192.168.1.2", false),
        ] {
            assert_eq!(in_tailscale(ip.parse().unwrap()), is, "{ip}");
        }
    }
}
