//! A collector belongs to one immutable scan. The UI can only name indexed IDs.
//! All mutations revoke pending confirmations. Revalidate before any filesystem change.
use crate::{
    Control, Item, Kind, Tree,
    entry::{Attributes, Reader, Stamp},
};
use serde::{Deserialize, Serialize};
use std::fs;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

const GRACE: Duration = Duration::from_secs(5);
const CHANGED: &str = "项目已变动，请重新扫描后再操作";

#[derive(Clone, Copy, Debug, Eq, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Method {
    Trash,
    Permanent,
    Cloud,
}

#[derive(Clone, Copy)]
struct Plan {
    ticket: u64,
    ready: Instant,
    method: Method,
}

#[derive(Default)]
pub struct Collector {
    ids: Vec<u32>,
    generation: u64,
    pending: Option<Plan>,
}

#[derive(Debug, Serialize)]
pub struct Collected {
    pub items: Vec<Item>,
    pub allocated: u64,
}

#[derive(Debug, Serialize)]
pub struct Outcome {
    pub completed: Vec<String>,
    pub errors: Vec<String>,
}

fn protected(path: &Path, home: Option<&Path>) -> bool {
    let lower = path.to_string_lossy().to_lowercase();
    let path = Path::new(&lower);
    if path.parent().is_none() || path.parent() == Some(Path::new("/")) {
        return true;
    }
    if [
        "/system",
        "/library",
        "/usr",
        "/bin",
        "/sbin",
        "/etc",
        "/dev",
        "/cores",
        "/opt",
        "/network",
        "/var",
        "/private",
        "/.vol",
        "/.spotlight-v100",
        "/.fseventsd",
        "/.documentrevisions-v100",
        "/.temporaryitems",
    ]
    .iter()
    .any(|base| path.starts_with(base))
    {
        return true;
    }
    if path.parent() == Some(Path::new("/volumes")) || path.parent() == Some(Path::new("/users")) {
        return true;
    }
    if path.components().any(|part| {
        matches!(
            part.as_os_str().to_str(),
            Some(
                ".trash"
                    | ".trashes"
                    | ".ssh"
                    | ".gnupg"
                    | "backups.backupdb"
                    | ".timemachine"
                    | ".fseventsd"
                    | ".spotlight-v100"
                    | ".documentrevisions-v100"
            )
        )
    }) {
        return true;
    }
    if let Some(home) = home {
        let home = PathBuf::from(home.to_string_lossy().to_lowercase());
        if home.starts_with(path) {
            return true;
        }
        if let Ok(rel) = path.strip_prefix(&home) {
            if [
                "desktop",
                "documents",
                "downloads",
                "library",
                "music",
                "movies",
                "pictures",
                "public",
                "applications",
            ]
            .iter()
            .any(|dir| rel == Path::new(dir))
            {
                return true;
            }
            if [
                "library/keychains",
                "library/accounts",
                "library/identityservices",
                "library/preferences",
                "library/application support/com.apple.tcc",
            ]
            .iter()
            .any(|dir| rel.starts_with(dir))
            {
                return true;
            }
        } else if path.starts_with("/users") && !path.starts_with("/users/shared") {
            return true;
        }
    }
    false
}

