use super::*;
use plist::{Dictionary, Value};
use std::fs;
use std::os::unix::fs::symlink;

struct World {
    _dir: tempfile::TempDir,
    root: PathBuf,
    home: PathBuf,
    service: Service,
}

impl World {
    fn new() -> Self {
        let dir = tempfile::Builder::new()
            .prefix("tidybay-tests-")
            .tempdir()
            .unwrap();
        let root = dir.path().canonicalize().unwrap();
        let home = root.join("Users/test");
        fs::create_dir_all(home.join(".Trash")).unwrap();
        let locations = Locations {
            home: home.clone(),
            system: root.clone(),
        };
        let service = Service {
            layout: Some(locations),
            ..Default::default()
        };
        Self {
            _dir: dir,
            root,
            home,
            service,
        }
    }

    fn software(&self, path: &str, id: &str) -> PathBuf {
        let path = self.root.join(path);
        let flat = path.extension().unwrap() == "wdgt";
        let contents = if flat {
            path.clone()
        } else {
            path.join("Contents")
        };
        fs::create_dir_all(&contents).unwrap();
        let mut dict = Dictionary::new();
        dict.insert(
            "CFBundleName".into(),
            Value::String(path.file_stem().unwrap().to_str().unwrap().to_owned()),
        );
        dict.insert("CFBundleIdentifier".into(), Value::String(id.into()));
        dict.insert(
            "CFBundleShortVersionString".into(),
            Value::String("1.2".into()),
        );
        let target = contents.join("Info.plist");
        if flat {
            Value::Dictionary(dict).to_file_xml(target).unwrap();
        } else {
            Value::Dictionary(dict).to_file_binary(target).unwrap();
        }
        path
    }
    fn app(&self) -> PathBuf {
        self.software("Applications/蓝湾.app", "org.tidy.Blue")
    }
    fn library(&self, path: &str) -> PathBuf {
        file(self.home.join("Library").join(path))
    }
    fn inspect(&self, paths: &[&Path]) -> (u64, Arc<Preview>) {
        let job = self.service.begin();
        let plan = self
            .service
            .inspect(
                job,
                paths.iter().map(PathBuf::from).collect(),
                &Policy::default(),
            )
            .unwrap();
        (job, plan)
    }
    fn trash(&self, from: &Path) -> Result<PathBuf, String> {
        let to = self.home.join(".Trash").join(from.file_name().unwrap());
        assert!(!to.exists());
        fs::rename(from, &to).unwrap();
        Ok(to)
    }
    fn veto(&self, job: u64, ids: Vec<usize>) {
        assert!(
            self.service
                .remove(job, ids, &Policy::default(), |_| panic!(
                    "callback must not be reached"
                ))
                .is_err()
        );
    }
}

fn file(path: PathBuf) -> PathBuf {
    fs::create_dir_all(path.parent().unwrap()).unwrap();
    fs::write(&path, b"original").unwrap();
    path
}
fn item<'a>(plan: &'a Preview, path: &Path) -> &'a Entry {
    plan.items
        .iter()
        .find(|i| i.path == path)
        .unwrap_or_else(|| panic!("missing {}", path.display()))
}

#[test]
fn inventory_reads_xml_and_binary_bundles_ignoring_nested_helpers_and_links() {
    let w = World::new();
    let app = w.app();
    let plugin = w.software(
        "Users/test/Library/PreferencePanes/Test.prefPane",
        "org.tidy.pref",
    );
    let widget = w.software("Library/Widgets/Clock.wdgt", "org.tidy.widget");
    let sub = w.software(
        "Users/test/Applications/Suite/Editor.app",
        "org.tidy.editor",
    );
    w.software(
        "Applications/蓝湾.app/Contents/Helpers/Agent.app",
        "org.tidy.agent",
    );
    symlink(app.clone(), w.root.join("Applications/Alias.app")).unwrap();
    let catalog = w.service.catalog().unwrap();
    assert_eq!(catalog.apps.len(), 4);
    for (path, kind, user) in [
        (app, Kind::App, false),
        (sub, Kind::App, true),
        (plugin, Kind::Plugin, true),
        (widget, Kind::Widget, false),
    ] {
        let app = catalog.apps.iter().find(|a| a.path == path).unwrap();
        assert_eq!(
            (app.kind, app.user, app.version.as_str()),
            (kind, user, "1.2")
        );
        assert_eq!(app.locked, None);
    }
}

