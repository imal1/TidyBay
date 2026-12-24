use super::duplicates::{file_type, package};
use super::*;

const WECHAT: &str = "com.tencent.xinWeChat";
const QQ: &str = "com.tencent.qq";

pub(super) fn partial(path: &Path) -> bool {
    let n = name(path).to_ascii_lowercase();
    n.starts_with("~$")
        || [
            ".part",
            ".partial",
            ".opdownload",
            ".crdownload",
            ".download",
            ".filepart",
            ".aria2",
            ".downloading",
            ".icloud",
            ".tmp",
            ".torrentpart",
        ]
        .iter()
        .any(|ext| n.ends_with(ext))
}

fn attachment(path: &Path) -> bool {
    let ext = path
        .extension()
        .and_then(|s| s.to_str())
        .unwrap_or_default()
        .to_ascii_lowercase();
    !partial(path)
        && !matches!(
            ext.as_str(),
            "db" | "sqlite"
                | "sqlite3"
                | "db3"
                | "db-wal"
                | "db-shm"
                | "db-journal"
                | "sqlite-wal"
                | "sqlite-shm"
                | "wal"
                | "shm"
                | "keychain"
                | "keychain-db"
                | "ldb"
                | "plist"
                | "ini"
                | "lock"
                | "log"
        )
        && !name(path).to_lowercase().starts_with("msg.db")
}

fn bundle_key(id: &str) -> bool {
    let mut parts = id.split('.');
    let Some(prefix) = parts.next() else {
        return false;
    };
    let lower = id.to_ascii_lowercase();
    matches!(
        prefix,
        "com"
            | "org"
            | "net"
            | "io"
            | "cn"
            | "me"
            | "app"
            | "dev"
            | "team"
            | "us"
            | "im"
            | "ai"
            | "cc"
            | "co"
            | "de"
            | "jp"
            | "uk"
            | "it"
            | "ru"
            | "xyz"
    ) && !lower.starts_with("com.apple.")
        && !lower.contains(".shared.")
        && !lower.ends_with(".shared")
        && parts.clone().count() >= 2
        && parts.all(|p| {
            !p.is_empty()
                && p.chars()
                    .all(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '_'))
        })
}

pub(super) fn known(id: &str, installed: &HashSet<String>) -> bool {
    let key = id.to_lowercase();
    installed.iter().any(|app| {
        app == &key
            || key
                .strip_prefix(app.as_str())
                .is_some_and(|s| s.starts_with('.'))
            || app.strip_prefix(&key).is_some_and(|s| s.starts_with('.'))
    })
}

struct Account<'a> {
    label: &'a str,
    id: &'a str,
    base: &'a Path,
}

