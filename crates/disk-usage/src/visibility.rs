//! Finder visibility uses one BSD flag. A filename is never rewritten.
//! Mutations accept only reviewed IDs and keep the original flags intact.
use serde::Serialize;
use std::collections::HashSet;
use std::fs::{self, Metadata};
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};

#[cfg(target_os = "macos")]
const HIDDEN: u32 = libc::UF_HIDDEN;
#[cfg(not(target_os = "macos"))]
const HIDDEN: u32 = 0x8000;
const STALE: &str = "项目或隐藏状态已变化，请刷新后重试";

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
struct Identity {
    device: u64,
    inode: u64,
    directory: bool,
    flags: u32,
}

impl Identity {
    fn new(m: &Metadata) -> Self {
        #[cfg(target_os = "macos")]
        let flags = std::os::macos::fs::MetadataExt::st_flags(m);
        #[cfg(not(target_os = "macos"))]
        let flags = 0;
        Self {
            device: m.dev(),
            inode: m.ino(),
            directory: m.is_dir(),
            flags,
        }
    }

    fn flagged(self) -> bool {
        self.flags & HIDDEN != 0
    }
    fn with_hidden(self, hidden: bool) -> u32 {
        if hidden {
            self.flags | HIDDEN
        } else {
            self.flags & !HIDDEN
        }
    }
}

fn protect(path: &Path) -> bool {
    if path.parent().is_none()
        || path.parent() == Some(Path::new("/"))
        || path.parent() == Some(Path::new("/Users"))
        || path.parent() == Some(Path::new("/Volumes"))
    {
        return true;
    }
    if [
        "/System",
        "/usr",
        "/bin",
        "/sbin",
        "/dev",
        "/Library",
        "/private/etc",
        "/private/var/db",
        "/private/var/root",
    ]
    .iter()
    .any(|p| path.starts_with(p))
    {
        return true;
    }
    if std::env::current_exe().is_ok_and(|p| p.starts_with(path))
        || std::env::home_dir().is_some_and(|p| p.starts_with(path))
    {
        return true;
    }
    path.ancestors().any(|parent| {
        let Some(name) = parent.file_name().and_then(|p| p.to_str()) else {
            return false;
        };
        let lower = name.to_lowercase();
        matches!(
            lower.as_str(),
            ".trash" | ".trashes" | ".timemachine" | "backups.backupdb"
        ) || (parent != path
            && [".app", ".framework", ".photoslibrary"]
                .iter()
                .any(|ext| lower.ends_with(ext)))
    })
}

#[derive(Serialize)]
pub struct Item {
    pub id: usize,
    pub path: PathBuf,
    pub directory: bool,
    pub dotted: bool,
    pub hidden: bool,
    pub disabled: Option<String>,
    #[serde(skip)]
    identity: Option<Identity>,
}

impl Item {
    fn inspect(id: usize, path: PathBuf) -> Self {
        let dotted = path
            .file_name()
            .is_some_and(|s| s.as_encoded_bytes().starts_with(b"."));
        let mut item = Self {
            id,
            path,
            directory: false,
            dotted,
            hidden: false,
            disabled: None,
            identity: None,
        };
        let path = &item.path;
        let check = (|| -> Result<Identity, String> {
            if !path.is_absolute()
                || path.to_str().is_none()
                || path
                    .components()
                    .any(|p| matches!(p, std::path::Component::ParentDir))
            {
                return Err("路径无效".into());
            }
            let m = fs::symlink_metadata(path).map_err(|e| e.to_string())?;
            if !m.is_file() && !m.is_dir() {
                return Err("跳过符号链接或特殊文件".into());
            }
            let identity = Identity::new(&m);
            item.directory = identity.directory;
            item.hidden = identity.flagged();
            if fs::canonicalize(path).as_deref().ok() != Some(path) {
                return Err("请直接选择原始路径".into());
            }
            if protect(path) {
                return Err("系统位置或受保护的项目".into());
            }
            if m.is_file() && m.nlink() > 1 {
                return Err("硬链接共享同一隐藏标记，已跳过".into());
            }
            if dotted {
                return Err("名称以点开头，可在访达中全局显示".into());
            }
            Ok(identity)
        })();
        match check {
            Ok(identity) => item.identity = Some(identity),
            Err(message) => item.disabled = Some(message),
        }
        item
    }

