//! Read-only system inventories. User approval and changes to other apps'
//! background services/permissions are handled in the macOS settings panels.
use super::{
    Kind, Service,
    catalog::{Locations, bundle_info},
};
use plist::Value;
use serde::Serialize;
use std::collections::{HashMap, HashSet};
use std::fs;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

#[derive(Serialize, Default)]
pub struct Inventory {
    entries: Vec<Entry>,
    warnings: Vec<String>,
}

#[derive(Serialize, Default)]
struct Entry {
    name: String,
    category: String,
    identifier: String,
    detail: String,
    owner: String,
    path: Option<PathBuf>,
    key: String,
    enabled: Option<bool>,
}

const PERMISSIONS: &[(&str, &str, &str)] = &[
    ("NSCameraUsageDescription", "摄像头", "Privacy_Camera"),
    (
        "NSMicrophoneUsageDescription",
        "麦克风",
        "Privacy_Microphone",
    ),
    (
        "NSAudioCaptureUsageDescription",
        "系统音频",
        "Privacy_ScreenCapture",
    ),
    ("NSContactsUsageDescription", "通讯录", "Privacy_Contacts"),
    ("NSCalendarsUsageDescription", "日历", "Privacy_Calendars"),
    (
        "NSCalendarsFullAccessUsageDescription",
        "日历",
        "Privacy_Calendars",
    ),
    (
        "NSCalendarsWriteOnlyAccessUsageDescription",
        "日历",
        "Privacy_Calendars",
    ),
    (
        "NSRemindersUsageDescription",
        "提醒事项",
        "Privacy_Reminders",
    ),
    (
        "NSRemindersFullAccessUsageDescription",
        "提醒事项",
        "Privacy_Reminders",
    ),
    (
        "NSAppleEventsUsageDescription",
        "自动化",
        "Privacy_Automation",
    ),
    (
        "NSLocationUsageDescription",
        "定位服务",
        "Privacy_LocationServices",
    ),
    (
        "NSLocationWhenInUseUsageDescription",
        "定位服务",
        "Privacy_LocationServices",
    ),
    (
        "NSLocationAlwaysAndWhenInUseUsageDescription",
        "定位服务",
        "Privacy_LocationServices",
    ),
    ("NSPhotoLibraryUsageDescription", "照片", "Privacy_Photos"),
    (
        "NSPhotoLibraryAddUsageDescription",
        "照片",
        "Privacy_Photos",
    ),
    (
        "NSBluetoothAlwaysUsageDescription",
        "蓝牙",
        "Privacy_Bluetooth",
    ),
    (
        "NSBluetoothPeripheralUsageDescription",
        "蓝牙",
        "Privacy_Bluetooth",
    ),
    (
        "NSLocalNetworkUsageDescription",
        "本地网络",
        "Privacy_LocalNetwork",
    ),
    (
        "NSDesktopFolderUsageDescription",
        "桌面",
        "Privacy_FilesAndFolders",
    ),
    (
        "NSDocumentsFolderUsageDescription",
        "文稿",
        "Privacy_FilesAndFolders",
    ),
    (
        "NSDownloadsFolderUsageDescription",
        "下载",
        "Privacy_FilesAndFolders",
    ),
    (
        "NSNetworkVolumesUsageDescription",
        "网络卷",
        "Privacy_FilesAndFolders",
    ),
    (
        "NSRemovableVolumesUsageDescription",
        "外接卷",
        "Privacy_FilesAndFolders",
    ),
    (
        "NSSpeechRecognitionUsageDescription",
        "语音识别",
        "Privacy_SpeechRecognition",
    ),
    ("NSMotionUsageDescription", "运动与健身", "Privacy_Motion"),
    (
        "NSScreenCaptureUsageDescription",
        "屏幕录制",
        "Privacy_ScreenCapture",
    ),
    (
        "NSInputMonitoringUsageDescription",
        "输入监控",
        "Privacy_ListenEvent",
    ),
    (
        "NSAccessibilityUsageDescription",
        "辅助功能",
        "Privacy_Accessibility",
    ),
];