impl Scanner<'_> {
    pub(super) fn downloads(&mut self) -> Result<(), String> {
        let root = self.home.join("Downloads");
        self.tick(&root)?;
        for path in self.list(&root) {
            self.worker.check()?;
            if name(&path).starts_with('.') || partial(&path) || !path.is_file() {
                continue;
            }
            if path
                .with_file_name(format!("{}.aria2", name(&path)))
                .exists()
            {
                continue;
            }
            let category = file_type(&path);
            let label = Label::new(
                category,
                "下载",
                match category {
                    "安装包" => "磁盘映像或安装包，请确认安装已完成",
                    "压缩包" => "归档文件，请确认已解压或有备份",
                    _ => "可移入下载目录下的同类文件夹",
                },
            );
            self.offer(&path, label);
            if self.result.items.len().is_multiple_of(100) {
                self.tick(&path)?;
            }
        }
        Ok(())
    }

    pub(super) fn leftovers(&mut self) -> Result<(), String> {
        if self.installed.is_empty() {
            return Err("应用清单为空，无法可靠判断历史残留".into());
        }
        for (folder, category, suffix, manual) in [
            ("Caches", "应用缓存", "", false),
            ("Logs", "日志", "", false),
            ("Saved Application State", "窗口状态", ".savedState", false),
            ("Preferences", "应用偏好", ".plist", true),
            ("HTTPStorages", "网络存储", "", true),
            ("WebKit", "网站数据", "", true),
            ("Application Support", "应用支持", "", true),
        ] {
            let root = self.home.join("Library").join(folder);
            self.tick(&root)?;
            for path in self.list(&root) {
                self.worker.check()?;
                let Some(id) = name(&path).strip_suffix(suffix) else {
                    continue;
                };
                if !bundle_key(id)
                    || known(id, &self.installed)
                    || known(id, &self.options.running)
                    || package(&path)
                    || id.ends_with(".plist")
                    || id.ends_with(".savedState")
                {
                    continue;
                }
                if folder == "Preferences" && !path.is_file() {
                    continue;
                }
                if folder != "Preferences" && !path.is_dir() {
                    continue;
                }
                let mut label = Label::new(
                    category,
                    id,
                    if manual {
                        "未匹配已安装应用，可能有用户数据，请逐项核对"
                    } else {
                        "未匹配已安装应用，可能来自外置盘或其他版本"
                    },
                )
                .app(id);
                if manual {
                    label = label.manual()
                }
                if folder == "Application Support" {
                    let sensitive = [
                        "Documents",
                        "User Data",
                        "Profiles",
                        "Database",
                        "Databases",
                        "Backups",
                        "Messages",
                        "Local Storage",
                        "Keychains",
                        "Extensions",
                    ];
                    if sensitive.iter().any(|n| path.join(n).exists()) {
                        label = label.locked("可能含个人文件或共享数据，仅供查看");
                    }
                }
                self.tick(&path)?;
                self.offer(&path, label);
            }
        }
        Ok(())
    }

    fn attachments(&mut self, account: &Account<'_>, dir: &Path, kind: &str) -> Result<(), String> {
        let meta = match fs::symlink_metadata(dir) {
            Ok(meta) => meta,
            Err(e) => {
                if e.kind() != std::io::ErrorKind::NotFound {
                    self.result.issue(dir, e);
                }
                return Ok(());
            }
        };
        if !meta.is_dir() || placeholder(&meta) || !original(dir) {
            return Ok(());
        }
        let mut stack = vec![dir.to_path_buf()];
        let mut scanned = 0usize;
        while let Some(folder) = stack.pop() {
            self.tick(&folder)?;
            let entries = match self.reader.read(&folder, &self.worker.control) {
                Ok(v) => v,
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
                if n.starts_with('.') || n.chars().any(char::is_control) {
                    continue;
                }
                let path = folder.join(n);
                let a = match entry.attributes {
                    Ok(a) => a,
                    Err(e) => {
                        self.result.issue(&path, e);
                        continue;
                    }
                };
                if a.stamp.device != meta.dev() {
                    continue;
                }
                match a.stamp.kind {
                    Kind::Directory
                        if !package(&path)
                            && !matches!(
                                n.to_ascii_lowercase().as_str(),
                                "db" | "database"
                                    | "databases"
                                    | "db_storage"
                                    | "contacts"
                                    | "config"
                                    | "account"
                                    | "key"
                                    | "keys"
                                    | "backup"
                                    | "backups"
                            ) =>
                    {
                        if fs::symlink_metadata(&path).is_ok_and(|m| m.is_dir() && !placeholder(&m))
                        {
                            stack.push(path)
                        }
                    }
                    Kind::File if a.links == 1 && attachment(&path) => {
                        scanned += 1;
                        if scanned.is_multiple_of(256) {
                            self.tick(&path)?
                        }
                        let label = Label::new(
                            kind,
                            account.label,
                            "移走后可能无法从聊天中打开，建议先导出",
                        )
                        .app(account.id);
                        if let Some(mut item) = self.make(&path, label) {
                            if item.directory {
                                continue;
                            }
                            let Ok(relative) = path.strip_prefix(account.base) else {
                                continue;
                            };
                            let app_folder = if account.id == WECHAT { "微信" } else { "QQ" };
                            item.relative = Some(
                                Path::new(app_folder)
                                    .join(name(account.base))
                                    .join(relative),
                            );
                            self.result.insert(item);
                        }
                    }
                    _ => (),
                }
            }
        }
        Ok(())
    }

    fn wechat(&mut self, root: &Path) -> Result<(), String> {
        self.result.chat_roots.push(root.to_owned());
        self.tick(root)?;
        for base in self.list(root) {
            self.worker.check()?;
            if !base.is_dir()
                || name(&base).starts_with('.')
                || matches!(name(&base), "all_users" | "All Users" | "Applet" | "WMPF")
            {
                continue;
            }
            let label = format!("微信 · {}", name(&base));
            let account = Account {
                label: &label,
                id: WECHAT,
                base: &base,
            };
            for (leaf, kind) in [
                ("msg/file", "文件"),
                ("msg/attach", "图片与附件"),
                ("msg/video", "视频"),
                ("msg/voice", "语音"),
                ("FileStorage/File", "文件"),
                ("FileStorage/Image", "图片与附件"),
                ("FileStorage/Video", "视频"),
                ("FileStorage/MsgAttach", "图片与附件"),
            ] {
                self.attachments(&account, &base.join(leaf), kind)?
            }
            let legacy = base.join("Message/MessageTemp");
            for chat in self.list(&legacy) {
                if !chat.is_dir() || name(&chat).starts_with('.') {
                    continue;
                }
                for (leaf, kind) in [
                    ("File", "文件"),
                    ("Image", "图片与附件"),
                    ("Video", "视频"),
                    ("Audio", "语音"),
                    ("ImageThumb", "缩略图"),
                ] {
                    self.attachments(&account, &chat.join(leaf), kind)?;
                }
            }
        }
        Ok(())
    }

    fn qq(&mut self, root: &Path) -> Result<(), String> {
        self.result.chat_roots.push(root.to_owned());
        self.tick(root)?;
        for base in self.list(root) {
            self.worker.check()?;
            if !base.is_dir()
                || !(name(&base).starts_with("nt_qq_")
                    || name(&base).chars().all(|c| c.is_ascii_digit()))
            {
                continue;
            }
            let label = format!("QQ · {}", name(&base).trim_start_matches("nt_qq_"));
            let account = Account {
                label: &label,
                id: QQ,
                base: &base,
            };
            for (leaf, kind) in [
                ("nt_data/Pic", "图片与附件"),
                ("nt_data/Video", "视频"),
                ("nt_data/File", "文件"),
                ("nt_data/Emoji", "表情"),
                ("nt_data/Ptt", "语音"),
                ("nt_data/FileRecv", "文件"),
                ("FileRecv", "文件"),
                ("Image", "图片与附件"),
                ("Video", "视频"),
                ("Audio", "语音"),
            ] {
                self.attachments(&account, &base.join(leaf), kind)?;
            }
        }
        Ok(())
    }

    pub(super) fn messenger(&mut self) -> Result<(), String> {
        let containers = self.home.join("Library/Containers");
        let wc = containers.join(WECHAT).join("Data");
        for root in [
            wc.join("Documents/xwechat_files"),
            wc.join("Documents/WeChat Files"),
        ] {
            self.wechat(&root)?;
        }
        for root in self.list(&wc.join("Library/Application Support/com.tencent.xinWeChat")) {
            if name(&root).starts_with("2.") || name(&root).starts_with("3.") {
                self.wechat(&root)?
            }
        }
        self.qq(&containers
            .join(QQ)
            .join("Data/Library/Application Support/QQ"))?;
        for root in self.options.roots.clone() {
            self.worker.check()?;
            match name(&root) {
                "xwechat_files" | "WeChat Files" => self.wechat(&root)?,
                "QQ" => self.qq(&root)?,
                _ => self
                    .result
                    .issue(&root, "请选择 xwechat_files、WeChat Files 或 QQ 文件夹"),
            }
        }
        Ok(())
    }
}
