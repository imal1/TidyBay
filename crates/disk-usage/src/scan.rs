use crate::entry::{Attributes, Entry, Kind, Reader, Stamp};
use serde::Serialize;
use std::collections::HashSet;
use std::ffi::{OsStr, OsString};
use std::fs;
use std::io::{self, Error, ErrorKind};
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::sync::{
    Mutex,
    atomic::{AtomicBool, Ordering},
};
use std::time::{Duration, Instant};

#[cfg(target_os = "macos")]
mod ahead;

#[derive(Clone, Copy, Debug, Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Totals {
    pub files: u64,
    pub folders: u64,
    pub allocated: u64,
    pub logical: u64,
    pub inaccessible: u64,
    pub other_mounts: u64,
    pub duplicate_links: u64,
    pub duplicate_clones: u64,
}

#[derive(Default, Clone, Debug, Serialize)]
pub struct Progress {
    pub totals: Totals,
    pub current: String,
}

#[derive(Default)]
pub struct Control {
    cancelled: AtomicBool,
    authorize: AtomicBool,
    // Only for broad interactive scans. Never use a partial tree to approve
    // a cleanup operation. An explicitly selected root remains accessible.
    excluded: HashSet<PathBuf>,
    progress: Mutex<Progress>,
}

impl Control {
    pub fn administrator_retry() -> Self {
        Self {
            authorize: AtomicBool::new(true),
            ..Self::default()
        }
    }

    pub(crate) fn may_authorize(&self) -> bool {
        self.authorize.load(Ordering::Acquire)
    }

    pub(crate) fn claim_authorization(&self) -> bool {
        self.authorize.swap(false, Ordering::AcqRel)
    }

    pub fn quiet_scan(mut self, selected: &Path) -> Self {
        if let Some(home) = std::env::home_dir().and_then(|p| p.canonicalize().ok()) {
            self.exclude_protected(&home, selected);
        }
        self
    }

    fn exclude_protected(&mut self, home: &Path, selected: &Path) {
        for leaf in [
            "Desktop",
            "Documents",
            "Downloads",
            ".Trash",
            "Library/Containers",
            "Library/Group Containers",
            "Library/Application Scripts",
            "Library/Mail",
            "Library/Messages",
            "Library/Safari",
            "Library/Calendars",
            "Library/Application Support/com.apple.TCC",
            "Library/Application Support/AddressBook",
            "Library/Mobile Documents",
            "Library/CloudStorage",
            "Pictures/Photos Library.photoslibrary",
        ] {
            let path = home.join(leaf);
            if path != selected && path.starts_with(selected) {
                self.excluded.insert(path);
            }
        }
    }

    pub(crate) fn allow_directory(&self, path: &Path) -> io::Result<()> {
        if !self.excluded.is_empty() && self.excluded.contains(path) {
            return Err(Error::new(
                ErrorKind::PermissionDenied,
                "已按权限设置跳过，可直接选择此目录，或在「权限指引」中调整范围",
            ));
        }
        Ok(())
    }

    pub fn cancel(&self) {
        self.cancelled.store(true, Ordering::Relaxed);
    }

    pub fn progress(&self) -> Progress {
        self.progress.lock().unwrap().clone()
    }

    pub fn check(&self) -> io::Result<()> {
        if self.cancelled.load(Ordering::Relaxed) {
            Err(Error::new(ErrorKind::Interrupted, "已取消扫描"))
        } else {
            Ok(())
        }
    }

    pub(crate) fn publish(&self, totals: Totals, path: &Path) {
        *self.progress.lock().unwrap() = Progress {
            totals,
            current: path.to_string_lossy().into_owned(),
        };
    }
}

#[derive(Debug, Clone, Copy, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum State {
    Normal,
    HardLink,
    DuplicateLink,
    Clone,
    DuplicateClone,
    Restricted,
    Unreadable,
    OtherMount,
    Revisited,
}

