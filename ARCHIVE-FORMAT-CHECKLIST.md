# 归档 / 镜像格式支持与隐患清单

> 目的：把「Filo 该支持哪些格式」拆成可逐条勾选的任务，每条都带**改哪里 / 怎么验 / 注意什么**。
> 结论先行：内置引擎（7zz 26.06）能力远大于当前接入面，**第一批几乎只是接线，第二批是一次架构重构**；两批之外不再扩大格式面，只做健壮性与体验打磨。

## 0. 现状快照（基线，改动前对照）

| 项 | 现状 | 位置 |
|---|---|---|
| 解压引擎 | 内置 `7zz 26.06`，`7zz i` 可读 40+ 容器格式 | `Contents/Helpers/7zz`，查找逻辑 `ArchiveCompressor.swift:110` |
| 可就地浏览 | 仅 `zip` / `cbz` | `FileItem.swift:81` |
| 可解压 | 20 个扩展名 | `FileItem.swift:82-84` |
| 可压缩 | 7z / zip / tar.{gz,xz,bz2} / tar / wim | `ArchiveCompressor.swift:4-11` |
| Android payload | 已支持 A/B OTA `payload.bin`（既有实现，本清单不扩展该方向） | `PayloadParser.swift`、`PayloadExtractorSheet.swift` |

**实测记录（可直接复用的判断依据）**
- `7zz l` 对 ISO 能列出完整目录树 → ISO 可就地浏览，无需挂载。
- `7zz l` 对 `hdiutil` 生成的标准 HFS+ UDZO dmg **失败**：`Cannot open the file as [Dmg] archive`，退化为按 GPT 分区表扫描，列不出文件 → dmg 不要依赖 7zz。
- `7zz` 的 codec 表**不含 lz4、不含 brotli**；`zstd` 只读不写（`-tzstd` 压缩返回 `E_NOTIMPL`）。

---

## A. 第一批：接入引擎已有能力（P0，预计 0.5–1 天）

- [x] **A1 建立统一格式注册表**
  - 改：新增 `Filo/Core/ArchiveFormatRegistry.swift`，单一数据源，按「扩展名 + 前 32 字节魔数」双判定，输出 `capability(for:)`（能否解压 / 能否浏览 / 能否压缩 / 显示名 / SF Symbol）
  - 验：单测覆盖 `CrAU`、`hsqs`、`7z¼¯'`、`Rar!`、`ustar@257`、`offset=1080`
  - 注意：魔数判定要限定扫描偏移，避免整文件读进内存（大文件只读头 512B + 关键偏移窗口）

- [x] **A2 扩充解压白名单**（`FileItem.swift:82-84`，按下面四组补）
  - 磁盘镜像：`img`（ext2/3/4、FAT、NTFS、HFS+）、`iso`（已有）、`vhd` `vhdx` `vmdk` `qcow2` `vdi` `sparseimage`
  - 安装包：`deb` `udeb` `rpm` `pkg` `xip` `msi` `cab`（已有）`ar` `lzh` `arj` `chm`
  - 压缩流：`zst` `tzst` `lzma` `Z` `cpio` `cpio.gz` `cpio.xz` `pmd`
  - 电子书 / 漫画：`epub`、`cb7` `cbr` `cbt`
  - 验：每类各造一个样本文件，右键「解压…」成功，且条目名/内容正常
  - 注意：`gz`/`xz`/`bz2` 单文件解压的产物命名（去掉后缀还是保留）要与现有规则一致，避免出现 `a.txt` 覆盖

- [x] **A3 `.epub` / `.cb7` / `.cbr` 直接进「可就地浏览」分支**（`FileItem.swift:81`）
  - 改：epub 本质是 zip，直接并入 `browseableZipExtensions`；cb7/cbr 需等 B2 的 backend
  - 验：双击 epub 显示章节层级，且能预览内嵌图片
  - 注意：epub 的 `mimetype` 是首个 stored 条目，`ZipArchiveReader` 需确认不因 stored + 无压缩头报错

- [x] **A4 `.dmg` 走系统原生挂载，不走 7zz**
  - 改：新增 `DmgMounter`，`hdiutil attach -nobrowse -readonly -noautoopen -plist`，解析 plist 拿挂载点；退出时 `hdiutil detach`
  - 验：HFS+ / APFS / 加密 dmg 各一个，均能浏览；异常退出后无残留挂载（`hdiutil info` 检查）
  - 注意：必须处理「已挂载」和「detach 失败（文件被占用）」，并提供 `force` 兜底；沙盒签名下 `hdiutil` 可用但需测试；不要用 `-mountroot` 到临时目录以外的地方

- [x] **A5 默认打开与右键菜单分流**
  - 改：`MainWindowView.swift:619` 的双击分流逻辑改为查注册表；右键「解压…」/「快速解压」对图片/镜像类显示「浏览」而不是「解压」
  - 验：双击 iso / rar / epub / dmg / vhd 各自行为正确；未知 `.bin` 给出「选择打开方式」而不是直接解压
  - 注意：`PayloadParser.swift:305` 也有同一套 zip 判定，一并改到注册表，否则三处行为会漂移

