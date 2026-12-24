//! Darwin packs variable-length attribute groups on 4-byte field boundaries.
//! Only the syscall uses raw pointers. Parse each record inside its own bounds.
use crate::entry::{Attributes, Entry, Kind, Reader, Stamp};
use crate::scan::Control;
use libc::*;
use std::ffi::OsStr;
use std::fs::OpenOptions;
use std::io::{self, Error, ErrorKind};
use std::os::unix::{ffi::OsStrExt, fs::OpenOptionsExt, io::AsRawFd};
use std::path::Path;

const ERROR: u32 = 0x2000_0000; // ATTR_CMN_ERROR
const FIRMLINK: u32 = 0x0080_0000; // SF_FIRMLINK
const COMMON: u32 = ATTR_CMN_NAME
    | ATTR_CMN_DEVID
    | ATTR_CMN_OBJTYPE
    | ATTR_CMN_MODTIME
    | ATTR_CMN_FLAGS
    | ATTR_CMN_FILEID;
const FILE: u32 = ATTR_FILE_LINKCOUNT | ATTR_FILE_TOTALSIZE | ATTR_FILE_ALLOCSIZE;
const EXTENDED: u32 = ATTR_CMNEXT_CLONEID | ATTR_CMNEXT_EXT_FLAGS;

fn malformed() -> Error {
    Error::new(ErrorKind::InvalidData, "无效的目录属性记录")
}

struct Fields<'a> {
    record: &'a [u8],
    pos: usize,
}

impl Fields<'_> {
    fn bytes<const N: usize>(&mut self) -> io::Result<[u8; N]> {
        let field = self
            .record
            .get(self.pos..self.pos + N)
            .ok_or_else(malformed)?;
        self.pos += N;
        Ok(field.try_into().unwrap())
    }
    fn u32(&mut self) -> io::Result<u32> {
        Ok(u32::from_ne_bytes(self.bytes()?))
    }
    fn u64(&mut self) -> io::Result<u64> {
        Ok(u64::from_ne_bytes(self.bytes()?))
    }
}

fn parse(record: &[u8], parent: &Path) -> io::Result<Entry> {
    let mut fields = Fields { record, pos: 4 };
    let common = fields.u32()?;
    let _volume = fields.u32()?;
    let directory = fields.u32()?;
    let file = fields.u32()?;
    let extra = fields.u32()?;
    let code = if common & ERROR != 0 {
        fields.u32()?
    } else {
        0
    };
    if common & ATTR_CMN_NAME == 0 {
        return Err(malformed());
    }
    let base = fields.pos;
    let offset = fields.u32()? as usize;
    let len = fields.u32()? as usize;
    let raw = record
        .get(base + offset..base + offset + len)
        .ok_or_else(malformed)?;
    let raw = raw.strip_suffix(&[0]).ok_or_else(malformed)?;
    if raw.is_empty() || raw == b"." || raw == b".." || raw.contains(&b'/') || raw.contains(&0) {
        return Err(malformed());
    }
    let name = OsStr::from_bytes(raw).to_owned();
    let stat = || Attributes::stat(&parent.join(&name));
    let attributes = if code != 0 {
        Err(Error::from_raw_os_error(code as i32))
    } else if common & COMMON != COMMON {
        stat()
    } else {
        let device = fields.u32()? as u64;
        let kind = match fields.u32()? {
            1 => Kind::File,
            2 => Kind::Directory,
            5 => Kind::Symlink,
            _ => Kind::Other,
        };
        let modified = fields.u64()? as i64;
        let nanos = fields.u64()? as u32;
        let flags = fields.u32()?;
        let inode = fields.u64()?;
        let mount =
            directory & ATTR_DIR_MOUNTSTATUS != 0 && fields.u32()? & DIR_MNTSTATUS_MNTPOINT != 0;
        // The kernel returns the underlying directory's attributes for both cases.
        if mount || flags & FIRMLINK != 0 || (kind != Kind::Directory && file & FILE != FILE) {
            stat()
        } else {
            let mut result = Attributes {
                stamp: Stamp {
                    device,
                    inode,
                    modified,
                    nanos,
                    kind,
                },
                logical: 0,
                allocated: 0,
                links: 1,
                clone_id: None,
            };
            if kind != Kind::Directory {
                result.links = fields.u32()? as u64;
                result.logical = fields.u64()?;
                result.allocated = fields.u64()?;
                if extra & EXTENDED == EXTENDED && kind == Kind::File {
                    let clone_id = fields.u64()?;
                    let extended_flags = fields.u64()?;
                    if clone_id != 0 && extended_flags & 1 != 0 {
                        // EF_MAY_SHARE_BLOCKS
                        result.clone_id = Some(clone_id);
                    }
                }
            }
            Ok(result)
        }
    };
    Ok(Entry { name, attributes })
}