    fn change(&mut self, hidden: bool) -> Result<(), String> {
        let before = self.identity.ok_or("此项目不可更改")?;
        if before.flagged() == hidden {
            return Ok(());
        }
        let expected = before.with_hidden(hidden);
        set_flags(&self.path, before, expected)?;
        self.identity = Some(Identity {
            flags: expected,
            ..before
        });
        self.hidden = hidden;
        Ok(())
    }
}

#[cfg(target_os = "macos")]
fn set_flags(path: &Path, before: Identity, flags: u32) -> Result<(), String> {
    use std::os::fd::AsRawFd;
    use std::os::unix::fs::OpenOptionsExt;
    if protect(path) {
        return Err(STALE.into());
    }
    let file = fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW_ANY | libc::O_NONBLOCK)
        .open(path)
        .map_err(|e| e.to_string())?;
    let stat = file.metadata().map_err(|e| e.to_string())?;
    if Identity::new(&stat) != before || (stat.is_file() && stat.nlink() != 1) {
        return Err(STALE.into());
    }
    // SAFETY: the descriptor remains open throughout, and the only change to
    // the just-verified flags is UF_HIDDEN. No shell or user-controlled command.
    if unsafe { libc::fchflags(file.as_raw_fd(), flags) } != 0 {
        return Err(std::io::Error::last_os_error().to_string());
    }
    let after = Identity::new(&file.metadata().map_err(|e| e.to_string())?);
    if after.flags != flags
        || fs::symlink_metadata(path).ok().map(|m| Identity::new(&m)) != Some(after)
    {
        return Err(STALE.into());
    }
    Ok(())
}
#[cfg(not(target_os = "macos"))]
fn set_flags(_: &Path, _: Identity, _: u32) -> Result<(), String> {
    Err("需要 macOS".into())
}

#[derive(Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Visibility {
    pub generation: u64,
    pub items: Vec<Item>,
    pub changed: usize,
    pub errors: Vec<String>,
    pub undo_count: usize,
    #[serde(skip)]
    undo: Vec<(usize, bool)>,
}

impl Visibility {
    pub fn inspect(&mut self, paths: Vec<PathBuf>) {
        let mut seen = HashSet::new();
        self.items = paths
            .into_iter()
            .filter(|path| seen.insert(path.clone()))
            .enumerate()
            .map(|(i, path)| Item::inspect(i, path))
            .collect();
        self.generation += 1;
        self.errors.clear();
        self.changed = 0;
        self.undo.clear();
        self.undo_count = 0;
    }

    pub fn apply(&mut self, generation: u64, ids: &[usize], hidden: bool) -> Result<(), String> {
        if generation != self.generation {
            return Err(STALE.into());
        }
        if ids.is_empty() || ids.iter().any(|&i| i >= self.items.len()) {
            return Err("请选择文件或文件夹".into());
        }
        self.errors.clear();
        let mut undo = Vec::new();
        for &id in ids {
            let item = &mut self.items[id];
            if item.hidden == hidden {
                continue;
            }
            match item.change(hidden) {
                Ok(()) => undo.push((id, !hidden)),
                Err(e) => self.errors.push(format!("{} — {e}", item.path.display())),
            }
        }
        self.generation += 1;
        self.changed = undo.len();
        if !undo.is_empty() {
            self.undo = undo;
        }
        self.undo_count = self.undo.len();
        Ok(())
    }

