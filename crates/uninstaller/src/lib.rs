//! Uninstall sessions operate on allowlisted, reviewed entries. No write endpoint
//! accepts a path, and every successful move goes through the macOS Trash.
mod catalog;
mod management;
mod related;
mod snapshot;

use catalog::Locations;
pub use catalog::{Bundle, Catalog, Kind, Policy};
use disk_usage::Control;
use serde::Serialize;
use snapshot::{Receipt, Snapshot, Stamp};
use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

#[derive(Serialize)]
pub struct Entry {
    pub id: usize,
    pub owner: usize,
    pub path: PathBuf,
    pub category: &'static str,
    pub reason: &'static str,
    pub bytes: u64,
    pub suggested: bool,
    pub main: bool,
    pub disabled: Option<String>,
    #[serde(skip)]
    snapshot: Option<Snapshot>,
}

#[derive(Serialize)]
pub struct Preview {
    pub apps: Vec<Bundle>,
    pub items: Vec<Entry>,
    pub warnings: Vec<String>,
    #[serde(skip)]
    sources: Vec<Stamp>,
}

#[derive(Serialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct ResultSummary {
    pub completed: Vec<PathBuf>,
    pub errors: Vec<String>,
    pub undo_count: usize,
    pub trash_paths: Vec<PathBuf>,
}

fn other_copy(app: &Bundle, selected: &[Bundle], catalog: &Catalog) -> bool {
    !app.identifier.is_empty()
        && catalog
            .apps
            .iter()
            .any(|a| a.key == app.key && !selected.iter().any(|b| b.path == a.path))
}

impl Preview {
    fn build(
        locations: &Locations,
        paths: Vec<PathBuf>,
        policy: &Policy,
        control: &Control,
    ) -> Result<Self, String> {
        if paths.is_empty() {
            return Err("请选择要检查的软件包".into());
        }
        let mut seen = HashSet::new();
        let mut preview = Self {
            apps: Vec::new(),
            items: Vec::new(),
            warnings: Vec::new(),
            sources: Vec::new(),
        };
        for path in paths {
            control.check().map_err(|e| e.to_string())?;
            if !seen.insert(path.clone()) {
                continue;
            }
            let app = locations.read(&path)?;
            let stamp = Stamp::read(&path)?;
            let owner = preview.apps.len();
            let blocked = policy.reason(&app);
            if let Some(reason) = blocked {
                preview.warnings.push(format!("{} — {reason}", app.name));
            }
            if !app.trashed {
                let category = match app.kind {
                    Kind::App => "应用程序",
                    Kind::Plugin => "插件",
                    Kind::Widget => "小组件",
                };
                preview.add(
                    owner,
                    path,
                    (category, "软件包本体"),
                    true,
                    true,
                    blocked,
                    control,
                );
            }
            preview.sources.push(stamp);
            preview.apps.push(app);
        }
        control.check().map_err(|e| e.to_string())?;
        let catalog = locations.catalog();
        let mut eligible = HashSet::new();
        for (i, app) in preview.apps.iter().enumerate() {
            if policy.reason(app).is_some() {
                continue;
            }
            if other_copy(app, &preview.apps, &catalog) {
                preview
                    .warnings
                    .push(format!("{} 还有其他安装副本，已保留共用数据", app.name));
            } else {
                eligible.insert(i);
            }
        }
        control.check().map_err(|e| e.to_string())?;
        if !eligible.is_empty() {
            let matches = related::find(
                locations,
                &preview.apps,
                &catalog,
                &mut preview.warnings,
                policy.quiet,
            );
            for candidate in matches {
                control.check().map_err(|e| e.to_string())?;
                if eligible.contains(&candidate.owner) {
                    preview.add(
                        candidate.owner,
                        candidate.path,
                        (candidate.category, candidate.reason),
                        candidate.suggested,
                        false,
                        None,
                        control,
                    );
                }
            }
        }
        preview.warnings.extend(catalog.warnings);
        preview
            .items
            .sort_by_key(|item| (item.owner, !item.main, !item.suggested));
        for (i, item) in preview.items.iter_mut().enumerate() {
            item.id = i;
        }
        Ok(preview)
    }

