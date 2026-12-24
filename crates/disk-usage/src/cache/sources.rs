//! Every root is derived locally. No cache operation accepts a caller-supplied
//! folder. We descend into explicit cache locations, never whole browser profiles.
use super::{App, Filter, Report};
use crate::Control;
use std::collections::{HashMap, HashSet};
use std::fs;
use std::io::ErrorKind;
use std::path::{Path, PathBuf};

#[derive(Clone, Copy)]
pub(super) enum Scope {
    User,
    System,
    Container,
    Browser,
    Embedded,
}
impl Scope {
    pub fn label(self) -> &'static str {
        match self {
            Self::User => "用户缓存",
            Self::System => "系统缓存",
            Self::Container => "沙盒缓存",
            Self::Browser => "浏览器缓存",
            Self::Embedded => "应用内缓存",
        }
    }
}

pub(super) struct Source {
    pub root: PathBuf,
    pub owner: String,
    pub scope: Scope,
    pub app: Option<App>,
}

pub(super) struct Layout {
    pub library: PathBuf,
    pub system: PathBuf,
}
impl Layout {
    pub fn local() -> Result<Self, String> {
        let home = std::env::home_dir()
            .and_then(|p| p.canonicalize().ok())
            .filter(|p| p.parent().is_some())
            .ok_or("找不到当前用户主目录")?;
        Ok(Self {
            library: home.join("Library"),
            system: "/Library".into(),
        })
    }
}

fn norm(s: &str) -> String {
    s.trim().to_lowercase()
}

struct Apps {
    exact: HashMap<String, App>,
    ambiguous: HashSet<String>,
}
impl Apps {
    fn new(apps: Vec<App>) -> Self {
        let mut exact = HashMap::<String, App>::new();
        let mut ambiguous = HashSet::new();
        for app in apps {
            if app.identifier.is_empty() {
                continue;
            }
            let stem = app
                .path
                .file_stem()
                .and_then(|s| s.to_str())
                .unwrap_or_default();
            for name in [&app.identifier, &app.name, stem] {
                let key = norm(name);
                if key.is_empty() {
                    continue;
                }
                if let Some(other) = exact.get(&key)
                    && !other.identifier.eq_ignore_ascii_case(&app.identifier)
                {
                    ambiguous.insert(key);
                } else {
                    exact.insert(key, app.clone());
                }
            }
        }
        Self { exact, ambiguous }
    }

    fn lookup(&self, key: &str) -> Option<App> {
        let name = norm(key);
        if self.ambiguous.contains(&name) {
            return None;
        }
        if let Some(app) = self.exact.get(&name) {
            return Some(app.clone());
        }
        let mut prefix = name.as_str();
        while let Some((head, _)) = prefix.rsplit_once('.') {
            if head.contains('.')
                && let Some(app) = self.exact.get(head)
                && app.identifier.eq_ignore_ascii_case(head)
            {
                return Some(app.clone());
            }
            prefix = head;
        }
        None
    }
}

const BROWSERS: &[(&str, &str, &str)] = &[
    ("Google/Chrome", "Google Chrome", "com.google.Chrome"),
    (
        "Google/Chrome Canary",
        "Chrome Canary",
        "com.google.Chrome.canary",
    ),
    ("Microsoft Edge", "Microsoft Edge", "com.microsoft.edgemac"),
    ("BraveSoftware/Brave-Browser", "Brave", "com.brave.Browser"),
    ("Chromium", "Chromium", "org.chromium.Chromium"),
    ("Vivaldi", "Vivaldi", "com.vivaldi.Vivaldi"),
    (
        "Opera Software/Opera Stable",
        "Opera",
        "com.operasoftware.Opera",
    ),
    ("Arc/User Data", "Arc", "company.thebrowser.Browser"),
    ("Firefox/Profiles", "Firefox", "org.mozilla.firefox"),
    ("Waterfox/Profiles", "Waterfox", "net.waterfox.waterfox"),
    ("com.apple.Safari", "Safari", "com.apple.Safari"),
    (
        "com.apple.SafariTechnologyPreview",
        "Safari 技术预览版",
        "com.apple.SafariTechnologyPreview",
    ),
];

const EMBEDDED: &[&str] = &[
    "Cache",
    "Code Cache",
    "GPUCache",
    "DawnCache",
    "DawnGraphiteCache",
    "DawnWebGPUCache",
    "ShaderCache",
    "GrShaderCache",
    "GraphiteDawnCache",
    "Media Cache",
];

