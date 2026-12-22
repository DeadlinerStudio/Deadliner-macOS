# Deadliner for macOS：开发约定

SwiftUI 原生客户端，数据库、同步和业务规则来自 KMP 的 DeadlinerCore（`Shared.framework`）。用中文和用户交流；代码标识符保留英文。

## 必须遵守

- **推送、发布、开 PR 前要用户明确同意**（用户会说 "Push"）。提交信息和 PR 里不加署名行。
- **不改 Core 的接口**，非必要不增实体。Core 缺的能力先在 Mac 侧用已有接口实现，确实不行再提出来。
- **私有 Lifi 不外流**：仓库和 PR 里不能出现 Lifi Core 源码。打包产物默认含闭源 Lifi，只在本机安装，不上传、不发布。
- **测试不碰真实数据**：测试跑在独立的 Test Host（`com.deadliner.macos.testhost`），不连 WebDAV，不读正式应用的数据和钥匙串。
- **构建产物放本地**（`build/`、`~/Library/Caches/DeadlinerMacBuild`），不进仓库。
- 不读工作区里的 `private-fixtures`、`preexisting-mac-data-backup` 和任何 `.private/` 目录；日志、截图、文档里不出现用户的真实任务和凭据。
- 不替用户输入密码或 API Key；钥匙串弹窗由用户自己处理。

## 构建与测试

先清掉本地 Core 调试用的环境变量，让构建使用 `core-package.lock.json` 锁定的组织 Core 包（需要 `gh` 已登录且有 `read:packages`）：

```bash
unset DEADLINER_CORE_DIR DEADLINER_LIFI_MODE DEADLINER_CORE_SOURCE
xcodegen generate -q
xcodebuild -project DeadlinerMac.xcodeproj -scheme DeadlinerMac -destination 'platform=macOS' \
  -derivedDataPath ~/Library/Caches/DeadlinerMacBuild/DebugDerivedData \
  test -testLanguage zh-Hans -testRegion CN
```

- 英文界面使用 `-testLanguage en -testRegion US`。文案或布局改动要中英文各跑一遍。两种语言的文案、逻辑和截图测试都需通过。
- 只跑部分测试：加 `-only-testing:DeadlinerMacTests/<类名>`。
- 截图测试（`TaskListSnapshotTests`、`StatsShareTests`、`CaptureTests`、`FocusTimerTests`、`DatePickerTests`）的输出在
  `~/Library/Containers/com.deadliner.macos.testhost/Data/tmp/deadliner-snapshots/`。改了界面要打开截图逐张看，确认没有截断、溢出或重叠。

## 打包与本机安装

每轮开发完成、测试通过后，替换安装到 `/Applications`：

```bash
scripts/package.sh build/package
osascript -e 'tell application id "com.deadliner.macos" to quit'
```

等应用退出后，把旧版移到废纸篓（`find /Applications ~/Applications -maxdepth 1 -iname '*deadliner*.app' -exec trash {} \;`），再用 `ditto -x -k build/package/Deadliner-for-macOS-<版本>-arm64.zip /Applications` 解压安装并 `open`。

- 不强制结束应用。退出失败也照样替换，并提醒用户：新构建是临时签名，首次读取 WebDAV 密码时会弹钥匙串窗口，需要用户自己处理，然后 ⌘Q 重开。
- 最后 `/Applications` 里只留 `Deadliner for macOS.app`。

## 本地化

- 文案写中文，中文就是 key；英文在 `Resources/Localizable.xcstrings` 里补。
- 新增文案后：用 `SWIFT_EMIT_LOC_STRINGS=YES` 构建到单独的 `LocDerivedData`，再
  `xcstringstool sync --skip-marking-strings-stale` 把 key 同步进目录。
- 用 Python 改目录时保持格式：`json.dumps(data, ensure_ascii=False, indent=2) + "\n"`。英文撇号用直引号（doesn't）。
- 删掉不再使用的 key，别留过期条目。

## Windows 版同步

Windows 版（Compose Multiplatform Desktop）以本仓库为参考实现，在单独的对话里开发。交接资料放在仓库外的 `../../windows-workspace/handoff/`（本机文件夹，不在本仓库里），入口是其中的 `README.md`。

**改了 Mac 的功能、界面、文案、设置项或快捷键，完成时同步更新 `../../windows-workspace/handoff/`**：

- 改对应模块的规格（`specs/NN-*.md`）：数值、文案和行为都要改，「对齐验收清单」也要更新；如果 Windows 已经勾掉相关条目，把它们改回 `- [ ]`。
- 设计令牌变了，改 `design-tokens.json`。
- 在 `CHANGELOG.md` 记一行：日期、提交、改了什么、Windows 需要跟进什么。
- 界面或文案变了，运行 `scripts/export-windows-reference.sh`，输出到新的 `reference-时间戳/` 并在交接说明标注版本，保留 Windows 逐图比对所用的原始参考。可指定新目录及两份带同名截图清单的中文、英文测试日志。用 `python3 -B -m unittest discover -s scripts/tests` 复测导出保护。