- [x] **A6 类型描述与图标**
  - 改：`FileItem.kindDescription` / `contentTypeIdentifier` 兜底（UTType 不认识时用注册表的显示名）
  - 验：列表视图「种类」列不再出现「文稿」这种糊掉的值
  - 注意：不要给 UTI 造假的 identifier，宁可显示自定义名称

- [x] **A7 搜索侧同步**
  - 改：`LightningSearchEngine.swift:37` 的跳过列表改为从注册表取
  - 验：新增格式加入后，闪电搜索仍会跳过归档内部（不误索引）
  - 注意：这里是性能关键路径，注册表查询要 O(1)，别每次做魔数读取

---

## B. 第二批：把所有归档做成「就地浏览」（P1，预计 1–2 天）

- [x] **B1 抽出 `ArchiveBackend` 协议**
  - 改：`list(innerPath:)` / `readEntry(_:to:)` / `extract(to:)` / `isEncrypted`，`ZipArchiveReader` 作为实现之一
  - 验：现有 zip 浏览用例全部通过（回归基线）
  - 注意：保持 `FiloCore` 不依赖 SwiftUI（AGENTS.md 约束），协议放 Core 层

- [x] **B2 新增 `SevenZipBackend`**
  - 改：`7zz l -slt` 一次取全表建虚拟目录树（一次进程，不要逐层调用）；单条目用 `7zz e -so -- <path>` 流式管道到预览缓存
  - 验：5 万条目的大 7z 能秒开目录；预览单个 200 MB 条目内存不爆
  - 注意：`-slt` 输出解析要按 `----------` 分段（可复用 `ArchiveExtractor.swift:194` 的 `parseSevenZipSLT`）；条目名含 `\n` 或 `=` 时用 `Path = ` 前缀整行取值；进程要能被 `Task.cancel` 终止

- [x] **B3 UI 去扩展名判断**
  - 改：`MainWindowView.swift:619`、`EditableAddressBarView.swift:270`、`EditableAddressBarView.swift:327`、`ArchiveExtractor.swift:103`、`PayloadParser.swift:305` 统一走 `capability(for:)`
  - 验：任意可选格式的双击 / 地址栏回车 / 拖入 行为一致
  - 注意：改完 grep 一遍 `browseableZipExtensions`，应只剩定义处

- [x] **B4 分卷识别**
  - 改：`.001` / `.r00` / `.part1.rar` / `.z01` 自动定位同组首个分卷；解压时只传首个卷
  - 验：三套分卷样本各解一次，内容完整
  - 注意：7zz 对 RAR 多卷要求按顺序传参或指向首卷，需实测；缺卷要报明确错误（缺哪个卷）

- [x] **B5 归档内条目预览缓存**
  - 改：`ArchivePreviewCache` 接入 backend，按「归档 inode + 条目路径 + mtime」做 key
  - 验：同一图片反复预览不重复解压；归档被外部修改后缓存失效
  - 注意：有界缓存 + 明确上限（AGENTS.md 要求），`prepareForReuse` 侧要取消在途请求

- [x] **B6 加密条目浏览体验**
  - 改：现在 `ZipArchiveReader.swift:286` 直接抛 `encryptedEntry`，改为可输入密码后索引加密条目的目录结构（AES-256 ZIP 的条目名通常不加密，可先展示列表）
  - 验：加密 7z 能列出文件名，输入密码后可预览
  - 注意：密码只走 stdin（现有实现正确，不要改成 argv），且不得进日志/错误信息（`sanitize` 已做，保持）

---

## C. 隐患清单（与格式扩展强相关，独立于 A/B）

- [x] **C1 格式判定分散在多处，必然漏改**
  - 现状：`FileItem.swift:81`、`FileItem.swift:82`、`ArchiveExtractor.swift:49`、`LightningSearchEngine.swift:37`、`MainWindowView.swift:619`、`EditableAddressBarView.swift:270/327`、`PayloadParser.swift:305`
  - 处理：A1 的注册表落地后，删掉这些散落判断；加一条单测「注册表可选格式数 ≥ N」防回退

- [x] **C2 引擎能力硬编码，版本漂移**
  - 现状：白名单写死 20 个扩展名，与实际 7zz 能力（40+）脱节
  - 处理：启动时执行一次 `7zz i`，解析 Formats 段缓存成能力表（进程内 + 磁盘缓存，带 7zz 版本号作 key）；注册表用它做可用性校验，引擎不支持时给出「需要升级 7zz」而非沉默失败

- [x] **C3 超时不分级**
  - 现状：`ArchiveExtractor.swift:121` 浏览与解压共用 300s
  - 处理：列目录 5–10s、单条目读取 30s、整包解压按体积估算（如 `max(300, size/20MB/s)`）；超时后要 kill 子进程并清理半成品

