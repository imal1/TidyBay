use super::duplicates::{equal, folder_allowed, open_file};
use super::*;
use std::ffi::CString;
use std::fs::OpenOptions;
use std::io::{Read, Write};
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::sync::atomic::{AtomicU64, Ordering};

#[derive(Debug, Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum Operation {
    Trash,
    Sort,
    Export { destination: PathBuf },
    Transfer { destination: PathBuf },
}

#[derive(Default, Serialize)]
pub struct Outcome {
    pub completed: usize,
    pub failed: usize,
    pub bytes: u64,
    pub stopped: bool,
    pub issues: Vec<String>,
}

impl Index {
    pub fn run(
        &mut self,
        worker: &Worker,
        revision: u64,
        op: Operation,
        running: &HashSet<String>,
        installed: &HashSet<String>,
        mut trash: impl FnMut(&Path, Option<&str>, bool) -> Result<(), String>,
    ) -> Result<Outcome, String> {
        if self.consumed || revision != self.revision || self.selected.is_empty() {
            return Err("选择已经失效，请重新扫描".into());
        }
        match (&op, self.tool) {
            (Operation::Trash, _) | (Operation::Sort, Tool::Downloads) => (),
            (
                Operation::Export { destination } | Operation::Transfer { destination },
                Tool::Messenger,
            ) => {
                if self
                    .chat_roots
                    .iter()
                    .any(|root| destination.starts_with(root))
                {
                    return Err(
                        "请选择微信和 QQ 数据目录以外的文件夹，以免再次扫描或清理导出的附件".into(),
                    );
                }
                if !folder_allowed(destination) {
                    return Err("请选择可写的普通文件夹作为导出位置".into());
                }
            }
            _ => return Err("不支持此操作".into()),
        }
        for family in self.groups.values() {
            if family.iter().all(|id| self.selected.contains(id)) {
                return Err("每组至少保留一份".into());
            }
        }
        let mut ids: Vec<_> = self.selected.iter().copied().collect();
        ids.sort_unstable();
        if !matches!(op, Operation::Export { .. })
            && ids.iter().any(|&id| self.items[id].export_only)
        {
            return Err("应用正在运行，仅可导出副本".into());
        }
        if ids.iter().any(|&id| self.items[id].disabled.is_some()) {
            return Err("无法处理受保护的项目".into());
        }
        self.consumed = true;
        let mut outcome = Outcome::default();
        let models_ok = if ids
            .iter()
            .any(|&id| self.items[id].source == "Ollama" && self.items[id].category == "本地模型")
        {
            self.ollama
                .as_ref()
                .is_some_and(|g| g.check(worker).is_ok())
        } else {
            true
        };
        for (n, id) in ids.into_iter().enumerate() {
            let item = &self.items[id];
            if worker.check().is_err() {
                outcome.stopped = true;
                break;
            }
            worker.publish(
                match op {
                    Operation::Trash => "正在移到废纸篓",
                    Operation::Sort => "正在分类整理",
                    Operation::Export { .. } => "正在导出并校验",
                    Operation::Transfer { .. } => "正在迁移并校验",
                },
                &item.path,
                n,
                outcome.bytes,
            );
            let perform = || -> Result<(), String> {
                if !models_ok && item.source == "Ollama" && item.category == "本地模型" {
                    return Err("模型清单已变化，请重新扫描".into());
                }
                if let Some(app) = &item.app {
                    if running.contains(&app.to_lowercase())
                        && !matches!(op, Operation::Export { .. })
                    {
                        return Err("应用正在运行，已跳过".into());
                    }
                    if self.tool == Tool::Leftovers && files::known(app, installed) {
                        return Err("发现关联应用，已保留".into());
                    }
                }
                if self.tool == Tool::Browser
                    && item.category == "浏览历史"
                    && privacy::has_sidecars(&item.path)
                {
                    return Err("浏览器数据库状态发生变化，已跳过".into());
                }
                if self.tool == Tool::Downloads
                    && item
                        .path
                        .with_file_name(format!("{}.aria2", name(&item.path)))
                        .exists()
                {
                    return Err("文件仍在下载，已跳过".into());
                }
                item.snapshot.check(worker)?;
                for link in &item.linked {
                    link.check(worker)?;
                }
                if let Some(group) = item.group {
                    let survivor = self.groups[&group]
                        .iter()
                        .filter(|id| !self.selected.contains(id))
                        .any(|&id| {
                            let keep = &self.items[id].snapshot;
                            equal(worker, &item.snapshot, keep).unwrap_or(false)
                        });
                    if !survivor {
                        return Err("保留的副本已变化或不可用，未移走此文件".into());
                    }
                }
                match &op {
                    Operation::Sort => {
                        let root = item.path.parent().ok_or(STALE)?;
                        let dir = ensure_subfolder(root, Path::new(&item.category))?;
                        item.snapshot.identity.check(&item.path)?;
                        return rename_new(&item.path, &dir.join(name(&item.path)));
                    }
                    Operation::Export { destination } | Operation::Transfer { destination } => {
                        let relative = item.relative.as_ref().ok_or(STALE)?;
                        let sub = Path::new("TidyBay 附件").join(relative.parent().ok_or(STALE)?);
                        let dir = ensure_subfolder(destination, &sub)?;
                        let target = dir.join(name(&item.path));
                        copy_verified(worker, &item.snapshot, &target)?;
                        if matches!(op, Operation::Export { .. }) {
                            return Ok(());
                        }
                    }
                    Operation::Trash => (),
                }
                worker.check()?;
                item.snapshot.identity.check(&item.path)?;
                trash(
                    &item.path,
                    item.app.as_deref(),
                    self.tool == Tool::Leftovers,
                )?;
                // A model's manifest goes first. If this fails, all of the
                // associated data is left alone. Shared layers never enter this list.
                for link in &item.linked {
                    link.identity
                        .check(&link.path)
                        .and_then(|_| trash(&link.path, item.app.as_deref(), false))
                        .map_err(|e| format!("已移走模型清单，部分模型层仍保留：{e}"))?;
                }
                Ok(())
            };
            let mut perform = perform;
            match perform() {
                Ok(()) => {
                    outcome.completed += 1;
                    outcome.bytes = outcome.bytes.saturating_add(item.bytes);
                }
                Err(_) if worker.check().is_err() => {
                    outcome.stopped = true;
                    break;
                }
                Err(e) => {
                    outcome.failed += 1;
                    if outcome.issues.len() < LIMIT {
                        outcome
                            .issues
                            .push(format!("{} — {e}", item.path.display()));
                    }
                }
            }
        }
        Ok(outcome)
    }
}

