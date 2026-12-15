# SnapLite · 轻截

[![Release](https://github.com/ZxyueHA/SnapLite/actions/workflows/release.yml/badge.svg)](https://github.com/ZxyueHA/SnapLite/actions/workflows/release.yml)

![选区截图](docs/selection.jpg)

> 下载：<https://github.com/ZxyueHA/SnapLite/releases/latest>（解压后拖进「应用程序」）

一个 macOS 菜单栏截屏小工具，纯 Swift + AppKit + 系统 ScreenCaptureKit 实现，**无任何第三方依赖，App 体积 384 KB**。

## 功能

| 操作 | 快捷键 |
| --- | --- |
| 区域截图（拖框，实时显示像素尺寸） | `⌥⌘A` |
| 全屏截图（鼠标所在屏幕） | `⌥⌘F` |
| 窗口截图（悬停高亮，点击即截） | `⌥⌘W` |

- 截完自动弹出右下角预览，3 秒后消失，点击可打开文件
- 默认同时 **保存到文件**（`~/Pictures/SnapLite/Shot_日期_时间.png`）和 **复制到剪贴板**
- 菜单栏可取景框图标中开关保存 / 复制、更改保存文件夹、打开截图文件夹、查看上次截图
- 支持多显示器、Retina（输出原生像素，不做缩放）
- `Esc` / 右键取消截图

## 首次使用（重要）

macOS 的屏幕录制权限是按 App 归属的，第一次运行需要授权：

1. 打开 App（或运行 `open build/SnapLite.app`）
2. 第一次按快捷键时，App 会自动弹出系统授权框，并在 **系统设置 › 隐私与安全性 › 屏幕与系统音频录制** 中列出 `SnapLite`
3. 把 `SnapLite` 的开关打开，回到 App 点「重启应用」（或直接再按一次快捷键），即可正常截图

（如果是从终端直接运行可执行文件，会继承终端的屏幕录制权限，可跳过授权。）

### 已授权却仍提示「未给予权限」？

本 App 使用**本机自签名证书**签名，正常情况下重新构建、替换 App 都不会让授权失效。
如果曾经用 ad-hoc 签名（或换了证书），macOS 的授权记录会绑定旧的 CDHash，表现为开关是开的、却依然提示未授权。解决：

1. 系统设置 › 隐私与安全性 › 屏幕与系统音频录制，把 `SnapLite` 开关 **关掉再打开**
2. 仍不行就在终端执行：`tccutil reset ScreenCapture local.snaplite`，重新打开 App 再授权一次

## 安装 / 构建

直接使用：把 `build/SnapLite.app` 拖进「应用程序」文件夹即可。

从源码重新构建（需要 Xcode Command Line Tools）：

```bash
./build.sh
```

脚本会分别以 arm64 / x86_64 编译（`-O -whole-module-optimization`），用 `lipo` 合成通用二进制，`strip` 后签名，产物在 `build/SnapLite.app`。

签名默认使用本机自签名证书（`SnapLite Self-Signed`），这样**每次重新构建，macOS 的屏幕录制授权都不会失效**。首次构建前运行一次：

```bash
./make-signing-cert.sh   # 生成并信任本机自签名证书（只授权一次屏幕录制即可长期有效）
```

证书与私钥保存在 `~/Library/Keychains/snaplite-signing.keychain-db`，钥匙串密码在 `~/Library/Application Support/SnapLite/signing-keychain-password`（仅本机有效，换机器重新运行脚本即可）。没有证书时 `build.sh` 会自动退回 ad-hoc 签名，但那样每次重建都要重新授权。

## 体积为什么这么小

- 不打包 SwiftUI / 不依赖任何第三方库，只链接系统 AppKit、ScreenCaptureKit、Carbon
- 双架构通用二进制 strip 后仅 372 KB；整个 .app 384 KB（其中约 36 KB 是签名与证书）
- 截屏走 `SCScreenshotManager`（`ScreenCaptureKit.framework`），不启动子进程、不落临时文件

## 自动发布

打 tag 即可自动构建并发布：

```bash
git tag v1.2.0 && git push origin v1.2.0
```

GitHub Actions 在 `macos-15` 上跑 `./build.sh` 交叉编译通用二进制，把
`SnapLite-mac.zip` 上传为 artifact，并创建同名 Release；也可以用 Actions 页面的
「Run workflow」手动构建（只出 artifact，不发 Release）。

## 目录结构

```
snap-lite/
├── build.sh                  # 一键构建通用二进制 + 打包 .app（使用固定证书签名）
├── make-signing-cert.sh      # 一次性生成并信任本机自签名证书
├── Resources/Info.plist      # LSUIElement 菜单栏应用，最低 macOS 14
├── docs/selection.jpg        # README 截图
└── Sources/
    ├── main.swift            # 入口
    ├── AppDelegate.swift     # 菜单栏、菜单、保存/剪贴板、权限、自检
    ├── Capture.swift         # ScreenCaptureKit 截屏 + 裁剪
    ├── Overlay.swift         # 全屏选区/窗口拾取覆盖层
    ├── Toast.swift           # 右下角预览浮层
    └── HotKey.swift          # Carbon 全局快捷键
```

## 自检

构建后可用内置自检确认截屏链路正常（会写一张 PNG 后退出）：

```bash
./build/SnapLite.app/Contents/MacOS/SnapLite --selftest /tmp/snap.png
# 输出 SELFTEST_OK 3840x2160 -> /tmp/snap.png
```
