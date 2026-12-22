# Deadliner for macOS

Deadliner，一款简洁高效的 Deadline 记录管理软件。这是它的 macOS 原生客户端，基于 SwiftUI 开发，与手机端共用 [DeadlinerCore](https://github.com/DeadlinerStudio/DeadlinerCore)：数据库、同步和业务规则来自 Core。Mac 端还负责本地权限、写入前核对、同步兼容和系统集成。

### 相关项目

- [**DeadlinerCore**](https://github.com/DeadlinerStudio/DeadlinerCore)：Deadliner 跨平台核心（Kotlin Multiplatform），各端共用的数据、同步与业务规则
- [**Deadliner**](https://github.com/DeadlinerStudio/Deadliner)：**Android** 客户端
- [**Deadliner-iOS**](https://github.com/DeadlinerStudio/Deadliner-iOS)：基于 SwiftUI 开发的 **iOS** 客户端
- [**DeadlinerNEXT**](https://github.com/DeadlinerStudio/DeadlinerNEXT)：基于 ArkTS 开发的**原生鸿蒙**客户端
- [**Deadliner-Client**](https://github.com/DeadlinerStudio/Deadliner-Client)：基于 Electron + React 的旧版桌面客户端

## 下载

目前暂不提供预编译的安装包，新版本发布后会放在 [Releases](../../releases) 页面。现在可以按下面的[从源码构建](#从源码构建)自行构建，适用于 Apple Silicon Mac，macOS 14 及以上。

Liquid Glass 与侧栏下的顶部浮光需要 macOS 26；更早的系统使用毛玻璃效果，功能相同。

## 功能

- **今天**（打开应用时的首页）：进行中的任务按已逾期、今天到期、其他进行中、尚未开始分组，旁边是今天要打卡的习惯与周期目标
- **任务**：新建、编辑、完成、放弃、归档、删除、标星、延期；子任务与分类
- **列表**：单列 / 双列 / 三列；搜索（含归档中的匹配）、按一个或多个分类筛选、排序
- **统一搜索**（⇧⌘F）：在灵感、任务、习惯和归档里一起查找，结果上直接完成、打卡、恢复或删除
- **多选操作**：工具栏「选择」或按住 ⌘ 点按卡片，批量完成（习惯为打卡）、归档、删除
- **任务分享** 默认 v1 链接保留名称、时间、备注、星标和子任务。向 Android 客户端发送时，对有截止时间的任务选「复制 Android v6 链接…」，确认后只带标题、本地截止时间（到分钟）和备注。Mac 可读两种版本。⇧⌘V 可手动导入，自动识别剪贴板默认关闭。
- **分类详情**：在「筛选 → 分类详情」中查看每个分类里的任务与习惯，可以直接完成、打卡、编辑或恢复
- **任务详情**：点按卡片查看时间进度、备注与子任务（子任务可直接勾选、添加、修改和删除），也可以完成、延期、放弃、归档或分享
- **系统日历**：把任务添加到日历（可选日历、起止时间和提醒），或从日历事件导入任务（可排除不需要的日历）
- **快捷指令**：新建任务、创建灵感、打开新建任务、导入分享链接
- **Lifi AI**（包含 Lifi 的构建）：对话助手（⌘L）安排任务、建立习惯、回答关于任务的问题；快速添加（⌥⌘N）一句话识别任务或习惯，时间、分类、重复、提醒和备注点一下就能改；记忆管理
- **习惯**：今日完成度、一周日期条、打卡（勾选型 / 计量型）、艾宾浩斯复习；「全部习惯」列出所有进行中的习惯并说明今天为什么不用打卡
- **灵感** 按 ⇧⌘I 或从菜单栏面板随手记，写了一半的草稿会保留到退出应用。可以直接整理或用 AI 整理成任务、习惯，几条也可以合并。若旧版整理后没找到目标，先在任务和习惯中搜索，再到「灵感 → 已整理」恢复原文。恢复只把未删除的原条目放回未整理列表，不删除已创建的任务或习惯。
- **概览** 包含总览、任务统计、趋势、月度回顾与统计卡片导出，可选全部时间、任意月份（‹ › 翻月）或任意起止日期；专注时长、时间投入、较上月同期、日历当天明细
- **专注**：从专注页、菜单栏、右键菜单或任务、习惯的窗口开始倒计时 / 正计时，计时窗可置顶，菜单栏显示计时；习惯专注结束后可以顺手打卡；查看近 7 天的时长、时间投入和各设备同步过来的专注记录，调整时长（只能改短）或删除记录
- **归档** 支持搜索、恢复和删除。归档页默认展示最近 30 天内归档的任务，可切换为全部。自动归档默认关闭，启用后只处理完成已超过所选整天数的任务。
- **WebDAV 同步** 与手机端共用同步文件，支持双向同步和后台间隔设置。「仅手动」关闭后台周期定时器，前台自动同步、唤醒与网络重试仍可能运行。要停止同步请关闭开关并保存。
- **通知**：任务临近到期（提前时间可选）、到期时与习惯打卡提醒，点开直接看到对应的任务或那一天的习惯，习惯可以在提醒上打卡；任务完成、改期后，已弹出的提醒自动收回；每日摘要通知
- **登录时打开**：在 **设置 → 通用** 中开启，登录后在后台运行，不弹出主窗口
- **备份**：导出 / 导入与手机端同一格式的完整备份
- **菜单栏**：四种显示样式；面板内查看任务、习惯与专注，概况数据、即将到期范围（含自定义日期）、专注图表方向都可以自定义
- **个人资料与引导**：侧栏显示头像和昵称（昵称同步）；首次启动有新手引导
- **外观**：浅色 / 深色 / 跟随系统、15 种主题色、顶部浮光、衬线字体、显示大小、完成时的彩带动画
- **CLI 任务（只读）** 可用本机连接码读取任务列表，支持搜索和重新连接。有相应启动脚本时还可以启动本机 CLI。
- **可访问性** 任务、习惯等卡片聚焦后支持 Return 和空格，提供辅助功能操作。

## 截图

<img src="./assets/tasks-light.png" alt="任务" width="100%" />
<img src="./assets/habits-dark.png" alt="习惯（深色）" width="100%" />
<img src="./assets/menubar-light.png" alt="菜单栏面板" width="49%" /><img src="./assets/menubar-dark.png" alt="菜单栏面板（深色）" width="49%" />

截图由测试 `TaskListSnapshotTests.testRenderReadmeScreenshots` 用示例数据生成。

## 技术栈

- **Swift 6** / **SwiftUI**，macOS 14+，Apple Silicon
- **DeadlinerCore**（Kotlin Multiplatform）：以 macOS framework 链接，提供数据库、同步、通知计划与统计
- **Swift Charts**：概览图表
- **UserNotifications**、**Security（钥匙串）**、**Network**
- **XcodeGen**：由 `project.yml` 生成 Xcode 工程

## 使用说明

1. 第一次打开可直接在本机使用。要和手机同步，在 **设置 → 同步** 填写一致的 HTTPS 服务器目录、用户名和应用密码。检测服务器会尝试写入并清理随机测试文件，清理失败时请留意提示。
2. 保存并启用时先预检云端文件。文件通过基本格式检查后会保存一份本地副本，404 时另行询问是否新建。换账号或重新检测后，旧确认失效。缺少应用密码时仍会保存表单，之前已连接的账号可能继续运行，切换前可先关闭旧同步并保存。
3. 点工具栏的 **+** 或按 ⌘N 新建任务；悬停在卡片上可以完成，右键菜单里有更多操作。
4. 在 **设置 → 通知** 中开启提醒，在 **设置 → 菜单栏** 中自定义菜单栏图标与面板。

快捷键：⌘N 新建任务、⌥⌘N 快速添加、⇧⌘I 记灵感、⌘L Lifi AI、⌘F 搜索当前页面、⇧⌘F 搜索全部内容、⌘R 立即同步、⇧⌘V 从剪贴板导入分享链接、⌘1～⌘8 切换页面、⌘, 设置；概览中 ⌘← / ⌘→ 切换月份。

## 从源码构建

需要：Xcode 27.2（完成 `sudo xcodebuild -runFirstLaunch`）、XcodeGen（`brew install xcodegen`）和 Python 3。首次构建会下载锁定的 macOS ARM64 framework。

```bash
scripts/build-core.sh debug      # 安装锁定的 Frameworks/Shared.framework
xcodegen generate                # 由 project.yml 生成 DeadlinerMac.xcodeproj
xcodebuild -project DeadlinerMac.xcodeproj -scheme DeadlinerMac \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath build/DerivedData test
scripts/package.sh ../Deadliner-for-macOS-package   # 打包 DMG 与 ZIP（临时签名，构建目录在 ~/Library/Caches）
```

在 Xcode 里构建时，第一步会自动运行 `scripts/build-core.sh`，避免打进旧版本的 Core。

**Core 的接入方式**

开发机首次构建前运行 `gh auth login -h github.com -s read:packages`。已登录时运行
`gh auth refresh -h github.com -s read:packages`。账号需有组织 Core 包的 Read 权限。
IDE 会读取 GitHub CLI 已保存的登录。也可通过环境变量 `GHCR_USERNAME` 和
`GHCR_TOKEN` 提供本人具有 `read:packages` 的 classic PAT。

- 默认构建校验 `core-package.lock.json` 中的版本和 SHA-256。
- 本地调试 Core 可设置 `DEADLINER_CORE_SOURCE=local`，安装 JDK 21。此模式下 Core 位置默认为 `../DeadlinerCore`，可以用 `DEADLINER_CORE_DIR` 指定。
- Mac 端依赖的 Core 改动都已合并到 DeadlinerCore 的 `main` 分支，组织发布的 Core 包已包含：
  `Ios*StateBridge`、`IosLifiCore`、`IosQuickAddBridge` 移到 `appleMain` 供 macOS 使用（[#1](https://github.com/DeadlinerStudio/DeadlinerCore/pull/1)、[#6](https://github.com/DeadlinerStudio/DeadlinerCore/pull/6)），
  导入无效备份时报错而不退出（[#2](https://github.com/DeadlinerStudio/DeadlinerCore/pull/2)），同步时不再用「未命名分类」覆盖分类（[#3](https://github.com/DeadlinerStudio/DeadlinerCore/pull/3)），
  按日期范围读取概览统计（[#4](https://github.com/DeadlinerStudio/DeadlinerCore/pull/4)），Core 日志写入诊断文件、云端已是最新时不重复上传（[#7](https://github.com/DeadlinerStudio/DeadlinerCore/pull/7)）。
  升级 Core 时把新版本号与 manifest 摘要一起写入 `core-package.lock.json`。
- 私有包中的预编译 Framework 已包含 LiFi。在源码模式下，`DEADLINER_LIFI_MODE=private` 使用已安装的私有实现，`stub` 可在只有公共 Core 源码的工作区编译。
- 构建前可统一设置：

  ```bash
  export DEADLINER_CORE_SOURCE=local
  export DEADLINER_CORE_DIR="/Users/aritxonly/Codes/ProjectDeadliner/DeadlinerCore"
  export DEADLINER_LIFI_MODE=private
  ```

  IDE 从 Finder 启动时不一定继承 shell 环境；同级目录布局无需配置路径，Xcode 也可在 Build Settings 中设置同名变量。
- `scripts/deadliner-mac.init.gradle` 在构建时为 Core 加上 macOS framework 导出，不修改 Core 的文件。
- Core 中用 `require()` 校验的数据（习惯周期、目标、记录方式、WebDAV 地址）在交给 Core 之前先在 Swift 中检查，避免未捕获的 Kotlin 异常导致崩溃。

**测试**：单元测试运行在独立的「Deadliner Test Host」（`com.deadliner.macos.testhost`），与正式应用的设置、钥匙串和数据完全分开，测试中不会连接 WebDAV。

| 目录 | 内容 |
|---|---|
| `Sources/App` | 应用入口、AppModel、侧栏 |
| `Sources/Core` | Core 容器、时间格式、数据目录 |
| `Sources/Stores` | 订阅层（Core 状态 → Swift 值类型）与写入命令 |
| `Sources/Sync` | WebDAV 设置、钥匙串、检测服务器、云端备份、本机备份、同步控制 |
| `Sources/Notifications` | 通知（Core `NotificationGateway` 的 Mac 实现） |
| `Sources/Features` | 各页面与编辑器 |
| `Sources/MenuBar` | 菜单栏项目与面板 |
| `Sources/Theme` | 调色板、主题色、玻璃兼容层、浮光、卡片布局 |

## 数据与隐私

- 正式应用启用 App Sandbox，默认目录为 `~/Library/Containers/com.deadliner.macos/Data/Library/Application Support/com.deadliner.macos/`。与旧版 Electron 客户端数据隔离。启动时会检查 SQLite 完整性、版本和必要字段。若无法打开，先保留整个数据目录及日志、WAL 等附属文件，不要覆盖原库。
- 导入备份会替换本机数据。导入前的副本放在 `local-backups/`，启用同步前下载的云端文件放在 `cloud-backups/`。导出的 JSON、统计图片和分享链接可能含个人信息，持有链接的人可读取分享内容。只向预期接收者发送。在开启同步的环境中恢复旧数据前，请先确认同步状态和备份来源。
- WebDAV 启用后会与所填服务器双向交换数据。应用密码与 AI 密钥使用钥匙串。服务器地址不能携带用户名、密码、查询串或片段。手动点「检查更新」会从 GitHub 读取此项目的公开发布信息。
- 日历权限由用户主动请求。导入前会重查整批事件。标题、时间、所属日历或备注变化时需要重新选择。权限撤销会清空待选列表。全天事件按实际占用的日期范围显示。授权后，标准和完整样式的「今天」会读取未排除日历中的当天日程。主动请求 Lifi 今日建议时会重新检查日历读取权限，并发送日程标题和时间。导入事件可将事件备注带入任务。写入系统日历时可能包含任务备注和子任务。
- 启用并使用 Lifi、AI 快速识别或月报时，相应输入、获准读取的内容或统计会发给你配置的服务。切换服务、模型或密钥后，会话会轮换，自动批准读取与静默添加关闭。原有画像和记忆片段仍可用于后续对话，切换前请在记忆管理中检查。关闭相关开关可停用相应功能。
- Lifi 的当前对话和最近 40 段历史对话保存在本机数据库中，不同步，也不进入备份文件。历史对话只能查看，不会再发给 AI 服务。可在对话窗口的「对话历史」中逐段删除，或在 Lifi 设置中全部清空。
- 读取任务需要许可。若 Core 要求本次询问（`AskUser`），先前的自动确认设置不生效。禁止执行（`Never`）会结束本轮。改期始终需逐次确认。创建任务或习惯默认显示卡片，只有明确开启静默添加后才可自动创建。单轮多个同标题、同截止但不同备注的提案可能被当前 Core 提前截断。需要分别保留时可分轮提出并逐条核对。
- 通知内容和菜单栏可能展示任务名称。在系统设置中可控制提醒和通知预览。可选 CLI 窗口通过回环地址读任务，断开后清空本窗口的会话数据。

### 跨端同步兼容

当前锁定的 Core 使用 SQLite schema 9。`MacCoreContainer` 在同一个写连接上安装临时规则，关闭连接时清除。对已有同步版本的记录，离线编辑也会推进版本。通过同步预检后，宿主补齐历史版本滞后的记录，并在接收父项删除时同步处理时间不晚于该删除的子任务和打卡。不会批量清理旧库里已经隐藏的历史行，也不会新增持久表或更改 v6 文件结构。

同一实体仍按协议依次比较时间戳文本、计数器和设备号。已见过的时间戳在同毫秒写入或本机时钟回拨时由计数器区分。相互未见的设备若在同一秒写入不同精度的时间戳，文本顺序可能与实际先后相反。避免同时在两端编辑同一条记录，重新连接前保留备份。升级 Core 时需重跑 `CoreSmokeTests`、`SyncTests` 和 `SyncSafetyTests`，并复核兼容规则。

## 贡献

欢迎提交 Issue 或 Pull Request。界面文案计划与 iOS 端统一，之后迁移到各端共用的本地化层。

## 许可证

本项目基于 GNU 宽通用公共许可证（LGPL）2.1 版发布，或（由你选择）任何更高版本（`LGPL-2.1-or-later`），详情请参见 [LICENSE](LICENSE)。

依赖的 [DeadlinerCore](https://github.com/DeadlinerStudio/DeadlinerCore) 使用 MIT 许可证。

### 连接本机 CLI（只读原型）

在终端运行支持只读服务的 `deadliner serve`，从 Mac 的「前往 → CLI 任务（只读）」打开窗口并粘贴连接码。窗口每两秒检查同一 CLI profile 的任务更新，支持按标题或备注搜索。在另一个终端修改任务即可看到变化。关闭窗口或点「断开」结束读取，Ctrl+C 结束服务。常规任务页、菜单栏和提醒继续使用 Mac 自己的数据。

自动启动可通过 CLI 包的 `scripts/enable-macos-autostart.sh` 一次性配置。此后打开只读窗口会启动当前用户授权的 CLI 并连接，在断开或关闭时结束该服务。未配置启动器时可照常使用连接码。