- [x] **C4 解压安全：路径穿越 / 绝对路径 / 符号链接逃逸**
  - 现状：直接交给 `7zz` / `tar` 解到目标目录，未做产物校验
  - 处理：解压后或流式写入时校验每个目标路径的 realpath 必须落在目标目录内；拒绝含 `..` 的条目名；对 tar 的符号链接/硬链接做二次校验；7zz 有 `-snl-` 之类开关需实测确认
  - 验：构造含 `../../etc/passwd`、绝对路径、指向 `/` 的符号链接的恶意包共 3 例，全部被拒绝且不留残余

- [x] **C5 zip bomb / 解压炸弹阈值**
  - 处理：解压前读总 uncompressed size 与条目数，压缩比 > 1000:1 或总量超过「目标卷剩余空间 × 0.9」时要求确认；条目数 > 100 万直接拒绝
  - 验：构造 1 GB 全零压缩包，应提示而非直接写盘

- [x] **C6 密码传递方式（保持）**
  - 现状：`ArchiveExtractor` 走 stdin，`ArchiveCompressor` 走 `forkpty`，均未用命令行明文 —— 符合 AGENTS.md
  - 处理：新增 backend 时保持一致；review 时 grep `-p` 防止回退

- [x] **C7 归档内文件名编码（中文乱码）**
  - 现状：zip 里 GBK 文件名会显示为乱码（Windows 打包常见）
  - 处理：条目名 UTF-8 解码失败时回退 GB18030；7zz 侧可试 `-mcp=936`；给「按 GBK 重新解码」的开关
  - 验：找一个 Windows 打的含中文文件名的 zip，显示正常

- [x] **C8 磁盘空间预检**
  - 现状：解压前不检查剩余空间；例如 5.4 GB 的 7z 解出 12 GB 产物
  - 处理：解压前用 `URLResourceValues.volumeAvailableCapacityForImportantUsage` + 头部声明的大小做预检，不足时提前提示
  - 注意：压缩流（gz/xz）拿不到总大小，只能边写边检查，写到 90% 阈值时中止并回滚

- [x] **C9 取消与清理**
  - 现状：`ArchiveExtractor.extract` 失败会删掉自己建的子目录（`:143-147`），但已部分写入目标目录的情况没有回滚
  - 处理：解压到临时目录再原子移动/subfolder 落位；取消时删临时目录，避免留半成品

- [x] **C10 解压后索引刷新**
  - 处理：走 `TabManager.reloadTabs(affectedDirectories:)` + `LocalFileIndex.upsert`，不要全量重建（AGENTS.md 要求）
  - 验：解出 1 万个文件后，当前标签页局部刷新且搜索立即可见

- [x] **C11 沙盒与临时目录**
  - 处理：临时目录放 `FileManager.default.temporaryDirectory` 下的专属子目录，退出时清理；`--sandbox` 构建下验证 dmg 挂载、7zz 子进程、`hdiutil` 均可用

- [x] **C12 大归档的条目数性能**
  - 处理：条目数 > 5 万时虚拟树分批构建 + 列表分页；`-slt` 输出边读边解析（不要 `readDataToEndOfFile` 一次性拿几百 MB）

---

## D. 验收清单（每批收尾跑一遍）

- [x] `./Scripts/build-app.sh --test` 通过
- [x] `./Scripts/test.sh` 通过，`Tests/FiloTests/FiloCoreTests.swift` 覆盖新增格式的识别与解压
- [ ] 冒烟矩阵：zip / 7z / rar / tar.gz / iso / dmg / epub / 加密 zip 各 1 例（单测已覆盖 zip / 7z / tar.gz / iso / dmg / epub / 加密 7z；待人工补充真实 rar 与加密 zip 实机冒烟）
- [x] 恶意样本矩阵：路径穿越、绝对路径、符号链接逃逸、zip bomb 共 4 例全部被拒
- [x] 中文文件名 zip（GBK）显示正常
- [ ] 无 7zz 的降级路径仍可用（临时改名 `Contents/Helpers/7zz` 复测）
- [x] `grep -rn "browseableZipExtensions" Filo` 仅剩定义处

---

## E. 建议执行顺序

1. **A1 → A2 → A5**（注册表 + 白名单 + 分流）：一天内拿到 20+ 格式可用、ISO/VHD 可直进。
2. **A4**（dmg 原生挂载）：macOS 用户体感提升最大的一步。
3. **B1 → B2 → B3**（backend + 7z 浏览）：消除「rar/7z 必须先解压」的断层。
4. **C4 → C5 → C8**（安全与空间预检）：在格式面扩大后必须前置，否则等于放大攻击面。
5. **C1 → C2 → C3**（判定归一、能力探测、超时分级）：纯工程债，越晚改成本越高。

不在本清单范围：需要自研解析引擎才能支持、且与「macOS 本地文件浏览器」定位无关的格式（如 EROFS、Android boot 镜像、UBI/JFFS2 等），不排期。