fn ensure_subfolder(root: &Path, relative: &Path) -> Result<PathBuf, String> {
    if !original(root) || !root.is_dir() || relative.as_os_str().is_empty() {
        return Err(STALE.into());
    }
    let mut dir = root.to_owned();
    for part in relative.components() {
        let Component::Normal(leaf) = part else {
            return Err("目录无效".into());
        };
        dir.push(leaf);
        if let Err(e) = fs::DirBuilder::new().mode(0o700).create(&dir)
            && e.kind() != std::io::ErrorKind::AlreadyExists
        {
            return Err(e.to_string());
        }
        if !original(&dir) || !dir.is_dir() {
            return Err("目标文件夹无效或是链接".into());
        }
    }
    Ok(dir)
}

fn rename_new(from: &Path, to: &Path) -> Result<(), String> {
    if !original(from) || !to.parent().is_some_and(original) {
        return Err(STALE.into());
    }
    let from = CString::new(from.as_os_str().as_encoded_bytes()).map_err(|_| STALE)?;
    let to = CString::new(to.as_os_str().as_encoded_bytes()).map_err(|_| STALE)?;
    #[cfg(target_os = "macos")]
    // SAFETY: both strings live through this call. RENAME_EXCL and
    // RENAME_NOFOLLOW_ANY reject collisions and redirected parents atomically.
    let result = unsafe { libc::renamex_np(from.as_ptr(), to.as_ptr(), libc::RENAME_EXCL | 0x10) };
    #[cfg(target_os = "linux")]
    // SAFETY: the path strings are NUL-terminated and remain live.
    let result = unsafe {
        libc::renameat2(
            libc::AT_FDCWD,
            from.as_ptr(),
            libc::AT_FDCWD,
            to.as_ptr(),
            libc::RENAME_NOREPLACE,
        )
    };
    if result == 0 {
        return Ok(());
    }
    let err = std::io::Error::last_os_error();
    if err.kind() == std::io::ErrorKind::AlreadyExists {
        return Err("目标已有同名文件，保留原件".into());
    }
    Err(err.to_string())
}

fn copy_verified(worker: &Worker, source: &Snapshot, target: &Path) -> Result<(), String> {
    static NEXT: AtomicU64 = AtomicU64::new(0);
    if fs::symlink_metadata(target).is_ok() {
        return Err("目标已有同名文件，保留原件".into());
    }
    let mut input = open_file(source)?;
    let temp = target.with_file_name(format!(
        ".tidybay-{}-{}.partial",
        std::process::id(),
        NEXT.fetch_add(1, Ordering::Relaxed)
    ));
    let mut options = OpenOptions::new();
    options.create_new(true).write(true).mode(0o600);
    #[cfg(target_os = "macos")]
    options.custom_flags(libc::O_NOFOLLOW_ANY);
    let mut out = options.open(&temp).map_err(|e| e.to_string())?;
    let created = out.metadata().map_err(|e| e.to_string())?;
    let result = (|| {
        let mut buffer = vec![0u8; 256 * 1024];
        let mut left = source.identity.length;
        while left > 0 {
            worker.check()?;
            let n = left.min(buffer.len() as u64) as usize;
            input
                .read_exact(&mut buffer[..n])
                .map_err(|e| e.to_string())?;
            out.write_all(&buffer[..n]).map_err(|e| e.to_string())?;
            left -= n as u64;
        }
        #[cfg(target_os = "macos")]
        {
            use std::os::fd::AsRawFd;
            // SAFETY: both are verified file descriptors. Preserve quarantine
            // and resource forks rather than silently dropping extended data.
            if unsafe {
                libc::fcopyfile(
                    input.as_raw_fd(),
                    out.as_raw_fd(),
                    std::ptr::null_mut(),
                    libc::COPYFILE_XATTR,
                )
            } != 0
            {
                return Err(std::io::Error::last_os_error().to_string());
            }
        }
        out.set_modified(
            input
                .metadata()
                .and_then(|m| m.modified())
                .map_err(|e| e.to_string())?,
        )
        .map_err(|e| e.to_string())?;
        out.sync_all().map_err(|e| e.to_string())?;
        let check = Snapshot::read(&temp, worker)?;
        if !equal(worker, source, &check)? {
            return Err("副本校验失败，保留原件".into());
        }
        rename_new(&temp, target)?;
        let now = fs::symlink_metadata(target).map_err(|e| e.to_string())?;
        if (created.dev(), created.ino(), source.identity.length)
            != (now.dev(), now.ino(), now.len())
        {
            return Err(STALE.into());
        }
        Ok(())
    })();
    // Never remove an existing destination or a substituted temp file.
    if result.is_err()
        && original(&temp)
        && fs::symlink_metadata(&temp)
            .is_ok_and(|m| m.dev() == created.dev() && m.ino() == created.ino())
    {
        let _ = fs::remove_file(&temp);
    }
    result
}