#[derive(Debug, Serialize)]
pub struct Issue {
    pub id: u32,
    pub path: String,
    pub message: String,
}

#[derive(Debug)]
pub(crate) struct Node {
    pub name: Box<OsStr>,
    pub stamp: Stamp,
    pub parent: u32,
    // A node and all its descendants occupy [id, end) in a single arena.
    pub end: u32,
    pub allocated: u64,
    pub logical: u64,
    pub state: State,
    pub incomplete: bool,
}

impl Node {
    pub(crate) fn new(name: OsString, stamp: Stamp, parent: u32) -> Self {
        Self {
            name: name.into_boxed_os_str(),
            stamp,
            parent,
            end: 0,
            allocated: 0,
            logical: 0,
            state: State::Normal,
            incomplete: false,
        }
    }

    pub fn is_dir(&self) -> bool {
        self.stamp.kind == Kind::Directory
    }

    pub fn package(&self) -> bool {
        self.is_dir()
            && Path::new(&self.name)
                .extension()
                .and_then(OsStr::to_str)
                .is_some_and(|extension| {
                    matches!(
                        extension.to_ascii_lowercase().as_str(),
                        "app"
                            | "framework"
                            | "bundle"
                            | "plugin"
                            | "photoslibrary"
                            | "xcodeproj"
                            | "rtfd"
                            | "pages"
                            | "key"
                            | "numbers"
                            | "playground"
                            | "xcarchive"
                    )
                })
    }
}

#[derive(Debug)]
pub struct Tree {
    pub(crate) root: PathBuf,
    pub(crate) nodes: Vec<Node>,
    pub totals: Totals,
    pub issues: Vec<Issue>,
    pub(crate) remote: Option<crate::cloud::Remote>,
}

impl Tree {
    pub fn root(&self) -> &Path {
        &self.root
    }

    /// Compare complete local snapshots before moving a bundle or its support folder.
    pub fn same_entries(&self, other: &Self) -> bool {
        self.root == other.root
            && self.remote.is_none()
            && other.remote.is_none()
            && !self.nodes[0].incomplete
            && !other.nodes[0].incomplete
            && self.nodes.len() == other.nodes.len()
            && self.nodes.iter().zip(&other.nodes).all(|(a, b)| {
                a.name == b.name
                    && a.parent == b.parent
                    && a.stamp == b.stamp
                    && a.logical == b.logical
            })
    }

    pub fn path(&self, mut id: u32) -> Option<PathBuf> {
        let mut names = Vec::new();
        while id != 0 {
            let node = self.nodes.get(id as usize)?;
            names.push(node.name.as_ref());
            id = node.parent;
        }
        let mut path = self.root.clone();
        for name in names.into_iter().rev() {
            path.push(name);
        }
        Some(path)
    }

    pub(crate) fn children(&self, id: u32) -> impl Iterator<Item = u32> + '_ {
        let end = self.nodes[id as usize].end;
        let mut child = id + 1;
        std::iter::from_fn(move || {
            if child >= end {
                return None;
            }
            let current = child;
            child = self.nodes[child as usize].end;
            Some(current)
        })
    }

    fn record_error(&mut self, id: u32, path: &Path, error: Error) {
        let node = &mut self.nodes[id as usize];
        node.state = if error.kind() == ErrorKind::PermissionDenied {
            State::Restricted
        } else {
            State::Unreadable
        };
        node.incomplete = true;
        self.totals.inaccessible += 1;
        if self.issues.len() < 128 {
            self.issues.push(Issue {
                id,
                path: path.to_string_lossy().into_owned(),
                message: error.to_string(),
            });
        }
    }

    pub(crate) fn finish(&mut self, id: u32) {
        let end = self.nodes.len() as u32;
        let node = &mut self.nodes[id as usize];
        node.end = end;
        if id != 0 {
            let (parent, allocated, logical, incomplete) =
                (node.parent, node.allocated, node.logical, node.incomplete);
            let parent = &mut self.nodes[parent as usize];
            parent.allocated = parent.allocated.saturating_add(allocated);
            parent.logical = parent.logical.saturating_add(logical);
            parent.incomplete |= incomplete;
        }
    }
}