pub(super) fn excluded(name: &str, directory: bool) -> bool {
    if name.is_empty() || name.contains(['\n', '\r']) {
        return true;
    }
    let lower = name.to_ascii_lowercase();
    if matches!(
        lower.as_str(),
        ".ds_store"
            | ".localized"
            | ".trash"
            | ".trashes"
            | ".ssh"
            | ".git"
            | ".gnupg"
            | "history"
            | "login data"
            | "login data for account"
            | "cookies"
            | "cookies.binarycookies"
            | "bookmarks"
            | "bookmarks.bak"
            | "bookmarks.plist"
            | "web data"
            | "places.sqlite"
            | "cookies.sqlite"
            | "logins.json"
            | "key4.db"
            | "formhistory.sqlite"
            | "favicons"
            | "extensions"
            | "sessions"
            | "session storage"
            | "sessionstore-backups"
            | "local storage"
            | "indexeddb"
            | "databases"
            | "service worker"
            | "blob_storage"
            | "webstorage"
            | "preferences"
            | "secure preferences"
            | "local state"
            | "downloads"
            | "documents"
            | "lock"
            | "singletonlock"
            | "singletoncookie"
            | "singletonsocket"
            | "keychains"
            | "wallet"
    ) {
        return true;
    }
    if lower.starts_with("._")
        || lower.ends_with(".lock")
        || lower.ends_with(".alias")
        || lower.starts_with("cookies.")
        || lower.starts_with("cookies-")
        || lower.starts_with("login data-")
        || lower.starts_with("history-")
        || lower.starts_with("sessionstore.")
        || lower.starts_with("places.sqlite-")
        || lower.ends_with(".keychain-db")
    {
        return true;
    }
    if directory && (lower.ends_with(".cachelibrary")) {
        return true;
    }
    matches!(
        lower.rsplit_once('.').map(|p| p.1),
        Some(
            "app"
                | "bundle"
                | "pkg"
                | "mpkg"
                | "xpc"
                | "appex"
                | "framework"
                | "plugin"
                | "photoslibrary"
                | "photolibrary"
                | "backupbundle"
                | "sparsebundle"
                | "kext"
                | "prefpane"
                | "qlgenerator"
                | "wdgt"
                | "xcodeproj"
                | "xcworkspace"
                | "rtfd"
                | "pages"
                | "numbers"
                | "key"
                | "playground"
                | "xcarchive"
                | "download"
                | "dmg"
        )
    )
}

fn children(root: &Path, report: &mut Report) -> Vec<(PathBuf, String, bool)> {
    if fs::canonicalize(root).is_ok_and(|p| p != root) {
        report.ignored += 1;
        return Vec::new();
    }
    let entries = match fs::read_dir(root) {
        Ok(entries) => entries,
        Err(e) => {
            if e.kind() != ErrorKind::NotFound {
                report.issue(root, e);
            }
            return Vec::new();
        }
    };
    let mut result = Vec::new();
    for entry in entries {
        let Ok(item) = entry else {
            report.issue(root, "有项目无法读取");
            continue;
        };
        let Ok(name) = item.file_name().into_string() else {
            report.ignored += 1;
            continue;
        };
        let Ok(kind) = item.file_type() else {
            report.issue(&item.path(), "无法读取类型");
            continue;
        };
        if !(kind.is_dir() || kind.is_file()) || excluded(&name, kind.is_dir()) {
            report.ignored += 1;
            continue;
        }
        result.push((item.path(), name, kind.is_dir()));
    }
    result
}

