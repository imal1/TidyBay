//! Optional rclone bridge for provider-side metadata. No account credentials or
//! remote contents are copied into the disk index. Commands never go through a shell.
use crate::entry::{Kind, Stamp};
use crate::scan::{Control, Node, State, Totals, Tree};
use serde::{
    Deserialize, Deserializer, Serialize,
    de::{self, SeqAccess, Visitor},
};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::io::BufReader;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
pub struct Profile {
    pub name: String,
    #[serde(rename = "type")]
    pub provider: String,
}

#[derive(Debug, Serialize)]
pub struct Accounts {
    pub installed: bool,
    pub profiles: Vec<Profile>,
}

#[derive(Debug, Clone)]
struct Client {
    program: PathBuf,
    #[cfg(test)]
    configuration: Option<PathBuf>,
}

impl Client {
    fn locate() -> Option<Self> {
        let bundled = std::env::current_exe().ok().and_then(|path| {
            path.parent()?
                .parent()
                .map(|dir| dir.join("Helpers/rclone"))
        });
        let home = std::env::home_dir().map(|dir| dir.join(".local/bin/rclone"));
        let program = [
            bundled,
            Some("/opt/homebrew/bin/rclone".into()),
            Some("/usr/local/bin/rclone".into()),
            home,
        ]
        .into_iter()
        .flatten()
        .find(|path| path.is_file())?;
        Some(Self {
            program,
            #[cfg(test)]
            configuration: None,
        })
    }

    fn command(&self, action: &str) -> Command {
        let mut cmd = Command::new(&self.program);
        cmd.arg(action)
            .args([
                "--ask-password=false",
                "--contimeout=15s",
                "--timeout=45s",
                "--retries=1",
                "--low-level-retries=2",
            ])
            .stdin(Stdio::null());
        #[cfg(test)]
        if let Some(config) = &self.configuration {
            cmd.arg("--config").arg(config);
        }
        cmd
    }

    fn run(&self, action: &str, args: &[&str]) -> Result<Vec<u8>, String> {
        let output = self
            .command(action)
            .args(args)
            .output()
            .map_err(|e| e.to_string())?;
        if !output.status.success() {
            return Err(format!(
                "云盘操作 {action} 失败，请检查账号授权、网络和 rclone 配置"
            ));
        }
        Ok(output.stdout)
    }

    fn profiles(&self) -> Result<Vec<Profile>, String> {
        let mut profiles: Vec<Profile> =
            serde_json::from_slice(&self.run("listremotes", &["--json"])?)
                .map_err(|_| "读取账号列表失败，请更新 rclone")?;
        profiles.retain(|p| p.valid());
        Ok(profiles)
    }

    fn listing(&self, root: &str, control: &Control) -> Result<Records, String> {
        let mut child = self
            .command("lsjson")
            .args(["--recursive", "--no-mimetype", root])
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .map_err(|e| e.to_string())?;
        let stdout = child.stdout.take().unwrap();
        let result = std::thread::scope(|scope| {
            let reader = scope.spawn(|| {
                let mut input = serde_json::Deserializer::from_reader(BufReader::new(stdout));
                let records = input.deserialize_seq(Listing(control))?;
                input.end()?;
                Ok::<_, serde_json::Error>(records)
            });
            while !reader.is_finished() {
                if control.check().is_err() {
                    let _ = child.kill();
                    break;
                }
                std::thread::sleep(Duration::from_millis(50));
            }
            reader.join()
        });
        let status = child.wait().map_err(|e| e.to_string())?;
        control.check().map_err(|e| e.to_string())?;
        if !status.success() {
            return Err("云盘扫描失败，未使用不完整的结果。请检查网络和账号授权。".into());
        }
        result
            .map_err(|_| "读取云端目录中断")?
            .map_err(|e| e.to_string())
    }
}

impl Profile {
    fn valid(&self) -> bool {
        !self.name.is_empty()
            && !self.name.starts_with('-')
            && !self
                .name
                .contains(|ch: char| ch.is_control() || matches!(ch, ':' | ',' | '/' | '\\'))
            && matches!(
                self.provider.as_str(),
                "drive" | "onedrive" | "dropbox" | "box"
            )
    }
}

pub fn accounts() -> Result<Accounts, String> {
    match Client::locate() {
        Some(client) => Ok(Accounts {
            installed: true,
            profiles: client.profiles()?,
        }),
        None => Ok(Accounts {
            installed: false,
            profiles: Vec::new(),
        }),
    }
}

#[derive(Deserialize, Debug, PartialEq, Eq)]
#[serde(rename_all = "PascalCase")]
struct Record {
    path: String,
    is_dir: bool,
    size: i64,
    #[serde(default, rename = "ID")]
    object: String,
    #[serde(default)]
    mod_time: String,
}