#[derive(Default)]
struct Seen {
    directories: HashSet<(u64, u64)>,
    links: HashSet<(u64, u64)>,
    clones: HashSet<(u64, u64, u64)>,
}

impl Seen {
    fn account(&mut self, node: &mut Node, attr: &Attributes, totals: &mut Totals) {
        totals.files += 1;
        let stamp = attr.stamp;
        let hard_link = attr.links > 1 && stamp.inode != 0;
        if hard_link && !self.links.insert((stamp.device, stamp.inode)) {
            node.state = State::DuplicateLink;
            totals.duplicate_links += 1;
            return;
        }
        node.logical = attr.logical;
        totals.logical = totals.logical.saturating_add(attr.logical);
        if let Some(clone) = attr.clone_id {
            if !self.clones.insert((stamp.device, clone, attr.logical)) {
                node.state = State::DuplicateClone;
                totals.duplicate_clones += 1;
                return;
            }
            node.state = State::Clone;
        } else if hard_link {
            node.state = State::HardLink;
        }
        node.allocated = attr.allocated;
        totals.allocated = totals.allocated.saturating_add(attr.allocated);
    }
}

struct Frame {
    id: u32,
    entries: std::vec::IntoIter<Entry>,
}

fn ordered(mut entries: Vec<Entry>) -> Vec<Entry> {
    // Deterministic first occurrence for hard links and full clones.
    entries.sort_unstable_by(|a, b| a.name.cmp(&b.name));
    entries
}

/// Scan only the selected filesystem. A manually selected root may itself be a
/// symlink, but links below that root are always leaves. No file contents are read.
pub fn scan(root: &Path, control: &Control) -> io::Result<Tree> {
    std::thread::scope(|scope| scan_scoped(root, control, scope))
}

