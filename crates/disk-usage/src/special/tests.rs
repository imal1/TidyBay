use super::*;
use std::os::unix::fs::symlink;

struct Fixture {
    _dir: tempfile::TempDir,
    home: PathBuf,
}
impl Fixture {
    fn new() -> Self {
        let tmp = tempfile::tempdir().unwrap();
        let home = tmp.path().canonicalize().unwrap();
        Self { _dir: tmp, home }
    }
    fn dir(&self, path: &str) -> PathBuf {
        let path = self.home.join(path);
        fs::create_dir_all(&path).unwrap();
        path
    }
    fn write(&self, path: &str, bytes: &[u8]) -> PathBuf {
        let path = self.home.join(path);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(&path, bytes).unwrap();
        path
    }
    fn scan(&self, tool: Tool) -> Index {
        let mut opt = options(tool);
        opt.roots = match tool {
            Tool::Duplicates => vec![self.dir("A"), self.dir("B")],
            Tool::Developer => vec![self.dir("Projects")],
            _ => vec![],
        };
        Worker::default()
            .scan_at(
                self.home.clone(),
                opt,
                HashSet::from(["org.kit.present".into()]),
            )
            .unwrap()
    }
}

fn options(tool: Tool) -> Options {
    Options {
        tool,
        roots: vec![],
        minimum: 1,
        running: HashSet::new(),
        hidden: false,
        quiet: false,
    }
}

fn paths(idx: &Index) -> HashSet<PathBuf> {
    idx.items.iter().map(|i| i.path.clone()).collect()
}

fn choose(idx: &mut Index) {
    idx.change(&Query::default(), Change::Visible { on: true })
        .unwrap()
}

fn run(idx: &mut Index, op: Operation, mut trash: impl FnMut(&Path)) -> Outcome {
    idx.run(
        &Worker::default(),
        idx.revision,
        op,
        &HashSet::new(),
        &HashSet::new(),
        |p, _, _| {
            trash(p);
            Ok(())
        },
    )
    .unwrap()
}

#[test]
fn duplicate_groups_ignore_aliases_packages_hardlinks_and_retain_a_copy() {
    let f = Fixture::new();
    let a = f.write("A/a.txt", b"repeat");
    let b = f.write("B/b.txt", b"repeat");
    let c = f.write("A/z.txt", b"unique");
    f.write("B/Hidden.app/data", b"repeat");
    f.write("B/.secret", b"repeat");
    f.write("B/incomplete.crdownload", b"repeat");
    f.write("B/pending.txt.icloud", b"repeat");
    symlink(&a, f.home.join("B/link")).unwrap();
    fs::hard_link(&c, f.home.join("B/hard")).unwrap();
    let mut idx = f.scan(Tool::Duplicates);
    assert_eq!(paths(&idx), HashSet::from([a.clone(), b.clone()]));
    assert_eq!(idx.items[0].path, a);
    assert_eq!(idx.groups.len(), 1);
    choose(&mut idx);
    assert_eq!(idx.selected, HashSet::from([1]));
    assert!(
        idx.change(&Query::default(), Change::One { id: 0, on: true })
            .is_err()
    );
    idx.change(&Query::default(), Change::Keep { id: 1 })
        .unwrap();
    assert_eq!(idx.selected, HashSet::from([0]));
    let query = Query {
        text: "b.txt".into(),
        ..Default::default()
    };
    assert_eq!(idx.page(&query).matches, 2);
    let out = run(&mut idx, Operation::Trash, |path| assert_eq!(path, a));
    assert_eq!(out.completed, 1);
    assert!(b.exists());
}

#[cfg(target_os = "macos")]
#[test]
fn equal_data_with_a_distinct_resource_fork_is_not_a_duplicate() {
    let f = Fixture::new();
    let first = f.write("A/resource", b"file");
    fs::write(first.join("..namedfork/rsrc"), b"different contents").unwrap();
    let forked = f.write("B/resource", b"file");
    fs::write(forked.join("..namedfork/rsrc"), b"additional content").unwrap();
    let idx = f.scan(Tool::Duplicates);
    assert!(idx.items.is_empty());
    assert_eq!(idx.skipped, 2);
    assert!(idx.issues.iter().all(|issue| issue.contains("资源分支")));
}

