//! Read approved cache roots into a private index. Only regular files that
//! still match the original entry and parent can reach the system Trash.
mod sources;
#[cfg(test)]
mod tests;

use crate::{
    Control, Kind,
    entry::{Attributes, Reader, Stamp},
};
use serde::{Deserialize, Serialize};
use sources::{Layout, Source};
use std::collections::HashSet;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::{SystemTime, UNIX_EPOCH};

const PAGE: usize = 100;
const MAX_ISSUES: usize = 128;

#[derive(Clone, Serialize)]
pub struct App {
    pub name: String,
    pub identifier: String,
    pub path: PathBuf,
}

#[derive(Deserialize, Clone)]
#[serde(rename_all = "camelCase")]
pub struct Filter {
    pub user: bool,
    pub system: bool,
    pub browsers: bool,
    pub containers: bool,
    pub recognized_only: bool,
    pub days: u32,
}

#[derive(Clone, Default, Serialize)]
pub struct Progress {
    pub current: String,
    pub processed: usize,
    pub bytes: u64,
}

#[derive(Default)]
pub struct Worker {
    control: Control,
    progress: Mutex<Progress>,
}
impl Worker {
    pub fn cancel(&self) {
        self.control.cancel();
    }
    pub fn progress(&self) -> Progress {
        self.progress.lock().unwrap().clone()
    }
    fn publish(&self, path: &Path, processed: usize, bytes: u64) {
        *self.progress.lock().unwrap() = Progress {
            current: path.to_string_lossy().into_owned(),
            processed,
            bytes,
        };
    }
    pub fn scan(&self, filter: &Filter, apps: Vec<App>) -> Result<Report, String> {
        self.scan_at(&Layout::local()?, filter, apps)
    }

    fn scan_at(&self, layout: &Layout, filter: &Filter, apps: Vec<App>) -> Result<Report, String> {
        if !(filter.user || filter.system || filter.browsers || filter.containers) {
            return Err("请至少选择一类缓存".into());
        }
        if !matches!(filter.days, 0 | 7 | 30 | 90 | 365) {
            return Err("无效的时间范围".into());
        }
        let cutoff = if filter.days == 0 {
            i64::MAX
        } else {
            let now = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map_err(|e| e.to_string())?;
            now.as_secs() as i64 - i64::from(filter.days) * 86400
        };
        let mut report = Report::default();
        let sources = sources::discover(layout, filter, apps, &self.control, &mut report);
        let mut reader = Reader::default();
        let mut seen = HashSet::new();
        for source in sources {
            if self.control.check().is_err() {
                break;
            }
            self.publish(&source.root, report.count, report.bytes);
            let mut group = Group::new(source);
            let result = group.collect(self, &mut reader, cutoff, &mut seen, &mut report);
            if let Err(e) = result
                && self.control.check().is_ok()
            {
                report.issue(&group.path, e);
            }
            if group.files.is_empty() {
                continue;
            }
            group.files.sort_unstable_by(|a, b| {
                b.bytes
                    .cmp(&a.bytes)
                    .then(b.stamp.modified.cmp(&a.stamp.modified))
                    .then(a.dir.cmp(&b.dir))
                    .then(a.name.cmp(&b.name))
            });
            group.count = group.files.len();
            report.count += group.count;
            report.bytes = report.bytes.saturating_add(group.bytes);
            report.groups.push(group);
        }
        report.stopped = self.control.check().is_err();
        report
            .groups
            .sort_unstable_by(|a, b| b.bytes.cmp(&a.bytes).then(a.path.cmp(&b.path)));
        for (i, g) in report.groups.iter_mut().enumerate() {
            g.id = i;
        }
        Ok(report)
    }
}

#[derive(Default, Serialize)]
pub struct Report {
    pub groups: Vec<Group>,
    pub count: usize,
    pub bytes: u64,
    pub ignored: usize,
    pub restricted: usize,
    pub issues: Vec<String>,
    pub stopped: bool,
}

impl Report {
    fn issue(&mut self, path: &Path, message: impl std::fmt::Display) {
        self.restricted += 1;
        if self.issues.len() < MAX_ISSUES {
            self.issues.push(format!("{} — {message}", path.display()));
        }
    }

    pub fn page(&self, id: usize, offset: usize) -> Result<Vec<Detail>, String> {
        let group = self.groups.get(id).ok_or("缓存分组不存在")?;
        Ok(group
            .files
            .iter()
            .enumerate()
            .skip(offset)
            .take(PAGE)
            .map(|(i, f)| Detail {
                id: i,
                path: group.path_of(f),
                modified: f.stamp.modified,
                bytes: f.bytes,
            })
            .collect())
    }
}

