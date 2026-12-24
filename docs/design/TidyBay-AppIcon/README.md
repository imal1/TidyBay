# TidyBay · 折纸 T

`AppIcon.png` 是定稿的 1024 × 1024 静态图。`AppIcon.icon` 可直接用 Icon Composer 打开，包含晴蓝海湾、丝带折面、横笔和星芒四层。

## TidyBay 原生图标接入

适用于当前最低支持 macOS 14、通过 `scripts/build.sh` 打包的工程。推荐在主应用签名前编译 `.icon`，将系统外观和旧系统回退图标一起打包。使用支持 Icon Composer 的 Xcode 26 或更新版本。

在脚本设置主应用的 `CFBundleExecutable` 后、执行 `plutil -lint "$plist"` 前加入以下内容。

```bash
xcrun actool docs/design/TidyBay-AppIcon/AppIcon.icon \
  --compile "$app/Contents/Resources" --platform macosx --target-device mac \
  --minimum-deployment-target "$MACOSX_DEPLOYMENT_TARGET" --app-icon AppIcon \
  --output-partial-info-plist "$build/IconInfo.plist"
(cd "$build" && /usr/libexec/PlistBuddy -c 'Merge IconInfo.plist' "$plist")
```

`Compiled/` 提供本次 Xcode 编译的 `Assets.car`、`AppIcon.icns` 和 `IconInfo.plist`。若直接使用预编译文件，将前两项放入主应用的 `Contents/Resources`，把第三项中的键合并到主应用的 `Info.plist`。如已有其他资源目录，请一起编译，避免覆盖已有 `Assets.car`。

## 静态图标

根目录 `AppIcon.icns` 由 `AppIcon.iconset/` 中的 10 个标准尺寸打包，保留 PNG 的静态外观。仅使用静态版时，将它复制到主应用的 `Contents/Resources`，并将 `CFBundleIconFile` 设为 `AppIcon.icns`。两种接入方式选一种即可。

## 后续修改

`TidyBayIcon.swift` 是 B 款的绘图源码。在本目录运行 `swift TidyBayIcon.swift` 会重绘 `AppIcon.png` 和 `AppIcon.icon`，覆盖在 Icon Composer 中手动修改的内容。修改后需重新导出多尺寸 PNG、ICNS 和预编译资源。