#[test]
fn matching_a_duplicate_shows_its_family_but_only_checks_matching_files() {
    let f = Fixture::new();
    let old = f.write("A/older", b"duplicate");
    f.write("B/newer", b"duplicate");
    fs::File::open(old)
        .unwrap()
        .set_modified(std::time::UNIX_EPOCH + std::time::Duration::from_secs(10_000_000))
        .unwrap();
    let mut idx = f.scan(Tool::Duplicates);
    let recent_excluded = Query {
        days: 30,
        ..Default::default()
    };
    let page = idx.page(&recent_excluded);
    assert_eq!(page.matches, 2);
    assert!(page.rows[1].context && !page.can_select);
    idx.change(&recent_excluded, Change::Visible { on: true })
        .unwrap();
    idx.change(&recent_excluded, Change::Keep { id: 0 })
        .unwrap();
    assert!(idx.selected.is_empty());
    let by_name = Query {
        text: "newer".into(),
        ..Default::default()
    };
    idx.change(&by_name, Change::Visible { on: true }).unwrap();
    assert_eq!(idx.selected, HashSet::from([1]));
    assert_eq!(idx.page(&recent_excluded).outside, 1);
    idx.change(&Query::default(), Change::Keep { id: 1 })
        .unwrap();
    assert!(!idx.page(&by_name).can_select);
}

#[test]
fn same_edges_different_middle_and_removed_survivor_never_clear() {
    let f = Fixture::new();
    let mut data = vec![1; 65536];
    let keep = f.write("A/keep", &data);
    let other = f.write("B/other", &data);
    data[30422] = 55;
    f.write("B/third", &data);
    let mut idx = f.scan(Tool::Duplicates);
    assert_eq!(idx.items.len(), 2);
    choose(&mut idx);
    fs::remove_file(&keep).unwrap();
    let out = run(&mut idx, Operation::Trash, |_| panic!("missing survivor"));
    assert_eq!((out.completed, out.failed), (0, 1));
    assert!(other.exists());
}

#[test]
fn duplicate_scan_de_duplicates_overlapping_roots_and_respects_minimum() {
    let f = Fixture::new();
    f.write("A/Sub/item", b"large");
    f.write("B/item", b"large");
    f.write("A/a", b"a");
    f.write("A/b", b"a");
    let mut opt = options(Tool::Duplicates);
    opt.roots = vec![f.dir("A/Sub"), f.dir("A"), f.dir("B")];
    opt.minimum = 5;
    let idx = Worker::default()
        .scan_at(f.home, opt, HashSet::new())
        .unwrap();
    assert_eq!(idx.items.len(), 2);
}

#[test]
fn developer_requires_project_markers_skips_repos_and_keeps_archives() {
    let f = Fixture::new();
    f.write("Projects/One/package.json", b"{}");
    let module = f.write("Projects/One/node_modules/pkg/a", b"lib");
    f.write("Projects/Two/node_modules/pkg/a", b"not a project");
    f.write("Projects/One/repo/package.json", b"{}");
    f.write("Projects/One/repo/node_modules/.git/HEAD", b"nested repo");
    f.write("Projects/Three/Cargo.toml", b"project");
    f.write("Projects/Three/target/.rustc_info.json", b"{}");
    f.write("Projects/Two/target/a", b"keep");
    let npm = f.write(".npm/_cacache/file", b"cache");
    f.write(".npmrc", b"preserve this");
    f.write(
        "Library/Developer/Xcode/Archives/test.xcarchive/data",
        b"archive",
    );
    f.write(
        "Library/Caches/JetBrains/Idea/LocalHistory/history",
        b"preserve",
    );
    let mut idx = f.scan(Tool::Developer);
    assert_eq!(
        paths(&idx),
        HashSet::from([
            module.parent().unwrap().parent().unwrap().to_owned(),
            f.dir("Projects/Three/target"),
            npm.parent().unwrap().to_owned()
        ])
    );
    choose(&mut idx);
    assert_eq!(idx.selected.len(), 1);
    f.write(".npm/_cacache/new", b"new");
    let out = run(&mut idx, Operation::Trash, |_| panic!("contents changed"));
    assert_eq!(out.failed, 1);
}