#[derive(Serialize)]
pub struct Group {
    pub id: usize,
    pub title: String,
    pub scope: &'static str,
    pub path: PathBuf,
    pub app: Option<App>,
    pub count: usize,
    pub bytes: u64,
    pub modified: i64,
    #[serde(skip)]
    directories: Vec<Directory>,
    #[serde(skip)]
    files: Vec<Record>,
}
struct Directory {
    path: PathBuf,
    stamp: Stamp,
}
struct Record {
    dir: usize,
    name: Box<str>,
    stamp: Stamp,
    bytes: u64,
    logical: u64,
}

#[derive(Serialize)]
pub struct Detail {
    pub id: usize,
    pub path: PathBuf,
    pub modified: i64,
    pub bytes: u64,
}

impl Group {
    fn new(source: Source) -> Self {
        let title = source
            .app
            .as_ref()
            .map(|a| a.name.clone())
            .unwrap_or(source.owner);
        Self {
            id: 0,
            title,
            scope: source.scope.label(),
            path: source.root,
            app: source.app,
            count: 0,
            bytes: 0,
            modified: 0,
            files: Vec::new(),
            directories: Vec::new(),
        }
    }

    fn path_of(&self, file: &Record) -> PathBuf {
        self.directories[file.dir].path.join(file.name.as_ref())
    }

    fn collect(
        &mut self,
        worker: &Worker,
        reader: &mut Reader,
        cutoff: i64,
        seen: &mut HashSet<(u64, u64)>,
        report: &mut Report,
    ) -> std::io::Result<()> {
        let root = Attributes::stat(&self.path)?;
        if fs::canonicalize(&self.path)? != self.path {
            report.ignored += 1;
            return Ok(());
        }
        let device = root.stamp.device;
        let mut pending = Vec::new();
        match root.stamp.kind {
            Kind::File => {
                let parent = self.path.parent().unwrap().to_path_buf();
                let stamp = Attributes::stat(&parent)?.stamp;
                if stamp.device != device || stamp.kind != Kind::Directory {
                    report.ignored += 1;
                    return Ok(());
                }
                self.directories.push(Directory {
                    path: parent,
                    stamp,
                });
                let name = self.path.file_name().unwrap().to_string_lossy().to_string();
                if root.links == 1
                    && root.stamp.modified <= cutoff
                    && seen.insert((device, root.stamp.inode))
                {
                    self.push(0, name, root);
                } else {
                    report.ignored += 1;
                }
            }
            Kind::Directory => pending.push(Directory {
                path: self.path.clone(),
                stamp: root.stamp,
            }),
            _ => report.ignored += 1,
        }
        while let Some(directory) = pending.pop() {
            worker.control.check()?;
            let dir = self.directories.len();
            if dir.is_multiple_of(64) {
                worker.publish(
                    &directory.path,
                    report.count + self.files.len(),
                    report.bytes.saturating_add(self.bytes),
                );
            }
            let entries = match reader.read(&directory.path, &worker.control) {
                Ok(entries) => entries,
                Err(e) if worker.control.check().is_err() => return Err(e),
                Err(e) => {
                    report.issue(&directory.path, e);
                    continue;
                }
            };
            let base = directory.path.clone();
            self.directories.push(directory);
            for entry in entries {
                worker.control.check()?;
                let Ok(name) = entry.name.into_string() else {
                    report.ignored += 1;
                    continue;
                };
                let attr = match entry.attributes {
                    Ok(attr) => attr,
                    Err(e) => {
                        report.issue(&base.join(name), e);
                        continue;
                    }
                };
                let s = attr.stamp;
                if s.device != device || sources::excluded(&name, s.kind == Kind::Directory) {
                    report.ignored += 1;
                    continue;
                }
                match s.kind {
                    Kind::Directory => pending.push(Directory {
                        path: base.join(name),
                        stamp: s,
                    }),
                    Kind::File
                        if attr.links == 1
                            && s.modified <= cutoff
                            && seen.insert((device, s.inode)) =>
                    {
                        self.push(dir, name, attr)
                    }
                    _ => report.ignored += 1,
                }
            }
        }
        Ok(())
    }