#[test]
fn quiet_lookup_excludes_containers_and_keeps_regular_caches() {
    let w = World::new();
    let app = w.app();
    let cache = w.library("Caches/org.tidy.Blue");
    let container = w.library("Containers/org.tidy.Blue");
    let group = w.library("Group Containers/group.org.tidy.Blue");
    let scripts = w.library("Application Scripts/org.tidy.blue");
    let policy = Policy {
        quiet: true,
        ..Policy::default()
    };
    let result = w
        .service
        .inspect(w.service.begin(), vec![app.clone()], &policy)
        .unwrap();
    item(&result, &cache);
    assert!(
        !result
            .items
            .iter()
            .any(|e| [&container, &group, &scripts].contains(&&e.path))
    );
    let (_, normal) = w.inspect(&[&app]);
    for expected in [cache, container, group, scripts] {
        item(&normal, &expected);
    }
}

#[test]
fn precise_identifiers_are_distinct_from_possible_or_shared_matches() {
    let w = World::new();
    let app = w.app();
    let exact=[
        "Caches/org.tidy.Blue","Preferences/org.tidy.Blue.plist",
        "Preferences/ByHost/org.tidy.blue.98765432-ABCD-DCBA-FFFF-000000000001.plist",
        "Saved Application State/org.tidy.blue.savedState","Logs/org.tidy.Blue.log",
        "Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments/org.tidy.blue.sfl3"
    ].map(|p|w.library(p));
    let review = [
        "Caches/org.tidy.Blue.ShipIt",
        "Application Support/蓝湾",
        "Application Support/org.tidy.Blue",
        "HTTPStorages/org.tidy.blue.binarycookies",
        "Containers/org.tidy.Blue",
        "WebKit/org.tidy.Blue",
        "Group Containers/group.org.tidy.Blue",
        "Group Containers/ABCDE12345.org.tidy.Blue",
        "Application Scripts/org.tidy.blue",
        "Cookies/org.tidy.Blue.binarycookies",
        "LaunchAgents/org.tidy.Blue.job.plist",
        "Logs/DiagnosticReports/蓝湾-2025-02-13.ips",
    ]
    .map(|p| w.library(p));
    let system = file(w.root.join("Library/Preferences/org.tidy.Blue.plist"));
    for name in [
        "Caches/org.tidy.BluePlus",
        "Preferences/org.tidy.BlueOther.plist",
        "Containers/org.tidy.Blue.pro",
        "Preferences/ByHost/org.tidy.blue.other.plist",
        "Cookies/org.tidy.Blue.plist",
        "Caches/蓝湾企业版",
        "Caches/com.apple.safari",
        "Documents/org.tidy.blue",
    ] {
        w.library(name);
    }
    let (_, plan) = w.inspect(&[&app]);
    assert_eq!(plan.items.len(), 1 + exact.len() + review.len() + 1);
    assert!(item(&plan, &app).main);
    for path in exact {
        assert!(item(&plan, &path).suggested);
    }
    for path in review.iter().chain([&system]) {
        assert!(!item(&plan, path).suggested);
    }
}

#[test]
fn symlink_ancestors_and_links_to_unrelated_data_are_never_candidates() {
    let w = World::new();
    let app = w.app();
    let original = w.library("Outside/org.tidy.Blue");
    symlink(original.parent().unwrap(), w.home.join("Library/Caches")).unwrap();
    let logs = w.library("Logs/decoy");
    symlink(&original, logs.parent().unwrap().join("org.tidy.Blue")).unwrap();
    let (_, plan) = w.inspect(&[&app]);
    assert_eq!(plan.items.len(), 1);
    let alias = w.home.join("Alias.app");
    symlink(&app, &alias).unwrap();
    assert!(
        w.service
            .inspect(w.service.begin(), vec![alias], &Policy::default())
            .is_err()
    );
    assert!(original.exists());
}