// The system background-task service sometimes stops answering. Drain the
// pipe while waiting, and reap only the reader we started before falling back.
fn registration_data(command: &mut Command, timeout: Duration) -> Option<Vec<u8>> {
    const LIMIT: u64 = 16 * 1024 * 1024;
    let mut child = command
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .ok()?;
    let stdout = child.stdout.take().expect("piped registration output");
    let deadline = Instant::now() + timeout;
    std::thread::scope(|scope| {
        let reader = scope.spawn(move || {
            let mut bytes = Vec::new();
            stdout.take(LIMIT + 1).read_to_end(&mut bytes).ok()?;
            (bytes.len() as u64 <= LIMIT).then_some(bytes)
        });
        loop {
            match child.try_wait() {
                Ok(Some(status)) if status.success() => return reader.join().ok().flatten(),
                Ok(Some(_)) => return None,
                Ok(None) if Instant::now() < deadline => {
                    std::thread::sleep(Duration::from_millis(20))
                }
                _ => {
                    let _ = child.kill();
                    let _ = child.wait();
                    return None;
                }
            }
        }
    })
}

impl Service {
    pub fn permissions(&self) -> Result<Inventory, String> {
        let catalog = self.catalog()?;
        let mut inventory = Inventory {
            warnings: catalog.warnings,
            ..Default::default()
        };
        for app in catalog.apps.into_iter().filter(|a| a.kind == Kind::App) {
            let Some(info) = bundle_info(&app.path) else {
                continue;
            };
            let mut seen = HashSet::new();
            for &(usage, category, key) in PERMISSIONS {
                let Some(message) = info.get(usage).and_then(Value::as_string) else {
                    continue;
                };
                if !seen.insert(category) {
                    continue;
                }
                inventory.entries.push(Entry {
                    category: category.into(),
                    key: key.into(),
                    name: app.name.clone(),
                    identifier: app.identifier.clone(),
                    path: Some(app.path.clone()),
                    detail: message.trim().chars().take(400).collect(),
                    owner: "用途声明".into(),
                    enabled: None,
                });
            }
        }
        Ok(inventory)
    }

    pub fn startup(&self) -> Result<Inventory, String> {
        let locations = self.locations()?;
        let catalog = locations.catalog();
        let apps: Vec<_> = catalog
            .apps
            .into_iter()
            .filter(|a| a.kind == Kind::App && !a.identifier.is_empty())
            .collect();
        let mut inv = Inventory {
            warnings: catalog.warnings,
            ..Default::default()
        };
        // Do not read logs, executable arguments or another user's entries.
        if locations.system == Path::new("/") {
            match registration_data(
                Command::new("/usr/bin/sfltool")
                    .arg("dumpbtm")
                    .env("LC_ALL", "C"),
                Duration::from_secs(3),
            ) {
                Some(out) => {
                    // SAFETY: getuid always returns the real UID of this process.
                    let uid = unsafe { libc::getuid() };
                    inv.entries = parse_btm(&String::from_utf8_lossy(&out), uid);
                    if inv.entries.is_empty() {
                        inv.warnings
                            .push("未获取到系统登录项，仅列出可读取的启动配置。".into());
                    }
                }
                None => inv
                    .warnings
                    .push("系统登录项暂时无法读取，可在系统设置中查看完整列表。".into()),
            }
        }
        collect_plists(&locations, &mut inv);
        for row in &mut inv.entries {
            let id = row.identifier.to_lowercase();
            if let Some(app) = apps
                .iter()
                .filter(|a| {
                    id == a.key
                        || id
                            .strip_prefix(&a.key)
                            .is_some_and(|tail| tail.starts_with('.'))
                        || row.path.as_deref().is_some_and(|p| p.starts_with(&a.path))
                })
                .max_by_key(|a| a.key.len())
            {
                row.owner = app.name.clone();
            }
        }
        inv.entries
            .sort_by(|a, b| a.category.cmp(&b.category).then(a.name.cmp(&b.name)));
        Ok(inv)
    }
}

fn local_path(raw: &str) -> Option<PathBuf> {
    let escaped = raw.strip_prefix("file://").unwrap_or(raw);
    if !escaped.starts_with('/') {
        return None;
    }
    let data = escaped.as_bytes();
    let mut out = Vec::new();
    let mut i = 0;
    while i < data.len() {
        if data[i] == b'%' && raw.starts_with("file://") {
            let hex = std::str::from_utf8(data.get(i + 1..i + 3)?).ok()?;
            out.push(u8::from_str_radix(hex, 16).ok()?);
            i += 3;
        } else {
            out.push(data[i]);
            i += 1;
        }
    }
    let path = String::from_utf8(out).ok()?;
    if path.chars().any(char::is_control) {
        return None;
    }
    Some(path.into())
}

