//! Search just one level of known Library locations. An identifier is a filename
//! comparison, never an input path, wildcard or unbounded substring search.
use crate::catalog::{Bundle, Catalog, Locations, bundle_info};
use std::collections::HashSet;
use std::fs;
use std::path::{Path, PathBuf};

#[derive(Clone, Copy, Eq, PartialEq)]
enum Rule {
    Regular,
    Preferences,
    Host,
    State,
    Cookies,
    Http,
    Reports,
    Groups,
    Recent,
    Agent,
}

struct Folder(&'static str, &'static str, Rule, bool);

// The last field allows preselection only for an exact, unique identifier in
// the current user's Library. Documents, containers and shared data are opt-in.
const FOLDERS: &[Folder] = &[
    Folder("Caches", "缓存", Rule::Regular, true),
    Folder("Preferences", "偏好设置", Rule::Preferences, true),
    Folder("Preferences/ByHost", "本机偏好", Rule::Host, true),
    Folder("Saved Application State", "窗口状态", Rule::State, true),
    Folder("Logs", "日志", Rule::Regular, true),
    Folder("Logs/DiagnosticReports", "诊断报告", Rule::Reports, false),
    Folder("Application Support", "应用支持", Rule::Regular, false),
    Folder(
        "Application Support/CrashReporter",
        "崩溃报告",
        Rule::Reports,
        false,
    ),
    Folder(
        "Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments",
        "最近项目",
        Rule::Recent,
        true,
    ),
    Folder("Containers", "应用容器", Rule::Regular, false),
    Folder("Group Containers", "共享容器", Rule::Groups, false),
    Folder("Application Scripts", "应用脚本", Rule::Groups, false),
    Folder("WebKit", "网页数据", Rule::Regular, false),
    Folder("HTTPStorages", "网络存储", Rule::Http, false),
    Folder("Cookies", "Cookie", Rule::Cookies, false),
    Folder("WebKit/WebsiteData", "网站数据", Rule::Regular, false),
    Folder("Autosave Information", "自动存档", Rule::Regular, false),
    Folder("LaunchAgents", "登录代理", Rule::Agent, false),
    Folder("LaunchDaemons", "后台服务", Rule::Agent, false),
    Folder("PrivilegedHelperTools", "辅助程序", Rule::Regular, false),
];

pub struct Candidate {
    pub path: PathBuf,
    pub owner: usize,
    pub category: &'static str,
    pub reason: &'static str,
    pub suggested: bool,
}

struct Keys {
    id: String,
    names: Vec<String>,
    components: HashSet<String>,
    groups: HashSet<String>,
}

fn identifier(value: &str) -> Option<String> {
    let value = value.to_ascii_lowercase();
    (value.len() <= 255
        && value.len() >= 5
        && value.contains('.')
        && value.split('.').all(|part| !part.is_empty())
        && value
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || b"._-".contains(&c))
        && !value.starts_with("com.apple.")
        && value != "com.apple"
        && !value.starts_with("local.mac.tidybay"))
    .then_some(value)
}

// Independently packaged helpers and app extensions can use IDs unrelated to
// the enclosing bundle name. Their data is always presented for manual review.
fn component_ids(app: &Bundle) -> HashSet<String> {
    let mut ids = HashSet::new();
    for relative in [
        "Contents/Library/LoginItems",
        "Contents/PlugIns",
        "Contents/XPCServices",
        "Contents/Frameworks",
        "Contents/Helpers",
        "Contents/Library/LaunchServices",
    ] {
        let root = app.path.join(relative);
        if !fs::canonicalize(&root).is_ok_and(|path| path == root) {
            continue;
        }
        let Ok(items) = fs::read_dir(root) else {
            continue;
        };
        for item in items.flatten() {
            if !item.file_type().is_ok_and(|t| t.is_dir()) {
                continue;
            }
            let path = item.path();
            if !matches!(
                path.extension().and_then(|s| s.to_str()),
                Some("app" | "appex" | "xpc" | "plugin")
            ) {
                continue;
            }
            if let Some(plist) = bundle_info(&path)
                && let Some(id) = plist
                    .get("CFBundleIdentifier")
                    .and_then(plist::Value::as_string)
                    .and_then(identifier)
            {
                ids.insert(id);
            }
        }
    }
    ids
}

// Read just the declared application groups, without running the target or
// treating a claimed group as proof of exclusive ownership.
#[cfg(target_os = "macos")]
fn application_groups(app: &Bundle) -> HashSet<String> {
    use std::process::{Command, Stdio};
    if !app.path.join("Contents/MacOS").is_dir() {
        return HashSet::new();
    }
    let Ok(output) = Command::new("/usr/bin/codesign")
        .args(["-d", "--xml", "--entitlements", "-"])
        .arg(&app.path)
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .output()
    else {
        return HashSet::new();
    };
    if !output.status.success() || output.stdout.len() > 1024 * 1024 {
        return HashSet::new();
    }
    group_ids(&output.stdout)
}