#[test]
fn ai_preserves_sessions_skills_and_models_in_bulk() {
    let f = Fixture::new();
    let model = f.write(".lmstudio/models/team/model/quant.gguf", b"weights");
    let log = f.write(".codex/log/log.txt", b"log");
    f.write(".codex/sessions/2026/record.jsonl", b"keep");
    f.write(".codex/auth.json", b"keep");
    f.write(".claude/skills/demo/SKILL.md", b"keep");
    f.write(".claude/projects/user/data.jsonl", b"keep");
    f.write(".gemini/tmp/project/chats/session.json", b"keep");
    f.write(
        "Library/Application Support/Cursor/User/workspaceStorage/a",
        b"keep",
    );
    let mut idx = f.scan(Tool::Ai);
    assert_eq!(
        paths(&idx),
        HashSet::from([model, log.parent().unwrap().to_owned()])
    );
    choose(&mut idx);
    let out = run(&mut idx, Operation::Trash, |p| {
        assert_eq!(p, log.parent().unwrap())
    });
    assert_eq!(out.completed, 1);
}

fn manifest(f: &Fixture, model: &str, layer: &str) {
    let shared = "a".repeat(64);
    let data = serde_json::json!({"schemaVersion":2,"config":{"digest":format!("sha256:{shared}")},
        "layers":[{"digest":format!("sha256:{layer}")}]});
    f.write(
        &format!(".ollama/models/manifests/registry/library/{model}/latest"),
        data.to_string().as_bytes(),
    );
    for digest in [&shared, layer] {
        let p = format!(".ollama/models/blobs/sha256-{digest}");
        if !f.home.join(&p).exists() {
            f.write(&p, b"weights");
        }
    }
}

#[test]
fn ollama_retains_shared_layers_and_guards_new_references() {
    let f = Fixture::new();
    manifest(&f, "one", &"b".repeat(64));
    manifest(&f, "two", &"c".repeat(64));
    let mut idx = f.scan(Tool::Ai);
    assert_eq!(idx.items.len(), 2);
    assert!(idx.items.iter().all(|i| i.linked.len() == 1 && i.manual));
    idx.change(&Query::default(), Change::One { id: 0, on: true })
        .unwrap();
    let mut moved = Vec::new();
    run(&mut idx, Operation::Trash, |p| moved.push(p.to_owned()));
    assert_eq!(moved.len(), 2);
    assert!(!name(&moved[1]).ends_with(&"a".repeat(64)));
    let mut idx = f.scan(Tool::Ai);
    idx.change(&Query::default(), Change::One { id: 0, on: true })
        .unwrap();
    manifest(&f, "three", &"b".repeat(64));
    let out = run(&mut idx, Operation::Trash, |_| {
        panic!("new model reference")
    });
    assert_eq!(out.failed, 1);
}

#[test]
fn bad_manifest_disables_entire_model_library() {
    let f = Fixture::new();
    manifest(&f, "one", &"b".repeat(64));
    f.write(".ollama/models/manifests/bad", b"invalid");
    let idx = f.scan(Tool::Ai);
    assert!(idx.items.is_empty() && !idx.issues.is_empty());
}

