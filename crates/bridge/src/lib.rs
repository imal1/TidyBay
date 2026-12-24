//! In-process bridge. A short registry lock only protects session membership.
//! The native client never receives a filesystem write API taking arbitrary paths.
mod apps;
mod maintenance;
mod tools;
use disk_usage::{Collector, Control, Method, Tree, ViewRequest, cloud, scan};
use serde::Deserialize;
use serde_json::{Value, json};
use std::collections::HashMap;
use std::ffi::{CStr, CString, c_char};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::PathBuf;
use std::sync::{
    Arc, LazyLock, Mutex, OnceLock,
    atomic::{AtomicU64, Ordering},
    mpsc,
};

struct Job {
    control: Control,
    result: OnceLock<Result<Tree, String>>,
    finished: Mutex<mpsc::Receiver<()>>,
    collector: Mutex<Collector>,
}

#[derive(Default)]
struct Engine {
    apps: uninstaller::Service,
    maintenance: maintenance::Maintenance,
    tools: tools::Tools,
    next: AtomicU64,
    jobs: Mutex<HashMap<u64, Arc<Job>>>,
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "camelCase")]
enum Op {
    Tools {
        request: tools::Action,
    },
    Maintenance {
        request: maintenance::Action,
    },
    Applications {
        request: apps::Action,
    },
    Start {
        path: PathBuf,
        #[serde(default)]
        administrator: bool,
        #[serde(default)]
        quiet: bool,
    },
    Accounts,
    Cloud {
        profile: cloud::Profile,
    },
    Space {
        path: PathBuf,
    },
    ThinSnapshots {
        path: PathBuf,
        volume: String,
        gigabytes: u64,
        confirmation: String,
    },
    DeleteSnapshot {
        path: PathBuf,
        uuid: String,
        confirmation: String,
    },
    Poll {
        #[serde(default)]
        wait: bool,
    },
    Forget,
    View {
        request: ViewRequest,
    },
    Stale {
        ids: Vec<u32>,
    },
    Verify {
        id: u32,
    },
    Toggle {
        id: u32,
    },
    Collected,
    Clear,
    Prepare {
        method: Method,
        confirmation: String,
    },
    Cancel,
    Execute {
        ticket: u64,
    },
}

#[derive(Deserialize)]
struct Request {
    #[serde(default)]
    job: u64,
    #[serde(flatten)]
    op: Op,
}

type TrashFn = unsafe extern "C" fn(*const c_char, *mut c_char, usize) -> bool;
static ENGINE: LazyLock<Engine> = LazyLock::new(Engine::default);

impl Engine {
    fn start(&self, path: PathBuf, administrator: bool, quiet: bool) -> Result<u64, String> {
        if !path.is_absolute() {
            return Err("请选择绝对路径".to_owned());
        }
        let mut control = if administrator {
            Control::administrator_retry()
        } else {
            Control::default()
        };
        if quiet {
            control = control.quiet_scan(&path);
        }
        self.spawn(control, move |control| {
            scan(&path, control).map_err(|err| format!("{} — {err}", path.display()))
        })
    }

    fn spawn(
        &self,
        control: Control,
        work: impl FnOnce(&Control) -> Result<Tree, String> + Send + 'static,
    ) -> Result<u64, String> {
        let id = self.next.fetch_add(1, Ordering::Relaxed) + 1;
        let (notify, finished) = mpsc::channel();
        let job = Arc::new(Job {
            control,
            result: OnceLock::new(),
            finished: Mutex::new(finished),
            collector: Mutex::default(),
        });
        let worker = job.clone();
        std::thread::Builder::new()
            .name(format!("scan-{id}"))
            .spawn(move || {
                let outcome = catch_unwind(AssertUnwindSafe(|| work(&worker.control)))
                    .unwrap_or_else(|_| Err("扫描中断".to_string()));
                let _ = worker.result.set(outcome);
                let _ = notify.send(());
            })
            .map_err(|e| e.to_string())?;
        self.jobs.lock().unwrap().insert(id, job);
        Ok(id)
    }

