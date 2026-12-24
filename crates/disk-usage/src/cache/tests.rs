use super::*;
use std::os::unix::fs::symlink;
use std::time::Duration;

struct Fixture {
    _temp: tempfile::TempDir,
    layout: Layout,
}
impl Fixture {
    fn new() -> Self {
        let temp = tempfile::tempdir().unwrap();
        let root = temp.path().canonicalize().unwrap();
        let layout = Layout {
            library: root.join("Home/Library"),
            system: root.join("Library"),
        };
        Self {
            _temp: temp,
            layout,
        }
    }
    fn file(&self, relative: &str) -> PathBuf {
        let path = self.layout.library.join(relative);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(&path, vec![91; 6000]).unwrap();
        path
    }
    fn scan(&self, filter: &Filter) -> Report {
        let apps = vec![
            App {
                name: "Blue".into(),
                identifier: "org.Blue".into(),
                path: "/Applications/Blue.app".into(),
            },
            App {
                name: "Chrome".into(),
                identifier: "com.google.Chrome".into(),
                path: "/Applications/Google Chrome.app".into(),
            },
        ];
        Worker::default()
            .scan_at(&self.layout, filter, apps)
            .unwrap()
    }
}
fn options() -> Filter {
    Filter {
        user: true,
        system: true,
        browsers: true,
        containers: true,
        recognized_only: false,
        days: 0,
    }
}
fn all(report: &Report) -> Vec<Choice> {
    report
        .groups
        .iter()
        .map(|g| Choice {
            group: g.id,
            all: true,
            exceptions: HashSet::new(),
        })
        .collect()
}
fn paths(report: &Report) -> HashSet<PathBuf> {
    report
        .groups
        .iter()
        .flat_map(|g| report.page(g.id, 0).unwrap().into_iter().map(|d| d.path))
        .collect()
}

#[test]
fn user_browser_container_and_system_are_separate_scopes() {
    let f = Fixture::new();
    let active = f.file("Caches/org.Blue/cache.dat");
    let other = f.file("Caches/Unknown/working");
    let single = f.file("Caches/sample.bin");
    let browser = f.file("Caches/Google/Chrome/Default/Cache/Cache_Data/data_0");
    let container = f.file("Containers/org.Blue/Data/Library/Caches/rendered");
    let group = f.file("Group Containers/team.Shared/Library/Caches/file");
    let system = f.layout.system.join("Caches/system/data");
    fs::create_dir_all(system.parent().unwrap()).unwrap();
    fs::write(&system, b"safe").unwrap();
    let report = f.scan(&options());
    assert_eq!(
        paths(&report),
        HashSet::from([
            active.clone(),
            other,
            single,
            browser.clone(),
            container.clone(),
            group,
            system
        ])
    );
    let recognized = f.scan(&Filter {
        recognized_only: true,
        ..options()
    });
    assert_eq!(
        paths(&recognized),
        HashSet::from([active, container, browser.clone()])
    );
    let only_browser = f.scan(&Filter {
        user: false,
        system: false,
        containers: false,
        ..options()
    });
    assert_eq!(paths(&only_browser), HashSet::from([browser]));
}

#[test]
fn browser_profiles_do_not_sweep_sessions_credentials_or_documents() {
    let f = Fixture::new();
    let a = f.file("Application Support/Google/Chrome/Profile 1/Code Cache/js/script");
    let b = f.file("Application Support/Firefox/Profiles/123.default/cache2/entries/123");
    let c = f.file("Application Support/Blue/GPUCache/cache");
    for path in [
        "Application Support/Google/Chrome/Profile 1/History",
        "Application Support/Google/Chrome/Default/Login Data",
        "Application Support/Google/Chrome/Default/Cookies",
        "Application Support/Blue/Documents/Cache/data",
        "Application Support/Unknown/Cache/Important",
        "Application Support/Firefox/Profiles/123.default/places.sqlite",
        "Caches/Google/Chrome/Default/Local Storage/item",
        "Caches/Google/Chrome/Default/Cookies-journal",
        "Caches/org.Blue/Session Storage/state",
        "Caches/org.Blue/Bookmarks",
        "Caches/Other/Installer.app/Contents/Info.plist",
        "Caches/Other/data.bundle/resource",
        "Containers/org.Blue/Data/Documents/user.txt",
        "Caches/.DS_Store",
    ] {
        f.file(path);
    }
    let report = f.scan(&options());
    assert_eq!(paths(&report), HashSet::from([a, b, c]));
    assert!(report.ignored > 0);
}

#[test]
fn age_limit_uses_each_file_not_the_folder_modification_time() {
    let f = Fixture::new();
    let old = f.file("Caches/org.Blue/old");
    let then = SystemTime::now() - Duration::from_secs(45 * 86400);
    fs::File::open(&old).unwrap().set_modified(then).unwrap();
    f.file("Caches/org.Blue/new");
    assert_eq!(
        paths(&f.scan(&Filter {
            days: 30,
            ..options()
        })),
        HashSet::from([old])
    );
    assert_eq!(
        f.scan(&Filter {
            days: 90,
            ..options()
        })
        .count,
        0
    );
    assert_eq!(f.scan(&options()).count, 2);
}