    fn push(&mut self, dir: usize, name: String, attr: Attributes) {
        self.modified = self.modified.max(attr.stamp.modified);
        self.bytes = self.bytes.saturating_add(attr.allocated);
        self.files.push(Record {
            dir,
            name: name.into_boxed_str(),
            stamp: attr.stamp,
            bytes: attr.allocated,
            logical: attr.logical,
        });
    }

    fn verified(&self, file: &Record) -> Result<PathBuf, &'static str> {
        let path = self.path_of(file);
        let directory = &self.directories[file.dir];
        if !path.starts_with(&self.path)
            || !fs::canonicalize(&directory.path).is_ok_and(|p| p == directory.path)
        {
            return Err("缓存位置发生变化");
        }
        let dir = Attributes::stat(&directory.path)
            .map_err(|_| "上级目录已不可用")?
            .stamp;
        if dir.inode != directory.stamp.inode
            || dir.device != directory.stamp.device
            || dir.kind != Kind::Directory
        {
            return Err("上级目录已被替换");
        }
        let attr = Attributes::stat(&path).map_err(|_| "已移动或无法读取")?;
        if attr.stamp != file.stamp
            || attr.stamp.kind != Kind::File
            || attr.links != 1
            || attr.logical != file.logical
            || attr.allocated != file.bytes
        {
            return Err("文件已发生变化");
        }
        Ok(path)
    }
}

#[derive(Deserialize)]
pub struct Choice {
    pub group: usize,
    // All except the listed IDs, or just the listed IDs. Large selections
    // therefore need no array of every path or file ID in Swift.
    pub all: bool,
    pub exceptions: HashSet<usize>,
}

#[derive(Serialize, Default)]
pub struct Outcome {
    pub moved: usize,
    pub skipped: usize,
    pub failed: usize,
    pub bytes: u64,
    pub stopped: bool,
    pub issues: Vec<String>,
}

impl Outcome {
    fn note(&mut self, path: &Path, reason: &str) {
        if self.issues.len() < MAX_ISSUES {
            self.issues.push(format!("{} — {reason}", path.display()));
        }
    }
}

impl Report {
    pub fn clean(
        &self,
        worker: &Worker,
        choices: &[Choice],
        running: &HashSet<String>,
        mut trash: impl FnMut(&Path, Option<&App>) -> Result<(), String>,
    ) -> Result<Outcome, String> {
        if self.stopped {
            return Err("扫描已停止，请重新扫描后再清理".into());
        }
        let mut seen = HashSet::new();
        let mut total = 0;
        for choice in choices {
            let group = self.groups.get(choice.group).ok_or("缓存分组不存在")?;
            if !seen.insert(choice.group)
                || choice.exceptions.iter().any(|&i| i >= group.files.len())
            {
                return Err("清理选择无效，请重新扫描".into());
            }
            total += if choice.all {
                group.count - choice.exceptions.len()
            } else {
                choice.exceptions.len()
            };
        }
        if total == 0 {
            return Err("请先选择要清理的文件".into());
        }
        let mut outcome = Outcome::default();
        let mut processed = 0usize;
        'groups: for choice in choices {
            let g = &self.groups[choice.group];
            let active = g
                .app
                .as_ref()
                .is_some_and(|a| running.contains(&a.identifier.to_lowercase()));
            if active {
                let count = if choice.all {
                    g.count - choice.exceptions.len()
                } else {
                    choice.exceptions.len()
                };
                outcome.skipped += count;
                processed += count;
                outcome.note(&g.path, "应用正在运行，请退出后重扫");
                continue;
            }
            for (i, file) in g.files.iter().enumerate() {
                if choice.all == choice.exceptions.contains(&i) {
                    continue;
                }
                if worker.control.check().is_err() {
                    outcome.stopped = true;
                    break 'groups;
                }
                if processed.is_multiple_of(16) {
                    worker.publish(&g.path, processed, outcome.bytes);
                }
                processed += 1;
                let path = match g.verified(file) {
                    Ok(path) => path,
                    Err(reason) => {
                        outcome.skipped += 1;
                        outcome.note(&g.path_of(file), reason);
                        continue;
                    }
                };
                if worker.control.check().is_err() {
                    outcome.stopped = true;
                    break 'groups;
                }
                match trash(&path, g.app.as_ref()) {
                    Ok(()) => {
                        outcome.moved += 1;
                        outcome.bytes = outcome.bytes.saturating_add(file.bytes);
                    }
                    Err(error) => {
                        outcome.failed += 1;
                        outcome.note(&path, &error);
                    }
                }
            }
        }
        worker.publish(Path::new(""), processed, outcome.bytes);
        Ok(outcome)
    }
}
