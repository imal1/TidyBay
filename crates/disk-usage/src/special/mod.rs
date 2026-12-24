//! Review-first maintenance. Scan requests specify locations only for the
//! tools which support folder pickers. Mutations consume an indexed selection.
mod actions;
mod cleanup;
mod duplicates;
mod files;
mod privacy;
mod review;
#[cfg(test)]
mod tests;

use crate::{
    Control, Kind, Tree,
    entry::{Reader, Stamp},
};
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use std::fs::{self, Metadata};
use std::os::unix::fs::MetadataExt;
use std::path::{Component, Path, PathBuf};
use std::sync::Mutex;

pub use actions::{Operation, Outcome};
pub use review::{Change, Page, Query};

const STALE: &str = "文件或所在位置已变化，请重新扫描";
const CANCELLED: &str = "已停止";
const LIMIT: usize = 100;

#[derive(Debug, Deserialize, Copy, Clone, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum Tool {
    Developer,
    Ai,
    Duplicates,
    Messenger,
    Leftovers,
    Downloads,
    Browser,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Options {
    pub tool: Tool,
    #[serde(default)]
    pub roots: Vec<PathBuf>,
    #[serde(default)]
    pub minimum: u64,
    #[serde(default)]
    pub running: HashSet<String>,
    #[serde(default)]
    pub hidden: bool,
    #[serde(default)]
    pub quiet: bool,
}

#[derive(Default, Serialize, Clone)]
pub struct Progress {
    pub stage: String,
    pub current: String,
    pub count: usize,
    pub bytes: u64,
}

#[derive(Default)]
pub struct Worker {
    control: Control,
    status: Mutex<Progress>,
}

impl Worker {
    pub fn cancel(&self) {
        self.control.cancel()
    }

    pub fn progress(&self) -> Progress {
        self.status.lock().unwrap().clone()
    }

    fn check(&self) -> Result<(), String> {
        self.control.check().map_err(|_| CANCELLED.to_string())
    }

    fn publish(&self, stage: &str, path: &Path, count: usize, bytes: u64) {
        *self.status.lock().unwrap() = Progress {
            stage: stage.into(),
            current: path.to_string_lossy().into_owned(),
            count,
            bytes,
        };
    }

    pub fn scan(&self, options: Options, installed: HashSet<String>) -> Result<Index, String> {
        let home = std::env::home_dir()
            .and_then(|p| p.canonicalize().ok())
            .filter(|p| p.parent().is_some())
            .ok_or("找不到用户主目录")?;
        self.scan_at(home, options, installed)
    }