    #[allow(clippy::too_many_arguments)]
    fn add(
        &mut self,
        owner: usize,
        path: PathBuf,
        (category, reason): (&'static str, &'static str),
        suggested: bool,
        main: bool,
        blocked: Option<&str>,
        control: &Control,
    ) {
        let result = if let Some(reason) = blocked {
            Err(reason.to_owned())
        } else {
            Snapshot::read(&path, control)
        };
        let (snapshot, disabled, bytes) = match result {
            Ok(value) => {
                let bytes = value.bytes();
                (Some(value), None, bytes)
            }
            Err(error) => (None, Some(error), 0),
        };
        self.items.push(Entry {
            id: self.items.len(),
            owner,
            path,
            category,
            reason,
            bytes,
            suggested: suggested && snapshot.is_some(),
            main,
            disabled,
            snapshot,
        });
    }

    fn check(&self, locations: &Locations, ids: &[usize], policy: &Policy) -> Result<(), String> {
        if ids.is_empty() {
            return Err("未选择任何项目".into());
        }
        let mut unique = HashSet::new();
        let mut reviewed = HashSet::new();
        for &id in ids {
            let item = self.items.get(id).ok_or("无效的项目")?;
            if !unique.insert(id) || item.snapshot.is_none() {
                return Err("包含重复或受保护的项目".into());
            }
            if reviewed.insert(item.owner) {
                let app = &self.apps[item.owner];
                self.sources[item.owner].check(&app.path)?;
                let current = locations.read(&app.path)?;
                if current != *app {
                    return Err("软件包信息已变更，请重新查找".into());
                }
                if let Some(reason) = policy.reason(app) {
                    return Err(format!("{} — {reason}", app.name));
                }
            }
        }
        if ids.iter().any(|&i| !self.items[i].main) {
            let catalog = locations.catalog();
            // Re-run attribution before moving anything. A newly installed copy,
            // or leaving another copy in a multi-selection, vetoes related data.
            let removing: HashSet<_> = ids
                .iter()
                .map(|&i| &self.items[i])
                .filter(|item| item.main)
                .map(|item| &item.path)
                .collect();
            let current = related::find(
                locations,
                &self.apps,
                &catalog,
                &mut Vec::new(),
                policy.quiet,
            );
            for item in ids
                .iter()
                .map(|&i| &self.items[i])
                .filter(|item| !item.main)
            {
                let app = &self.apps[item.owner];
                let mut copies = catalog
                    .apps
                    .iter()
                    .chain(&self.apps)
                    .filter(|other| !other.trashed && other.key == app.key)
                    .map(|other| &other.path)
                    .collect::<HashSet<_>>();
                copies.retain(|path| !removing.contains(*path));
                let data_only = !app.trashed
                    && !removing.contains(&app.path)
                    && !self
                        .apps
                        .iter()
                        .any(|other| other.key == app.key && other.path != app.path);
                if !(copies.is_empty()
                    || (data_only && copies.len() == 1 && copies.contains(&app.path)))
                    || !current.iter().any(|c| {
                        c.path == item.path && c.owner == item.owner && c.reason == item.reason
                    })
                {
                    return Err(format!(
                        "{} 的归属或其他安装副本已变更，请重新查找",
                        item.path.display()
                    ));
                }
            }
        }
        for &id in ids {
            let item = &self.items[id];
            item.snapshot
                .as_ref()
                .ok_or("项目已锁定")?
                .check(&item.path)?;
        }
        Ok(())
    }
}

struct Session {
    id: u64,
    control: Arc<Control>,
    preview: Option<Arc<Preview>>,
}

/// Each new selection cancels the previous scan. No registry lock is held while
/// walking application packages or when calling back to the system Trash.
#[derive(Default)]
pub struct Service {
    next: AtomicU64,
    current: Mutex<Option<Session>>,
    undo: Mutex<Vec<Receipt>>,
    #[cfg(test)]
    layout: Option<Locations>,
}