fn parse_btm(text: &str, uid: u32) -> Vec<Entry> {
    let mut rows = Vec::new();
    let mut fields = HashMap::<&str, &str>::new();
    let mut accept = false;
    let mut seen = HashSet::new();
    let mut append = |fields: &HashMap<&str, &str>| {
        let value = |key: &str| fields.get(key).copied().unwrap_or("");
        let kind = value("Type").split(" (").next().unwrap_or_default();
        let category = match kind {
            "login item" | "legacy login item" | "login item app" | "legacy login item app" => {
                "登录时打开"
            }
            "agent" | "legacy agent" | "launch agent" => "LaunchAgent",
            "daemon" | "legacy daemon" | "launch daemon" => "LaunchDaemon",
            "background task" | "managed login item" => "后台项目",
            _ => return,
        };
        let path = local_path(value("URL")).or_else(|| local_path(value("Executable Path")));
        let identifier = if value("Identifier").is_empty() {
            value("Bundle Identifier")
        } else {
            value("Identifier")
        };
        if identifier.is_empty() && path.is_none() {
            return;
        }
        if !seen.insert((identifier.to_owned(), path.clone())) {
            return;
        }
        let disposition = value("Disposition");
        let enabled = if disposition.contains("disabled")
            || disposition.contains("disallowed")
            || disposition.contains("not allowed")
        {
            Some(false)
        } else if disposition.contains("enabled") && disposition.contains("allowed") {
            Some(true)
        } else {
            None
        };
        let title = if value("Name").is_empty() {
            identifier
        } else {
            value("Name")
        };
        let owner = if value("Developer Name").is_empty() {
            value("Bundle Identifier")
        } else {
            value("Developer Name")
        };
        rows.push(Entry {
            name: title.into(),
            identifier: identifier.into(),
            category: category.into(),
            path,
            detail: if category == "登录时打开" {
                "登录时打开此项目"
            } else {
                "系统登记的后台服务"
            }
            .into(),
            owner: owner.into(),
            enabled,
            key: String::new(),
        });
    };
    for line in text.lines() {
        let line = line.trim();
        if line.starts_with("Records for UID ") || (line.starts_with('#') && line.ends_with(':')) {
            if accept {
                append(&fields)
            }
            fields.clear();
            if let Some(rest) = line.strip_prefix("Records for UID ") {
                accept = rest
                    .split_whitespace()
                    .next()
                    .and_then(|n| n.parse::<i64>().ok())
                    .is_some_and(|n| n == 0 || n == i64::from(uid));
            }
            continue;
        }
        if accept
            && let Some((k, v)) = line.split_once(':')
            && matches!(
                k,
                "Name"
                    | "Type"
                    | "URL"
                    | "Executable Path"
                    | "Identifier"
                    | "Bundle Identifier"
                    | "Developer Name"
                    | "Disposition"
            )
        {
            fields.insert(k, v.trim());
        }
    }
    if accept {
        append(&fields)
    }
    rows
}

