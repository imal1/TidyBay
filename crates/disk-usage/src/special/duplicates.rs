use super::*;
use std::collections::hash_map::DefaultHasher;
use std::fs::File;
use std::hash::Hasher;
use std::io::{Read, Seek, SeekFrom};
use std::os::unix::fs::OpenOptionsExt;

const SAMPLE: usize = 8192;
const BLOCK: usize = 256 * 1024;

// Equal data forks are insufficient when the file also has a resource fork.
#[cfg(target_os = "macos")]
fn has_resource_fork(path: &Path) -> Result<bool, String> {
    let path = std::ffi::CString::new(path.as_os_str().as_encoded_bytes()).map_err(|_| STALE)?;
    // SAFETY: the names are valid C strings and a null output requests size only.
    let size = unsafe {
        libc::getxattr(
            path.as_ptr(),
            c"com.apple.ResourceFork".as_ptr(),
            std::ptr::null_mut(),
            0,
            0,
            libc::XATTR_NOFOLLOW,
        )
    };
    if size >= 0 {
        return Ok(size > 0);
    }
    let error = std::io::Error::last_os_error();
    match error.raw_os_error() {
        Some(libc::ENOATTR | libc::ENOTSUP | libc::EOPNOTSUPP) => Ok(false),
        _ => Err(error.to_string()),
    }
}

pub(super) fn open_file(snapshot: &Snapshot) -> Result<File, String> {
    snapshot.identity.check(&snapshot.path)?;
    let mut options = fs::OpenOptions::new();
    options.read(true);
    #[cfg(target_os = "macos")]
    options.custom_flags(libc::O_NOFOLLOW_ANY | libc::O_NONBLOCK);
    #[cfg(not(target_os = "macos"))]
    options.custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK);
    let file = options.open(&snapshot.path).map_err(|e| e.to_string())?;
    let meta = file.metadata().map_err(|e| e.to_string())?;
    if !meta.is_file()
        || placeholder(&meta)
        || Stamp::from_stat(&meta) != snapshot.identity.stamp
        || meta.nlink() != 1
    {
        return Err(STALE.into());
    }
    Ok(file)
}

// Sampling and hashing are only filters. A matching hash never authorizes a move.
fn fingerprint(worker: &Worker, snapshot: &Snapshot, full: bool) -> Result<u64, String> {
    let mut f = open_file(snapshot)?;
    let mut hash = DefaultHasher::new();
    let length = snapshot.identity.length;
    if !full && length > (2 * SAMPLE) as u64 {
        let mut data = [0u8; SAMPLE];
        f.read_exact(&mut data).map_err(|e| e.to_string())?;
        hash.write(&data);
        f.seek(SeekFrom::End(-(SAMPLE as i64)))
            .map_err(|e| e.to_string())?;
        f.read_exact(&mut data).map_err(|e| e.to_string())?;
        hash.write(&data);
    } else {
        let mut data = vec![0; BLOCK.min(length as usize)];
        let mut remaining = length;
        while remaining > 0 {
            worker.check()?;
            let n = remaining.min(data.len() as u64) as usize;
            f.read_exact(&mut data[..n]).map_err(|e| e.to_string())?;
            hash.write(&data[..n]);
            remaining -= n as u64;
        }
    }
    snapshot.identity.check(&snapshot.path)?;
    Ok(hash.finish())
}

pub(super) fn equal(worker: &Worker, one: &Snapshot, two: &Snapshot) -> Result<bool, String> {
    if one.identity.length != two.identity.length {
        return Ok(false);
    }
    let mut a = open_file(one)?;
    let mut b = open_file(two)?;
    let mut left = one.identity.length;
    let mut x = vec![0; BLOCK.min(left as usize)];
    let mut y = vec![0; x.len()];
    while left > 0 {
        worker.check()?;
        let n = left.min(BLOCK as u64) as usize;
        a.read_exact(&mut x[..n]).map_err(|e| e.to_string())?;
        b.read_exact(&mut y[..n]).map_err(|e| e.to_string())?;
        if x[..n] != y[..n] {
            return Ok(false);
        }
        left -= n as u64;
    }
    one.identity.check(&one.path)?;
    two.identity.check(&two.path)?;
    Ok(true)
}

