use crate::catalog::Locations;
use disk_usage::{Control, Tree, scan};
use std::ffi::CString;
use std::fs::{self, File, Metadata};
use std::os::fd::AsRawFd;
use std::os::unix::fs::{MetadataExt, OpenOptionsExt};
use std::path::{Path, PathBuf};

const CHANGED: &str = "项目或上级文件夹已经变化，请重新查找";
#[derive(Clone, Copy, Eq, PartialEq, Debug)]
struct Identity(u64, u64);

impl From<&Metadata> for Identity {
    fn from(m: &Metadata) -> Self {
        Self(m.dev(), m.ino())
    }
}

#[derive(Clone, Copy, Eq, PartialEq, Debug)]
pub struct Stamp {
    parent: Identity,
    object: Identity,
    modified: (i64, i64),
    changed: (i64, i64),
    directory: bool,
    size: u64,
    allocated: u64,
}

impl Stamp {
    pub fn read(path: &Path) -> Result<Self, String> {
        let parent = path.parent().ok_or(CHANGED)?;
        let meta = fs::symlink_metadata(path).map_err(|e| e.to_string())?;
        let dir = fs::symlink_metadata(parent).map_err(|e| e.to_string())?;
        if !(meta.is_file() || meta.is_dir())
            || !dir.is_dir()
            || meta.dev() != dir.dev()
            || fs::canonicalize(path).as_deref().ok() != Some(path)
        {
            return Err(CHANGED.into());
        }
        Ok(Self {
            parent: (&dir).into(),
            object: (&meta).into(),
            modified: (meta.mtime(), meta.mtime_nsec()),
            changed: (meta.ctime(), meta.ctime_nsec()),
            directory: meta.is_dir(),
            size: meta.len(),
            allocated: meta.blocks().saturating_mul(512),
        })
    }

    pub fn check(&self, path: &Path) -> Result<(), String> {
        if Self::read(path).ok().as_ref() != Some(self) {
            return Err(format!("{} — {CHANGED}", path.display()));
        }
        Ok(())
    }
}

pub struct Snapshot {
    pub stamp: Stamp,
    tree: Option<Tree>,
}

impl Snapshot {
    pub fn read(path: &Path, control: &Control) -> Result<Self, String> {
        let stamp = Stamp::read(path)?;
        let tree = if stamp.directory {
            let tree = scan(path, control).map_err(|e| e.to_string())?;
            if tree.root() != path
                || tree.totals.inaccessible > 0
                || tree.totals.other_mounts > 0
                || !tree.issues.is_empty()
            {
                return Err("目录中有不可读取的项目或其他挂载卷，已保护".into());
            }
            stamp.check(path)?;
            Some(tree)
        } else {
            None
        };
        Ok(Self { stamp, tree })
    }

    pub fn bytes(&self) -> u64 {
        self.tree
            .as_ref()
            .map(|t| t.totals.allocated)
            .unwrap_or(self.stamp.allocated)
    }

    pub fn check(&self, path: &Path) -> Result<(), String> {
        self.stamp.check(path)?;
        if let Some(original) = &self.tree {
            let current =
                scan(path, &Control::default()).map_err(|e| format!("{} — {e}", path.display()))?;
            if !original.same_entries(&current) {
                return Err(format!("{} — {CHANGED}", path.display()));
            }
        }
        Ok(())
    }
}

pub struct Receipt {
    pub original: PathBuf,
    destination: PathBuf,
    previous: Stamp,
    moved: Stamp,
}

impl Receipt {
    pub fn capture(
        original: &Path,
        previous: Stamp,
        destination: PathBuf,
        layout: &Locations,
    ) -> Result<Self, String> {
        let moved = Stamp::read(&destination)?;
        if !layout.trash(&destination)
            || moved.object != previous.object
            || moved.directory != previous.directory
        {
            return Err("无法确认废纸篓中的项目，请在访达中还原".into());
        }
        Ok(Self {
            original: original.to_owned(),
            destination,
            previous,
            moved,
        })
    }

    pub fn restore(&self) -> Result<(), String> {
        // The returned URL grants access to this item, not the entire Trash.
        // Keep the destination anchored and disallow symlinks and replacement.
        #[cfg(target_os = "macos")]
        let name =
            CString::new(self.destination.as_os_str().as_encoded_bytes()).map_err(|_| CHANGED)?;
        #[cfg(target_os = "linux")]
        let (from, name) = open_parent(&self.destination, self.moved.parent)?;
        let (to, target) = open_parent(&self.original, self.previous.parent)?;
        // Finder can attach Trash metadata asynchronously (ctime and allocated
        // blocks change). Only accept the same item, parent, type and contents.
        let current = Stamp::read(&self.destination)?;
        if current.object != self.moved.object
            || current.parent != self.moved.parent
            || current.directory != self.moved.directory
            || current.size != self.moved.size
            || current.modified != self.moved.modified
        {
            return Err("废纸篓中的项目发生变化，未还原".into());
        }
        #[cfg(target_os = "macos")]
        const RENAME_NOFOLLOW_ANY: libc::c_uint = 0x10; // Darwin sys/stdio.h
        #[cfg(target_os = "macos")]
        // SAFETY: both names and the original parent descriptor live through the call.
        let status = unsafe {
            libc::renameatx_np(
                libc::AT_FDCWD,
                name.as_ptr(),
                to.as_raw_fd(),
                target.as_ptr(),
                libc::RENAME_EXCL | RENAME_NOFOLLOW_ANY,
            )
        };
        #[cfg(target_os = "linux")]
        // SAFETY: same as the macOS call with the platform's no-overwrite flag.
        let status = unsafe {
            libc::renameat2(
                from.as_raw_fd(),
                name.as_ptr(),
                to.as_raw_fd(),
                target.as_ptr(),
                libc::RENAME_NOREPLACE,
            )
        };
        if status == 0 {
            return Ok(());
        }
        let err = std::io::Error::last_os_error();
        if err.kind() == std::io::ErrorKind::AlreadyExists {
            return Err("原位置已有同名项目，未覆盖。请在访达中处理后重试".into());
        }
        Err(err.to_string())
    }
}

fn open_parent(path: &Path, expected: Identity) -> Result<(File, CString), String> {
    let parent = path.parent().ok_or(CHANGED)?;
    #[cfg(target_os = "macos")]
    let flags = libc::O_NOFOLLOW_ANY | libc::O_DIRECTORY;
    #[cfg(not(target_os = "macos"))]
    let flags = libc::O_NOFOLLOW | libc::O_DIRECTORY;
    let directory = File::options()
        .read(true)
        .custom_flags(flags)
        .open(parent)
        .map_err(|e| e.to_string())?;
    if Identity::from(&directory.metadata().map_err(|e| e.to_string())?) != expected
        || fs::canonicalize(parent).as_deref().ok() != Some(parent)
    {
        return Err(CHANGED.into());
    }
    let name =
        CString::new(path.file_name().ok_or(CHANGED)?.as_encoded_bytes()).map_err(|_| CHANGED)?;
    Ok((directory, name))
}
