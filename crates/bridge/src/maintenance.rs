use super::TrashFn;
use disk_usage::{
    cache::{self, Choice, Filter, Report, Worker},
    visibility::Visibility,
};
use serde::Deserialize;
use serde_json::{Value, json};
use std::collections::HashSet;
use std::ffi::{CString, c_char};
use std::path::{Path, PathBuf};
use std::sync::{
    Arc, Mutex, OnceLock,
    atomic::{AtomicBool, AtomicU64, Ordering},
};

#[derive(Deserialize)]
#[serde(tag = "action", rename_all = "camelCase")]
pub enum Action {
    Inspect {
        paths: Vec<PathBuf>,
    },
    Visibility {
        ids: Vec<usize>,
        hidden: bool,
    },
    UndoVisibility,
    Begin,
    Scan {
        filter: Filter,
    },
    Progress,
    Stop,
    Dismiss,
    Files {
        group: usize,
        offset: usize,
    },
    Clean {
        choices: Vec<Choice>,
        running: HashSet<String>,
    },
}

#[derive(Default)]
struct CacheJob {
    scan: Worker,
    clean: Worker,
    report: OnceLock<Report>,
    started: AtomicBool,
    consumed: AtomicBool,
}
impl CacheJob {
    fn cancel(&self) {
        self.scan.cancel();
        self.clean.cancel();
    }
}

#[derive(Default)]
pub struct Maintenance {
    visibility: Mutex<Visibility>,
    next: AtomicU64,
    job: Mutex<Option<(u64, Arc<CacheJob>)>>,
}

impl Maintenance {
    pub fn handle(
        &self,
        key: u64,
        action: Action,
        applications: &uninstaller::Service,
        trash: Option<TrashFn>,
    ) -> Result<Value, String> {
        match action {
            Action::Begin => {
                let id = self.next.fetch_add(1, Ordering::Relaxed) + 1;
                if let Some((_, old)) = self.job.lock().unwrap().replace((id, Arc::default())) {
                    old.cancel();
                }
                return Ok(json!(id));
            }
            Action::Dismiss => {
                if let Some((_, old)) = self.job.lock().unwrap().take_if(|(id, _)| *id == key) {
                    old.cancel();
                }
                return Ok(json!(true));
            }
            Action::Inspect { paths } => {
                let mut session = self.visibility.lock().unwrap();
                session.inspect(paths);
                return Ok(json!(&*session));
            }
            Action::Visibility { ids, hidden } => {
                let mut session = self.visibility.lock().unwrap();
                session.apply(key, &ids, hidden)?;
                return Ok(json!(&*session));
            }
            Action::UndoVisibility => {
                let mut session = self.visibility.lock().unwrap();
                session.undo(key)?;
                return Ok(json!(&*session));
            }
            _ => {}
        }
        let job = self
            .job
            .lock()
            .unwrap()
            .as_ref()
            .filter(|(id, _)| *id == key)
            .map(|(_, job)| job.clone())
            .ok_or("缓存扫描已关闭")?;
        match action {
            Action::Scan { filter } => {
                if job.started.swap(true, Ordering::SeqCst) {
                    return Err("请重新发起扫描".into());
                }
                let catalog = applications.catalog()?;
                let apps = catalog
                    .apps
                    .into_iter()
                    .filter(|a| a.kind == uninstaller::Kind::App)
                    .map(|a| cache::App {
                        name: a.name,
                        identifier: a.identifier,
                        path: a.path,
                    })
                    .collect();
                let mut report = job.scan.scan(&filter, apps)?;
                report.restricted += catalog.warnings.len();
                report.issues.extend(catalog.warnings);
                let output = json!(&report);
                job.report.set(report).map_err(|_| "缓存扫描已变动")?;
                Ok(output)
            }
            Action::Progress => {
                let worker = if job.consumed.load(Ordering::Acquire) {
                    &job.clean
                } else {
                    &job.scan
                };
                Ok(json!(worker.progress()))
            }
            Action::Stop => {
                job.cancel();
                Ok(json!(true))
            }
            Action::Files { group, offset } => Ok(json!(
                job.report.get().ok_or("请先扫描")?.page(group, offset)?
            )),
            Action::Clean { choices, running } => {
                let callback = trash.ok_or("未连接系统废纸篓")?;
                let report = job.report.get().ok_or("请先扫描")?;
                if job.consumed.swap(true, Ordering::SeqCst) {
                    return Err("清理计划已使用，请重新扫描".into());
                }
                let result = report.clean(&job.clean, &choices, &running, |path, app| {
                    move_file(path, app.map(|a| a.identifier.as_str()), callback)
                })?;
                Ok(json!(result))
            }
            _ => unreachable!(),
        }
    }
}

// The active-app check and Finder-alias check are repeated by the native
// callback immediately before asking macOS to recycle a regular file.
fn move_file(path: &Path, identifier: Option<&str>, callback: TrashFn) -> Result<(), String> {
    let input = CString::new(json!({"path":path,"identifier":identifier}).to_string())
        .map_err(|_| "无效路径")?;
    let mut output = [0 as c_char; 1024];
    // SAFETY: both pointers remain valid for this synchronous call.
    if unsafe { callback(input.as_ptr(), output.as_mut_ptr(), output.len()) } {
        return Ok(());
    }
    let bytes: Vec<u8> = output
        .into_iter()
        .take_while(|&b| b != 0)
        .map(|b| b as u8)
        .collect();
    Err(String::from_utf8_lossy(&bytes).into_owned())
}