fn scan_scoped<'s, 'env>(
    root: &Path,
    control: &'env Control,
    _scope: &'s std::thread::Scope<'s, 'env>,
) -> io::Result<Tree> {
    control.check()?;
    let root = fs::canonicalize(root)?;
    #[cfg(target_os = "macos")]
    if control.may_authorize() && !crate::authorization::eligible(&root) {
        return Err(Error::other("管理员重试仅支持本地 APFS 和 HFS+ 卷"));
    }
    let stat = fs::symlink_metadata(&root)?;
    if !stat.is_dir() {
        return Err(Error::new(ErrorKind::NotADirectory, "请选择文件夹或磁盘"));
    }
    let device = stat.dev();
    let boot = cfg!(target_os = "macos") && root == Path::new("/");
    let data_device = if boot {
        fs::metadata("/System/Volumes/Data")
            .ok()
            .map(|meta| meta.dev())
    } else {
        None
    };
    let name = root.file_name().unwrap_or(root.as_os_str()).to_owned();
    let mut path = root.clone();
    let mut tree = Tree {
        root,
        nodes: vec![Node::new(name, Stamp::from_stat(&stat), 0)],
        totals: Totals::default(),
        issues: Vec::new(),
        remote: None,
    };
    let mut seen = Seen::default();
    seen.directories.insert((device, stat.ino()));
    let mut reader = Reader::default();
    control.publish(tree.totals, &path);
    let first = ordered(reader.read(&path, control)?);
    #[cfg(target_os = "macos")]
    let mut ahead = ahead::Queue::start(_scope, control, &path, &first);
    let mut stack = vec![Frame {
        id: 0,
        entries: first.into_iter(),
    }];
    let mut updated = Instant::now();

    while let Some(frame) = stack.last_mut() {
        control.check()?;
        let Some(entry) = frame.entries.next() else {
            tree.finish(frame.id);
            stack.pop();
            path.pop();
            continue;
        };
        if tree.nodes.len() >= u32::MAX as usize - 1 {
            return Err(Error::other("目录过大，请分目录扫描"));
        }
        let id = tree.nodes.len() as u32;
        path.push(&entry.name);
        if (id.is_multiple_of(256)
            || entry
                .attributes
                .as_ref()
                .is_ok_and(|a| a.stamp.kind == Kind::Directory))
            && updated.elapsed() >= Duration::from_millis(100)
        {
            control.publish(tree.totals, path.parent().unwrap_or(&tree.root));
            updated = Instant::now();
        }
        let stamp = entry.attributes.as_ref().map(|a| a.stamp).unwrap_or(Stamp {
            device: 0,
            inode: 0,
            modified: 0,
            nanos: 0,
            kind: Kind::Unknown,
        });
        tree.nodes.push(Node::new(entry.name, stamp, frame.id));
        let node = &mut tree.nodes[id as usize];
        match entry.attributes {
            Err(error) => tree.record_error(id, &path, error),
            Ok(_)
                if (stamp.device != device && Some(stamp.device) != data_device)
                    || (boot && path == Path::new("/System/Volumes/Data")) =>
            {
                node.incomplete = true;
                node.state = State::OtherMount;
                tree.totals.other_mounts += 1;
            }
            Ok(_) if node.is_dir() => {
                tree.totals.folders += 1;
                if stamp.inode != 0 && !seen.directories.insert((stamp.device, stamp.inode)) {
                    node.state = State::Revisited;
                    node.incomplete = true;
                } else {
                    #[cfg(target_os = "macos")]
                    let cached = ahead.as_mut().and_then(|queue| {
                        queue.take(&path, frame.entries.as_slice(), stamp.device)
                    });
                    #[cfg(not(target_os = "macos"))]
                    let cached: Option<io::Result<Vec<Entry>>> = None;
                    let entries = match cached {
                        Some(entries) => entries,
                        None => reader.read(&path, control).map(ordered),
                    };
                    match entries {
                        Ok(entries) => {
                            stack.push(Frame {
                                id,
                                entries: entries.into_iter(),
                            });
                            continue;
                        }
                        Err(error) if error.kind() == ErrorKind::Interrupted => return Err(error),
                        Err(error) => tree.record_error(id, &path, error),
                    }
                }
            }
            Ok(attr) => seen.account(node, &attr, &mut tree.totals),
        }
        tree.finish(id);
        path.pop();
    }
    control.check()?;
    control.publish(tree.totals, &tree.root);
    Ok(tree)
}

#[cfg(test)]
mod access_tests {
    use super::*;

    #[test]
    fn quiet_scan_marks_skipped_locations_but_honors_direct_selection() {
        let dir = tempfile::tempdir().unwrap();
        let home = dir.path().canonicalize().unwrap();
        for leaf in ["Documents", "Documents-old", "Library/Containers"] {
            let folder = home.join(leaf);
            fs::create_dir_all(&folder).unwrap();
            fs::write(folder.join("file.txt"), b"example").unwrap();
        }
        let mut quiet = Control::default();
        quiet.exclude_protected(&home, &home);
        let result = scan(&home, &quiet).unwrap();
        assert_eq!(result.totals.files, 1);
        assert_eq!(result.totals.inaccessible, 2);
        assert!(result.nodes[0].incomplete);
        assert!(
            result
                .issues
                .iter()
                .all(|issue| issue.message.contains("权限指引"))
        );
        let documents = home.join("Documents");
        let mut direct = Control::default();
        direct.exclude_protected(&home, &documents);
        let result = scan(&documents, &direct).unwrap();
        assert_eq!(result.totals.files, 1);
        assert!(result.issues.is_empty());
        assert_eq!(scan(&home, &Control::default()).unwrap().totals.files, 3);
    }
}