#[cfg(not(target_os = "macos"))]
fn application_groups(_: &Bundle) -> HashSet<String> {
    HashSet::new()
}

#[cfg(any(target_os = "macos", test))]
pub(super) fn group_ids(data: &[u8]) -> HashSet<String> {
    let Ok(info) = plist::Value::from_reader(std::io::Cursor::new(data)) else {
        return HashSet::new();
    };
    info.as_dictionary()
        .and_then(|v| v.get("com.apple.security.application-groups"))
        .and_then(plist::Value::as_array)
        .into_iter()
        .flatten()
        .filter_map(plist::Value::as_string)
        .filter_map(identifier)
        .collect()
}

fn names(app: &Bundle) -> Vec<String> {
    let mut names = Vec::new();
    for name in [
        app.name.as_str(),
        app.path
            .file_stem()
            .and_then(|p| p.to_str())
            .unwrap_or_default(),
    ] {
        let lower = name.trim().to_lowercase();
        if lower.chars().count() < 2
            || lower.starts_with('.')
            || lower.starts_with("com.apple.")
            || lower.starts_with("local.mac.tidybay")
            || lower.contains([':', '\\'])
            || matches!(
                lower.as_str(),
                "apple"
                    | "com.apple"
                    | "shared"
                    | "default"
                    | "byhost"
                    | "crashreporter"
                    | "diagnosticreports"
                    | "system"
                    | "google"
                    | "adobe"
                    | "microsoft"
                    | "mozilla"
                    | "oracle"
                    | "webkit"
                    | "settings"
                    | "application support"
                    | "preferences"
                    | "logs"
                    | "caches"
                    | "containers"
                    | "application scripts"
                    | "tidybay"
                    | "websitedata"
            )
        {
            continue;
        }
        if !names.contains(&lower) {
            names.push(lower);
        }
    }
    names
}

fn unique_keys(app: &Bundle, catalog: &Catalog) -> Keys {
    let mut aliases = names(app);
    for other in catalog.apps.iter().filter(|a| a.path != app.path) {
        let used = names(other);
        aliases.retain(|alias| !used.contains(alias));
    }
    let id = identifier(&app.identifier).unwrap_or_default();
    let mut components = HashSet::new();
    let mut groups = HashSet::new();
    if app.locked.is_none() {
        components = component_ids(app);
        groups = application_groups(app);
    }
    Keys {
        id,
        names: aliases,
        components,
        groups,
    }
}

fn host_stem(name: &str) -> Option<&str> {
    let (stem, uuid) = name.strip_suffix(".plist")?.rsplit_once('.')?;
    if uuid.len() != 36
        || !uuid.bytes().enumerate().all(|(i, b)| {
            if matches!(i, 8 | 13 | 18 | 23) {
                b == b'-'
            } else {
                b.is_ascii_hexdigit()
            }
        })
    {
        return None;
    }
    Some(stem)
}

fn related_key(rule: Rule, name: &str) -> Option<&str> {
    match rule {
        Rule::Preferences | Rule::Agent => name
            .strip_suffix(".plist")
            .or_else(|| name.strip_suffix(".plist.lockfile")),
        Rule::Host => host_stem(name),
        Rule::State => name.strip_suffix(".savedstate"),
        Rule::Cookies => name
            .strip_suffix(".binarycookies")
            .or_else(|| name.strip_suffix(".cookies")),
        Rule::Http => Some(name.strip_suffix(".binarycookies").unwrap_or(name)),
        Rule::Recent => name
            .strip_suffix(".sfl2")
            .or_else(|| name.strip_suffix(".sfl3"))
            .or_else(|| name.strip_suffix(".sfl")),
        Rule::Reports => name
            .strip_suffix(".ips")
            .or_else(|| name.strip_suffix(".crash"))
            .or_else(|| name.strip_suffix(".plist")),
        Rule::Regular | Rule::Groups => Some(name),
    }
}