impl Reader {
    pub fn bulk(&mut self, path: &Path, control: &Control) -> io::Result<Vec<Entry>> {
        self.bulk_limited(path, control, usize::MAX)
    }

    // Background reads may only retain a small directory. If a batch would
    // exceed that budget the foreground scan will read this folder normally.
    pub fn bulk_limited(
        &mut self,
        path: &Path,
        control: &Control,
        limit: usize,
    ) -> io::Result<Vec<Entry>> {
        control.check()?;
        control.allow_directory(path)?;
        let directory = match OpenOptions::new()
            .read(true)
            .custom_flags(O_DIRECTORY | O_NOFOLLOW_ANY)
            .open(path)
        {
            Ok(directory) => directory,
            // EPERM can mean macOS privacy protection. It requires Full Disk
            // Access, never an administrator retry.
            Err(error) if error.raw_os_error() == Some(EACCES) && control.claim_authorization() => {
                crate::authorization::open_readonly(path, control)?
            }
            Err(error) => return Err(error),
        };
        let mut attrs = attrlist {
            bitmapcount: ATTR_BIT_MAP_COUNT,
            reserved: 0,
            commonattr: ATTR_CMN_RETURNED_ATTRS | ERROR | COMMON,
            volattr: 0,
            dirattr: ATTR_DIR_MOUNTSTATUS,
            fileattr: FILE,
            forkattr: EXTENDED,
        };
        self.buffer.resize(128 * 1024, 0);
        let mut entries = Vec::new();
        loop {
            control.check()?;
            // SAFETY: the descriptor stays open and both buffers are exclusively
            // borrowed and valid for the entire synchronous system call.
            let count = unsafe {
                getattrlistbulk(
                    directory.as_raw_fd(),
                    (&raw mut attrs).cast(),
                    self.buffer.as_mut_ptr().cast(),
                    self.buffer.len(),
                    FSOPT_ATTR_CMN_EXTENDED as u64,
                )
            };
            if count < 0 {
                return Err(Error::last_os_error());
            }
            if count == 0 {
                return Ok(entries);
            }
            if count as usize > limit - entries.len() {
                return Err(Error::from_raw_os_error(EOVERFLOW));
            }
            let mut rest = self.buffer.as_slice();
            for _ in 0..count {
                let len =
                    u32::from_ne_bytes(rest.first_chunk().copied().ok_or_else(malformed)?) as usize;
                let record = rest.get(..len).ok_or_else(malformed)?;
                entries.push(parse(record, path)?);
                rest = &rest[len..];
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::os::unix::fs::symlink;

    #[test]
    fn bulk_matches_lstat_on_real_entries() {
        let dir = tempfile::tempdir().unwrap();
        let root = &fs::canonicalize(dir.path()).unwrap();
        fs::write(root.join("文档 1"), vec![42; 18000]).unwrap();
        fs::hard_link(root.join("文档 1"), root.join("第二份")).unwrap();
        fs::create_dir(root.join("empty")).unwrap();
        symlink("文档 1", root.join("link")).unwrap();
        let entries = Reader::default().bulk(root, &Control::default()).unwrap();
        assert_eq!(entries.len(), 4);
        for item in entries {
            let attr = item.attributes.unwrap();
            let actual = Attributes::stat(&root.join(&item.name)).unwrap();
            assert_eq!(attr.stamp, actual.stamp, "{:?}", item.name);
            if attr.stamp.kind == Kind::File {
                assert_eq!(attr.links, actual.links);
                assert_eq!(attr.logical, actual.logical);
                assert_eq!(attr.allocated, actual.allocated);
            }
        }
    }

    #[test]
    fn read_ahead_overflow_falls_back_to_an_intact_directory() {
        let dir = tempfile::tempdir().unwrap();
        let root = fs::canonicalize(dir.path()).unwrap();
        for i in 0..12 {
            fs::write(root.join(i.to_string()), b"file").unwrap();
        }
        let mut reader = Reader::default();
        let control = Control::default();
        let error = reader.bulk_limited(&root, &control, 11).err().unwrap();
        assert_eq!(error.raw_os_error(), Some(EOVERFLOW));
        assert_eq!(reader.bulk_limited(&root, &control, 12).unwrap().len(), 12);
        assert_eq!(reader.read(&root, &control).unwrap().len(), 12);
    }

    #[test]
    fn short_and_malformed_records_are_rejected() {
        for len in 0..140 {
            for fill in [0, 255] {
                assert!(parse(&vec![fill; len], Path::new("/")).is_err());
            }
        }
    }
}