    fn scan_at(
        &self,
        home: PathBuf,
        options: Options,
        installed: HashSet<String>,
    ) -> Result<Index, String> {
        self.check()?;
        let tool = options.tool;
        if !matches!(tool, Tool::Developer | Tool::Duplicates | Tool::Messenger)
            && !options.roots.is_empty()
        {
            return Err("此工具使用固定的扫描位置".into());
        }
        let mut scan = Scanner {
            worker: self,
            home,
            options,
            installed,
            result: Index::new(tool),
            reader: Reader::default(),
            visited: HashSet::new(),
        };
        match tool {
            Tool::Developer => scan.developer()?,
            Tool::Ai => scan.ai()?,
            Tool::Duplicates => scan.duplicates()?,
            Tool::Messenger => scan.messenger()?,
            Tool::Downloads => scan.downloads()?,
            Tool::Leftovers => scan.leftovers()?,
            Tool::Browser => scan.browser()?,
        }
        self.check()?;
        scan.result.finish();
        Ok(scan.result)
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
struct Identity {
    stamp: Stamp,
    parent: (u64, u64),
    length: u64,
    changed: (i64, i64),
}

fn placeholder(m: &Metadata) -> bool {
    #[cfg(target_os = "macos")]
    {
        // SF_DATALESS. Do not materialize iCloud or other provider placeholders.
        std::os::macos::fs::MetadataExt::st_flags(m) & 0x4000_0000 != 0
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = m;
        false
    }
}

fn original(path: &Path) -> bool {
    path.is_absolute()
        && path
            .to_str()
            .is_some_and(|p| !p.chars().any(char::is_control))
        && !path.components().any(|c| c == Component::ParentDir)
        && fs::canonicalize(path).as_deref().ok() == Some(path)
}

fn name(path: &Path) -> &str {
    path.file_name()
        .and_then(|n| n.to_str())
        .unwrap_or_default()
}

impl Identity {
    fn inspect(path: &Path) -> Result<(Self, u64), String> {
        let m = fs::symlink_metadata(path).map_err(|e| e.to_string())?;
        if !(m.is_dir() || (m.is_file() && m.nlink() == 1)) || placeholder(&m) || !original(path) {
            return Err("已跳过链接、云端占位文件或特殊位置".into());
        }
        let parent =
            fs::symlink_metadata(path.parent().ok_or(STALE)?).map_err(|e| e.to_string())?;
        if !parent.is_dir() || m.dev() != parent.dev() {
            return Err(STALE.into());
        }
        Ok((
            Self {
                stamp: Stamp::from_stat(&m),
                parent: (parent.dev(), parent.ino()),
                length: m.len(),
                changed: (m.ctime(), m.ctime_nsec()),
            },
            m.blocks().saturating_mul(512),
        ))
    }

    fn check(self, path: &Path) -> Result<(), String> {
        if Self::inspect(path).is_ok_and(|(identity, _)| identity == self) {
            Ok(())
        } else {
            Err(STALE.into())
        }
    }
}

struct Snapshot {
    path: PathBuf,
    identity: Identity,
    tree: Option<Tree>,
    bytes: u64,
}

impl Snapshot {
    fn read(path: &Path, worker: &Worker) -> Result<Self, String> {
        worker.check()?;
        let (identity, mut bytes) = Identity::inspect(path)?;
        let tree = if identity.stamp.kind == Kind::Directory {
            let tree = crate::scan(path, &worker.control).map_err(|e| e.to_string())?;
            if tree.root() != path
                || !tree.issues.is_empty()
                || tree.totals.other_mounts > 0
                || tree.totals.inaccessible > 0
                || tree.nodes[0].incomplete
            {
                return Err("目录包含受限项目或挂载卷，已跳过".into());
            }
            identity.check(path)?;
            bytes = tree.totals.allocated;
            Some(tree)
        } else {
            None
        };
        Ok(Self {
            path: path.to_owned(),
            identity,
            tree,
            bytes,
        })
    }

    fn check(&self, worker: &Worker) -> Result<(), String> {
        worker.check()?;
        self.identity.check(&self.path)?;
        if let Some(tree) = &self.tree {
            let now = crate::scan(&self.path, &worker.control).map_err(|e| e.to_string())?;
            if !tree.same_entries(&now) {
                return Err(STALE.into());
            }
            self.identity.check(&self.path)?;
        }
        Ok(())
    }
}

#[derive(Default, Clone)]
struct Label {
    category: String,
    source: String,
    reason: String,
    app: Option<String>,
    manual: bool,
    disabled: Option<String>,
}

impl Label {
    fn new(category: &str, source: &str, reason: &str) -> Self {
        Self {
            category: category.into(),
            source: source.into(),
            reason: reason.into(),
            ..Self::default()
        }
    }
    fn app(mut self, id: &str) -> Self {
        self.app = Some(id.to_owned());
        self
    }
    fn manual(mut self) -> Self {
        self.manual = true;
        self
    }
    fn locked(mut self, reason: &str) -> Self {
        self.disabled = Some(reason.into());
        self
    }
}

#[derive(Serialize)]
pub struct Item {
    pub id: usize,
    pub path: PathBuf,
    pub title: String,
    pub category: String,
    pub source: String,
    pub reason: String,
    pub bytes: u64,
    pub modified: i64,
    pub directory: bool,
    pub count: u64,
    pub manual: bool,
    pub disabled: Option<String>,
    pub group: Option<usize>,
    pub suggested: bool,
    #[serde(skip)]
    export_only: bool,
    #[serde(skip)]
    app: Option<String>,
    #[serde(skip)]
    snapshot: Snapshot,
    #[serde(skip)]
    linked: Vec<Snapshot>,
    #[serde(skip)]
    relative: Option<PathBuf>,
}

impl Item {
    fn from_snapshot(snapshot: Snapshot, label: Label) -> Self {
        let mut modified = snapshot.identity.stamp.modified;
        if let Some(tree) = snapshot.tree.as_ref()
            && let Some(last) = tree.nodes.iter().map(|n| n.stamp.modified).max()
        {
            modified = modified.max(last);
        }
        let path = snapshot.path.clone();
        Self {
            id: 0,
            title: name(&path).to_owned(),
            path,
            category: label.category,
            source: label.source,
            reason: label.reason,
            bytes: snapshot.bytes,
            modified,
            directory: snapshot.tree.is_some(),
            count: snapshot.tree.as_ref().map_or(1, |t| t.totals.files),
            manual: label.manual,
            disabled: label.disabled,
            app: label.app,
            group: None,
            suggested: false,
            export_only: false,
            snapshot,
            linked: Vec::new(),
            relative: None,
        }
    }
}

pub struct Index {
    tool: Tool,
    items: Vec<Item>,
    groups: HashMap<usize, Vec<usize>>,
    selected: HashSet<usize>,
    revision: u64,
    bytes: u64,
    skipped: usize,
    issues: Vec<String>,
    categories: Vec<String>,
    sources: Vec<String>,
    consumed: bool,
    ollama: Option<Snapshot>,
    chat_roots: Vec<PathBuf>,
}

impl Index {
    fn new(tool: Tool) -> Self {
        Self {
            tool,
            items: Vec::new(),
            groups: HashMap::new(),
            selected: HashSet::new(),
            revision: 0,
            bytes: 0,
            skipped: 0,
            issues: Vec::new(),
            categories: Vec::new(),
            sources: Vec::new(),
            consumed: false,
            ollama: None,
            chat_roots: Vec::new(),
        }
    }
    fn issue(&mut self, path: &Path, e: impl std::fmt::Display) {
        self.skipped += 1;
        if self.issues.len() < LIMIT {
            self.issues.push(format!("{} — {e}", path.display()));
        }
    }
    fn insert(&mut self, mut item: Item) {
        item.id = self.items.len();
        self.bytes = self.bytes.saturating_add(item.bytes);
        self.items.push(item);
    }
    fn finish(&mut self) {
        let mut kinds = HashSet::new();
        let mut owners = HashSet::new();
        for item in &self.items {
            if let Some(group) = item.group {
                self.groups.entry(group).or_default().push(item.id);
            }
            kinds.insert(item.category.clone());
            owners.insert(item.source.clone());
        }
        self.categories = kinds.into_iter().collect();
        self.sources = owners.into_iter().collect();
        self.categories.sort();
        self.sources.sort();
    }
}

struct Scanner<'a> {
    worker: &'a Worker,
    home: PathBuf,
    options: Options,
    installed: HashSet<String>,
    result: Index,
    reader: Reader,
    visited: HashSet<PathBuf>,
}

impl Scanner<'_> {
    fn tick(&self, path: &Path) -> Result<(), String> {
        self.worker.check()?;
        self.worker
            .publish("正在检查", path, self.result.items.len(), self.result.bytes);
        Ok(())
    }