fn collect_plists(locations: &Locations, inventory: &mut Inventory) {
    for (root, category, detail) in [
        (
            locations.home.join("Library/LaunchAgents"),
            "LaunchAgent",
            "当前用户的启动配置",
        ),
        (
            locations.system.join("Library/LaunchAgents"),
            "LaunchAgent",
            "所有用户的启动配置",
        ),
        (
            locations.system.join("Library/LaunchDaemons"),
            "LaunchDaemon",
            "系统级后台服务配置",
        ),
    ] {
        if fs::canonicalize(&root).is_ok_and(|path| path != root) {
            continue;
        }
        let files = match fs::read_dir(&root) {
            Ok(files) => files,
            Err(e) => {
                if e.kind() != std::io::ErrorKind::NotFound {
                    inventory.warnings.push(format!("{} — {e}", root.display()))
                }
                continue;
            }
        };
        for file in files.flatten() {
            let path = file.path();
            if path.extension().is_none_or(|e| e != "plist")
                || !file.file_type().is_ok_and(|f| f.is_file())
                || !file.metadata().is_ok_and(|m| m.len() < 1024 * 1024)
            {
                continue;
            }
            let Ok(Value::Dictionary(dict)) = Value::from_file(&path) else {
                continue;
            };
            let Some(label) = dict.get("Label").and_then(Value::as_string) else {
                continue;
            };
            if label.is_empty() || label.chars().any(char::is_control) {
                continue;
            }
            if let Some(existing) = inventory
                .entries
                .iter_mut()
                .find(|e| e.path.as_ref() == Some(&path) || e.identifier == label)
            {
                existing.detail = detail.into();
                existing.path = Some(path);
                continue;
            }
            inventory.entries.push(Entry {
                name: label.into(),
                identifier: label.into(),
                category: category.into(),
                detail: detail.into(),
                path: Some(path),
                ..Default::default()
            });
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn startup_falls_back_when_system_reader_stalls_or_fails() {
        let start = Instant::now();
        assert!(
            registration_data(
                Command::new("/bin/sleep").arg("10"),
                Duration::from_millis(80)
            )
            .is_none()
        );
        assert!(start.elapsed() < Duration::from_secs(3));
        assert!(
            registration_data(&mut Command::new("/usr/bin/false"), Duration::from_secs(1))
                .is_none()
        );
        let result = registration_data(
            Command::new("/bin/echo").arg("record"),
            Duration::from_secs(1),
        );
        assert_eq!(result.as_deref(), Some(&b"record\n"[..]));
    }

    #[test]
    fn startup_parser_filters_other_users_and_does_not_infer_running_status() {
        let text = "Records for UID 900 : example\n#1:\nName: Private\nType: login item (0x10)\nIdentifier: usr.private\nRecords for UID 501 : sample\n #1:\nName: Tool\nType: login item (0x10)\nIdentifier: com.example.tool\nURL: file:///Applications/Tool%20One.app/\nDisposition: [enabled, allowed, notified]\n #2:\nName: Agent\nIdentifier: com.example.agent\nType: legacy agent (0x100)\nDisposition: [disabled, allowed]\n #3:\nType: app (0x2)\nIdentifier: extra\nRecords for UID 0 : root\n#1:\nName: System\nIdentifier: io.example.helper\nType: legacy daemon (0x10010)\n";
        let rows = parse_btm(text, 501);
        assert_eq!(rows.len(), 3);
        assert_eq!(
            rows[0].path.as_deref(),
            Some(Path::new("/Applications/Tool One.app"))
        );
        assert_eq!(rows[0].enabled, Some(true));
        assert_eq!(rows[1].enabled, Some(false));
        assert_eq!(rows[2].enabled, None);
    }

    #[test]
    fn declarations_and_startup_plists_are_read_only() {
        let temp = tempfile::tempdir().unwrap();
        let base = temp.path().canonicalize().unwrap();
        let loc = Locations {
            home: base.join("User"),
            system: base.clone(),
        };
        let path = base.join("Applications/Tool.app/Contents/Info.plist");
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        let mut plist = plist::Dictionary::new();
        plist.insert("CFBundleIdentifier".into(), "org.local.Tool".into());
        plist.insert("NSMicrophoneUsageDescription".into(), "Record voice".into());
        Value::Dictionary(plist).to_file_binary(&path).unwrap();
        let agent = loc
            .home
            .join("Library/LaunchAgents/org.local.Tool.helper.plist");
        fs::create_dir_all(agent.parent().unwrap()).unwrap();
        let mut info = plist::Dictionary::new();
        info.insert("Label".into(), "org.local.Tool.helper".into());
        Value::Dictionary(info).to_file_binary(&agent).unwrap();
        let service = Service {
            layout: Some(loc),
            ..Default::default()
        };
        let permissions = service.permissions().unwrap();
        assert_eq!(permissions.entries.len(), 1);
        assert_eq!(permissions.entries[0].key, "Privacy_Microphone");
        assert_eq!(permissions.entries[0].enabled, None);
        let startup = service.startup().unwrap();
        assert_eq!(startup.entries[0].owner, "Tool");
        assert!(agent.exists() && path.exists());
    }
}
