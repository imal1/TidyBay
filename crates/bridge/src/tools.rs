use super::TrashFn;
use disk_usage::special::{Change, Index, Operation, Options, Query, Tool, Worker};
use serde::Deserialize;
use serde_json::{Value, json};
use std::collections::{HashMap, HashSet};
use std::ffi::{CString, c_char};
use std::path::Path;
use std::sync::{
    Arc, Mutex,
    atomic::{AtomicBool, AtomicU64, Ordering},
};

#[derive(Deserialize)]
#[serde(tag = "action", rename_all = "camelCase")]
pub enum Action {
    Begin,
    Scan {
        options: Options,
    },
    Page {
        query: Query,
    },
    Select {
        query: Query,
        change: Change,
    },
    Perform {
        revision: u64,
        operation: Operation,
        running: HashSet<String>,
    },
    Progress,
    Stop,
    Dismiss,
    Startup,
    Permissions,
}

#[derive(Default)]
struct Job {
    worker: Worker,
    started: AtomicBool,
    leftovers: AtomicBool,
    index: Mutex<Option<Index>>,
}
#[derive(Default)]
pub struct Tools {
    jobs: Mutex<HashMap<u64, Arc<Job>>>,
    next: AtomicU64,
}

fn installed(apps: &uninstaller::Service) -> Result<HashSet<String>, String> {
    let list = apps.catalog()?;
    let ids: HashSet<_> = list
        .apps
        .into_iter()
        .filter(|a| !a.identifier.is_empty())
        .map(|a| a.identifier.to_lowercase())
        .collect();
    if ids.is_empty() {
        return Err("无法获取已安装的应用清单".into());
    }
    Ok(ids)
}

impl Tools {
    pub fn handle(
        &self,
        key: u64,
        action: Action,
        apps: &uninstaller::Service,
        trash: Option<TrashFn>,
    ) -> Result<Value, String> {
        match action {
            Action::Begin => {
                let mut jobs = self.jobs.lock().unwrap();
                if jobs.len() >= 16 {
                    return Err("扫描数量已达上限，请先关闭部分结果".into());
                }
                let id = self.next.fetch_add(1, Ordering::Relaxed) + 1;
                jobs.insert(id, Arc::default());
                return Ok(json!(id));
            }
            Action::Dismiss => {
                let old = self.jobs.lock().unwrap().remove(&key);
                if let Some(job) = old {
                    job.worker.cancel()
                }
                return Ok(json!(true));
            }
            Action::Permissions => return Ok(json!(apps.permissions()?)),
            Action::Startup => return Ok(json!(apps.startup()?)),
            _ => (),
        }
        let job = self
            .jobs
            .lock()
            .unwrap()
            .get(&key)
            .cloned()
            .ok_or("扫描已关闭")?;
        let stale = "扫描尚未完成或已使用";
        match action {
            Action::Stop => {
                job.worker.cancel();
                Ok(json!(true))
            }
            Action::Progress => Ok(json!(job.worker.progress())),
            Action::Scan { options } => {
                if job.started.swap(true, Ordering::SeqCst) {
                    return Err("请重新发起扫描".into());
                }
                let ids = if options.tool == Tool::Leftovers {
                    job.leftovers.store(true, Ordering::Release);
                    installed(apps)?
                } else {
                    HashSet::new()
                };
                let index = job.worker.scan(options, ids)?;
                let page = json!(index.page(&Query::default()));
                *job.index.lock().unwrap() = Some(index);
                Ok(page)
            }
            Action::Page { query } => {
                let guard = job.index.lock().unwrap();
                Ok(json!(guard.as_ref().ok_or(stale)?.page(&query)))
            }
            Action::Select { query, change } => {
                let mut guard = job.index.lock().unwrap();
                let index = guard.as_mut().ok_or(stale)?;
                index.change(&query, change)?;
                Ok(json!(index.page(&query)))
            }
            Action::Perform {
                revision,
                operation,
                running,
            } => {
                let callback = trash.ok_or("未连接系统废纸篓")?;
                let all = if job.leftovers.load(Ordering::Acquire) {
                    installed(apps)?
                } else {
                    HashSet::new()
                };
                let mut index = job.index.lock().unwrap().take().ok_or(stale)?;
                let result = index.run(
                    &job.worker,
                    revision,
                    operation,
                    &running,
                    &all,
                    |path, id, orphan| move_selected(path, id, orphan, callback),
                )?;
                Ok(json!(result))
            }
            _ => unreachable!(),
        }
    }
}

fn move_selected(
    path: &Path,
    app: Option<&str>,
    orphan: bool,
    callback: TrashFn,
) -> Result<(), String> {
    let message = CString::new(json!({"path":path,"app":app,"orphan":orphan}).to_string())
        .map_err(|_| "路径无效")?;
    let mut output = [0 as c_char; 1024];
    // SAFETY: input and output remain allocated for the synchronous native call.
    if unsafe { callback(message.as_ptr(), output.as_mut_ptr(), output.len()) } {
        return Ok(());
    }
    let bytes: Vec<_> = output
        .into_iter()
        .take_while(|b| *b != 0)
        .map(|b| b as u8)
        .collect();
    Err(String::from_utf8_lossy(&bytes).to_string())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn duplicate_job_requires_a_live_handle_and_cannot_be_redirected() {
        let tools = Tools::default();
        let apps = uninstaller::Service::default();
        let key = tools
            .handle(0, Action::Begin, &apps, None)
            .unwrap()
            .as_u64()
            .unwrap();
        assert!(
            tools
                .handle(
                    key,
                    Action::Page {
                        query: Query::default()
                    },
                    &apps,
                    None
                )
                .is_err()
        );
        tools.handle(key, Action::Dismiss, &apps, None).unwrap();
        assert!(tools.handle(key, Action::Progress, &apps, None).is_err());
        assert!(
            serde_json::from_value::<Action>(
                json!({"action":"perform","paths":["/"],"operation":{"kind":"trash"}})
            )
            .is_err()
        );
    }
}
