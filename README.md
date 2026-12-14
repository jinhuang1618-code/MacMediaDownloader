# MacMediaDownloader

类似 Downie 的 macOS 原生音视频下载器（SwiftUI + WebKit + `yt-dlp` + `ffmpeg`）。

## 主要特性
- **macOS 原生毛玻璃窗口**：基于 `NSVisualEffectView`（`.hudWindow`）的通透磨砂界面与极简底栏
- **智能剪贴板检测 & 多入口**：
  - 打开或切回窗口自动检测剪贴板中的新视频链接
  - 支持直接拖拽链接、`⌘V` 粘贴以及左下角 `+` 批量多链接输入
- **弹窗选画质（最低 720p）**：点击下载后自动解析视频信息与封面，展示 `720p` 及以上可选分辨率、M4A/MP3 音频与字幕选项，选中即刻下载
- **全铺封面进度卡片**：视频封面作为卡片底层背景，进度通过整块半透明玻璃推进层与右下角百分比展示，支持网速、剩余时间与单文件大小显示
- **瞬时暂停 / 继续**：基于 `SIGSTOP` / `SIGCONT` 实现毫秒级挂起与恢复，并在长暂停断线时自动回退 `--continue` 断点续传
- **未完成临时文件管理**：启动检测、取消/移除任务或退出软件时自动提示是否清理 `.part` / `.ytdl` 半截文件
- **内置 `WKWebView` 浏览器与流嗅探**：可在软件内置浏览器中登录网页（如处理 B 站 `412`），支持同步网页 Cookies 与嗅探 `.m3u8` / `.mp4` 流
- **菜单栏常驻图标**：顶部状态栏显示单色闪电模板图标，支持关闭主窗口后后台待命与快速唤起
- **独立免环境打包**：支持将独立版 `yt-dlp` 与自包含 `ffmpeg` 打入 `.app` 与 `.dmg`

## 本地构建与打包

### 1. 准备内置二进制（`yt-dlp` + `ffmpeg`）
需先在本机通过 Homebrew 安装一次 `ffmpeg`（`brew install ffmpeg`），然后运行：
```bash
bash scripts/prepare_binaries.sh
```

### 2. 编译 `.app` 或生成 `.dmg`
```bash
# 仅编译打包 .app
bash scripts/build_app.sh

# 打包带独立内核的 .dmg 安装包
bash scripts/package_dmg.sh
```

### 3. Xcode 打开调试
```bash
open Package.swift
```
