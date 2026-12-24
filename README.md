<p align="center">
  <a name="top"></a>
  <img src="docs/readme/bay.svg" width="100%" alt="TidyBay">
</p>

<p align="center">
  <strong>Mac 空间管理</strong> &nbsp;·&nbsp; Rust × SwiftUI &nbsp;·&nbsp; <a href="LICENSE">MIT</a>
</p>

<p align="center">
  <a href="https://github.com/imal1/TidyBay/releases/latest"><strong>下载最新版 ↗</strong></a>
  &nbsp;·&nbsp; <a href="docs/guide.md">使用手册</a>
  &nbsp;·&nbsp; <a href="docs/development.md">开发指南</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/readme/disk-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/readme/disk-light.png">
    <img src="docs/readme/disk-light.png" width="100%" alt="示例项目「海岸短片」的旭日图与文件列表">
  </picture>
</p>

## 磁盘空间

拖入文件夹，沿[旭日图](docs/guide.md#磁盘空间)逐层查看占用。扇区越宽，所占空间越大。

<kbd>空格</kbd> 预览　 <kbd>⌘⌫</kbd> 加入待清理　 <kbd>⌘K</kbd> 核对清单

## 日常整理

<table width="100%">
  <tr>
    <td width="440" valign="top">
      <img src="docs/readme/uninstall.svg" width="42" alt=""><br>
      <strong><a href="docs/guide.md#应用卸载">应用卸载</a></strong><br>
      拖入应用，核对并清理关联文件。
    </td>
    <td width="440" valign="top">
      <img src="docs/readme/duplicates.svg" width="42" alt=""><br>
      <strong><a href="docs/guide.md#重复文件清理">重复文件清理</a></strong><br>
      逐字节比对，指定保留哪一份。
    </td>
  </tr>
  <tr>
    <td width="440" valign="top">
      <img src="docs/readme/cache.svg" width="42" alt=""><br>
      <strong><a href="docs/guide.md#缓存清理">缓存清理</a></strong><br>
      按应用和修改时间筛选缓存。
    </td>
    <td width="440" valign="top">
      <img src="docs/readme/visibility.svg" width="42" alt=""><br>
      <strong><a href="docs/guide.md#隐藏文件管理">隐藏文件管理</a></strong><br>
      显示隐藏文件，收起桌面图标。
    </td>
  </tr>
</table>

[应用残留](docs/guide.md#应用历史残留) · [浏览器隐私](docs/guide.md#浏览器隐私清理) · [启动项](docs/guide.md#启动项管理) · [应用权限](docs/guide.md#应用权限管理)

开发者清理、AI 工具清理、微信与 QQ 清理和下载目录整理可在「专项工具 → [显示附加功能](docs/guide.md#专项清理)」中开启。

## 安装

**Apple 芯片 · macOS 14+**　[下载 ZIP](https://github.com/imal1/TidyBay/releases/latest)，解压后将 `TidyBay.app` 拖入「应用程序」。

> 当前版本使用本地签名，未经 Apple 公证。macOS 可能阻止首次打开。

[权限指引](docs/guide.md#空间与权限)　·　[自动更新](docs/guide.md#安装与更新)　·　[源码构建](docs/development.md#本地构建)

## 许可

[MIT](LICENSE) © 2026 xk-chenzhoujun。[Sparkle](https://github.com/sparkle-project/Sparkle) 和 [rclone](https://github.com/rclone/rclone) 遵循各自的许可证。

<p align="center">
  <img src="docs/readme/tide.svg" width="100%" alt="">
  <br><sub><a href="https://github.com/imal1/TidyBay/issues">反馈问题</a> &nbsp; · &nbsp; <a href="#top">回到顶部 ↑</a></sub>
</p>