#[test]
fn never_unlock_system_self_or_embedded_apps() {
    let w = World::new();
    for (path, id) in [
        ("System/Applications/System.app", "com.apple.launchpad"),
        ("Applications/OurApp.app", "local.mac.tidybay"),
        (
            "Applications/Demo.app/Contents/Tools/Inside.app",
            "org.tidy.inside",
        ),
        ("Applications/A.app", "local.mac.tidybay.trash-reminder"),
    ] {
        let target = w.software(path, id);
        let permissive = Policy {
            protect_running: false,
            protect_apple: false,
            ..Default::default()
        };
        let job = w.service.begin();
        let preview = w.service.inspect(job, vec![target], &permissive).unwrap();
        assert!(preview.items[0].disabled.is_some());
        w.veto(job, vec![0]);
    }
}

#[test]
fn policy_is_rechecked_when_a_process_launches_or_an_app_is_protected() {
    let w = World::new();
    let app = w.app();
    for policy in [
        Policy {
            running: HashSet::from(["org.tidy.blue".to_owned()]),
            ..Default::default()
        },
        Policy {
            running: HashSet::from([app.join("Contents/Helpers/Tray.app").display().to_string()]),
            ..Default::default()
        },
        Policy {
            protected: HashSet::from(["org.tidy.blue".to_owned()]),
            ..Default::default()
        },
    ] {
        let (job, _) = w.inspect(&[&app]);
        assert!(
            w.service
                .remove(job, vec![0], &policy, |_| panic!())
                .is_err()
        );
        let job = w.service.begin();
        let preview = w.service.inspect(job, vec![app.clone()], &policy).unwrap();
        assert!(preview.items[0].disabled.is_some() && !preview.items[0].suggested);
    }
}

#[test]
fn duplicate_ids_and_renamed_copies_preserve_data() {
    let w = World::new();
    let app = w.app();
    let data = w.library("Caches/org.tidy.Blue");
    let (job, _) = w.inspect(&[&app]);
    let other = w.software("Users/test/Applications/Old.app", "org.tidy.blue");
    w.veto(job, vec![0, 1]);
    let (_, plan) = w.inspect(&[&app]);
    assert_eq!(plan.items.len(), 1);
    assert!(!plan.warnings.is_empty());
    let (_, plan) = w.inspect(&[&app, &other]);
    assert!(!item(&plan, &data).suggested);
    assert_eq!(plan.items.iter().filter(|i| i.path == data).count(), 1);
    assert!(data.exists());
}

#[test]
fn matching_another_installed_id_or_name_cannot_capture_its_files() {
    let w = World::new();
    let app = w.app();
    w.software("Applications/Other/蓝湾.app", "org.tidy.Blue.Helper");
    w.library("Caches/org.tidy.Blue.Helper");
    w.library("Application Support/蓝湾");
    let (_, plan) = w.inspect(&[&app]);
    assert_eq!(plan.items.len(), 1);
}

#[test]
fn suspended_and_consumed_plans_reject_replay_or_unlisted_ids() {
    let w = World::new();
    let app = w.app();
    let (a, _) = w.inspect(&[&app]);
    let (b, _) = w.inspect(&[&app]);
    w.veto(a, vec![0]);
    w.service.dismiss(b);
    w.veto(b, vec![0]);
    for ids in [vec![], vec![99], vec![0, 0]] {
        let (job, _) = w.inspect(&[&app]);
        w.veto(job, ids);
        w.veto(job, vec![0]);
    }
    assert!(app.exists());
}

