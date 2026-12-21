# Filo

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
![platform](https://img.shields.io/badge/platform-macOS_14+-1E90FF)
[![PRs Welcome](https://img.shields.io/badge/PRs-welcome-brightgreen.svg)](#贡献)

> **A browser-style file workspace for Mac.**
> 像浏览器一样管理文件，像工具箱一样处理文件。

Filo 是一款 macOS 本地优先的开源文件管理工作台：把目录浏览、内容预览、整理归类和常用文件处理集中到一个原生界面，减少为了管理文件而零散安装的解压、图片、PDF、分屏、搜索类软件。

- 浏览器式标签页、彩色标签分组、工作区与 12 种分屏布局
- 就地预览文件夹与 ZIP 压缩包内容，先看内容再决定是否打开
- 内置图片 / PDF / 批量重命名 / 加密压缩 / 文件夹对比等常用工具
- 后台异步文件 I/O（带实时进度、可取消与 ⌘Z / ⇧⌘Z 撤销重做）
- 搜索与文件处理均在本机完成，无需注册账号

> 本项目为独立开源作品，灵感来自日常文件管理场景；不复制任何现有产品的素材、界面资源或商标。

## 功能概览

### 浏览与导航
- 列表 / 图标双视图、可编辑地址栏与面包屑路径栏、排序与隐藏文件切换
- 多标签页、彩色标签分组（折叠/重命名/配色）、恢复最近关闭标签页、拖拽式个人收藏
- 12 种分屏布局、跨窗格拖拽复制/移动、可保存与恢复的工作区
- 后台文件操作进度条（支持取消）与 `⌘Z` / `⇧⌘Z` 撤销重做
- 导入访达收藏，连接 SMB / AFP / NFS / WebDAV / FTP 网络位置

### 超级预览
- 文件夹逐层展开，ZIP 压缩包不落地解压即可浏览与导出单个条目
- 预览图片、PDF、Markdown、HTML、SVG、Office 文档、表格、代码与音视频等常见格式
- 支持空格 QuickLook 缩放动画预览，预览态即可复制、重命名、移到废纸篓、分享

### 内置工具
- **批量重命名**：组合多条规则（替换、正则、大小写、序号、扩展名），预览冲突后再应用
- **图片工具**：裁切、旋转、格式转换、压缩、水印、Vision 去背景、清除 EXIF/位置数据、合并生成 PDF
- **PDF 工具**：合并、拆分、压缩、旋转、提取页面、导出图片
- **压缩包**：ZIP 浏览、单条目导出、普通压缩与 `forkpty` 控制终端加密压缩
- **文件夹对比与同步**：双目录差异对比并按方案同步
- **桌面收纳 & 自定义文件夹图标**：按类别收纳桌面、为文件夹定制颜色/符号/图片图标

### 效率与临时存取
- **闪电搜索**：本地文件索引（支持增量更新 `upsert/move/remove`），支持 `ext:` / `size:` / `in:` / `tag:` / `content:` 表达式与全局快捷键呼出
- **文件浮窗与暂存区**：屏幕边缘 / 刘海唤出，快速访问暂存区、下载、收藏与授权目录，支持整批堆叠拖拽
- **剪贴板粘贴为文件**：直接将剪贴板文字或图片保存为文件

## 技术栈

| 层 | 选型 | 说明 |
| --- | --- | --- |
| 界面 | SwiftUI + AppKit 混编 | 主界面与工具栏使用 SwiftUI（适配 macOS 26 Liquid Glass），列表/网格/拖拽/QuickLook 使用 AppKit |
| 平台 | macOS 14+（SwiftPM） | 支持 App Sandbox 与安全作用域书签（`SecurityScopeManager`） |
| 预览 | QuickLook / `QLThumbnailGenerator` / PDFKit / AVKit / WebKit | 图标网格带 64 MB 有界缩略图缓存与复用取消 |
| 搜索 | 自建本地索引 `LocalFileIndex` | 全本地遍历与增量维护，支持文件名与文本/PDF 内容检索 |
| 持久化 | `UserDefaults` + JSON | 个人收藏、标签页、工作区、窗口位置、设置与安全作用域书签 |

## 项目结构

```text
Filo/
├── Package.swift
├── Filo/
│   ├── App/                   # 应用入口、菜单命令 (AppCommands)、撤销控制器 (FileUndoController)
│   ├── Core/                  # FiloCore 库：文件操作、安全作用域、ZIP 读取、闪电搜索、对比/重命名引擎
│   ├── Features/
│   │   ├── Browser/           # 列表/图标视图、右键菜单、路径栏、地址栏、简介面板
│   │   ├── Operations/        # 后台文件操作协调器 (FileOperationCoordinator)
│   │   ├── Tabs/              # 标签页模型、TabManager、12 种分屏容器
│   │   ├── Preview/           # 超级预览检查器、QuickLook、压缩包临时缓存 (SHA256)
│   │   ├── Search/            # 闪电搜索面板与全局热键
│   │   ├── Tools/             # 批量重命名、图片/PDF 工具、压缩、对比同步、桌面收纳、网络位置
│   │   ├── Floating/          # 边缘文件浮窗与暂存区
│   │   ├── Sidebar/           # 侧边栏收藏、授权目录、外接卷与标签
│   │   └── Settings/          # 设置界面
│   ├── UI/                    # 设计系统、MainWindowView 与窗口辅助视图
│   └── Resources/             # Info.plist
├── Scripts/
│   ├── build-app.sh           # 构建并签名 build/Filo.app（支持 --release / --sandbox / --no-bump / --test）
│   ├── test.sh                # 运行单元测试
│   └── generate-icon.swift    # 生成 AppIcon.icns
├── Tests/FiloTests/           # FiloCore 单元测试
├── PRIORITY.md                # 功能路线图与完成状态
└── README.md
```

## 本地构建与测试

### 命令行构建 `.app`
```bash
# 调试构建（默认自动递增 Build 号）
./Scripts/build-app.sh

# 发布构建且不改动 Info.plist 的 Build 号
./Scripts/build-app.sh --release --no-bump

# 启用 App Sandbox 签名构建
./Scripts/build-app.sh --release --sandbox

# 构建前先运行单元测试
./Scripts/build-app.sh --test
```

### 运行单元测试
```bash
./Scripts/test.sh
```

> 若仅安装了 CommandLineTools（无完整 Xcode）且系统 SDK 为 macOS 27.x，`Scripts/build-app.sh` 与 `Scripts/test.sh` 会自动探测并切换到已安装的 `MacOSX26.*.sdk` 与 `TestingMacros` 插件目录。

## 隐私与权限

- 所有文件索引、预览与处理均在本机完成，不上传文件、不要求账号；
- 默认非沙盒构建配合完全磁盘访问权限引导；也支持 `--sandbox` App Sandbox 模式，通过 `SecurityScopeManager` 管理用户明确授权的文件夹书签；
- 加密压缩通过 `forkpty` 控制终端向系统 `/usr/bin/zip -e` 按提示交互传递密码，不会在进程命令行参数中暴露明文密码，失败时会脱敏并保留原目标文件。

## 贡献

欢迎 Issue 与 Pull Request。提交前请先浏览 [PRIORITY.md](./PRIORITY.md) 了解当前进度与工程约定；新功能建议先开 Issue 讨论方向与边界。

## 许可

本项目以 [MIT 许可证](./LICENSE) 开源，可自由使用、修改与分发。