type Records = BTreeMap<PathBuf, Record>;
struct Listing<'a>(&'a Control);

impl<'de> Visitor<'de> for Listing<'_> {
    type Value = Records;

    fn expecting(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
        f.write_str("云端目录列表")
    }

    fn visit_seq<A: SeqAccess<'de>>(self, mut sequence: A) -> Result<Records, A::Error> {
        let mut records = Records::new();
        let mut totals = Totals::default();
        let mut update = Instant::now();
        while let Some(mut record) = sequence.next_element::<Record>()? {
            self.0.check().map_err(de::Error::custom)?;
            if record
                .path
                .split('/')
                .any(|part| matches!(part, "" | "." | "..") || part.contains('\0'))
            {
                return Err(de::Error::custom("云盘返回了不安全的相对路径"));
            }
            let path = PathBuf::from(std::mem::take(&mut record.path));
            if record.is_dir {
                totals.folders += 1;
            } else {
                totals.files += 1;
                totals.allocated = totals.allocated.saturating_add(record.size.max(0) as u64);
            }
            if update.elapsed() > Duration::from_millis(150) {
                self.0.publish(totals, &path);
                update = Instant::now();
            }
            if records.insert(path, record).is_some() {
                return Err(de::Error::custom(
                    "云端含重名项目，无法安全区分，请先在云端处理",
                ));
            }
        }
        Ok(records)
    }
}

#[derive(Debug)]
pub(crate) struct Remote {
    client: Client,
    profile: Profile,
    objects: HashMap<u32, Record>,
}

fn remote_node(path: &Path, parent: u32, kind: Kind) -> Node {
    let stamp = Stamp {
        device: 0,
        inode: 0,
        modified: 0,
        nanos: 0,
        kind,
    };
    Node::new(
        path.file_name().unwrap_or_default().to_owned(),
        stamp,
        parent,
    )
}

fn index(
    client: Client,
    profile: Profile,
    records: Records,
    control: &Control,
) -> Result<Tree, String> {
    let root = PathBuf::from(format!("{}:", profile.name));
    let mut tree = Tree {
        nodes: vec![remote_node(&root, 0, Kind::Directory)],
        root,
        totals: Totals::default(),
        issues: vec![],
        remote: None,
    };
    let mut open = vec![(PathBuf::new(), 0u32)];
    let mut ids = HashSet::new();
    let mut objects = HashMap::new();
    // BTreeMap orders PathBuf by components. Parents precede their descendants,
    // including when records arrive out of order or the backend omits folders.
    let mut previous_file: Option<PathBuf> = None;
    for (path, entry) in records {
        if previous_file
            .as_ref()
            .is_some_and(|file| path.starts_with(file))
        {
            return Err("云盘文件与目录路径冲突".to_string());
        }
        if !entry.is_dir {
            previous_file = Some(path.clone());
        }
        control.check().map_err(|e| e.to_string())?;
        let parent = path.parent().unwrap();
        while !parent.starts_with(&open.last().unwrap().0) {
            tree.finish(open.pop().unwrap().1);
        }
        let mut ancestor = open.last().unwrap().0.clone();
        for part in parent.strip_prefix(&ancestor).unwrap().to_path_buf().iter() {
            ancestor.push(part);
            let id = u32::try_from(tree.nodes.len()).map_err(|_| "云盘目录过大")?;
            tree.nodes.push(remote_node(
                &ancestor,
                open.last().unwrap().1,
                Kind::Directory,
            ));
            open.push((ancestor.clone(), id));
            tree.totals.folders += 1;
        }
        let id = u32::try_from(tree.nodes.len()).map_err(|_| "云盘目录过大")?;
        let kind = if entry.is_dir {
            Kind::Directory
        } else {
            Kind::File
        };
        let mut node = remote_node(&path, open.last().unwrap().1, kind);
        if entry.is_dir {
            tree.totals.folders += 1;
            tree.nodes.push(node);
            open.push((path, id));
        } else {
            tree.totals.files += 1;
            if entry.size < 0 {
                node.incomplete = true;
                node.state = State::Unreadable;
                tree.totals.inaccessible += 1;
            } else if !entry.object.is_empty() && !ids.insert(entry.object.clone()) {
                node.state = State::DuplicateLink;
                tree.totals.duplicate_links += 1;
            } else {
                node.logical = entry.size as u64;
                node.allocated = node.logical;
            }
            tree.nodes.push(node);
            tree.finish(id);
        }
        objects.insert(id, entry);
    }
    while let Some((_, id)) = open.pop() {
        tree.finish(id);
    }
    tree.totals.allocated = tree.nodes[0].allocated;
    tree.totals.logical = tree.nodes[0].logical;
    tree.remote = Some(Remote {
        client,
        profile,
        objects,
    });
    control.publish(tree.totals, tree.root());
    Ok(tree)
}

