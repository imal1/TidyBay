//! Inspect the APFS container separately from the directory scan. Never allocate
//! dummy files to create disk pressure, or treat "purgeable" as an exact sum.
use serde::Serialize;
use serde_json::Value;
use std::collections::HashSet;
use std::path::Path;
use std::process::{Command, Stdio};

#[derive(Debug, Serialize)]
pub struct SharedVolume {
    pub name: String,
    pub device: String,
    pub used: u64,
}

#[derive(Debug, Serialize)]
pub struct Snapshot {
    pub uuid: String,
    pub name: String,
    pub purgeable: bool,
    pub device: String,
    pub removable: bool,
}

#[derive(Default, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Space {
    pub apfs: bool,
    pub volume_id: String,
    pub others: Vec<SharedVolume>,
    pub snapshots: Vec<Snapshot>,
    pub messages: Vec<String>,
    pub free: Option<u64>,
    pub total: Option<u64>,
}

fn checked_output(command: &mut Command) -> Result<Vec<u8>, String> {
    let output = command.output().map_err(|e| e.to_string())?;
    if output.status.success() {
        return Ok(output.stdout);
    }
    let details = if output.stderr.is_empty() {
        output.stdout
    } else {
        output.stderr
    };
    let message = String::from_utf8_lossy(&details).trim().to_string();
    Err(if message.is_empty() {
        format!("磁盘工具返回 {}", output.status)
    } else {
        message
    })
}

fn diskutil(args: &[&str]) -> Result<Value, String> {
    let mut child = Command::new("/usr/sbin/diskutil")
        .args(args)
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|e| e.to_string())?;
    let pipe = child.stdout.take().unwrap();
    let converted = checked_output(
        Command::new("/usr/bin/plutil")
            .args(["-convert", "json", "-o", "-", "-"])
            .stdin(pipe),
    );
    let status = child.wait().map_err(|e| e.to_string())?;
    if !status.success() {
        return Err(format!(
            "系统无法读取 {} 的磁盘信息",
            args.last().unwrap_or(&"")
        ));
    }
    serde_json::from_slice(&converted?).map_err(|e| e.to_string())
}

fn string<'a>(value: &'a Value, key: &str) -> &'a str {
    value.get(key).and_then(Value::as_str).unwrap_or("")
}

fn device_id(id: &str) -> bool {
    id.strip_prefix("disk").is_some_and(|parts| {
        !parts.is_empty()
            && parts
                .split('s')
                .all(|p| !p.is_empty() && p.bytes().all(|b| b.is_ascii_digit()))
    })
}

fn underlying(info: &Value) -> String {
    let id = string(info, "DeviceIdentifier");
    if info["APFSSnapshot"] == true && id.matches('s').count() >= 3 {
        // e.g. the mounted boot snapshot disk3s1s1 belongs to disk3s1.
        return id.rsplit_once('s').unwrap().0.to_string();
    }
    id.to_string()
}

fn mounted_info(path: &Path) -> Result<Value, String> {
    let path = path
        .to_str()
        .filter(|_| path.is_absolute())
        .ok_or("请选择已挂载的磁盘")?;
    let info = diskutil(&["info", "-plist", path])?;
    if string(&info, "MountPoint") != path || !device_id(string(&info, "DeviceIdentifier")) {
        return Err("挂载点已经改变，请刷新磁盘列表".into());
    }
    Ok(info)
}

fn siblings(container: &Value, group: &HashSet<String>) -> Vec<SharedVolume> {
    let mut result = Vec::new();
    for volume in container["Volumes"].as_array().into_iter().flatten() {
        let device = string(volume, "DeviceIdentifier");
        if group.contains(device) || !device_id(device) {
            continue;
        }
        let name = string(volume, "Name");
        result.push(SharedVolume {
            device: device.to_owned(),
            name: if name.is_empty() { device } else { name }.to_owned(),
            used: volume["CapacityInUse"].as_u64().unwrap_or_default(),
        });
    }
    result.sort_unstable_by_key(|v| std::cmp::Reverse(v.used));
    result
}

fn snapshots(value: &Value, device: &str) -> Vec<Snapshot> {
    value["Snapshots"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|s| {
            let uuid = string(s, "SnapshotUUID").to_owned();
            let name = string(s, "SnapshotName").to_owned();
            let purgeable = s["Purgeable"] == true;
            let removable = purgeable
                && name.starts_with("com.apple.TimeMachine.")
                && s["RootTo"] != true
                && s["RevertTo"] != true;
            (!uuid.is_empty()).then(|| Snapshot {
                uuid,
                name,
                purgeable,
                device: device.to_owned(),
                removable,
            })
        })
        .collect()
}