pub(super) fn package(path: &Path) -> bool {
    matches!(
        path.extension()
            .and_then(|e| e.to_str())
            .unwrap_or_default()
            .to_ascii_lowercase()
            .as_str(),
        "app"
            | "appex"
            | "bundle"
            | "framework"
            | "xpc"
            | "plugin"
            | "photoslibrary"
            | "photolibrary"
            | "musiclibrary"
            | "sparsebundle"
            | "backupbundle"
            | "xcarchive"
            | "xcodeproj"
            | "xcworkspace"
            | "rtfd"
            | "numbers"
            | "key"
            | "pages"
            | "pkg"
            | "mpkg"
            | "playground"
            | "download"
            | "vmwarevm"
            | "pvm"
            | "utm"
            | "kext"
            | "prefpane"
    )
}

pub(super) fn excluded(path: &Path) -> bool {
    matches!(
        name(path).to_ascii_lowercase().as_str(),
        ".trash"
            | ".trashes"
            | ".git"
            | ".hg"
            | ".svn"
            | ".ssh"
            | ".gnupg"
            | ".aws"
            | ".config"
            | ".kube"
            | ".docker"
            | ".password-store"
            | ".timemachine"
            | "backups.backupdb"
            | ".spotlight-v100"
            | ".fseventsd"
            | "keychains"
            | "library"
            | "system volume information"
            | "$recycle.bin"
    ) || package(path)
}

pub(super) fn folder_allowed(path: &Path) -> bool {
    original(path)
        && path.is_dir()
        && path.parent().is_some()
        && ![
            "/System",
            "/Applications",
            "/Library",
            "/usr",
            "/dev",
            "/bin",
            "/sbin",
            "/private/var/db",
            "/private/etc",
            "/private/var/root",
        ]
        .iter()
        .any(|p| path.starts_with(p))
        && !path.ancestors().any(excluded)
}

fn label(path: &Path) -> &'static str {
    match path
        .extension()
        .and_then(|s| s.to_str())
        .unwrap_or_default()
        .to_ascii_lowercase()
        .as_str()
    {
        "png" | "heic" | "jpg" | "jpeg" | "gif" | "tiff" | "webp" | "raw" | "avif" | "dng" => {
            "图片"
        }
        "mp4" | "mov" | "m4v" | "mkv" | "webm" | "avi" => "视频",
        "mp3" | "flac" | "wav" | "aac" | "m4a" => "音频",
        "pdf" | "txt" | "rtf" | "doc" | "docx" | "xls" | "xlsx" | "ppt" | "pptx" | "md" | "csv" => {
            "文档"
        }
        "zip" | "rar" | "tar" | "7z" | "gz" | "tgz" | "bz2" | "xz" | "zst" => "压缩包",
        "dmg" | "pkg" | "mpkg" | "iso" => "安装包",
        _ => "其他文件",
    }
}
pub(super) fn file_type(path: &Path) -> &'static str {
    label(path)
}