#[test]
fn all_children_are_checked_before_the_first_move() {
    let w = World::new();
    let app = w.app();
    let data = w.library("Caches/org.tidy.Blue/Folder/Nested/file");
    let (job, _) = w.inspect(&[&app]);
    fs::write(data, b"changed and longer").unwrap();
    w.veto(job, vec![0, 1]);
    let (job, _) = w.inspect(&[&app]);
    file(app.join("Contents/Resources/Additional"));
    w.veto(job, vec![0, 1]);
    assert!(app.exists());
}

#[test]
fn replacing_a_parent_directory_vetoes_all_moves() {
    let w = World::new();
    let app = w.app();
    let data = w.library("Caches/org.tidy.Blue");
    let (job, _) = w.inspect(&[&app]);
    let dir = data.parent().unwrap();
    fs::rename(dir, dir.with_file_name("previous")).unwrap();
    file(data.clone());
    w.veto(job, vec![0, 1]);
    assert!(data.exists() && app.exists());
}

#[test]
fn failure_to_trash_the_app_leaves_every_file_in_place() {
    let w = World::new();
    let app = w.app();
    let cache = w.library("Caches/org.tidy.Blue");
    let (job, _) = w.inspect(&[&app]);
    let r = w
        .service
        .remove(job, vec![1, 0], &Policy::default(), |p| {
            assert_eq!(p, app);
            Err("no access".into())
        })
        .unwrap();
    assert_eq!(r.errors.len(), 1);
    assert_eq!(r.undo_count, 0);
    assert!(app.exists() && cache.exists());
}

#[test]
fn leftovers_only_when_app_is_already_in_trash() {
    let w = World::new();
    let app = w.trash(&w.app()).unwrap();
    let cache = w.library("Caches/org.tidy.Blue");
    let (job, plan) = w.inspect(&[&app]);
    assert_eq!(plan.items.len(), 1);
    assert!(plan.apps[0].trashed && !plan.items[0].main);
    let r = w
        .service
        .remove(job, vec![0], &Policy::default(), |p| w.trash(p))
        .unwrap();
    assert_eq!(r.completed, std::slice::from_ref(&cache));
    assert!(app.exists() && !cache.exists());
    w.service.restore().unwrap();
    assert!(app.exists() && cache.exists());
}

#[test]
fn undo_uses_returned_names_and_never_overwrites_existing_files() {
    let w = World::new();
    let app = w.app();
    let cache = w.library("Caches/org.tidy.Blue");
    let keep = w.library("Application Support/org.tidy.Blue");
    let (job, plan) = w.inspect(&[&app]);
    let r = w
        .service
        .remove(
            job,
            vec![0, item(&plan, &cache).id],
            &Policy::default(),
            |p| {
                let relocated = w.home.join(".Trash").join(format!(
                    "renamed-{}",
                    p.file_name().unwrap().to_string_lossy()
                ));
                fs::rename(p, &relocated).unwrap();
                Ok(relocated)
            },
        )
        .unwrap();
    assert_eq!(r.undo_count, 2);
    assert!(keep.exists() && !app.exists() && !cache.exists());
    fs::write(&cache, b"new").unwrap();
    let r = w.service.restore().unwrap();
    assert_eq!((r.completed.len(), r.errors.len(), r.undo_count), (1, 1, 1));
    assert_eq!(fs::read(&cache).unwrap(), b"new");
    fs::remove_file(&cache).unwrap();
    assert_eq!(w.service.restore().unwrap().undo_count, 0);
    assert_eq!(fs::read(&cache).unwrap(), b"original");
    assert!(app.exists() && keep.exists() && w.service.restore().is_err());
}

