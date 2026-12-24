use plist::Value;
use serde::{Deserialize, Serialize};
use std::collections::HashSet;
use std::fs;
use std::io::{Cursor, Read};
use std::path::{Path, PathBuf};

// Do not enumerate a user's home directory, descend into bundles or load executable code.
const PLUGINS: &[&str] = &[
    "Contextual Menu Items",
    "Input Managers",
    "Internet Plug-Ins",
    "Mail/Bundles",
    "PreferencePanes",
    "QuickLook",
    "QuickTime",
    "Screen Savers",
    "Spotlight",
    "Audio/Plug-Ins/Components",
    "Audio/Plug-Ins/VST",
    "Audio/Plug-Ins/VST3",
    "Audio/Plug-Ins/HAL",
    "Address Book Plug-Ins",
    "ScriptingAdditions",
    "ColorPickers",
    "Services",
    "Graphics/Quartz Composer Plug-Ins",
];

#[derive(Clone)]
pub(crate) struct Locations {
    pub home: PathBuf,
    pub system: PathBuf,
}

pub(crate) fn bundle_info(path: &Path) -> Option<plist::Dictionary> {
    ["Contents/Info.plist", "Info.plist"]
        .into_iter()
        .find_map(|name| {
            let plist = path.join(name);
            if !fs::canonicalize(&plist).is_ok_and(|p| p == plist) {
                return None;
            }
            let stat = fs::symlink_metadata(&plist).ok()?;
            if !stat.is_file() || stat.len() > 4 * 1024 * 1024 {
                return None;
            }
            let mut bytes = Vec::new();
            fs::File::open(plist)
                .ok()?
                .take(4 * 1024 * 1024)
                .read_to_end(&mut bytes)
                .ok()?;
            Value::from_reader(Cursor::new(bytes))
                .ok()?
                .into_dictionary()
        })
}

impl Locations {
    pub fn local() -> Result<Self, String> {
        let home = std::env::home_dir()
            .and_then(|p| p.canonicalize().ok())
            .filter(|p| p.parent().is_some())
            .ok_or("无法定位个人文件夹")?;
        Ok(Self {
            home,
            system: "/".into(),
        })
    }

    pub fn libraries(&self) -> [PathBuf; 2] {
        [self.home.join("Library"), self.system.join("Library")]
    }

    pub fn trash(&self, path: &Path) -> bool {
        let Some(parent) = path.parent() else {
            return false;
        };
        if parent == self.home.join(".Trash") {
            return true;
        }
        // SAFETY: getuid takes no arguments and has no failure mode.
        let uid = unsafe { libc::getuid() }.to_string();
        let Some(disk) = parent.parent().and_then(Path::parent) else {
            return false;
        };
        disk.parent() == Some(self.system.join("Volumes").as_path())
            && parent == disk.join(".Trashes").join(uid)
    }

    fn allowed(&self, path: &Path, kind: Kind) -> bool {
        if self.trash(path) {
            return true;
        }
        let Some(parent) = path.parent() else {
            return false;
        };
        if path == self.home || parent == self.system {
            return false;
        }
        if path.ancestors().skip(1).any(|part| {
            Kind::of(part).is_some()
                || part.file_name().is_some_and(|name| {
                    let name = name.to_string_lossy().to_lowercase();
                    name.starts_with('.')
                        || name.ends_with(".framework")
                        || name.ends_with(".photoslibrary")
                        || name == "backups.backupdb"
                })
        }) {
            return false;
        }
        for library in self.libraries() {
            if path.starts_with(&library) {
                return match kind {
                    Kind::Widget => parent.starts_with(library.join("Widgets")),
                    Kind::Plugin => PLUGINS
                        .iter()
                        .any(|dir| parent.starts_with(library.join(dir))),
                    Kind::App => false,
                };
            }
        }
        // Only regular user locations, Applications and explicitly chosen external volumes.
        path.starts_with(&self.home)
            || path.starts_with(self.system.join("Applications"))
            || path.starts_with(self.system.join("Users/Shared"))
            || path
                .strip_prefix(self.system.join("Volumes"))
                .is_ok_and(|p| p.components().count() >= 2)
    }

    pub fn catalog(&self) -> Catalog {
        let mut result = Catalog::default();
        for root in [&self.home, &self.system] {
            self.collect(&root.join("Applications"), Kind::App, 4, &mut result);
        }
        self.collect(
            &self.system.join("System/Applications"),
            Kind::App,
            2,
            &mut result,
        );
        self.collect(
            &self.system.join("System/Library/CoreServices/Applications"),
            Kind::App,
            1,
            &mut result,
        );
        for library in self.libraries() {
            self.collect(&library.join("Widgets"), Kind::Widget, 1, &mut result);
            for folder in PLUGINS {
                self.collect(&library.join(folder), Kind::Plugin, 2, &mut result);
            }
        }
        result
            .apps
            .sort_by_cached_key(|item| (item.name.to_lowercase(), item.path.clone()));
        result
    }

