use super::duplicates::{excluded, folder_allowed, open_file};
use super::*;
use std::io::Read;

impl Scanner<'_> {
    pub(super) fn developer(&mut self) -> Result<(), String> {
        // Only cache and build locations. Never remove package managers, Docker
        // disk images, checked-out code, signing archives or simulator data.
        for (rel, source, category) in [
            (".npm/_cacache", "npm", "包管理器"),
            (".npm/_logs", "npm", "日志"),
            (".npm/_npx", "npx", "包管理器"),
            ("Library/Caches/Yarn", "Yarn", "包管理器"),
            ("Library/Caches/pnpm", "pnpm", "包管理器"),
            ("Library/pnpm/store", "pnpm", "包管理器"),
            (".bun/install/cache", "Bun", "包管理器"),
            ("Library/Caches/deno", "Deno", "包管理器"),
            ("Library/Caches/Homebrew/downloads", "Homebrew", "包管理器"),
            (".cargo/registry/cache", "Cargo", "包管理器"),
            (".cargo/registry/src", "Cargo", "包管理器"),
            ("Library/Caches/pip", "pip", "包管理器"),
            (".cache/pip", "pip", "包管理器"),
            (".cache/uv", "uv", "包管理器"),
            ("Library/Caches/uv", "uv", "包管理器"),
            ("Library/Caches/go-build", "Go", "编译缓存"),
            ("Library/Caches/CocoaPods", "CocoaPods", "包管理器"),
            ("Library/Caches/org.swift.swiftpm", "SwiftPM", "包管理器"),
            (".gradle/caches", "Gradle", "编译缓存"),
            ("Library/Caches/com.apple.dt.Xcode", "Xcode", "编译缓存"),
            ("Library/Logs/CoreSimulator", "Xcode", "日志"),
            ("Library/Caches/com.microsoft.VSCode", "VS Code", "编辑器"),
            (
                "Library/Application Support/Code/CachedData",
                "VS Code",
                "编辑器",
            ),
            (
                "Library/Application Support/Code/CachedExtensionVSIXs",
                "VS Code",
                "编辑器",
            ),
            ("Library/Application Support/Code/logs", "VS Code", "日志"),
            ("Library/Caches/com.docker.docker", "Docker", "应用缓存"),
            (
                "Library/Containers/com.docker.docker/Data/log",
                "Docker",
                "日志",
            ),
        ] {
            if self.options.quiet && rel.starts_with("Library/Containers/") {
                continue;
            }
            let path = self.home.join(rel);
            self.tick(&path)?;
            let mut label = Label::new(category, source, "下次使用时可能重新下载或编译");
            label = match source {
                "Xcode" => label.app("com.apple.dt.Xcode"),
                "VS Code" => label.app("com.microsoft.VSCode"),
                "Docker" => label.app("com.docker.docker"),
                _ => label,
            };
            if matches!(
                rel,
                ".cargo/registry/src" | "Library/pnpm/store" | ".gradle/caches"
            ) {
                label = label.manual();
            }
            self.offer(&path, label);
        }
        let derived = self.home.join("Library/Developer/Xcode/DerivedData");
        for dir in self.list(&derived) {
            if dir.is_dir() && !name(&dir).starts_with('.') {
                self.tick(&dir)?;
                self.offer(
                    &dir,
                    Label::new(
                        "构建产物",
                        "Xcode",
                        "DerivedData · 下次打开项目时会重建索引",
                    )
                    .app("com.apple.dt.Xcode"),
                );
            }
        }
        for dir in self.list(&self.home.join("Library/Developer/Xcode/iOS DeviceSupport")) {
            if dir.is_dir() && !name(&dir).starts_with('.') {
                self.offer(
                    &dir,
                    Label::new(
                        "设备支持",
                        "Xcode",
                        "用于真机调试，确认不再需要该版本后再选",
                    )
                    .app("com.apple.dt.Xcode")
                    .manual(),
                );
            }
        }
        for product in self.list(&self.home.join("Library/Caches/JetBrains")) {
            if product.is_dir() && !name(&product).starts_with('.') {
                // LocalHistory can contain the only copy of an uncommitted edit.
                for rel in ["caches", "index", "jcef_cache", "compiler", "tmp", "log"] {
                    self.offer(
                        &product.join(rel),
                        Label::new("编辑器", "JetBrains", "请先关闭对应 IDE，保留本地历史记录")
                            .app("com.jetbrains"),
                    );
                }
            }
        }
        // Maven repositories can also contain local, unpublished artifacts.
        let maven = self.home.join(".m2/repository");
        if maven.is_dir() {
            self.offer(
                &maven,
                Label::new("包管理器", "Maven", "本地仓库可能包含未发布的构件")
                    .locked("可能含本地构件，仅供查看"),
            );
        }
        let mut seen = HashSet::new();
        for root in self.options.roots.clone() {
            if !folder_allowed(&root) || root == self.home || root.parent() == Some(Path::new("/"))
            {
                self.result.issue(&root, "请选择具体的项目目录或工作区");
                continue;
            }
            let Ok(meta) = fs::symlink_metadata(&root) else {
                continue;
            };
            let mut stack = vec![root];
            while let Some(dir) = stack.pop() {
                self.worker.check()?;
                let Ok(m) = fs::symlink_metadata(&dir) else {
                    continue;
                };
                if m.dev() != meta.dev()
                    || !m.is_dir()
                    || placeholder(&m)
                    || !seen.insert((m.dev(), m.ino()))
                {
                    continue;
                }
                if seen.len() % 64 == 1 {
                    self.tick(&dir)?
                }
                let entries = match self.reader.read(&dir, &self.worker.control) {
                    Ok(entries) => entries,
                    Err(e) => {
                        self.result.issue(&dir, e);
                        continue;
                    }
                };
                let marker = |n: &str| {
                    entries.iter().any(|e| {
                        e.name == n
                            && e.attributes
                                .as_ref()
                                .is_ok_and(|a| a.stamp.kind == Kind::File)
                    })
                };
                let js = marker("package.json") || marker("pnpm-workspace.yaml");
                let rust = marker("Cargo.toml");
                let jvm = marker("build.gradle") || marker("build.gradle.kts");
                let mvn = marker("pom.xml");
                for e in entries {
                    self.worker.check()?;
                    let Some(leaf) = e.name.to_str() else {
                        continue;
                    };
                    let Ok(attr) = e.attributes else { continue };
                    if attr.stamp.kind != Kind::Directory || attr.stamp.device != meta.dev() {
                        continue;
                    }
                    let sub = dir.join(leaf);
                    let info = match leaf {
                        "node_modules" if js => Some(("项目依赖", "可通过包管理器重新安装")),
                        ".next" | ".nuxt" | ".turbo" | ".parcel-cache" | ".vite"
                        | ".svelte-kit"
                            if js =>
                        {
                            Some(("构建产物", "前端编译与开发服务器缓存"))
                        }
                        "target"
                            if rust
                                && (sub.join(".rustc_info.json").is_file()
                                    || sub.join("debug/.cargo-lock").is_file()
                                    || sub.join("release/.cargo-lock").is_file()) =>
                        {
                            Some(("构建产物", "Cargo 构建目录，包含编译后的程序"))
                        }
                        "target" if mvn && sub.join("maven-status").is_dir() => {
                            Some(("构建产物", "Maven 编译结果"))
                        }
                        ".gradle" if jvm => Some(("编译缓存", "Gradle 项目缓存")),
                        "build"
                            if jvm
                                && (sub.join("intermediates").is_dir()
                                    || sub.join("classes").is_dir()) =>
                        {
                            Some(("构建产物", "Gradle 编译结果"))
                        }
                        "__pycache__" if sub.join(".git").symlink_metadata().is_err() => {
                            Some(("编译缓存", "Python 字节码缓存"))
                        }
                        _ => None,
                    };
                    if let Some((category, reason)) = info {
                        self.tick(&sub)?;
                        if sub.join(".git").exists()
                            || std::env::current_exe().is_ok_and(|exe| exe.starts_with(&sub))
                        {
                            self.result
                                .issue(&sub, "含项目仓库或正在运行的工具，已保护");
                            continue;
                        }
                        let mut label = Label::new(category, name(&dir), reason);
                        if matches!(leaf, "node_modules" | "target" | "build") {
                            label = label.manual()
                        }
                        if let Some(mut item) = self.make(&sub, label) {
                            item.title = format!("{} / {leaf}", name(&dir));
                            self.result.insert(item);
                        }
                    } else if !leaf.starts_with('.')
                        && !excluded(&sub)
                        && !matches!(
                            leaf,
                            "node_modules"
                                | "target"
                                | "Pods"
                                | "vendor"
                                | "venv"
                                | "DerivedData"
                                | "dist"
                        )
                    {
                        stack.push(sub);
                    }
                }
            }
        }
        Ok(())
    }

    pub(super) fn ai(&mut self) -> Result<(), String> {
        for (source, id, rel) in [
            ("Claude", "com.anthropic.claudefordesktop", "Claude"),
            (
                "Claude Code",
                "com.anthropic.claudefordesktop",
                "Claude Code",
            ),
            ("Codex", "com.openai.codex", "Codex"),
            ("ChatGPT", "com.openai.chat", "com.openai.chat"),
            ("Cursor", "com.todesktop.230313mzl4w4u92", "Cursor"),
            ("Gemini", "com.google.Gemini", "Gemini"),
            ("Windsurf", "com.exafunction.windsurf", "Windsurf"),
            ("LM Studio", "com.lmstudio.lmstudio", "LM Studio"),
            ("Ollama", "com.electron.ollama", "Ollama"),
        ] {
            self.tick(&self.home.join("Library/Caches").join(rel))?;
            for dir in [rel, id] {
                for (base, category) in [("Library/Caches", "应用缓存"), ("Library/Logs", "日志")]
                {
                    self.offer(
                        &self.home.join(base).join(dir),
                        Label::new(category, source, "保留配置和对话目录").app(id),
                    );
                }
            }
            for leaf in [
                "Cache",
                "Code Cache",
                "GPUCache",
                "CachedData",
                "ShaderCache",
                "DawnCache",
                "CachedExtensionVSIXs",
                "logs",
            ] {
                let path = self
                    .home
                    .join("Library/Application Support")
                    .join(rel)
                    .join(leaf);
                self.offer(
                    &path,
                    Label::new(
                        if leaf == "logs" {
                            "日志"
                        } else {
                            "应用缓存"
                        },
                        source,
                        "仅清理指定的临时数据目录",
                    )
                    .app(id),
                );
            }
        }
        for (rel, source, category, id) in [
            (".codex/log", "Codex", "日志", "com.openai.codex"),
            (".codex/logs", "Codex", "日志", "com.openai.codex"),
            (".codex/cache", "Codex", "工具缓存", "com.openai.codex"),
            (
                ".claude/debug",
                "Claude Code",
                "日志",
                "com.anthropic.claudefordesktop",
            ),
            (
                ".claude/cache",
                "Claude Code",
                "工具缓存",
                "com.anthropic.claudefordesktop",
            ),
            (
                ".cache/claude-cli-nodejs",
                "Claude Code",
                "工具缓存",
                "com.anthropic.claudefordesktop",
            ),
            (
                ".cursor/logs",
                "Cursor",
                "日志",
                "com.todesktop.230313mzl4w4u92",
            ),
            (".gemini/cache", "Gemini", "工具缓存", "com.google.Gemini"),
            (".ollama/logs", "Ollama", "日志", "com.electron.ollama"),
            (
                ".lmstudio/logs",
                "LM Studio",
                "日志",
                "com.lmstudio.lmstudio",
            ),
        ] {
            self.offer(
                &self.home.join(rel),
                Label::new(
                    category,
                    source,
                    "请先关闭相关命令行工具，保留会话、配置和 Skills",
                )
                .app(id),
            );
        }
        for folder in [".lmstudio/models", ".cache/lm-studio/models"] {
            let root = self.home.join(folder);
            self.tick(&root)?;
            let mut stack = vec![(root, 0)];
            while let Some((path, depth)) = stack.pop() {
                for child in self.list(&path) {
                    self.worker.check()?;
                    if name(&child).starts_with('.') {
                        continue;
                    }
                    if child.is_dir() && depth < 5 {
                        stack.push((child, depth + 1));
                        continue;
                    }
                    if child.is_file() && name(&child).to_ascii_lowercase().ends_with(".gguf") {
                        self.offer(
                            &child,
                            Label::new("本地模型", "LM Studio", "模型权重，需要时必须重新下载")
                                .app("com.lmstudio.lmstudio")
                                .manual(),
                        );
                    }
                }
            }
        }
        self.ollama()
    }

    fn ollama(&mut self) -> Result<(), String> {
        let root = self.home.join(".ollama/models");
        let manifests = root.join("manifests");
        if !manifests.is_dir() {
            return Ok(());
        }
        self.tick(&manifests)?;
        let guard = match Snapshot::read(&manifests, self.worker) {
            Ok(s) => s,
            Err(e) => {
                self.result.issue(&manifests, e);
                return Ok(());
            }
        };
        let Some(tree) = guard.tree.as_ref() else {
            return Ok(());
        };
        let mut refs = HashMap::<String, usize>::new();
        let mut models = Vec::new();
        // The whole manifest set must be readable before any blob is eligible.
        for (n, node) in tree.nodes.iter().enumerate().skip(1) {
            self.worker.check()?;
            if node.is_dir() {
                continue;
            }
            let Some(path) = tree.path(n as u32) else {
                return Ok(());
            };
            let Some(item) = self.make(
                &path,
                Label::new(
                    "本地模型",
                    "Ollama",
                    "仅移走此版本的清单和独占数据，保留共享层",
                )
                .app("com.electron.ollama")
                .manual(),
            ) else {
                self.result.issue(&path, "无法核对模型引用，已保护模型库");
                return Ok(());
            };
            let Some(digests) = model_digests(&item.snapshot) else {
                self.result.issue(&path, "不支持的模型清单，已保护模型库");
                return Ok(());
            };
            for digest in &digests {
                *refs.entry(digest.clone()).or_default() += 1
            }
            models.push((item, digests));
        }
        for (mut item, digests) in models {
            let model = item.path.parent().map(name).unwrap_or_default();
            item.title = format!("{model}:{}", name(&item.path));
            for digest in digests {
                if refs[&digest] != 1 {
                    continue;
                }
                let blob = root.join("blobs").join(format!("sha256-{digest}"));
                match Snapshot::read(&blob, self.worker) {
                    Ok(s) if s.tree.is_none() => {
                        item.bytes = item.bytes.saturating_add(s.bytes);
                        item.count += 1;
                        item.linked.push(s);
                    }
                    _ => {
                        item.disabled = Some("模型数据不完整，请在 Ollama 中管理".into());
                        break;
                    }
                }
            }
            self.result.insert(item);
        }
        self.result.ollama = Some(guard);
        Ok(())
    }
}

fn model_digests(snapshot: &Snapshot) -> Option<HashSet<String>> {
    if snapshot.identity.length > 1024 * 1024 {
        return None;
    }
    let mut bytes = Vec::new();
    open_file(snapshot)
        .ok()?
        .take(1024 * 1024)
        .read_to_end(&mut bytes)
        .ok()?;
    let json: serde_json::Value = serde_json::from_slice(&bytes).ok()?;
    if json["schemaVersion"].as_u64() != Some(2) {
        return None;
    }
    let layers = json["layers"].as_array()?;
    let mut result = HashSet::new();
    for descriptor in layers.iter().chain([&json["config"]]) {
        let digest = descriptor["digest"].as_str()?.strip_prefix("sha256:")?;
        if digest.len() != 64 || !digest.chars().all(|c| c.is_ascii_hexdigit()) {
            return None;
        }
        result.insert(digest.to_ascii_lowercase());
    }
    Some(result)
}