#[test]
fn download_sort_never_overwrites_or_follows_directory_links() {
    let f = Fixture::new();
    let a = f.write("Downloads/name.dmg", b"installer");
    let b = f.write("Downloads/file.pdf", b"text");
    let c = f.write("Downloads/photo.png", b"image");
    f.write("Downloads/old.crdownload", b"partial");
    f.write("Downloads/pending.pdf.icloud", b"partial");
    f.write("Downloads/archive.zip.aria2", b"metadata");
    f.write("Downloads/archive.zip", b"partial");
    f.write("Downloads/.Trash/test", b"keep");
    let old = f.write("Downloads/文档/file.pdf", b"old");
    let elsewhere = f.dir("Elsewhere");
    symlink(&elsewhere, f.home.join("Downloads/图片")).unwrap();
    let mut idx = f.scan(Tool::Downloads);
    assert_eq!(
        paths(&idx),
        HashSet::from([a.clone(), b.clone(), c.clone()])
    );
    choose(&mut idx);
    let out = run(&mut idx, Operation::Sort, |_| {
        panic!("sorting never needs Trash")
    });
    assert_eq!((out.completed, out.failed), (1, 2), "{:?}", out.issues);
    assert!(!a.exists() && b.exists() && c.exists());
    assert_eq!(fs::read(old).unwrap(), b"old");
    assert_eq!(
        fs::read(f.home.join("Downloads/安装包/name.dmg")).unwrap(),
        b"installer"
    );
    assert!(!elsewhere.join("photo.png").exists());
}

#[test]
fn chat_export_and_verified_transfer_ignore_databases_and_keep_both_accounts() {
    let f = Fixture::new();
    let wc = "Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wx1";
    let qq =
        "Library/Containers/com.tencent.qq/Data/Library/Application Support/QQ/nt_qq_123/nt_data";
    let one = f.write(&format!("{wc}/msg/file/2026-10/a.pdf"), b"document");
    let two = f.write(&format!("{qq}/Pic/2026/IMG/a.png"), &vec![1; 600000]);
    f.write(&format!("{wc}/db_storage/message/msg.db"), b"keep");
    f.write(&format!("{wc}/msg/file/x.sqlite"), b"keep");
    f.write(&format!("{wc}/msg/attach/.config/hidden"), b"keep");
    f.write(&format!("{qq}/nt_db/message.db"), b"keep");
    f.write(&format!("{qq}/File/config/data"), b"keep");
    let mut idx = f.scan(Tool::Messenger);
    assert_eq!(paths(&idx), HashSet::from([one.clone(), two.clone()]));
    choose(&mut idx);
    let export = f.dir("Exports");
    let out = run(
        &mut idx,
        Operation::Export {
            destination: export.clone(),
        },
        |_| panic!("copy removed a file"),
    );
    assert_eq!(out.completed, 2, "{:?}", out.issues);
    assert!(one.exists() && two.exists());
    let saved = export.join("TidyBay 附件/微信/wx1/msg/file/2026-10/a.pdf");
    assert_eq!(fs::read(&saved).unwrap(), b"document");
    let mut again = f.scan(Tool::Messenger);
    choose(&mut again);
    let out = run(
        &mut again,
        Operation::Transfer {
            destination: export,
        },
        |_| panic!("collision overwrote a file"),
    );
    assert_eq!(out.failed, 2);
    let mut third = f.scan(Tool::Messenger);
    choose(&mut third);
    let second = f.dir("Second");
    let out = run(
        &mut third,
        Operation::Transfer {
            destination: second.clone(),
        },
        |path| {
            let destination = if path == one {
                "TidyBay 附件/微信/wx1/msg/file/2026-10/a.pdf"
            } else {
                "TidyBay 附件/QQ/nt_qq_123/nt_data/Pic/2026/IMG/a.png"
            };
            assert_eq!(
                fs::read(path).unwrap(),
                fs::read(second.join(destination)).unwrap()
            );
        },
    );
    assert_eq!(out.completed, 2);
}

#[test]
fn messenger_copies_cannot_become_new_chat_cleanup_candidates() {
    let f = Fixture::new();
    let root = f.dir("xwechat_files");
    let original = f.write("xwechat_files/wxid/msg/file/doc.pdf", b"pdf");
    let mut opt = options(Tool::Messenger);
    opt.roots = vec![root.clone()];
    let mut idx = Worker::default()
        .scan_at(f.home, opt, HashSet::new())
        .unwrap();
    choose(&mut idx);
    let destination = root.join("wxid/msg/file");
    for op in [
        Operation::Export {
            destination: destination.clone(),
        },
        Operation::Transfer {
            destination: destination.clone(),
        },
    ] {
        assert!(
            idx.run(
                &Worker::default(),
                idx.revision,
                op,
                &HashSet::new(),
                &HashSet::new(),
                |_, _, _| panic!()
            )
            .is_err()
        );
    }
    assert!(original.exists() && !destination.join("TidyBay 附件").exists());
}

