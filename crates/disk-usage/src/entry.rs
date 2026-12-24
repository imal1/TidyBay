use crate::scan::Control;
use serde::Serialize;
use std::ffi::OsString;
use std::fs::{self, Metadata};
use std::io;
use std::os::unix::fs::MetadataExt;
use std::path::Path;

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Kind {
    Directory,
    File,
    Symlink,
    Other,
    Unknown,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(crate) struct Stamp {
    pub device: u64,
    pub inode: u64,
    pub modified: i64,
    pub nanos: u32,
    pub kind: Kind,
}

impl Stamp {
    pub fn from_stat(meta: &Metadata) -> Self {
        let kind = if meta.is_dir() {
            Kind::Directory
        } else if meta.is_file() {
            Kind::File
        } else if meta.is_symlink() {
            Kind::Symlink
        } else {
            Kind::Other
        };
        Self {
            device: meta.dev(),
            inode: meta.ino(),
            modified: meta.mtime(),
            nanos: meta.mtime_nsec() as u32,
            kind,
        }
    }
}

#[derive(Clone, Debug)]
pub(crate) struct Attributes {
    pub stamp: Stamp,
    pub logical: u64,
    pub allocated: u64,
    pub links: u64,
    pub clone_id: Option<u64>,
}

impl Attributes {
    pub fn stat(path: &Path) -> io::Result<Self> {
        let meta = fs::symlink_metadata(path)?;
        Ok(Self {
            stamp: Stamp::from_stat(&meta),
            logical: meta.len(),
            allocated: meta.blocks().saturating_mul(512),
            links: meta.nlink(),
            clone_id: None,
        })
    }
}

pub(crate) struct Entry {
    pub name: OsString,
    pub attributes: io::Result<Attributes>,
}

#[derive(Default)]
pub(crate) struct Reader {
    #[cfg(target_os = "macos")]
    pub buffer: Vec<u8>,
}

impl Reader {
    pub fn read(&mut self, path: &Path, control: &Control) -> io::Result<Vec<Entry>> {
        #[cfg(not(target_os = "macos"))]
        control.allow_directory(path)?;
        #[cfg(target_os = "macos")]
        match self.bulk(path, control) {
            Ok(entries) => return Ok(entries),
            // Fall back only when the filesystem rejects bulk attributes.
            // A directory that turned into a symlink must never be reopened
            // through the path-following read_dir fallback.
            Err(error)
                if matches!(
                    error.raw_os_error(),
                    Some(
                        libc::EINVAL
                            | libc::ERANGE
                            | libc::ENOTSUP
                            | libc::ENOSYS
                            | libc::EOPNOTSUPP
                    )
                ) || error.kind() == io::ErrorKind::InvalidData =>
            {
                let resolved = fs::canonicalize(path)?;
                if resolved != path {
                    return Err(io::Error::from_raw_os_error(libc::ELOOP));
                }
            }
            Err(error) => return Err(error),
        }
        let mut entries = Vec::new();
        for child in fs::read_dir(path)? {
            control.check()?;
            let child = child?;
            entries.push(Entry {
                name: child.file_name(),
                attributes: Attributes::stat(&child.path()),
            });
        }
        Ok(entries)
    }
}