pub fn inspect(path: &Path) -> Result<Space, String> {
    let info = mounted_info(path)?;
    let reference = string(&info, "APFSContainerReference");
    if !device_id(reference) {
        return Ok(Space::default());
    }
    let mounted = underlying(&info);
    let mut group = HashSet::from([mounted.clone()]);
    if path == Path::new("/")
        && let Ok(data) = mounted_info(Path::new("/System/Volumes/Data"))
        && string(&data, "APFSContainerReference") == reference
    {
        group.insert(underlying(&data));
    }
    let mut result = Space {
        apfs: true,
        volume_id: string(&info, "VolumeUUID").to_string(),
        free: info["APFSContainerFree"].as_u64(),
        total: info["APFSContainerSize"].as_u64(),
        ..Space::default()
    };
    match diskutil(&["apfs", "list", "-plist", reference]) {
        Ok(value) => {
            if let Some(container) = value["Containers"]
                .as_array()
                .into_iter()
                .flatten()
                .find(|c| string(c, "ContainerReference") == reference)
            {
                result.others = siblings(container, &group);
            }
        }
        Err(message) => result.messages.push(message),
    }
    for device in group {
        // On a sealed startup disk the base device is not itself mounted.
        let target = if device == mounted {
            string(&info, "MountPoint")
        } else {
            &device
        };
        match diskutil(&["apfs", "listSnapshots", "-plist", target]) {
            Ok(info) => result.snapshots.extend(snapshots(&info, &device)),
            Err(message) => result.messages.push(message),
        }
    }
    result.snapshots.sort_by(|a, b| b.name.cmp(&a.name));
    Ok(result)
}

/// Resolve the selected UUID on the same mounted volume immediately before use.
/// tmutil deletelocalsnapshots by date can affect multiple drives, so avoid it.
pub fn delete_snapshot(path: &Path, uuid: &str, confirmation: &str) -> Result<(), String> {
    if confirmation != "删除快照"
        || uuid.len() != 36
        || !uuid.bytes().all(|b| b.is_ascii_hexdigit() || b == b'-')
    {
        return Err("需要确认选中的快照".into());
    }
    let space = inspect(path)?;
    let snapshot = space
        .snapshots
        .into_iter()
        .find(|s| s.uuid == uuid && s.removable && device_id(&s.device))
        .ok_or("快照已变化或属于不可删除的系统快照")?;
    checked_output(Command::new("/usr/sbin/diskutil").args([
        "apfs",
        "deleteSnapshot",
        &snapshot.device,
        "-uuid",
        &snapshot.uuid,
    ]))?;
    Ok(())
}

/// Ask Time Machine to thin local backups on one verified mount only. This is a
/// request to macOS, so do not promise that the requested amount was reclaimed.
pub fn thin_snapshots(
    path: &Path,
    volume_id: &str,
    gigabytes: u64,
    confirmation: &str,
) -> Result<(), String> {
    if confirmation != "回收快照" || !matches!(gigabytes, 1 | 5 | 10 | 20) || volume_id.is_empty()
    {
        return Err("请选择回收量并确认本地快照操作".into());
    }
    let info = inspect(path)?;
    if volume_id != info.volume_id || !info.snapshots.iter().any(|snapshot| snapshot.removable) {
        return Err("磁盘已改变或没有可回收的本地时间机器快照".into());
    }
    let requested = (gigabytes * 1_000_000_000).to_string();
    checked_output(
        Command::new("/usr/bin/tmutil")
            .arg("thinlocalsnapshots")
            .arg(path)
            .arg(requested)
            .arg("1"),
    )?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn thinning_requires_an_explicit_amount_and_volume_identity() {
        assert!(thin_snapshots(Path::new("/"), "", 1, "回收快照").is_err());
        assert!(thin_snapshots(Path::new("/"), "id", 0, "回收快照").is_err());
        assert!(thin_snapshots(Path::new("/"), "id", 1, "").is_err());
    }

    #[test]
    fn startup_container_excludes_the_mounted_system_and_data() {
        let device = underlying(&json!({"DeviceIdentifier":"disk12s1s1","APFSSnapshot":true}));
        assert_eq!(device, "disk12s1");
        let volumes = json!({"Volumes":[
            {"DeviceIdentifier":"disk12s1","Name":"Mac","CapacityInUse":20},
            {"DeviceIdentifier":"disk12s5","Name":"Data","CapacityInUse":30},
            {"DeviceIdentifier":"disk12s4","Name":"VM","CapacityInUse":10}
        ]});
        let result = siblings(&volumes, &HashSet::from([device, "disk12s5".into()]));
        assert_eq!(result.len(), 1);
        assert_eq!(result[0].used, 10);
        assert!(!device_id("disk2s1;rm"));
        assert!(!device_id("disk"));
    }

    #[test]
    fn only_purgeable_time_machine_snapshots_can_be_selected() {
        let list = snapshots(
            &json!({"Snapshots":[
                {"SnapshotUUID":"1","SnapshotName":"com.apple.os.update-01","Purgeable":true},
                {"SnapshotUUID":"2","SnapshotName":"com.apple.TimeMachine.a","Purgeable":true},
                {"SnapshotUUID":"3","SnapshotName":"com.apple.TimeMachine.b","Purgeable":false},
                {"SnapshotUUID":"4","SnapshotName":"com.apple.TimeMachine.c","Purgeable":true,"RootTo":true}
            ]}),
            "disk1s2",
        );
        assert_eq!(list.len(), 4);
        assert_eq!(list.iter().filter(|s| s.removable).count(), 1);
        assert!(list[1].removable);
        assert!(delete_snapshot(Path::new("/"), "", "").is_err());
    }

    #[test]
    #[cfg(target_os = "macos")]
    fn reads_mounted_startup_volume_without_changes() {
        let space = inspect(Path::new("/")).unwrap();
        if space.apfs {
            assert!(space.total.unwrap() > 0);
            assert!(space.free.unwrap() <= space.total.unwrap());
            assert!(space.messages.is_empty(), "{:?}", space.messages);
        }
    }
}