#[test]
fn chat_running_app_and_empty_external_root_are_protected() {
    let f = Fixture::new();
    let root = f.dir("xwechat_files");
    f.write("xwechat_files/wxid_1/msg/video/one.mp4", b"video");
    let mut opt = options(Tool::Messenger);
    opt.roots = vec![root, f.dir("Other")];
    opt.running.insert("com.tencent.xinwechat".into());
    let mut idx = Worker::default()
        .scan_at(f.home, opt, HashSet::new())
        .unwrap();
    assert_eq!(idx.items.len(), 1);
    assert!(!idx.issues.is_empty() && idx.items[0].export_only);
    choose(&mut idx);
    assert!(idx.page(&Query::default()).export_only);
    let worker = Worker::default();
    let running = HashSet::from(["com.tencent.xinwechat".into()]);
    assert!(
        idx.run(
            &worker,
            idx.revision,
            Operation::Trash,
            &running,
            &HashSet::new(),
            |_, _, _| panic!()
        )
        .is_err()
    );
    let destination = f._dir.path().canonicalize().unwrap();
    let out = idx
        .run(
            &worker,
            idx.revision,
            Operation::Export { destination },
            &running,
            &HashSet::new(),
            |_, _, _| panic!(),
        )
        .unwrap();
    assert_eq!(out.completed, 1);
}

#[test]
fn leftovers_exclude_active_and_shared_ids_and_recheck_installs() {
    let f = Fixture::new();
    for path in [
        "org.kit.present",
        "org.kit.present.helper",
        "org.kit",
        "com.apple.Safari",
        "com.apple.tcc",
        "org.kit.shared.storage",
        "no-id",
    ] {
        f.write(&format!("Library/Caches/{path}/cache"), b"preserve");
    }
    f.write("Library/Caches/org.kit.gone/cache", b"temp");
    f.write("Library/Preferences/org.kit.gone.plist", b"prefs");
    f.write(
        "Library/Application Support/org.kit.old/Documents/text",
        b"docs",
    );
    let mut idx = f.scan(Tool::Leftovers);
    assert_eq!(idx.items.len(), 3);
    assert_eq!(idx.items.iter().filter(|i| i.disabled.is_some()).count(), 1);
    choose(&mut idx);
    assert_eq!(idx.selected.len(), 1);
    let out = idx
        .run(
            &Worker::default(),
            idx.revision,
            Operation::Trash,
            &HashSet::new(),
            &HashSet::from(["org.kit.gone".into()]),
            |_, _, _| panic!("new install"),
        )
        .unwrap();
    assert_eq!(out.failed, 1);
}

#[test]
fn browser_scans_cache_and_origins_without_selecting_shared_private_databases() {
    let f = Fixture::new();
    let base = "Library/Application Support/Google/Chrome/Profile 1";
    let ff = "Library/Application Support/Firefox/Profiles/primary";
    for path in [
        "Cookies",
        "Network/Cookies",
        "Login Data",
        "Bookmarks",
        "Local Storage/leveldb/001.ldb",
        "IndexedDB/chrome-extension_secret_0.indexeddb.leveldb/data",
        "Sessions/current",
    ] {
        f.write(&format!("{base}/{path}"), b"keep");
    }
    f.write(&format!("{base}/Cache/data"), b"cache");
    f.write(
        &format!("{base}/IndexedDB/https_demo.example_0.indexeddb.leveldb/data"),
        b"site",
    );
    f.write(&format!("{base}/History"), b"history");
    f.write(&format!("{ff}/places.sqlite"), b"bookmarks");
    f.write(
        &format!("{ff}/storage/default/https+++demo.test/a"),
        b"site",
    );
    let mut idx = f.scan(Tool::Browser);
    assert_eq!(idx.items.len(), 4);
    assert!(idx.items.iter().any(|i| i.title == "demo.example"));
    assert!(idx.items.iter().any(|i| i.title == "demo.test"));
    choose(&mut idx);
    assert_eq!(idx.selected.len(), 1);
    let history = idx.items.iter().find(|i| i.title == "History").unwrap().id;
    idx.change(
        &Query::default(),
        Change::One {
            id: history,
            on: true,
        },
    )
    .unwrap();
    f.write(&format!("{base}/History-wal"), b"transaction");
    let out = run(&mut idx, Operation::Trash, |p| assert_eq!(name(p), "Cache"));
    assert_eq!((out.completed, out.failed), (1, 1));
}