    fn request(&self, body: &[u8], trash: Option<TrashFn>) -> Result<Value, String> {
        let Request { job: key, op } = serde_json::from_slice(body).map_err(|e| e.to_string())?;
        if let Op::Tools { request } = op {
            return self.tools.handle(key, request, &self.apps, trash);
        }
        if let Op::Maintenance { request } = op {
            return self.maintenance.handle(key, request, &self.apps, trash);
        }
        if let Op::Applications { request } = op {
            return apps::handle(&self.apps, key, request, trash);
        }
        if let Op::Start {
            path,
            administrator,
            quiet,
        } = op
        {
            return self.start(path, administrator, quiet).map(Value::from);
        }
        if let Op::Accounts = op {
            return Ok(json!(cloud::accounts()?));
        }
        if let Op::Cloud { profile } = op {
            return self
                .spawn(Control::default(), move |control| {
                    cloud::scan(profile, control)
                })
                .map(Value::from);
        }
        if let Op::Space { path } = op {
            return Ok(json!(disk_usage::space::inspect(&path)?));
        }
        if let Op::ThinSnapshots {
            path,
            volume,
            gigabytes,
            confirmation,
        } = op
        {
            disk_usage::space::thin_snapshots(&path, &volume, gigabytes, &confirmation)?;
            return Ok(Value::Bool(true));
        }
        if let Op::DeleteSnapshot {
            path,
            uuid,
            confirmation,
        } = op
        {
            disk_usage::space::delete_snapshot(&path, &uuid, &confirmation)?;
            return Ok(Value::Bool(true));
        }
        if let Op::Forget = op {
            if let Some(job) = self.jobs.lock().unwrap().remove(&key) {
                job.control.cancel();
            }
            return Ok(Value::Bool(true));
        }
        let job = self
            .jobs
            .lock()
            .unwrap()
            .get(&key)
            .cloned()
            .ok_or("扫描已关闭")?;
        if let Op::Poll { wait } = op {
            // The native client waits off the UI thread. The timeout delivers
            // progress snapshots, while completion wakes it immediately.
            if wait && job.result.get().is_none() {
                let _ = job
                    .finished
                    .lock()
                    .unwrap()
                    .recv_timeout(std::time::Duration::from_millis(100));
            }
            let result = job.result.get();
            return Ok(json!({
                "done": result.is_some(),
                "progress": job.control.progress(),
                "failure": result.and_then(|r| r.as_ref().err()),
            }));
        }
        let tree = job
            .result
            .get()
            .ok_or("正在扫描")?
            .as_ref()
            .map_err(Clone::clone)?;
        match op {
            Op::View { request } => return Ok(json!(tree.view(&request)?)),
            Op::Stale { ids } => return Ok(json!(tree.stale_items(&ids)?)),
            Op::Verify { id } => {
                tree.verify(id)?;
                return Ok(Value::Bool(true));
            }
            _ => {}
        }
        let mut collector = job.collector.lock().map_err(|_| "请重新扫描")?;
        match op {
            Op::Collected => (),
            Op::Toggle { id } => collector.toggle(tree, id)?,
            Op::Clear => collector.clear(),
            Op::Prepare {
                method,
                confirmation,
            } => return Ok(json!(collector.prepare(method, &confirmation)?)),
            Op::Cancel => collector.cancel(),
            Op::Execute { ticket } => {
                let outcome = collector.execute(tree, ticket, |path| {
                    let callback = trash.ok_or("未连接系统废纸篓")?;
                    let name = CString::new(path.as_os_str().as_encoded_bytes())
                        .map_err(|_| "路径无效")?;
                    let mut error = [0 as c_char; 1024];
                    // SAFETY: Swift consumes path synchronously and is told the exact error capacity.
                    if unsafe { callback(name.as_ptr(), error.as_mut_ptr(), error.len()) } {
                        return Ok(());
                    }
                    let message = error
                        .iter()
                        .take_while(|&&byte| byte != 0)
                        .map(|&b| b as u8)
                        .collect::<Vec<_>>();
                    Err(String::from_utf8_lossy(&message).into_owned())
                })?;
                return Ok(json!(outcome));
            }
            _ => unreachable!(),
        }
        Ok(json!(collector.contents(tree)))
    }
}