impl Tree {
    fn checked_target(&self, id: u32) -> Result<PathBuf, String> {
        let node = self.nodes.get(id as usize).ok_or("项目不存在")?;
        let path = self.path(id).unwrap();
        if id == 0 || !path.starts_with(&self.root) || path.to_str().is_none() {
            return Err("扫描根目录或路径无效，无法清理".into());
        }
        if node.incomplete
            || !matches!(
                node.stamp.kind,
                Kind::Directory | Kind::File | Kind::Symlink
            )
        {
            return Err("项目包含无法检查的内容，请先检查访问权限".into());
        }
        if let Some(remote) = &self.remote {
            remote.selectable(id)?;
            return Ok(path);
        }
        let home = std::env::home_dir().and_then(|home| home.canonicalize().ok());
        if protected(&path, home.as_deref())
            || std::env::current_exe().is_ok_and(|exe| exe.starts_with(&path))
        {
            return Err("为保护系统和个人数据，不能清理这个位置".into());
        }
        // Directly selecting a file inside a bundle would break the package.
        if path.ancestors().skip(1).any(|p| {
            p.extension().and_then(|v| v.to_str()).is_some_and(|v| {
                matches!(
                    v.to_ascii_lowercase().as_str(),
                    "app" | "framework" | "photoslibrary"
                )
            })
        }) {
            return Err("请选中完整的应用或资源包".into());
        }
        let parent = path.parent().ok_or(CHANGED)?;
        let resolved = fs::canonicalize(parent).map_err(|_| CHANGED)?;
        if resolved != parent || !resolved.starts_with(&self.root) {
            return Err(CHANGED.into());
        }
        let parent_stat = Attributes::stat(parent).map_err(|_| CHANGED)?.stamp;
        let expected = self.nodes[node.parent as usize].stamp;
        if parent_stat.kind != Kind::Directory
            || expected.device != parent_stat.device
            || parent_stat.inode != expected.inode
            || parent_stat.device != node.stamp.device
        {
            return Err(CHANGED.into());
        }
        self.verify(id)?;
        Ok(path)
    }

    pub fn verify(&self, id: u32) -> Result<(), String> {
        if self.remote.is_some() {
            return Err("云盘项目不在本机".into());
        }
        let path = self.path(id).ok_or(CHANGED)?;
        let node = &self.nodes[id as usize];
        let current = fs::symlink_metadata(path).map_err(|_| CHANGED)?;
        if Stamp::from_stat(&current) != node.stamp {
            return Err(CHANGED.into());
        }
        Ok(())
    }

    fn preflight(&self, id: u32) -> Result<PathBuf, String> {
        let path = self.checked_target(id)?;
        if let Some(remote) = &self.remote {
            remote.preflight(self, id)?;
            return Ok(path);
        }
        // Validate directory membership as well as the files we already know.
        // A new child must veto moving a folder, even on a coarse-mtime filesystem.
        let mut reader = Reader::default();
        let control = Control::default();
        let home = std::env::home_dir().and_then(|home| home.canonicalize().ok());
        for parent in id..self.nodes[id as usize].end {
            if !self.nodes[parent as usize].is_dir() {
                continue;
            }
            let directory = self.path(parent).ok_or(CHANGED)?;
            let mut current = reader.read(&directory, &control).map_err(|_| CHANGED)?;
            current.sort_unstable_by(|a, b| a.name.cmp(&b.name));
            let mut expected = self.children(parent);
            for entry in current {
                let key = expected.next().ok_or(CHANGED)?;
                let previous = &self.nodes[key as usize];
                if entry.name.as_os_str() != previous.name.as_ref()
                    || entry.attributes.map_err(|_| CHANGED)?.stamp != previous.stamp
                {
                    return Err(CHANGED.into());
                }
                // Selecting an enclosing directory must not bypass protected paths.
                if protected(&directory.join(&entry.name), home.as_deref()) {
                    return Err("文件夹中包含受保护的项目，请单独选择其他内容".into());
                }
            }
            if expected.next().is_some() {
                return Err(CHANGED.into());
            }
        }
        Ok(path)
    }
}

impl Collector {
    pub fn contents(&self, tree: &Tree) -> Collected {
        let items: Vec<_> = self.ids.iter().filter_map(|&id| tree.item(id)).collect();
        let allocated = items
            .iter()
            .fold(0u64, |n, item| n.saturating_add(item.allocated));
        Collected { items, allocated }
    }

    pub fn toggle(&mut self, tree: &Tree, id: u32) -> Result<(), String> {
        self.cancel();
        if let Some(index) = self.ids.iter().position(|&key| key == id) {
            self.ids.remove(index);
            return Ok(());
        }
        tree.checked_target(id)?;
        let end = tree.nodes[id as usize].end;
        if self
            .ids
            .iter()
            .any(|&parent| parent < id && tree.nodes[parent as usize].end > id)
        {
            return Err("它的上级文件夹已在待清理列表中".into());
        }
        self.ids.retain(|&key| key < id || key >= end);
        self.ids.push(id);
        Ok(())
    }