#[test]
fn page_and_selection_bind_to_current_revision_and_snapshot() {
    let f = Fixture::new();
    for n in 0..105 {
        f.write(&format!("Downloads/file-{n:03}.txt"), b"one");
    }
    let mut idx = f.scan(Tool::Downloads);
    let mut query = Query {
        offset: 100,
        ..Default::default()
    };
    assert_eq!(idx.page(&query).rows.len(), 5);
    query.text = "file-104".into();
    idx.change(&query, Change::Visible { on: true }).unwrap();
    query.text = "other".into();
    let p = idx.page(&query);
    assert_eq!((p.matches, p.outside, p.selected), (0, 1, 1));
    assert!(
        idx.run(
            &Worker::default(),
            0,
            Operation::Trash,
            &HashSet::new(),
            &HashSet::new(),
            |_, _, _| panic!("stale revision")
        )
        .is_err()
    );
    assert!(
        idx.change(&query, Change::One { id: 200, on: true })
            .is_err()
    );
    f.write("Downloads/file-104.txt", b"two");
    let out = run(&mut idx, Operation::Trash, |_| panic!("replaced file"));
    assert_eq!(out.failed, 1);
    assert!(idx.change(&query, Change::Clear).is_err());
}

#[test]
fn scanner_cancellation_and_wrong_operations_do_not_mutate() {
    let f = Fixture::new();
    let a = f.write("Downloads/item.zip", b"zip");
    let b = f.write("Downloads/other.zip", b"zip");
    let worker = Worker::default();
    worker.cancel();
    assert!(
        worker
            .scan_at(f.home.clone(), options(Tool::Downloads), HashSet::new())
            .is_err()
    );
    let mut idx = f.scan(Tool::Downloads);
    choose(&mut idx);
    let worker = Worker::default();
    assert!(
        idx.run(
            &worker,
            idx.revision,
            Operation::Transfer {
                destination: f.dir("bad")
            },
            &HashSet::new(),
            &HashSet::new(),
            |_, _, _| panic!()
        )
        .is_err()
    );
    let out = idx
        .run(
            &worker,
            idx.revision,
            Operation::Trash,
            &HashSet::new(),
            &HashSet::new(),
            |_, _, _| {
                worker.cancel();
                Ok(())
            },
        )
        .unwrap();
    assert!(out.stopped && out.completed == 1);
    assert!(a.exists() && b.exists());
}

#[test]
fn quiet_tools_skip_app_containers_but_keep_accessible_caches() {
    let f = Fixture::new();
    for (tool, cache, sandbox) in [
        (
            Tool::Developer,
            "Library/Caches/com.docker.docker",
            "Library/Containers/com.docker.docker/Data/log",
        ),
        (
            Tool::Browser,
            "Library/Caches/com.apple.Safari/WebKitCache",
            "Library/Containers/com.apple.Safari/Data/Library/Caches/com.apple.Safari/WebKitCache",
        ),
    ] {
        f.write(&format!("{cache}/item"), b"ordinary");
        f.write(&format!("{sandbox}/item"), b"container");
        let mut opt = options(tool);
        opt.quiet = true;
        let quiet = Worker::default()
            .scan_at(f.home.clone(), opt, HashSet::new())
            .unwrap();
        let paths_quiet = paths(&quiet);
        assert!(paths_quiet.contains(&f.home.join(cache)));
        assert!(!paths_quiet.contains(&f.home.join(sandbox)));
        assert!(paths(&f.scan(tool)).contains(&f.home.join(sandbox)));
    }
}