/// # Safety
/// The request must be a valid NUL-terminated string for this call. The optional
/// trash callback may write at most the specified bytes, and cannot retain pointers.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn disk_call(body: *const c_char, trash: Option<TrashFn>) -> *mut c_char {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if body.is_null() {
            return Err("请求为空".into());
        }
        // SAFETY: the caller provides the live request string.
        ENGINE.request(unsafe { CStr::from_ptr(body) }.to_bytes(), trash)
    }))
    .unwrap_or_else(|_| Err("磁盘操作中断，请重新扫描".into()));
    let response = match result {
        Ok(data) => json!({"data": data}),
        Err(error) => json!({"error": error}),
    };
    CString::new(response.to_string()).unwrap().into_raw()
}

/// # Safety
/// Pass only a pointer returned by disk_call, exactly once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn disk_release(response: *mut c_char) {
    if !response.is_null() {
        // SAFETY: ownership is transferred back to Rust by the caller.
        drop(unsafe { CString::from_raw(response) });
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{Duration, Instant};

    fn call(engine: &Engine, value: Value) -> Result<Value, String> {
        engine.request(value.to_string().as_bytes(), None)
    }

    #[test]
    fn waiting_for_completion_still_delivers_progress_and_failures() {
        let engine = Engine::default();
        let (release, held) = mpsc::channel();
        let id = engine
            .spawn(Control::default(), move |_| {
                let _ = held.recv_timeout(Duration::from_secs(5));
                Err("test failure".into())
            })
            .unwrap();
        let request = json!({"op":"poll", "job":id, "wait":true});
        let running = call(&engine, request.clone()).unwrap();
        assert_eq!(running["done"], false);
        assert!(running["progress"].is_object());
        release.send(()).unwrap();
        let deadline = Instant::now() + Duration::from_secs(2);
        loop {
            let status = call(&engine, request.clone()).unwrap();
            if status["done"] == true {
                assert_eq!(status["failure"], "test failure");
                break;
            }
            assert!(Instant::now() < deadline);
        }
    }

    #[test]
    fn sessions_are_independent_and_forget_invalidates_old_ids() {
        let engine = Engine::default();
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("记录"), "abc").unwrap();
        let a = engine.start(dir.path().to_owned(), false, true).unwrap();
        let b = engine.start(dir.path().to_owned(), false, false).unwrap();
        assert_ne!(a, b);
        call(&engine, json!({"op":"forget","job":a})).unwrap();
        assert!(call(&engine, json!({"op":"poll","job":a})).is_err());
        let deadline = Instant::now() + Duration::from_secs(5);
        while call(&engine, json!({"op":"poll","job":b})).unwrap()["done"] != true {
            assert!(Instant::now() < deadline);
            std::thread::sleep(Duration::from_millis(2));
        }
        let page = call(
            &engine,
            json!({"op":"view","job":b,"request":{"metric":"logical"}}),
        )
        .unwrap();
        assert_eq!(page["rows"][0]["name"], "记录");
        assert_eq!(page["rows"][0]["logical"], 3);
        assert!(call(&engine, json!({"op":"execute","job":b,"ticket":1})).is_err());
        assert!(call(&engine, json!({"op":"toggle","job":b,"id":0})).is_err());
        call(&engine, json!({"op":"forget","job":b})).unwrap();
        assert!(engine.jobs.lock().unwrap().is_empty());
    }

    #[test]
    fn ffi_converts_invalid_requests_to_owned_errors() {
        let bad = CString::new("not JSON").unwrap();
        // SAFETY: bad is a live C string. Exactly one release for each response.
        unsafe {
            for body in [std::ptr::null(), bad.as_ptr()] {
                let response = disk_call(body, None);
                let value: Value =
                    serde_json::from_slice(CStr::from_ptr(response).to_bytes()).unwrap();
                assert!(value["error"].is_string());
                disk_release(response);
            }
        }
    }
}