    fn list(&mut self, root: &Path) -> Vec<PathBuf> {
        match fs::symlink_metadata(root) {
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Vec::new(),
            Err(e) => {
                self.result.issue(root, e);
                return Vec::new();
            }
            Ok(m) if !m.is_dir() || placeholder(&m) || !original(root) => return Vec::new(),
            _ => (),
        }
        let children = match self.reader.read(root, &self.worker.control) {
            Ok(v) => v,
            Err(e) => {
                self.result.issue(root, e);
                return Vec::new();
            }
        };
        let mut out = Vec::new();
        for child in children {
            let Some(n) = child.name.to_str() else {
                continue;
            };
            if n.chars().any(char::is_control)
                || matches!(n, ".DS_Store" | ".localized")
                || n.starts_with("._")
            {
                continue;
            }
            match child.attributes {
                Ok(a) if matches!(a.stamp.kind, Kind::File | Kind::Directory) => {
                    out.push(root.join(n))
                }
                Err(e) => self.result.issue(&root.join(n), e),
                _ => (),
            }
        }
        out.sort_unstable();
        out
    }

    fn make(&mut self, path: &Path, mut label: Label) -> Option<Item> {
        if self.visited.contains(path) {
            return None;
        }
        match fs::symlink_metadata(path) {
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return None,
            Err(e) => {
                self.result.issue(path, e);
                return None;
            }
            _ => (),
        }
        let mut export_only = false;
        if label.disabled.is_none()
            && label
                .app
                .as_ref()
                .is_some_and(|a| self.options.running.contains(&a.to_lowercase()))
        {
            if self.options.tool == Tool::Messenger {
                label.reason = "运行中，仅可导出副本。退出应用并重扫后可移走原件".into();
                export_only = true;
            } else {
                label.disabled = Some("应用正在运行，请退出并重新扫描".into());
            }
        }
        let snapshot = match Snapshot::read(path, self.worker) {
            Ok(v) => v,
            Err(e) => {
                self.result.issue(path, e);
                return None;
            }
        };
        if snapshot.tree.as_ref().is_some_and(|t| t.totals.files == 0) {
            return None;
        }
        self.visited.insert(path.to_owned());
        let mut item = Item::from_snapshot(snapshot, label);
        item.export_only = export_only;
        Some(item)
    }

    fn offer(&mut self, path: &Path, label: Label) {
        if let Some(item) = self.make(path, label) {
            self.result.insert(item);
        }
    }
}