    fn collect(&self, dir: &Path, kind: Kind, depth: u8, output: &mut Catalog) {
        if fs::canonicalize(dir).is_ok_and(|resolved| resolved != dir) {
            return;
        }
        let entries = match fs::read_dir(dir) {
            Ok(entries) => entries,
            Err(err) => {
                if err.kind() != std::io::ErrorKind::NotFound {
                    output.warnings.push(format!("{} — {err}", dir.display()));
                }
                return;
            }
        };
        for item in entries.flatten() {
            if item.file_name().as_encoded_bytes().first() == Some(&b'.')
                || !item.file_type().is_ok_and(|v| v.is_dir())
            {
                continue;
            }
            let path = item.path();
            if let Some(found) = Kind::of(&path) {
                if found == kind
                    && let Ok(app) = self.read(&path)
                {
                    output.apps.push(app);
                }
            } else if depth > 0
                && !path.extension().is_some_and(|s| {
                    matches!(
                        s.to_str(),
                        Some("framework" | "appex" | "xpc" | "photoslibrary" | "kext")
                    )
                })
            {
                self.collect(&path, kind, depth - 1, output);
            }
        }
    }

    pub fn read(&self, path: &Path) -> Result<Bundle, String> {
        let kind = Kind::of(path).ok_or("请选择应用、独立插件或小组件")?;
        if !path.is_absolute()
            || path.to_str().is_none()
            || !fs::symlink_metadata(path).is_ok_and(|m| m.is_dir())
            || !fs::canonicalize(path).is_ok_and(|p| p == path)
        {
            return Err(format!(
                "{} 不是可读取的原始软件包，请勿选择替身或符号链接",
                path.display()
            ));
        }
        let info = bundle_info(path)
            .ok_or_else(|| format!("无法读取 {} 的 Info.plist", path.display()))?;
        let string = |key: &str| {
            info.get(key)
                .and_then(Value::as_string)
                .map(str::trim)
                .filter(|v| {
                    !v.is_empty()
                        && v.len() <= 256
                        && !v.contains(['/', '\0'])
                        && !v.chars().any(char::is_control)
                })
        };
        let stem = path
            .file_stem()
            .and_then(|s| s.to_str())
            .ok_or("软件包名称无效")?;
        let id = string("CFBundleIdentifier")
            .filter(|v| {
                v.split('.').all(|s| !s.is_empty())
                    && v.bytes()
                        .all(|c| c.is_ascii_alphanumeric() || b".-_".contains(&c))
            })
            .unwrap_or_default();
        let name = string("CFBundleDisplayName")
            .or_else(|| string("CFBundleName"))
            .unwrap_or(stem);
        if id.is_empty()
            && string("CFBundleName").is_none()
            && string("CFBundleExecutable").is_none()
        {
            return Err(format!("{} 缺少有效的软件包信息", path.display()));
        }
        let identifier = id.to_lowercase();
        let locked = if identifier == "local.mac.tidybay"
            || identifier.starts_with("local.mac.tidybay.")
            || std::env::current_exe().is_ok_and(|exe| exe.starts_with(path))
        {
            Some("TidyBay 正在使用此组件")
        } else if !self.allowed(path, kind)
            || matches!(
                identifier.as_str(),
                "com.apple.safari" | "com.apple.finder" | "com.apple.systempreferences"
            )
        {
            Some("系统位置或受保护的软件包")
        } else {
            None
        };
        let key = if identifier.is_empty() {
            path.to_string_lossy().into_owned()
        } else {
            identifier
        };
        Ok(Bundle {
            name: name.into(),
            identifier: id.into(),
            path: path.into(),
            kind,
            key,
            version: string("CFBundleShortVersionString")
                .or_else(|| string("CFBundleVersion"))
                .unwrap_or_default()
                .into(),
            trashed: self.trash(path),
            user: path.starts_with(&self.home),
            locked,
        })
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Kind {
    App,
    Plugin,
    Widget,
}

impl Kind {
    fn of(path: &Path) -> Option<Self> {
        match path.extension()?.to_str()?.to_ascii_lowercase().as_str() {
            "app" => Some(Self::App),
            "wdgt" | "widget" => Some(Self::Widget),
            "plugin" | "bundle" | "prefpane" | "qlgenerator" | "saver" | "mdimporter"
            | "mailbundle" | "component" | "vst" | "vst3" | "osax" | "driver" | "colorpicker"
            | "service" | "action" | "webplugin" | "inputmanager" | "qtplugin" => {
                Some(Self::Plugin)
            }
            _ => None,
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize)]
pub struct Bundle {
    pub path: PathBuf,
    pub name: String,
    pub identifier: String,
    pub key: String,
    pub kind: Kind,
    pub version: String,
    pub user: bool,
    pub trashed: bool,
    pub locked: Option<&'static str>,
}

#[derive(Default, Serialize)]
pub struct Catalog {
    pub apps: Vec<Bundle>,
    pub warnings: Vec<String>,
}

#[derive(Clone, Debug, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Policy {
    pub protected: HashSet<String>,
    pub running: HashSet<String>,
    pub protect_running: bool,
    pub protect_apple: bool,
    pub quiet: bool,
}

impl Default for Policy {
    fn default() -> Self {
        Self {
            protected: HashSet::new(),
            running: HashSet::new(),
            protect_running: true,
            protect_apple: true,
            quiet: false,
        }
    }
}

impl Policy {
    pub fn reason(&self, app: &Bundle) -> Option<&'static str> {
        if app.locked.is_some() {
            return app.locked;
        }
        if self.protected.contains(&app.key) {
            return Some("已加入保护列表");
        }
        if self.protect_apple && app.key.starts_with("com.apple.") {
            return Some("已保护 Apple 应用");
        }
        if self.protect_running
            && (self.running.contains(&app.key)
                || self
                    .running
                    .iter()
                    .any(|p| Path::new(p).starts_with(&app.path)))
        {
            return Some("应用正在运行，请先退出");
        }
        None
    }
}