fn matches(key: &Keys, folder: &Folder, value: &str) -> Option<(&'static str, bool)> {
    if !key.id.is_empty() {
        if value == key.id {
            return Some(("标识符匹配", folder.3));
        }
        if folder.2 == Rule::Groups
            && let Some(prefix) = value
                .strip_suffix(&key.id)
                .and_then(|s| s.strip_suffix('.'))
            && (prefix == "group"
                || (prefix.len() == 10 && prefix.bytes().all(|c| c.is_ascii_alphanumeric())))
        {
            return Some(("可能由多个应用共享", false));
        }
        if let Some(suffix) = value
            .strip_prefix(&key.id)
            .and_then(|s| s.strip_prefix('.'))
            && (matches!(
                suffix,
                "shipit"
                    | "helper"
                    | "helper.renderer"
                    | "updater"
                    | "update"
                    | "launcher"
                    | "loginitem"
                    | "loginhelper"
                    | "agent"
                    | "daemon"
                    | "service"
                    | "xpc"
                    | "sparkle"
                    | "crashpad"
                    | "privilegedhelper"
                    | "helper.gpu"
                    | "helper.plugin"
            ) || (folder.2 == Rule::Agent && !suffix.is_empty()))
        {
            return Some(("可能是辅助组件", false));
        }
        if folder.1 == "日志" && value.strip_suffix(".log") == Some(&key.id) {
            return Some(("标识符匹配", true));
        }
    }
    if key.components.contains(value) {
        return Some(("应用内组件", false));
    }
    if folder.2 == Rule::Groups && key.groups.contains(value) {
        return Some(("应用声明的共享组", false));
    }
    for alias in &key.names {
        if value == alias || (folder.1 == "日志" && value.strip_suffix(".log") == Some(alias)) {
            return Some(("仅名称匹配", false));
        }
        if folder.2 == Rule::Reports
            && value.strip_prefix(alias).is_some_and(|tail| {
                (tail.starts_with('-') || tail.starts_with('_'))
                    && tail.len() > 6
                    && tail.as_bytes()[1..5].iter().all(u8::is_ascii_hexdigit)
            })
        {
            return Some(("报告名称匹配", false));
        }
    }
    None
}

fn reserved(path: &Path) -> bool {
    // Never present an encompassing folder such as Caches or CrashReporter
    // as a candidate, even when an Info.plist asks for that exact name.
    FOLDERS
        .iter()
        .any(|folder| Path::new(folder.0).starts_with(path))
}

pub fn find(
    locations: &Locations,
    apps: &[Bundle],
    catalog: &Catalog,
    warnings: &mut Vec<String>,
    quiet: bool,
) -> Vec<Candidate> {
    let keys: Vec<_> = apps.iter().map(|app| unique_keys(app, catalog)).collect();
    let installed: HashSet<_> = catalog
        .apps
        .iter()
        .filter(|b| !apps.iter().any(|app| app.path == b.path))
        .map(|b| b.key.as_str())
        .collect();
    let mut found = Vec::new();
    for (scope, library) in locations.libraries().iter().enumerate() {
        for folder in FOLDERS {
            if quiet
                && matches!(
                    folder.0,
                    "Containers" | "Group Containers" | "Application Scripts" | "Cookies"
                )
            {
                continue;
            }
            let base = library.join(folder.0);
            if fs::canonicalize(&base).is_ok_and(|v| v != base) {
                continue;
            }
            let listing = match fs::read_dir(&base) {
                Ok(entries) => entries,
                Err(error) => {
                    if error.kind() != std::io::ErrorKind::NotFound {
                        warnings.push(format!("{} — {error}", base.display()));
                    }
                    continue;
                }
            };
            for item in listing {
                let Ok(item) = item else {
                    warnings.push(format!("{} 有项目无法读取", base.display()));
                    continue;
                };
                let Ok(filename) = item.file_name().into_string() else {
                    continue;
                };
                let name = filename.to_lowercase();
                if name.starts_with('.')
                    || name.starts_with("com.apple.")
                    || name.starts_with("local.mac.tidybay")
                    || name.contains(['\n', '\r'])
                {
                    continue;
                }
                let Some(value) = related_key(folder.2, &name) else {
                    continue;
                };
                if installed.contains(value) {
                    continue;
                }
                let mut owners = keys.iter().enumerate().filter_map(|(index, key)| {
                    matches(key, folder, value)
                        .map(|(reason, suggested)| (index, reason, suggested))
                });
                let Some((owner, reason, suggested)) = owners.next() else {
                    continue;
                };
                let shared = owners.next().is_some();
                let path = item.path();
                if reserved(path.strip_prefix(library).unwrap())
                    || !item.file_type().is_ok_and(|t| t.is_file() || t.is_dir())
                {
                    continue;
                }
                let reason = if shared {
                    "多项共用"
                } else if scope != 0 {
                    "所有用户 · 需核对"
                } else if folder.2 == Rule::Groups {
                    "可能由多个应用共享"
                } else {
                    reason
                };
                found.push(Candidate {
                    path,
                    owner,
                    category: folder.1,
                    reason,
                    suggested: suggested && scope == 0 && !shared,
                });
            }
        }
    }
    found.sort_by(|a, b| {
        a.owner
            .cmp(&b.owner)
            .then(b.suggested.cmp(&a.suggested))
            .then(a.path.cmp(&b.path))
    });
    found
}