    pub fn undo(&mut self, generation: u64) -> Result<(), String> {
        if self.generation != generation || self.undo.is_empty() {
            return Err("没有可撤销的显隐操作".into());
        }
        self.changed = 0;
        self.errors.clear();
        self.undo.retain(|&(i, hidden)| {
            let item = &mut self.items[i];
            match item.change(hidden) {
                Ok(()) => {
                    self.changed += 1;
                    false
                }
                Err(e) => {
                    self.errors.push(format!("{} — {e}", item.path.display()));
                    true
                }
            }
        });
        self.generation += 1;
        self.undo_count = self.undo.len();
        Ok(())
    }
}

#[cfg(all(test, target_os = "macos"))]
mod tests {
    use super::*;
    use std::os::unix::fs::symlink;
    fn temporary() -> tempfile::TempDir {
        tempfile::tempdir().unwrap()
    }

    #[test]
    fn flags_change_without_renaming_and_undo_the_last_batch_only() {
        let dir = temporary();
        let base = dir.path().canonicalize().unwrap();
        let file = base.join("两 份 \\ 文件.txt");
        let folder = base.join("folder");
        fs::create_dir(&folder).unwrap();
        fs::write(&file, b"first").unwrap();
        let original = Identity::new(&fs::metadata(&file).unwrap());
        let mut v = Visibility::default();
        v.inspect(vec![file.clone(), folder.clone(), folder.clone()]);
        assert_eq!(v.items.len(), 2);
        v.apply(v.generation, &[0], true).unwrap();
        assert_eq!(v.changed, 1, "{:?}", v.errors);
        v.apply(v.generation, &[0, 1], true).unwrap();
        assert_eq!(v.changed, 1);
        v.undo(v.generation).unwrap();
        assert!(v.items[0].hidden && !v.items[1].hidden);
        v.apply(v.generation, &[0], false).unwrap();
        assert_eq!(Identity::new(&fs::metadata(&file).unwrap()), original);
        assert_eq!(fs::read(file).unwrap(), b"first");
    }

    #[test]
    fn links_dots_and_swapped_objects_cannot_change_another_target() {
        let dir = temporary();
        let base = dir.path().canonicalize().unwrap();
        let file = base.join("item");
        let dot = base.join(".env");
        let link = base.join("linked");
        fs::write(&file, b"old").unwrap();
        fs::write(&dot, b"private").unwrap();
        symlink(&file, &link).unwrap();
        let mut v = Visibility::default();
        v.inspect(vec![dot.clone(), link, file.clone()]);
        assert!(v.items[0].disabled.is_some() && v.items[1].disabled.is_some());
        fs::rename(&file, base.join("original")).unwrap();
        fs::write(&file, b"new").unwrap();
        v.apply(v.generation, &[2], true).unwrap();
        assert_eq!(v.changed, 0);
        assert_eq!(v.errors.len(), 1);
        assert!(!Identity::new(&fs::metadata(&file).unwrap()).flagged());
        assert!(dot.exists());
        let generation = v.generation;
        v.inspect(vec![file]);
        assert!(v.apply(generation, &[0], true).is_err());
    }

    #[test]
    fn protected_locations_and_hard_links_cannot_be_hidden() {
        let dir = temporary();
        let base = dir.path().canonicalize().unwrap();
        let file = base.join("one");
        let hard = base.join("two");
        let trash = base.join(".Trash");
        fs::write(&file, b"do not hide").unwrap();
        fs::hard_link(&file, &hard).unwrap();
        fs::create_dir(&trash).unwrap();
        let nested = trash.join("test");
        fs::write(&nested, b"keep").unwrap();
        let mut v = Visibility::default();
        assert!(protect(Path::new("/System")));
        v.inspect(vec![file.clone(), hard, trash, nested]);
        assert!(v.items.iter().all(|item| item.disabled.is_some()));
        v.apply(v.generation, &[0, 1, 2, 3], true).unwrap();
        assert_eq!(v.changed, 0);
        assert_eq!(v.errors.len(), 4);
        assert!(!Identity::new(&fs::metadata(file).unwrap()).flagged());
    }
}
