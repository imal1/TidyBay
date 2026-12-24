//! Browser maintenance enumerates cache locations and per-origin directories.
//! Never open browser databases or export their contents. Mixed databases (such
//! as Firefox places.sqlite), cookies and credentials stay with the browser.
use super::*;

const CHROMIUM: &[(&str, &str, &str)] = &[
    ("Google/Chrome", "Chrome", "com.google.Chrome"),
    (
        "Google/Chrome Canary",
        "Chrome Canary",
        "com.google.Chrome.canary",
    ),
    ("Microsoft Edge", "Edge", "com.microsoft.edgemac"),
    ("BraveSoftware/Brave-Browser", "Brave", "com.brave.Browser"),
    ("Chromium", "Chromium", "org.chromium.Chromium"),
    ("Vivaldi", "Vivaldi", "com.vivaldi.Vivaldi"),
    ("Arc/User Data", "Arc", "company.thebrowser.Browser"),
    (
        "com.operasoftware.Opera",
        "Opera",
        "com.operasoftware.Opera",
    ),
];

pub(super) fn has_sidecars(path: &Path) -> bool {
    ["-wal", "-shm", "-journal"].iter().any(|ext| {
        fs::symlink_metadata(path.with_file_name(format!("{}{ext}", name(path)))).is_ok()
    })
}

fn site(folder: &Path) -> Option<String> {
    let raw = name(folder);
    let origin = raw
        .strip_prefix("https_")
        .or_else(|| raw.strip_prefix("http_"))
        .map(|name| name.split('_').next().unwrap_or_default())
        .or_else(|| {
            raw.strip_prefix("https+++")
                .or_else(|| raw.strip_prefix("http+++"))
                .map(|s| s.split(['+', '^']).next().unwrap_or_default())
        })?;
    if origin.is_empty()
        || origin.len() > 255
        || !origin
            .chars()
            .all(|c| c.is_alphanumeric() || c == '.' || c == '-')
    {
        return None;
    }
    Some(origin.to_owned())
}

impl Scanner<'_> {
    fn web_cache(&mut self, dir: &Path, source: &str, app: &str) {
        self.offer(
            dir,
            Label::new("浏览缓存", source, "网页资源缓存，之后可能重新下载").app(app),
        );
    }

    fn origins(&mut self, dir: &Path, source: &str, app: &str) -> Result<(), String> {
        for folder in self.list(dir) {
            self.worker.check()?;
            if !folder.is_dir() {
                continue;
            }
            let Some(domain) = site(&folder) else {
                continue;
            };
            let label = Label::new(
                "网站存储",
                source,
                "网站的离线数据，可能包含草稿和未同步内容",
            )
            .app(app)
            .manual();
            if let Some(mut item) = self.make(&folder, label) {
                item.title = domain;
                self.result.insert(item);
            }
        }
        Ok(())
    }

    pub(super) fn browser(&mut self) -> Result<(), String> {
        let library = self.home.join("Library");
        let support = library.join("Application Support");
        let caches = library.join("Caches");
        for &(rel, browser, id) in CHROMIUM {
            let base = support.join(rel);
            self.tick(&base)?;
            // Discover profiles from both locations; a cache can exist when
            // the corresponding Application Support folder has been removed.
            let mut profiles = HashSet::new();
            for root in [&base, &caches.join(rel)] {
                for path in self.list(root) {
                    let key = name(&path);
                    if path.is_dir()
                        && (key == "Default"
                            || key == "Guest Profile"
                            || key.starts_with("Profile "))
                    {
                        profiles.insert(key.to_owned());
                    }
                }
            }
            if browser == "Opera" {
                profiles.insert(String::new());
            }
            for profile in profiles {
                self.worker.check()?;
                let source = if profile.is_empty() {
                    browser.to_owned()
                } else {
                    format!("{browser} · {profile}")
                };
                let data = base.join(&profile);
                for root in [&data, &caches.join(rel).join(&profile)] {
                    for leaf in [
                        "Cache",
                        "Code Cache",
                        "GPUCache",
                        "Media Cache",
                        "Network/Cache",
                        "DawnCache",
                        "DawnWebGPUCache",
                    ] {
                        self.web_cache(&root.join(leaf), &source, id);
                    }
                }
                for leaf in ["IndexedDB", "databases"] {
                    self.origins(&data.join(leaf), &source, id)?;
                }
                let history = data.join("History");
                if fs::symlink_metadata(&history).is_ok_and(|m| m.is_file()) {
                    let mut label = Label::new(
                        "浏览历史",
                        &source,
                        "整个配置的本地历史和下载记录，保留下载的文件",
                    )
                    .app(id)
                    .manual();
                    if has_sidecars(&history) {
                        label = label.locked("数据库存在事务文件，请使用浏览器内置清理");
                    }
                    self.offer(&history, label);
                }
            }
        }
        for (rel, browser, id) in [
            ("Firefox/Profiles", "Firefox", "org.mozilla.firefox"),
            ("Waterfox/Profiles", "Waterfox", "net.waterfox.waterfox"),
        ] {
            for root in [support.join(rel), caches.join(rel)] {
                self.tick(&root)?;
                for profile in self.list(&root) {
                    if !profile.is_dir() || name(&profile).starts_with('.') {
                        continue;
                    }
                    let source = format!("{browser} · {}", name(&profile));
                    for leaf in ["cache2", "startupCache", "shader-cache"] {
                        self.web_cache(&profile.join(leaf), &source, id);
                    }
                    self.origins(&profile.join("storage/default"), &source, id)?;
                }
            }
        }
        for (browser, id) in [
            ("Safari", "com.apple.Safari"),
            ("Safari 技术预览版", "com.apple.SafariTechnologyPreview"),
        ] {
            let sandbox = library.join("Containers").join(id).join("Data/Library");
            self.tick(&sandbox)?;
            for root in [&library, &sandbox] {
                if self.options.quiet && root == &sandbox {
                    continue;
                }
                for leaf in ["WebKitCache", "fsCachedData"] {
                    self.web_cache(&root.join("Caches").join(id).join(leaf), browser, id);
                }
                for leaf in ["WebsiteData/IndexedDB", "WebsiteData/LocalStorage"] {
                    self.origins(&root.join("WebKit").join(id).join(leaf), browser, id)?;
                }
                self.web_cache(
                    &root.join("Caches").join(id).join("WebKit/NetworkCache"),
                    browser,
                    id,
                );
            }
        }
        Ok(())
    }
}