    pub fn clear(&mut self) {
        self.cancel();
        self.ids.clear();
    }

    pub fn cancel(&mut self) {
        self.pending = None;
    }

    pub fn prepare(&mut self, method: Method, confirmation: &str) -> Result<u64, String> {
        self.cancel();
        if self.ids.is_empty() {
            return Err("请先选择要清理的项目".into());
        }
        if method == Method::Permanent && confirmation != "永久删除" {
            return Err("请完整输入“永久删除”".into());
        }
        if method == Method::Cloud && confirmation != "删除云端项目" {
            return Err("请完整输入“删除云端项目”".into());
        }
        self.generation += 1;
        self.pending = Some(Plan {
            ticket: self.generation,
            ready: Instant::now() + GRACE,
            method,
        });
        Ok(self.generation)
    }

    pub fn execute(
        &mut self,
        tree: &Tree,
        ticket: u64,
        mut trash: impl FnMut(&Path) -> Result<(), String>,
    ) -> Result<Outcome, String> {
        let plan = self
            .pending
            .filter(|p| p.ticket == ticket)
            .ok_or("清理计划已失效")?;
        if Instant::now() < plan.ready {
            return Err("仍在撤销倒计时内".into());
        }
        self.cancel();
        if tree.remote.is_some() != (plan.method == Method::Cloud) {
            return Err("清理操作与扫描位置不匹配".into());
        }
        // A failed preflight vetoes the entire batch. There is no fallback from
        // a failed move-to-Trash operation to irreversible removal.
        for &id in &self.ids {
            tree.preflight(id)?;
        }
        let mut result = Outcome {
            completed: Vec::new(),
            errors: Vec::new(),
        };
        self.ids.retain(|&id| {
            let path = tree.path(id).unwrap();
            let status = tree
                .checked_target(id)
                .and_then(|target| match plan.method {
                    Method::Trash => trash(&target),
                    Method::Permanent => erase(tree, id),
                    Method::Cloud => tree.remote.as_ref().ok_or("无效云盘")?.remove(tree, id),
                });
            match status {
                Ok(()) => {
                    result.completed.push(path.to_string_lossy().into_owned());
                    false
                }
                Err(error) => {
                    result.errors.push(format!("{} — {error}", path.display()));
                    true
                }
            }
        });
        Ok(result)
    }
}

