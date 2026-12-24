# TidyBay · 海湾白帆

`AppIcon.png` 是 1024 × 1024 的静态图标。图案取自 TidyBay 项目的 `docs/readme/bay.svg`，沿用 `translate(989 327)` 组内的双帆、船身、桅杆、橙旗和倒影路径，以及 `sail` 渐变。为适配图标留白，缩短了左侧水线。`Bay.svg` 从同一幅原画中截取日出海湾，保留远山、飞鸟、旭日扇环和水面倒影。水线位于画面自上而下三分之一处，海面占下方三分之二。直接打开 `Bay.svg` 可查看包含帆船的完整构图。导出时会单独绘制帆船，请保留 SVG 中标记前景起止位置的注释。重绘时请将 `Bay.svg` 与绘图源码放在同一目录。

## 项目接入

构建脚本 `scripts/build.sh` 从 `docs/design/TidyBay-AppIcon/` 读取资源。Xcode 26 及以上会编译 `AppIcon.icon`，旧版工具链使用 `Compiled/` 中的 `Assets.car`、`AppIcon.icns` 和 `IconInfo.plist`。在项目根目录运行 `make build` 后，新构建的应用会使用帆船图标。

在 Icon Composer 中打开 `AppIcon.icon` 可分别调整双帆与橙旗、桅杆与船身、海湾与倒影。帆面启用玻璃材质，背景保持不透明。

独立的 `AppIcon.icns` 由 `AppIcon.iconset/` 的 10 个尺寸生成。64 像素及以下的静态图标省略细水线和倒影，32 像素及以下加宽船身、放大旗帜。

## 更新绘图

在本目录执行以下命令可从 `TidyBayIcon.swift` 重新生成静态图、分层源文件、多尺寸图标和编译资源。此操作会覆盖在 Icon Composer 中手动做的更改。

```sh
swift TidyBayIcon.swift
iconutil -c icns AppIcon.iconset -o AppIcon.icns
mkdir -p Compiled
xcrun actool AppIcon.icon --compile "$PWD/Compiled" --platform macosx \
  --target-device mac --minimum-deployment-target 14.0 --app-icon AppIcon \
  --output-partial-info-plist "$PWD/Compiled/IconInfo.plist" --output-format human-readable-text
```