#[test]
fn links_hard_links_and_redirected_cache_roots_are_skipped() {
    let f = Fixture::new();
    let outside = f.file("Documents/private");
    let inside = f.file("Caches/Blue/regular");
    let dir = inside.parent().unwrap();
    symlink(&outside, dir.join("link")).unwrap();
    symlink(dir, dir.join("loop")).unwrap();
    fs::hard_link(&outside, dir.join("hard")).unwrap();
    symlink(
        outside.parent().unwrap(),
        dir.parent().unwrap().join("Redirect"),
    )
    .unwrap();
    let report = f.scan(&options());
    assert_eq!(paths(&report), HashSet::from([inside]));
    assert!(outside.exists());
}

#[test]
fn changes_after_scan_are_not_moved_and_new_files_are_not_added() {
    let f = Fixture::new();
    let old = f.file("Caches/Blue/old");
    let resized = f.file("Caches/Blue/resize");
    let file = f.file("Caches/Blue/same");
    let report = f.scan(&options());
    let added = f.file("Caches/Blue/new");
    fs::rename(&old, f.layout.library.join("previous")).unwrap();
    symlink(&added, &old).unwrap();
    fs::write(&resized, b"changed").unwrap();
    let mut moved = vec![];
    let result = report
        .clean(
            &Worker::default(),
            &all(&report),
            &HashSet::new(),
            |p, _| {
                moved.push(p.to_owned());
                Ok(())
            },
        )
        .unwrap();
    assert_eq!(moved, [file]);
    assert_eq!((result.moved, result.skipped, result.failed), (1, 2, 0));
    assert!(added.exists());
}

#[test]
fn substituted_parent_and_newly_launched_apps_block_cleanup() {
    let f = Fixture::new();
    let file = f.file("Caches/org.Blue/one");
    let report = f.scan(&options());
    let running = HashSet::from(["org.blue".to_string()]);
    let result = report
        .clean(&Worker::default(), &all(&report), &running, |_, _| panic!())
        .unwrap();
    assert_eq!(result.skipped, 1);
    let dir = file.parent().unwrap();
    let old = dir.with_file_name("was");
    fs::rename(dir, &old).unwrap();
    fs::create_dir(dir).unwrap();
    fs::rename(old.join("one"), &file).unwrap();
    let result = report
        .clean(
            &Worker::default(),
            &all(&report),
            &HashSet::new(),
            |_, _| panic!(),
        )
        .unwrap();
    assert_eq!(result.skipped, 1);
    assert!(file.exists());
}

#[test]
fn pages_and_partial_selections_only_accept_bound_ids() {
    let f = Fixture::new();
    for i in 0..105 {
        f.file(&format!("Caches/org.Blue/{i}"));
    }
    let report = f.scan(&options());
    assert_eq!(report.page(0, 0).unwrap().len(), 100);
    assert_eq!(report.page(0, 100).unwrap().len(), 5);
    assert!(report.page(2, 0).is_err());
    let target = report.page(0, 100).unwrap()[0].path.clone();
    let mut choices = vec![Choice {
        group: 0,
        all: false,
        exceptions: HashSet::from([100]),
    }];
    let result = report
        .clean(&Worker::default(), &choices, &HashSet::new(), |p, _| {
            assert_eq!(p, target);
            Ok(())
        })
        .unwrap();
    assert_eq!(result.moved, 1);
    choices[0].all = true;
    let result = report
        .clean(&Worker::default(), &choices, &HashSet::new(), |p, _| {
            assert_ne!(p, target);
            Ok(())
        })
        .unwrap();
    assert_eq!(result.moved, 104);
    choices[0].exceptions.insert(400);
    assert!(
        report
            .clean(
                &Worker::default(),
                &choices,
                &HashSet::new(),
                |_, _| panic!()
            )
            .is_err()
    );
}

#[test]
fn stop_and_trash_errors_never_fall_back_to_unlink() {
    let f = Fixture::new();
    let first = f.file("Caches/Test/one");
    let second = f.file("Caches/Test/two");
    let worker = Worker::default();
    worker.cancel();
    let partial = worker.scan_at(&f.layout, &options(), vec![]).unwrap();
    assert!(partial.stopped);
    let report = f.scan(&options());
    let worker = Worker::default();
    let result = report
        .clean(&worker, &all(&report), &HashSet::new(), |_, _| {
            worker.cancel();
            Err("no permission".into())
        })
        .unwrap();
    assert!(result.stopped);
    assert_eq!(result.failed, 1);
    assert_eq!(result.moved, 0);
    assert!(first.exists() && second.exists());
}