struct Discovery<'a> {
    apps: Apps,
    filter: &'a Filter,
    report: &'a mut Report,
    seen: HashSet<PathBuf>,
    sources: Vec<Source>,
}
impl Discovery<'_> {
    fn push(&mut self, path: PathBuf, owner: &str, scope: Scope, id: &str) {
        if !self.seen.insert(path.clone()) {
            return;
        }
        let app = self.apps.lookup(id);
        if self.filter.recognized_only && app.is_none() {
            return;
        }
        match fs::symlink_metadata(&path) {
            Ok(m)
                if (m.is_dir() || m.is_file())
                    && fs::canonicalize(&path).as_deref().ok() == Some(path.as_path()) =>
            {
                self.sources.push(Source {
                    root: path,
                    owner: owner.to_owned(),
                    scope,
                    app,
                });
            }
            Ok(_) => self.report.ignored += 1,
            Err(e) if e.kind() != ErrorKind::NotFound => self.report.issue(&path, e),
            _ => (),
        }
    }

    fn user_caches(&mut self, library: &Path, control: &Control) {
        for (path, name, dir) in children(&library.join("Caches"), self.report) {
            if control.check().is_err() {
                return;
            }
            let browser = BROWSERS.iter().find(|(suffix, _, id)| {
                suffix.eq_ignore_ascii_case(&name) || id.eq_ignore_ascii_case(&name)
            });
            if let Some((_, app, id)) = browser {
                if self.filter.browsers {
                    self.push(path, app, Scope::Browser, id);
                }
            } else if dir
                && BROWSERS
                    .iter()
                    .any(|(prefix, _, _)| prefix.split_once('/').is_some_and(|p| p.0 == name))
            {
                // Split vendor folders to avoid treating unrelated apps as a single browser.
                for (sub, child, _) in children(&path, self.report) {
                    let key = format!("{name}/{child}");
                    if let Some((_, app, id)) = BROWSERS.iter().find(|(s, _, _)| *s == key) {
                        if self.filter.browsers {
                            self.push(sub, app, Scope::Browser, id);
                        }
                    } else if self.filter.user {
                        self.push(sub, &key, Scope::User, &child);
                    }
                }
            } else if self.filter.user {
                self.push(path, &name, Scope::User, &name);
            }
        }
    }

    fn embedded(&mut self, library: &Path, control: &Control) {
        let support = library.join("Application Support");
        if self.filter.user {
            for (dir, key, is_dir) in children(&support, self.report) {
                if control.check().is_err() {
                    return;
                }
                if !is_dir
                    || key.starts_with('.')
                    || BROWSERS.iter().any(|(path, _, id)| {
                        path.split('/').next() == Some(&key) || id.eq_ignore_ascii_case(&key)
                    })
                {
                    continue;
                }
                // A folder simply named "Cache" inside arbitrary application data
                // isn't sufficient. Require a known owner or an Electron layout.
                if self.apps.lookup(&key).is_none()
                    && !dir.join("GPUCache").is_dir()
                    && !dir.join("Code Cache").is_dir()
                {
                    continue;
                }
                for leaf in EMBEDDED {
                    self.push(dir.join(leaf), &key, Scope::Embedded, &key);
                }
            }
        }
        if !self.filter.browsers {
            return;
        }
        for &(suffix, name, id) in BROWSERS {
            if control.check().is_err() {
                return;
            }
            let base = support.join(suffix);
            let mut profiles = vec![base.clone()];
            for (dir, child, is_dir) in children(&base, self.report) {
                if is_dir
                    && (suffix.ends_with("/Profiles")
                        || child == "Default"
                        || child == "Guest Profile"
                        || child == "System Profile"
                        || child.starts_with("Profile "))
                {
                    profiles.push(dir);
                }
            }
            for profile in profiles {
                for leaf in
                    EMBEDDED
                        .iter()
                        .copied()
                        .chain(["cache2", "startupCache", "Network/Cache"])
                {
                    self.push(profile.join(leaf), name, Scope::Browser, id);
                }
            }
        }
    }
}

pub(super) fn discover(
    layout: &Layout,
    filter: &Filter,
    apps: Vec<App>,
    control: &Control,
    report: &mut Report,
) -> Vec<Source> {
    let mut scan = Discovery {
        apps: Apps::new(apps),
        filter,
        report,
        seen: HashSet::new(),
        sources: Vec::new(),
    };
    if filter.user || filter.browsers {
        scan.user_caches(&layout.library, control);
        scan.embedded(&layout.library, control);
    }
    if filter.system {
        for (root, name, _) in children(&layout.system.join("Caches"), scan.report) {
            if control.check().is_err() {
                break;
            }
            scan.push(root, &name, Scope::System, &name);
        }
    }
    if filter.containers {
        for folder in ["Containers", "Group Containers"] {
            for (container, name, is_dir) in children(&layout.library.join(folder), scan.report) {
                if control.check().is_err() {
                    break;
                }
                if !is_dir || name.starts_with('.') {
                    continue;
                }
                scan.push(
                    container.join("Data/Library/Caches"),
                    &name,
                    Scope::Container,
                    &name,
                );
                if folder == "Group Containers" {
                    scan.push(
                        container.join("Library/Caches"),
                        &name,
                        Scope::Container,
                        &name,
                    );
                }
            }
        }
    }
    scan.sources.sort_unstable_by(|a, b| a.root.cmp(&b.root));
    scan.sources
}