pub fn scan(profile: Profile, control: &Control) -> Result<Tree, String> {
    let client = Client::locate().ok_or("未安装 rclone")?;
    if !profile.valid() || !client.profiles()?.contains(&profile) {
        return Err("未找到指定的云盘账号".into());
    }
    let root = format!("{}:", profile.name);
    let listing = client.listing(&root, control)?;
    index(client, profile, listing, control)
}

impl Remote {
    pub(crate) fn selectable(&self, id: u32) -> Result<(), String> {
        let item = self.objects.get(&id).ok_or("不支持删除这个虚拟目录")?;
        if item.object.is_empty() || (!item.is_dir && (item.size < 0 || item.mod_time.is_empty())) {
            return Err("无法确认云端项目身份，请通过云盘客户端处理".into());
        }
        Ok(())
    }

    fn verify(&self, tree: &Tree, id: u32) -> Result<String, String> {
        self.selectable(id)?;
        let item = &self.objects[&id];
        let path = tree.path(id).ok_or("无效的云盘项目")?;
        let target = path.to_str().ok_or("云盘路径编码无效")?;
        let current: Record = serde_json::from_slice(
            &self
                .client
                .run("lsjson", &["--stat", "--no-mimetype", target])?,
        )
        .map_err(|_| "无法核实云盘项目")?;
        if current.is_dir != item.is_dir
            || current.object != item.object
            || (!item.is_dir && (current.size != item.size || current.mod_time != item.mod_time))
        {
            return Err(format!("{target} 已变化，请重新扫描云盘"));
        }
        Ok(target.to_owned())
    }

    pub(crate) fn preflight(&self, tree: &Tree, id: u32) -> Result<(), String> {
        if !self.client.profiles()?.contains(&self.profile) {
            return Err("云盘配置已更改".into());
        }
        for key in id..tree.nodes[id as usize].end {
            self.verify(tree, key)?;
        }
        Ok(())
    }

    pub(crate) fn remove(&self, tree: &Tree, id: u32) -> Result<(), String> {
        // Never purge a folder. If a new file appeared after scanning, rmdir
        // will fail rather than delete anything beyond the reviewed selection.
        for key in (id..tree.nodes[id as usize].end).rev() {
            let target = self.verify(tree, key)?;
            let command = if tree.nodes[key as usize].is_dir() {
                "rmdir"
            } else {
                "deletefile"
            };
            self.client.run(command, &[&target])?;
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{Collector, Method, ViewRequest};
    use serde_json::json;

    fn client() -> Client {
        Client {
            program: PathBuf::from("/does/not/exist"),
            configuration: None,
        }
    }

    fn profile() -> Profile {
        Profile {
            name: "Example".to_string(),
            provider: "drive".to_string(),
        }
    }

    fn records(json: &str) -> Result<Records, serde_json::Error> {
        serde_json::Deserializer::from_str(json).deserialize_seq(Listing(&Control::default()))
    }

    #[test]
    fn provider_metadata_supports_shared_ids_implicit_parents_and_sorted_rings() {
        let items = records(
            r#"[
            {"Path":"工作/存档/a","IsDir":false,"ID":"f1","Size":16,"ModTime":"2025-01"},
            {"Path":"图片","IsDir":true,"ID":"d1","Size":-1},
            {"Path":"图片/b","IsDir":false,"ID":"f2","Size":8,"ModTime":"2025-01"},
            {"Path":"重复","IsDir":false,"ID":"f2","Size":8,"ModTime":"2025-01"}
        ]"#,
        )
        .unwrap();
        let tree = index(client(), profile(), items, &Control::default()).unwrap();
        let page = tree.view(&ViewRequest::default()).unwrap();
        assert_eq!(page.totals.files, 3);
        assert_eq!(page.totals.folders, 3);
        assert_eq!(page.totals.duplicate_links, 1);
        assert_eq!(page.folder.logical, 24);
        assert_eq!(page.rows[0].path, "Example:/工作");
        assert_eq!(page.rows[0].descendants, 2);
        assert_eq!(
            page.arcs[2].item.as_ref().unwrap().path,
            "Example:/工作/存档/a"
        );
        let mut c = Collector::default();
        assert!(c.toggle(&tree, page.rows[0].id).is_err());
        let id = page.arcs[2].item.as_ref().unwrap().id;
        c.toggle(&tree, id).unwrap();
        assert!(c.prepare(Method::Cloud, "").is_err());
        assert!(tree.verify(id).is_err());
    }

    #[test]
    fn disallows_local_paths_dynamic_remotes_and_ambiguous_objects() {
        for name in ["drive:root", "--config", "x,y", "/tmp", "x\n", ""] {
            assert!(
                !Profile {
                    name: name.to_string(),
                    ..profile()
                }
                .valid()
            );
        }
        assert!(
            !Profile {
                provider: "local".to_string(),
                ..profile()
            }
            .valid()
        );
        for path in ["..", "/root", "a/../file", "a//b", "a/./b", ""] {
            assert!(records(&json!([{"Path":path,"IsDir":false,"Size":1}]).to_string()).is_err());
        }
        assert!(
            records(r#"[{"Path":"x","Size":0,"IsDir":true},{"Path":"x","Size":1,"IsDir":false}]"#)
                .is_err()
        );
    }

    #[test]
    fn unknown_size_is_not_eligible_for_cleanup() {
        let items = records(r#"[{"Path":"x","IsDir":false,"Size":-1}]"#).unwrap();
        let tree = index(client(), profile(), items, &Control::default()).unwrap();
        assert_eq!(tree.totals.inaccessible, 1);
        assert!(Collector::default().toggle(&tree, 1).is_err());
    }

    #[test]
    fn remote_removal_checks_identity_and_only_removes_reviewed_paths() {
        use std::os::unix::fs::PermissionsExt;
        let dir = tempfile::tempdir().unwrap();
        let program = dir.path().join("provider-double");
        // No credentials and no network. This test executable records intended
        // provider calls instead of executing them against an online account.
        std::fs::write(
            &program,
            r#"#!/bin/sh
set -eu
dir="$(dirname "$0")"
for target do :; done
case "$1" in
  listremotes) echo '[{"name":"Example","type":"drive"}]' ;;
  lsjson)
    case "$target" in
      "Example:/a") echo '{"Path":"a","IsDir":true,"ID":"d1","Size":-1}' ;;
      "Example:/a/file")
        if [ -e "$dir/replaced" ]; then
          echo '{"Path":"file","IsDir":false,"ID":"different","Size":9,"ModTime":"2025"}'
        else
          echo '{"Path":"file","IsDir":false,"ID":"f1","Size":9,"ModTime":"2025"}'
        fi ;;
      *) exit 3 ;;
    esac ;;
  deletefile|rmdir) echo "$1 $target" >> "$dir/actions" ;;
  *) exit 4 ;;
