# TidyBay 开发指南

[返回首页](../README.md)　·　[使用手册](guide.md)

[本地构建](#本地构建)　·　[界面与源码](#界面与源码)　·　[应用图标](#应用图标)　·　[发布稳定版](#发布稳定版)

## 本地构建

需要 macOS 14 或更高版本、带 macOS SDK 的 Xcode 工具链和 Rust stable。首次构建会下载并核验固定版本的 [Sparkle](https://sparkle-project.org/)，也可用 `SPARKLE_ARCHIVE` 指定本地同版本压缩包。构建当前机器架构的原生应用，不需要 Node 或前端开发服务器。

```sh
git clone https://github.com/imal1/TidyBay.git
cd TidyBay
make run
```

- `make build` 生成 `dist/TidyBay.app`，并做本机临时签名。分发前需另行做开发者签名与公证。
- `make check` 检查 Rust 格式、Clippy、Swift 类型和项目代码占比。
- `make test` 运行 Rust 测试与 Swift 跨语言集成测试。测试只操作专用临时文件。真实提权、云端账号和系统快照变更不在自动测试里。
- `make test-trash` 会在当前用户的主目录和缓存中创建带随机标识的临时插件和测试数据，用系统废纸篓验证移动、延迟撤销和内容一致性。
- `make cloud` 从 rclone 官方站点下载匹配当前架构的工具，核对发布校验和后放到项目的 `target/cloud/` 并重新构建。也可直接使用已安装的 rclone。
- `./scripts/build.sh run --scan "$HOME/Downloads"` 直接打开指定目录。首次访问受保护文件夹或外接卷时，macOS 可能要求授权。
- `./scripts/build.sh run --tool developer` 直接进入开发者清理。其他页面可把 `developer` 换成 `ai`、`duplicates`、`messenger`、`leftovers`、`downloads`、`browser`、`startup` 或 `permissions`。

根目录的 `app-name` 统一指定应用包、进程和菜单名称。[`macos/Info.plist`](../macos/Info.plist) 中的本地应用标识为 `local.mac.tidybay`。从旧预览版切换到 TidyBay 后，系统权限和收藏设置可能需要重新配置。

## 界面与源码

- [`macos/Platform/App.swift`](../macos/Platform/App.swift) 是主窗口、侧栏和菜单，`Workspace.swift` 管理任务与收藏。
- [`macos/Disk/Home.swift`](../macos/Disk/Home.swift) 是磁盘首页。结果页在 `ScanScreen.swift`，旭日图及配色在 `Rings.swift`，列表在 `ItemList.swift`，清理面板在 `Collector.swift`。
- [`macos/Disk/ScanModel.swift`](../macos/Disk/ScanModel.swift) 负责扫描状态、导航和界面事件。`Bridge.swift` 与 [`macos/Bridge.h`](../macos/Bridge.h) 对接 Rust 静态库。
- [`macos/Uninstall`](../macos/Uninstall) 包含卸载界面、状态、系统废纸篓接口及监测逻辑，[`macos/TrashReminder`](../macos/TrashReminder) 是可选的登录项。软件包清单、关联文件识别、复核和撤销逻辑位于 [`crates/uninstaller`](../crates/uninstaller)。
- [`macos/Maintenance/CacheView.swift`](../macos/Maintenance/CacheView.swift) 和 `VisibilityView.swift` 是两个专项工具的界面。缓存索引及显隐标记处理分别在 [`crates/disk-usage/src/cache.rs`](../crates/disk-usage/src/cache.rs) 与 `visibility.rs`，桥接入口为 [`crates/bridge/src/maintenance.rs`](../crates/bridge/src/maintenance.rs)。
- [`macos/Tools/ToolView.swift`](../macos/Tools/ToolView.swift) 与 `ToolSheets.swift` 是七个清理工具的页面和确认框。`InventoryView.swift` 展示启动项与权限。Rust 扫描与操作位于 [`crates/disk-usage/src/special`](../crates/disk-usage/src/special)，系统清单位于 [`crates/uninstaller/src/management.rs`](../crates/uninstaller/src/management.rs)，桥接入口为 [`crates/bridge/src/tools.rs`](../crates/bridge/src/tools.rs)。
- [`crates/bridge`](../crates/bridge) 管理各扫描会话。[`crates/disk-usage`](../crates/disk-usage) 负责磁盘索引、目录分页、搜索、扇区几何、APFS 信息、云端元数据和清理校验。改布局或颜色不需要改 Rust。

交互参考 [DaisyDisk 用户指南](https://daisydiskapp.com/guide/4/en/)，独立实现。云盘配置参见 [rclone 配置文档](https://rclone.org/commands/rclone_config/)。快照详情参见 [Apple 磁盘工具指南](https://support.apple.com/guide/disk-utility/dskuf82354dc/mac)。

## 应用图标

[海湾白帆设计文件](design/TidyBay-AppIcon/)包含 Icon Composer 工程、绘图源码和预编译资源。构建时，Xcode 26 及以上版本会编译 `AppIcon.icon`，旧工具链直接使用 `Compiled/`。两种构建方式都会打包 `ClassicIcon.icns`，供用户在应用菜单里切换到“折纸 T”。修改默认图标后请同时更新两套产物，并检查打包后的应用图标。分层工程里的前景组排在最前，海湾背景排在最后。

## 发布稳定版

在持有原发布凭据的 Apple 芯片 Mac 上执行，使用支持 `-legacy` 的 OpenSSL。修改 [`macos/Info.plist`](../macos/Info.plist) 的版本号并递增构建号，编写 `release-notes/<版本>.md`。运行 `make check`、`make test` 和 `make release`。签名脚本会校验内置公钥、检查更新清单与 ZIP 的版本、地址和签名。构建命令不会推送代码。

将已验证的提交推送到 GitHub，按 `v<版本>` 给对应提交创建普通 Release 草稿。一起上传 `dist/release/v<版本>/` 内的 ZIP、`appcast.xml` 和 `SHA256SUMS`，再设为最新稳定版并发布。更新器读取 [最新签名清单](https://github.com/imal1/TidyBay/releases/latest/download/appcast.xml)，只接受应用标识匹配且验签通过的清单和安装包。请勿手工修改已签名的文件。

发布机使用两份独立凭据。Sparkle 的 Ed25519 私钥保存在钥匙串的 `io.github.imal1.TidyBay.updates` 账户。固定的本地签名证书保存在 `~/Library/Application Support/TidyBay Release/identity.p12`，口令由钥匙串保管。两者都应做加密备份，切勿上传。换机时恢复原凭据。仅在初始化全新发布渠道时运行 `scripts/sign-local.sh --init` 并单独配置对应的 Sparkle 签名密钥和公钥。现有渠道请保留原密钥。