/// Only unlink entries in the approved snapshot. An unexpected new file makes
/// removal of its directory fail, and a symlink is always unlinked as a leaf.
fn erase(tree: &Tree, id: u32) -> Result<(), String> {
    use std::ffi::CString;
    use std::os::unix::{ffi::OsStrExt, fs::OpenOptionsExt, io::AsRawFd};
    #[cfg(target_os = "macos")]
    let flags = libc::O_DIRECTORY | libc::O_NOFOLLOW_ANY;
    #[cfg(not(target_os = "macos"))]
    let flags = libc::O_DIRECTORY | libc::O_NOFOLLOW;
    for key in (id..tree.nodes[id as usize].end).rev() {
        let node = &tree.nodes[key as usize];
        let expected = tree.nodes[node.parent as usize].stamp;
        let parent = tree.path(node.parent).ok_or(CHANGED)?;
        let dir = fs::OpenOptions::new()
            .read(true)
            .custom_flags(flags)
            .open(parent)
            .map_err(|error| error.to_string())?;
        let current = Stamp::from_stat(&dir.metadata().map_err(|error| error.to_string())?);
        if current.device != expected.device || current.inode != expected.inode {
            return Err(CHANGED.into());
        }
        let name = CString::new(node.name.as_bytes()).map_err(|_| CHANGED)?;
        let mut stat = std::mem::MaybeUninit::<libc::stat>::uninit();
        // SAFETY: the directory owns the descriptor, name is terminated and the
        // stat buffer is read only after the kernel reported successful completion.
        let result = unsafe {
            libc::fstatat(
                dir.as_raw_fd(),
                name.as_ptr(),
                stat.as_mut_ptr(),
                libc::AT_SYMLINK_NOFOLLOW,
            )
        };
        if result != 0 {
            return Err(CHANGED.into());
        }
        // SAFETY: fstatat above filled the entire stat structure.
        let stat = unsafe { stat.assume_init() };
        if stat.st_dev as u64 != node.stamp.device || stat.st_ino != node.stamp.inode {
            return Err(CHANGED.into());
        }
        // Children removed earlier in this loop legitimately change directory mtime.
        if !node.is_dir()
            && (stat.st_mtime != node.stamp.modified
                || stat.st_mtime_nsec as u32 != node.stamp.nanos)
        {
            return Err(CHANGED.into());
        }
        let flag = if node.is_dir() { libc::AT_REMOVEDIR } else { 0 };
        // SAFETY: name comes from one verified directory entry with no slash.
        if unsafe { libc::unlinkat(dir.as_raw_fd(), name.as_ptr(), flag) } != 0 {
            return Err(std::io::Error::last_os_error().to_string());
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{Control, scan};
    use std::os::unix::fs::symlink;
    use tempfile::TempDir;

    fn fixture() -> (TempDir, Tree, Collector) {
        let dir = tempfile::Builder::new()
            .prefix("collector-")
            .tempdir_in(std::env::current_dir().unwrap())
            .unwrap();
        fs::create_dir(dir.path().join("a")).unwrap();
        fs::write(dir.path().join("a/first"), b"first").unwrap();
        fs::write(dir.path().join("second"), b"second").unwrap();
        let tree = scan(dir.path(), &Control::default()).unwrap();
        (dir, tree, Collector::default())
    }

    fn confirmed(c: &mut Collector, method: Method) -> u64 {
        let ticket = c.prepare(method, "永久删除").unwrap();
        c.pending.as_mut().unwrap().ready = Instant::now();
        ticket
    }

    #[test]
    fn no_collection_of_protected_locations() {
        let home = Some(Path::new("/Users/tester"));
        for path in [
            "/",
            "/LiBrAry",
            "/System/Volumes/Data/Users",
            "/usr/bin/a",
            "/Applications",
            "/Volumes/Drive",
            "/Users/tester",
            "/Users/tester/Desktop",
            "/Users/tester/.ssh/id",
            "/Users/other/Docs/1",
            "/Users/tester/Library/Keychains/secrets",
        ] {
            assert!(protected(Path::new(path), home), "{path}");
        }
        assert!(!protected(Path::new("/Users/tester/Downloads/one"), home));
        let (_dir, tree, mut c) = fixture();
        assert!(c.toggle(&tree, 0).is_err());
        assert!(c.toggle(&tree, 99).is_err());
    }

    #[test]
    fn parent_selection_replaces_children_and_mutations_revoke_confirmation() {
        let (_dir, tree, mut c) = fixture();
        c.toggle(&tree, 2).unwrap();
        c.toggle(&tree, 1).unwrap();
        assert_eq!(c.ids, [1]);
        assert!(c.toggle(&tree, 2).is_err());
        assert!(c.prepare(Method::Permanent, "").is_err());
        let ticket = c.prepare(Method::Trash, "").unwrap();
        assert!(c.execute(&tree, ticket, |_| panic!()).is_err());
        c.toggle(&tree, 3).unwrap();
        assert!(c.execute(&tree, ticket, |_| panic!()).is_err());
        let ticket = confirmed(&mut c, Method::Trash);
        c.cancel();
        assert!(c.execute(&tree, ticket, |_| panic!()).is_err());
        assert!(tree.root().join("a/first").exists());
    }

    #[test]
    fn protected_descendant_vetoes_entire_cleanup_before_first_move() {
        let (dir, _, mut c) = fixture();
        let protected_child = dir.path().join("a/nested/.ssh");
        fs::create_dir_all(&protected_child).unwrap();
        let tree = scan(dir.path(), &Control::default()).unwrap();
        let second = tree.nodes[1].end;
        c.toggle(&tree, second).unwrap();
        c.toggle(&tree, 1).unwrap();
        for method in [Method::Trash, Method::Permanent] {
            let ticket = confirmed(&mut c, method);
            let error = c.execute(&tree, ticket, |_| panic!()).unwrap_err();
            assert!(error.contains("受保护"));
            assert!(protected_child.exists());
            assert!(dir.path().join("second").exists());
        }
    }

    #[test]
    fn changed_descendant_vetoes_whole_batch() {
        let (_dir, tree, mut c) = fixture();
        c.toggle(&tree, 3).unwrap();
        c.toggle(&tree, 1).unwrap();
        fs::rename(tree.root().join("a/first"), tree.root().join("a/saved")).unwrap();
        fs::write(tree.root().join("a/first"), b"replacement").unwrap();
        let ticket = confirmed(&mut c, Method::Trash);
        assert!(c.execute(&tree, ticket, |_| panic!()).is_err());
        assert_eq!(c.ids.len(), 2);
    }

    #[test]
    fn new_children_cannot_be_trashed_by_restoring_a_folder_timestamp() {
        let (_dir, tree, mut c) = fixture();
        c.toggle(&tree, 1).unwrap();
        let dir = tree.root().join("a");
        let modified = fs::metadata(&dir).unwrap().modified().unwrap();
        fs::write(dir.join("arrived"), b"added since the scan").unwrap();
        fs::File::open(&dir)
            .unwrap()
            .set_modified(modified)
            .unwrap();
        assert!(tree.verify(1).is_ok());
        let ticket = confirmed(&mut c, Method::Trash);
        assert!(c.execute(&tree, ticket, |_| panic!()).is_err());
        assert_eq!(
            fs::read(dir.join("arrived")).unwrap(),
            b"added since the scan"
        );
    }

    #[test]
    fn cloud_method_is_rejected_for_local_files() {
        let (_dir, tree, mut c) = fixture();
        c.toggle(&tree, 3).unwrap();
        let ticket = c.prepare(Method::Cloud, "删除云端项目").unwrap();
        c.pending.as_mut().unwrap().ready = Instant::now();
        assert!(c.execute(&tree, ticket, |_| panic!()).is_err());
        assert!(tree.path(3).unwrap().exists());
    }

    #[test]
    fn swapped_parent_symlink_never_redirects_cleanup() {
        let (_dir, tree, mut c) = fixture();
        c.toggle(&tree, 2).unwrap();
        fs::rename(tree.root().join("a"), tree.root().join("other")).unwrap();
        symlink("other", tree.root().join("a")).unwrap();
        let ticket = confirmed(&mut c, Method::Permanent);
        assert!(c.execute(&tree, ticket, |_| panic!()).is_err());
        assert!(tree.root().join("other/first").exists());
    }

    #[test]
    fn partial_trash_failure_is_reported_and_never_permanently_deletes() {
        let (_dir, tree, mut c) = fixture();
        c.toggle(&tree, 2).unwrap();
        c.toggle(&tree, 3).unwrap();
        let ticket = confirmed(&mut c, Method::Trash);
        let outcome = c
            .execute(&tree, ticket, |path| {
                if path.ends_with("second") {
                    return Err("只读卷".into());
                }
                fs::rename(path, tree.root().join("fake-trash")).map_err(|e| e.to_string())
            })
            .unwrap();
        assert_eq!(outcome.errors.len(), 1);
        assert_eq!(outcome.completed.len(), 1);
        assert_eq!(c.ids, [3]);
        assert!(tree.root().join("second").exists());
        assert!(c.execute(&tree, ticket, |_| panic!()).is_err());
    }

    #[test]
    fn irreversible_mode_does_not_follow_symlinks() {
        let (dir, _, mut c) = fixture();
        symlink("../second", dir.path().join("a/link")).unwrap();
        let tree = scan(dir.path(), &Control::default()).unwrap();
        c.toggle(&tree, 1).unwrap();
        let ticket = confirmed(&mut c, Method::Permanent);
        let result = c.execute(&tree, ticket, |_| panic!()).unwrap();
        assert!(result.errors.is_empty(), "{:?}", result.errors);
        assert!(!dir.path().join("a").exists());
        assert!(dir.path().join("second").exists());
    }
}