esac
"#,
        )
        .unwrap();
        std::fs::set_permissions(&program, std::fs::Permissions::from_mode(0o700)).unwrap();
        let items = records(
            r#"[{"Path":"a/file","IsDir":false,"ID":"f1","Size":9,"ModTime":"2025"},
            {"Path":"a","IsDir":true,"ID":"d1","Size":-1}]"#,
        )
        .unwrap();
        let tree = index(
            Client {
                program,
                configuration: None,
            },
            profile(),
            items,
            &Control::default(),
        )
        .unwrap();
        let remote = tree.remote.as_ref().unwrap();
        std::fs::write(dir.path().join("replaced"), b"x").unwrap();
        assert!(remote.preflight(&tree, 1).is_err());
        assert!(remote.remove(&tree, 1).is_err());
        assert!(!dir.path().join("actions").exists());
        std::fs::remove_file(dir.path().join("replaced")).unwrap();
        remote.preflight(&tree, 1).unwrap();
        remote.remove(&tree, 1).unwrap();
        assert_eq!(
            std::fs::read_to_string(dir.path().join("actions")).unwrap(),
            "deletefile Example:/a/file\nrmdir Example:/a\n"
        );
    }

    #[test]
    #[ignore = "uses a separately downloaded rclone with an isolated local fixture"]
    fn rclone_real_binary_reads_only_the_fixture() {
        let dir = tempfile::tempdir().unwrap();
        let config = dir.path().join("isolated.conf");
        std::fs::write(&config, "[demo]\ntype = local\n[Example]\ntype = drive\n").unwrap();
        let source = dir.path().join("folder");
        std::fs::create_dir_all(source.join("deep")).unwrap();
        std::fs::write(source.join("deep/document"), b"file contents").unwrap();
        let program = PathBuf::from(std::env::var_os("TEST_RCLONE").unwrap());
        let client = Client {
            program,
            configuration: Some(config),
        };
        assert_eq!(client.profiles().unwrap(), [profile()]);
        let listing = client
            .listing(&format!("demo:{}", source.display()), &Control::default())
            .unwrap();
        assert_eq!(listing.len(), 2);
        assert_eq!(listing[Path::new("deep/document")].size, 13);
    }
}