impl Scanner<'_> {
    fn split(&mut self, files: Vec<Snapshot>, full: bool) -> Result<Vec<Vec<Snapshot>>, String> {
        let mut matches = HashMap::<u64, Vec<Snapshot>>::new();
        for snapshot in files {
            self.worker.check()?;
            self.worker.publish(
                if full {
                    "正在比较内容"
                } else {
                    "正在抽样比对"
                },
                &snapshot.path,
                self.result.items.len(),
                self.result.bytes,
            );
            match fingerprint(self.worker, &snapshot, full) {
                Ok(hash) => matches.entry(hash).or_default().push(snapshot),
                Err(e) => self.result.issue(&snapshot.path, e),
            }
        }
        Ok(matches
            .into_values()
            .filter(|files| files.len() > 1)
            .collect())
    }

    pub(super) fn duplicates(&mut self) -> Result<(), String> {
        if self.options.roots.is_empty() {
            return Err("请先添加要查重的文件夹".into());
        }
        let mut dirs = HashSet::new();
        let mut sizes: HashMap<u64, Vec<PathBuf>> = HashMap::new();
        let mut checked = 0usize;
        for root in &self.options.roots {
            if !folder_allowed(root) {
                self.result.issue(root, "请选择普通文件夹或数据卷");
                continue;
            }
            let Ok(root_meta) = fs::symlink_metadata(root) else {
                continue;
            };
            let mut next = vec![root.clone()];
            while let Some(folder) = next.pop() {
                self.worker.check()?;
                let Ok(m) = fs::symlink_metadata(&folder) else {
                    continue;
                };
                if !m.is_dir()
                    || m.dev() != root_meta.dev()
                    || placeholder(&m)
                    || !dirs.insert((m.dev(), m.ino()))
                {
                    continue;
                }
                if dirs.len() % 64 == 1 {
                    self.worker.publish("正在按大小筛选", &folder, checked, 0)
                }
                let entries = match self.reader.read(&folder, &self.worker.control) {
                    Ok(entries) => entries,
                    Err(e) => {
                        self.result.issue(&folder, e);
                        continue;
                    }
                };
                for entry in entries {
                    self.worker.check()?;
                    let Some(n) = entry.name.to_str() else {
                        continue;
                    };
                    if (!self.options.hidden && n.starts_with('.'))
                        || n.starts_with("._")
                        || n.chars().any(char::is_control)
                        || matches!(
                            n,
                            ".DS_Store"
                                | ".localized"
                                | ".env"
                                | "Cookies"
                                | "Login Data"
                                | "key4.db"
                        )
                    {
                        continue;
                    }
                    let attrs = match entry.attributes {
                        Ok(a) => a,
                        Err(e) => {
                            self.result.issue(&folder.join(n), e);
                            continue;
                        }
                    };
                    if attrs.stamp.device != root_meta.dev() {
                        continue;
                    }
                    let path = folder.join(n);
                    match attrs.stamp.kind {
                        Kind::Directory if !excluded(&path) => next.push(path),
                        Kind::File
                            if attrs.links == 1
                                && attrs.logical >= self.options.minimum.max(1)
                                && !super::files::partial(&path) =>
                        {
                            checked += 1;
                            sizes.entry(attrs.logical).or_default().push(path);
                        }
                        _ => (),
                    }
                }
            }
        }
        let mut sizes: Vec<_> = sizes.into_iter().filter(|(_, g)| g.len() > 1).collect();
        sizes.sort_unstable_by_key(|(size, _)| std::cmp::Reverse(*size));
        let mut next_group = 1;
        for (length, paths) in sizes {
            self.worker.check()?;
            let mut files = Vec::new();
            for path in paths {
                self.worker.check()?;
                match Snapshot::read(&path, self.worker) {
                    Ok(s) if s.tree.is_none() => {
                        #[cfg(target_os = "macos")]
                        match has_resource_fork(&path) {
                            Ok(false) => (),
                            Ok(true) => {
                                self.result.issue(&path, "另含资源分支，已跳过");
                                continue;
                            }
                            Err(e) => {
                                self.result.issue(&path, e);
                                continue;
                            }
                        }
                        if s.identity.length == length {
                            files.push(s);
                        } else {
                            self.result.issue(&path, STALE);
                        }
                    }
                    Ok(_) => self.result.issue(&path, STALE),
                    Err(e) => self.result.issue(&path, e),
                }
            }
            if files.len() < 2 {
                continue;
            }
            let sampled = if files.len() == 2 {
                vec![files]
            } else {
                self.split(files, false)?
            };
            for batch in sampled {
                let groups = if batch.len() > 2 && length > (2 * SAMPLE) as u64 {
                    self.split(batch, true)?
                } else {
                    vec![batch]
                };
                for mut group in groups {
                    group.sort_unstable_by(|a, b| {
                        let key = |s: &Snapshot| {
                            self.options
                                .roots
                                .iter()
                                .position(|p| s.path.starts_with(p))
                                .unwrap_or(usize::MAX)
                        };
                        key(a)
                            .cmp(&key(b))
                            .then(a.identity.stamp.modified.cmp(&b.identity.stamp.modified))
                            .then(a.path.cmp(&b.path))
                    });
                    let mut confirmed: Vec<Vec<Snapshot>> = Vec::new();
                    'file: for file in group {
                        self.worker.check()?;
                        self.worker.publish(
                            "正在逐字节核对",
                            &file.path,
                            self.result.items.len(),
                            self.result.bytes,
                        );
                        for family in &mut confirmed {
                            match equal(self.worker, &family[0], &file) {
                                Ok(true) => {
                                    family.push(file);
                                    continue 'file;
                                }
                                Ok(false) => (),
                                Err(e) => {
                                    self.result.issue(&file.path, e);
                                    continue 'file;
                                }
                            }
                        }
                        confirmed.push(vec![file]);
                    }
                    for family in confirmed.into_iter().filter(|f| f.len() > 1) {
                        let kind = label(&family[0].path);
                        for (i, file) in family.into_iter().enumerate() {
                            let reason = if i == 0 {
                                "建议保留 · 优先第一个目录，其次保留较早的文件"
                            } else {
                                "内容完全相同"
                            };
                            let mut item =
                                Item::from_snapshot(file, Label::new(kind, "内容相同", reason));
                            item.group = Some(next_group);
                            item.suggested = i > 0;
                            self.result.insert(item);
                        }
                        next_group += 1;
                    }
                }
            }
        }
        Ok(())
    }
}
