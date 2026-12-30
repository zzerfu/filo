# Filo

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
![platform](https://img.shields.io/badge/platform-macOS_14+-1E90FF)
[![Release](https://img.shields.io/github/v/release/zzerfu/filo)](https://github.com/zzerfu/filo/releases)
[![PRs Welcome](https://img.shields.io/badge/PRs-welcome-brightgreen.svg)](#贡献)

> **A pure, browser-style file browser for Mac.**
> 像浏览器一样纯粹、流畅地管理文件。

Filo 是一款 macOS 本地优先的开源文件浏览器，内置 **极简卡片（DuoGit）** 与 **macOS 26 Liquid Glass（液态玻璃原生）** 两套完整主题并支持浅色/深色/跟随系统实时切换：专注于高速目录浏览、自适应标签页与动画分屏、原生 DMG 安装布局、就地预览、本地闪电搜索、刘海暂存/隔空投送以及内置 **7-Zip** 多格式压缩解压——纯粹轻量，不堆砌无关的图片编辑或 PDF 编辑工具，无需注册账号。

- **双主题与外观自由切换**：提供「极简卡片（DuoGit）」一体化无边界卡片风格与「液态玻璃（原生）」macOS 26 悬浮玻璃风格，在设置「主题与外观」或菜单栏即时切换
- **浏览器式标签页**：果冻切换、宽度不足自动收拢为仅图标胶囊（当前标签常驻名称、悬停展开名称）、鼠标滚轮横向滚动、新建默认打开用户目录、后台预排序与图标预热实现瞬切体验
- **动画分屏工作区**：12 种弹簧动画分屏布局，当前窗格清晰高亮、支持跨窗格拖拽复制/移动与工作区保存恢复
- **丝滑原生交互**：列表/图标视图仿访达两侧留白与拉框多选、圆角分组选中高亮、个人收藏磁吸卡片拖拽排序与**外部文件夹磁吸插槽拖入**、OrbStack/网络/外接卷一键推出、覆盖/保留同名冲突确认、复制/移动/废纸篓完整访达原生音效
- **超级预览与 DMG 安装布局**：文件夹与 40+ 归档/镜像格式就地树状展开；双击 DMG 自动新建标签页并解析 `.DS_Store` 还原原生背景图与图标坐标（支持将 `.app` 直接拖入 `Applications` 替身安装，非应用拖入 `/Applications` 自动预警），HTML 支持同目录 CSS/JS 完整渲染，空格 QuickLook 缩放预览
- **内置 7-Zip 全格式归档引擎**：统一格式注册表与有界魔数检测、流式 `7zz` 浏览、分卷识别、GBK 解码切换、加密归档内联解锁，以及解压路径穿越/炸弹/空间预检安全防护
- **Android OTA `payload.bin` 解析器**：原生解析 `CrAU` v2 清单并支持从 STORED OTA `.zip` 零拷贝读取，提取 `RAW` / `BZ2` / `XZ` / `ZSTD` / `ZERO` 分区镜像并校验 SHA-256
- **刘海暂存与隔空投送**：鼠标悬停或拖拽到刘海/顶部中央展开（全屏应用仅在呼出顶部状态栏时显示），内置「暂存区 / 下载 / 隔空投送」三栏
- **Rust 并行实时体积统计与磁盘分析**：内置零外部依赖 Rust 静态库（`filo-disk-rs`），通过 macOS `getattrlistbulk(2)` 多线程高速扫描实现列表/预览/简介实时文件夹与 `.app` 体积统计（支持按大小排序、硬链接去重与稀疏文件识别），以及交互式**旭日图 / 矩形树图 / 大文件排行**磁盘空间分析器
- **大镜像与原始文件安全预览防护**：内置 `PreviewSafetyPolicy` 对虚拟机磁盘（如 460 GB OrbStack `data.img.raw`、`.vmdk`、`.qcow2`）、非文件系统 `.img`（如 `swap.img`）及超大图像/PDF 进行魔数与体积拦截，彻底避免系统解码器与 QuickLook 卡死
- **全本地与隐私安全**：索引、搜索、磁盘分析、预览与文件操作均在本机完成，后台异步 I/O 支持实时进度、取消与 `⌘Z` / `⇧⌘Z` 撤销重做

> 本项目为独立开源作品，灵感来自日常文件管理场景；不复制任何现有产品的素材、界面资源或商标。

## 功能概览

### 浏览与标签页
- **自适应标签栏**：空间充足时舒适展示标题（`106–204pt`）；超出宽度时优先缩窄非当前标签，最窄收拢为 `34×28pt` 仅图标胶囊；当前标签始终保留名称，鼠标悬停任意收拢标签即平滑展开名称与关闭按钮，且不影响左侧标签位置；溢出时支持普通鼠标滚轮上下滚动左右浏览、触控板横滑与自动滚入可视区域；点击 `+` / 双击空白 / `⌘T` 新建标签页默认打开用户主目录
- **标签与分组**：Liquid Glass 果冻胶囊切换、彩色标签分组（折叠/重命名/配色）、双击空白处新建标签、拖拽排序、拖文件至标签页复制/移动、恢复最近关闭标签
- **列表与图标视图**：仿访达两侧留白与鼠标左键拉框多选（支持侧边/底部空白拖选、自动滚动、`⇧` 连选、`⌘` 反选），列表采用圆角分组选中高亮、连续圆角框选框与原子绘制的深色无断层斑马纹；图标网格内置 64 MB 有界缩略图缓存与复用取消
- **侧边栏与导航**：可编辑路径栏与面包屑导航、排序与隐藏文件切换、**iCloud 云盘**、个人收藏（支持从主界面/访达**磁吸插槽拖入文件夹到指定位置**、**仿访达磁吸卡片拖拽排序**、导入访达收藏）、位置栏支持 **OrbStack (NFS) / 网络挂载 / 外接盘 / DMG 一键推出**、连接 SMB / AFP / NFS / WebDAV / FTP 网络位置（左对齐卡片表单）

### 分屏与工作区
- **12 种弹簧动画分屏布局**：支持可拖拽分隔线、当前窗格高亮玻璃标题栏与「当前」徽章、非活动窗格轻度柔化
- 跨窗格拖拽复制/移动，每个窗格保留独立历史记录与视图状态
- 工作区可保存、命名、切换与恢复（包含标签页与分屏布局）

### 超级预览
- 文件夹及 40+ 归档 / 磁盘镜像格式（ZIP / 7z / RAR / ISO / EPUB / CB7 / CBR / TAR / DEB / RPM / PKG / VHD / IMG 等）就地树状展开浏览与单条目流式导出；支持加密归档内联解锁与 GBK 中文文件名一键切换
- **DMG 磁盘映像与原生安装布局**：调用系统 `hdiutil` 只读挂载（加密 DMG 经 `-stdinpass` 传密），默认在新标签页中打开并解析 `.DS_Store` 还原安装器背景图与图标坐标；支持直接将 `.app` 拖入 `Applications` 符号链接/替身进行覆盖或保留安装，非 `.app` 拖入应用程序目录自动弹窗确认；退出 Filo 时后台并行安全卸载，绝不卡死程序坞退出
- 选中 `payload.bin` 或含 `payload.bin` 的 OTA `.zip` 时，右侧直接展示 Android OTA 分区汇总与解析入口
- 支持图片、PDF、Markdown、HTML（可调用同目录 CSS 与 JS）、SVG（保持无脚本渲染）、Office 文档、表格、代码与音视频等常见格式
- 空格 QuickLook 缩放动画预览，预览态即可复制、重命名、移到废纸篓、分享

### 压缩解压、Payload 解析与内置工具
- **统一归档引擎与格式注册表**：覆盖 40+ 扩展名与有界魔数检测，启动时动态探测 `7zz i` 能力表并按版本缓存，支持 `.7z.001` / `.part1.rar` / `.r00` / `.z01` 分卷自动识别与缺卷提示
- **压缩（集成 7-Zip / `7zz`）**：支持 `.7z`（AES-256 + 文件名加密）、`.zip`（AES-256 / 传统 ZipCrypto）、`.tar.gz`、`.tar.xz`、`.tar.bz2`、`.tar`、`.wim` 多格式与多档压缩等级；无 `7zz` 时自动回退系统 `zip` / `tar`
- **安全解压与快速解压**：右键支持「解压…」（自选目录）与「快速解压」（智能判断是否建同名文件夹；加密包弹窗输密并支持错密重试）；内置路径穿越 / 绝对路径 / 符号硬链接逃逸拦截、高压缩比炸弹预警（`> 1000:1`）、100 万条目上限、磁盘 90% 空间预检、分级超时与临时隔离目录原子落位
- **Android OTA `payload.bin` 解析器**：原生 Swift 解析 `CrAU` v2 清单与 Protobuf，支持独立 `payload.bin` 与 STORED OTA `.zip` 零拷贝读取，按分区筛选提取 `RAW` / `BZ2` / `XZ` / `ZSTD` / `ZERO` 镜像并校验 SHA-256，支持自动识别增量补丁操作
- **智能双击分流**：ISO / VHD / IMG 等镜像直接就地浏览，DMG 自动只读挂载浏览，`payload.bin` 打开解析器，常规归档在未关联第三方解压软件时于 Filo 内直接浏览
- **批量重命名**：组合多条规则（替换、正则、大小写、序号、扩展名），预览冲突后再应用
- **文件夹对比与同步**：双目录差异对比并按方案同步
- **桌面收纳 & 自定义文件夹图标**：按类别收纳桌面、为文件夹定制颜色/符号/图片图标

### 效率与临时存取
- **闪电搜索**：本地增量索引 `LocalFileIndex`（`upsert/move/remove`），支持 `ext:` / `size:` / `in:` / `tag:` / `content:` 表达式；弹窗自动跟随当前活跃的 Filo 主窗口居中打开；回车/双击/主按钮默认在 Filo 新标签页打开，次按钮支持「在访达中打开」
- **实时文件夹体积统计与磁盘空间分析**：由 Rust 多线程 `getattrlistbulk(2)` 引擎驱动，列表/预览/简介实时显示文件夹与 `.app` 体积并支持按大小排序；独立可调尺寸磁盘分析窗口提供 **旭日图 / 矩形树图 / 大文件排行**（支持分类、最小体积、未修改时间筛选与关键词检索），配套 GPU 分层零重绘与磁吸弹簧高光联动动画，支持逐层下钻、快速查看、在 Filo 中定位与安全移到废纸篓实时扣减
- **文件浮窗与暂存区**：在 Filo 内悬停或从任意应用拖拽到刘海 / 顶部中央即可展开（无外框透明阴影，全屏应用仅在呼出顶部状态栏时显示），包含「暂存区 / 下载 / 隔空投送」三栏；选中文件后隔空投送按钮呈蓝色高亮；支持整批堆叠拖拽、剪贴板粘贴为文件（带悬停说明）
- **后台文件操作与音效**：复制/移动/副本/废纸篓均在后台异步执行，支持同名冲突选择「替换 / 保留两者 / 取消」、实时进度条、取消、复制/移动/废纸篓完整 macOS 原生访达音效，以及异步安全 `⌘Z` / `⇧⌘Z` 撤销重做（与文本编辑态隔离）

## 技术栈

| 层 | 选型 | 说明 |
| --- | --- | --- |
| 定位 | 纯粹的 macOS 文件浏览器 | 聚焦浏览、预览、搜索、标签/分屏、暂存与 7-Zip 压缩解压，不做图片/PDF 编辑器 |
| 界面 | SwiftUI + AppKit + Liquid Glass | macOS 14+，适配 macOS 26 原生 `glassEffect`、`GlassEffectContainer` 与弹性弹簧动画 |
| 磁盘分析引擎 | Rust（`filo-disk-rs` 静态库）+ C-ABI | 零外部依赖，多线程 `getattrlistbulk(2)` 批量系统调用、硬链接去重、稀疏/iCloud 识别与紧凑二进制树序列化 |
| 压缩引擎 | 内置 `7zz`（7-Zip）+ 系统 `zip` / `tar` | `build-app.sh` 自动打包并独立签名至 `Contents/Helpers/7zz` |
| 预览 | QuickLook / `QLThumbnailGenerator` / PDFKit / AVKit / WebKit | 图标网格带 64 MB 有界缩略图缓存与复用取消 |
| 搜索 | 自建本地索引 `LocalFileIndex` | 全本地遍历与增量维护，支持文件名与文本/PDF 内容检索 |
| 持久化 | `UserDefaults` + JSON | 个人收藏顺序、标签页、分组、工作区、窗口位置、设置与安全作用域书签 |

## 项目结构

```text
Filo/
├── Package.swift
├── Filo/
│   ├── App/                   # 应用入口、菜单命令 (AppCommands)、撤销控制器 (FileUndoController)
│   ├── CFiloDiskRust/         # Rust 磁盘分析引擎的 C-ABI 桥接模块
│   ├── Core/                  # FiloCore 库：文件操作、安全作用域、统一格式注册表、ArchiveBackend/7zz、DMG 挂载、Payload 解析、Rust 磁盘分析桥接、安全预览策略、闪电搜索、对比/重命名引擎
│   ├── Features/
│   │   ├── Browser/           # 列表(圆角分组选中/拉框多选/无断层斑马纹/实时文件夹体积)/图标视图、右键菜单、路径栏、地址栏、简介面板
│   │   ├── Operations/        # 后台文件操作协调器 (FileOperationCoordinator) 与系统音效反馈
│   │   ├── Tabs/              # 标签页模型、TabManager、自适应标签栏、12 种动画分屏容器
│   │   ├── Preview/           # 超级预览检查器、QuickLook、HTML 本地资源预览、有界 LRU 归档缓存
│   │   ├── Search/            # 闪电搜索气泡面板与全局热键
│   │   ├── Tools/             # 磁盘空间分析(旭日图/矩形树图/大文件)、7-Zip 压缩、Payload 解析提取、批量重命名、对比同步、桌面收纳、网络位置
│   │   ├── Floating/          # 刘海/顶部中央文件浮窗、暂存区与隔空投送
│   │   ├── Sidebar/           # 侧边栏收藏(磁吸卡片拖拽排序)、iCloud、外接/网络卷(含一键推出)与标签
│   │   └── Settings/          # 设置界面
│   ├── UI/                    # 设计系统 (Liquid Glass/弹簧曲线)、气泡面板 (BubblePanel)、MainWindowView
│   └── Resources/             # Info.plist
├── Rust/
│   └── filo-disk-rs/          # 零外部依赖 Rust 多线程 getattrlistbulk 磁盘分析与文件夹体积核心
├── Scripts/
│   ├── build-app.sh           # 编译 Rust、构建 Swift、嵌入 7zz 并签名 build/Filo.app（支持 --release / --sandbox / --no-bump / --test）
│   ├── build-rust.sh          # 编译并测试 Rust 静态库 libfilo_disk_rs.a
│   ├── test.sh                # 运行 Rust 与 Swift 全部单元测试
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

> 本地构建需安装 Swift（CommandLineTools 或 Xcode）及 Rust 工具链（`cargo` / `rustc`）。若仅安装了 CommandLineTools（无完整 Xcode）且系统 SDK 为 macOS 27.x，`Scripts/build-app.sh` 与 `Scripts/test.sh` 会自动探测并切换到已安装的 `MacOSX26.*.sdk` 与 `TestingMacros` 插件目录；打包脚本也会自动编译 `Rust/filo-disk-rs` 并查找 Homebrew 安装的 `sevenzip`（`7zz`）签名嵌入到 `Contents/Helpers/7zz`。

## 安装提示

- 当前发布的二进制为**本地签名（未经 Apple Developer ID 公证）**。首次打开若被 Gatekeeper 拦截，可右键点击 `Filo.app` 选择「打开」，或在终端执行：
  ```bash
  xattr -cr /Applications/Filo.app
  ```
- 默认非沙盒构建。如需流畅访问受保护目录，请在 **系统设置 → 隐私与安全性 → 完全磁盘访问权限** 中勾选一次 `Filo.app`。

## 隐私与权限

- 所有文件索引、预览与处理均在本机完成，不上传文件、不要求账号；
- 默认非沙盒构建配合完全磁盘访问权限引导；也支持 `--sandbox` App Sandbox 模式，通过 `SecurityScopeManager` 管理用户明确授权的文件夹书签；
- 加密压缩与解压均通过交互方式传递密码（7-Zip 使用标准输入管道，系统 `zip -e` 使用 `forkpty` 控制终端），绝不会在进程命令行参数中暴露明文密码，失败时会脱敏并保留原目标文件。

## 贡献

欢迎 Issue 与 Pull Request。提交前请先浏览 [PRIORITY.md](./PRIORITY.md) 了解当前进度与工程约定；新功能建议先开 Issue 讨论方向与边界。

## 许可

本项目以 [MIT 许可证](./LICENSE) 开源，可自由使用、修改与分发。