impl Service {
    fn locations(&self) -> Result<Locations, String> {
        #[cfg(test)]
        if let Some(locations) = &self.layout {
            return Ok(locations.clone());
        }
        Locations::local()
    }

    pub fn catalog(&self) -> Result<Catalog, String> {
        Ok(self.locations()?.catalog())
    }

    pub fn begin(&self) -> u64 {
        let id = self.next.fetch_add(1, Ordering::Relaxed) + 1;
        if let Some(old) = self.current.lock().unwrap().replace(Session {
            id,
            control: Arc::default(),
            preview: None,
        }) {
            old.control.cancel();
        }
        id
    }

    pub fn dismiss(&self, id: u64) {
        let mut guard = self.current.lock().unwrap();
        if let Some(old) = guard.take_if(|s| s.id == id) {
            old.control.cancel();
        }
    }

    pub fn inspect(
        &self,
        id: u64,
        paths: Vec<PathBuf>,
        policy: &Policy,
    ) -> Result<Arc<Preview>, String> {
        let control = self
            .current
            .lock()
            .unwrap()
            .as_ref()
            .filter(|s| s.id == id && s.preview.is_none())
            .ok_or("已取消")?
            .control
            .clone();
        let preview = Arc::new(Preview::build(&self.locations()?, paths, policy, &control)?);
        let mut guard = self.current.lock().unwrap();
        let session = guard
            .as_mut()
            .filter(|s| s.id == id && s.preview.is_none())
            .ok_or("已取消")?;
        session.preview = Some(preview.clone());
        Ok(preview)
    }

    pub fn remove(
        &self,
        id: u64,
        mut ids: Vec<usize>,
        policy: &Policy,
        mut trash: impl FnMut(&Path) -> Result<PathBuf, String>,
    ) -> Result<ResultSummary, String> {
        let mut undo = self.undo.try_lock().map_err(|_| "另一项卸载操作正在进行")?;
        let preview = self
            .current
            .lock()
            .unwrap()
            .take_if(|s| s.id == id)
            .and_then(|s| s.preview)
            .ok_or("请重新查找关联文件")?;
        let locations = self.locations()?;
        preview.check(&locations, &ids, policy)?;
        // Move bundles first. If moving an app fails, do not touch any of its data.
        ids.sort_by_key(|&i| (!preview.items[i].main, i));
        let mut summary = ResultSummary::default();
        for i in ids {
            let item = &preview.items[i];
            let previous = item.snapshot.as_ref().unwrap().stamp;
            match previous.check(&item.path).and_then(|_| trash(&item.path)) {
                Err(err) => {
                    summary
                        .errors
                        .push(format!("{} — {err}。其余项目未移动", item.path.display()));
                    break;
                }
                Ok(destination) => {
                    if summary.completed.is_empty() {
                        undo.clear();
                    }
                    summary.completed.push(item.path.clone());
                    summary.trash_paths.push(destination.clone());
                    match Receipt::capture(&item.path, previous, destination, &locations) {
                        Ok(receipt) => undo.push(receipt),
                        Err(err) => summary.errors.push(format!(
                            "{} 已移动，无法自动撤销 — {err}",
                            item.path.display()
                        )),
                    }
                }
            }
        }
        summary.undo_count = undo.len();
        Ok(summary)
    }

    pub fn restore(&self) -> Result<ResultSummary, String> {
        let mut undo = self.undo.try_lock().map_err(|_| "另一项卸载操作正在进行")?;
        if undo.is_empty() {
            return Err("没有可撤销的卸载".into());
        }
        let mut summary = ResultSummary::default();
        undo.retain(|receipt| match receipt.restore() {
            Ok(()) => {
                summary.completed.push(receipt.original.clone());
                false
            }
            Err(err) => {
                summary
                    .errors
                    .push(format!("{} — {err}", receipt.original.display()));
                true
            }
        });
        summary.undo_count = undo.len();
        Ok(summary)
    }
}

#[cfg(test)]
mod tests;