#[test]
fn undo_accepts_system_metadata_updates_but_rejects_replacement() {
    use std::os::unix::fs::PermissionsExt;
    let w = World::new();
    let app = w.app();
    let cache = w.library("Caches/org.tidy.Blue");
    let (job, _) = w.inspect(&[&app]);
    let result = w
        .service
        .remove(job, vec![0, 1], &Policy::default(), |p| w.trash(p))
        .unwrap();
    fs::set_permissions(&result.trash_paths[0], fs::Permissions::from_mode(0o750)).unwrap();
    fs::rename(&result.trash_paths[1], w.home.join("saved")).unwrap();
    fs::write(&result.trash_paths[1], b"unrelated").unwrap();
    let restored = w.service.restore().unwrap();
    assert_eq!(restored.completed, [app]);
    assert_eq!(restored.errors.len(), 1);
    assert!(!cache.exists());
}

#[test]
fn no_undo_for_an_arbitrary_callback_destination() {
    let w = World::new();
    let app = w.app();
    let (job, _) = w.inspect(&[&app]);
    let result = w
        .service
        .remove(job, vec![0], &Policy::default(), |p| {
            let to = w.home.join("other");
            fs::rename(p, &to).unwrap();
            Ok(to)
        })
        .unwrap();
    assert_eq!(result.errors.len(), 1);
    assert_eq!(result.undo_count, 0);
    assert!(w.service.restore().is_err());
}

#[test]
fn embedded_components_use_their_own_ids_without_being_preselected() {
    let w = World::new();
    let app = w.app();
    w.software(
        "Applications/蓝湾.app/Contents/PlugIns/Share.appex",
        "org.tidy.ShareExtension",
    );
    w.software(
        "Applications/蓝湾.app/Contents/Library/LoginItems/Starter.app",
        "net.tidy.StartAtLogin",
    );
    let cache = w.library("Caches/net.tidy.StartAtLogin");
    let prefs = w.library("Preferences/org.tidy.ShareExtension.plist");
    let (_, plan) = w.inspect(&[&app]);
    for path in [cache, prefs] {
        assert_eq!(item(&plan, &path).reason, "应用内组件");
        assert!(!item(&plan, &path).suggested);
    }
}

#[test]
fn only_valid_declared_group_names_are_considered() {
    let mut entitlements = Dictionary::new();
    let groups = [
        "TEAM123456.notes.sync",
        "../../Documents",
        "*",
        "com.apple.system",
        "local.mac.tidybay",
    ];
    entitlements.insert(
        "com.apple.security.application-groups".to_string(),
        Value::Array(
            groups
                .iter()
                .map(|s| Value::String(s.to_string()))
                .collect(),
        ),
    );
    let mut bytes = Vec::new();
    Value::Dictionary(entitlements)
        .to_writer_xml(&mut bytes)
        .unwrap();
    assert_eq!(
        related::group_ids(&bytes),
        HashSet::from(["team123456.notes.sync".to_owned()])
    );
    assert!(related::group_ids(b"no entitlements").is_empty());
}

#[test]
fn resetting_data_only_is_allowed_for_a_single_copy() {
    let w = World::new();
    let app = w.app();
    let cache = w.library("Caches/org.tidy.Blue");
    let (job, preview) = w.inspect(&[&app]);
    w.service
        .remove(
            job,
            vec![item(&preview, &cache).id],
            &Policy::default(),
            |p| w.trash(p),
        )
        .unwrap();
    assert!(app.exists() && !cache.exists());
    w.service.restore().unwrap();
    let copy = w.software("Applications/Old.app", "org.tidy.Blue");
    let (job, preview) = w.inspect(&[&app, &copy]);
    w.veto(
        job,
        vec![item(&preview, &cache).id, item(&preview, &copy).id],
    );
    assert!(app.exists() && copy.exists() && cache.exists());
}

#[test]
fn unknown_bundle_identifiers_do_not_become_filesystem_paths() {
    let w = World::new();
    let app = w.software("Applications/Tool.app", "../../Documents");
    let unrelated = w.library("Caches/Tool");
    let (_, preview) = w.inspect(&[&app]);
    assert_eq!(preview.apps[0].identifier, "");
    assert!(!item(&preview, &unrelated).suggested);
    assert_eq!(preview.items.len(), 2);
}
