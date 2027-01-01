# DotSay 项目进度

> 按日期倒序记录实质性开发、重构、测试与发布节点。

## 2027-01-01 · 发布 v0.2.3（构建号 13）

- 版本号统一升级至 `0.2.3`（构建号 `13`）：`Resources/Info.plist`、`AppMetadata.swift`、`scripts/build_dmg.sh`。
- 包含自 `v0.2.2` 以来的功能与修复（`ead222a`、`1c108df`、`2475911`）：
  - **新增百炼模型预设**：`BailianNativeASR` 与 `ProviderCatalog` 支持 `qwen-audio-4-asr` 批量原生接口，并新增 `qwen-audio-4-asr-streaming`、`paraformer-realtime-v2` 流式预设。
  - **修复百炼流式 ASR WebSocket 协议**：对齐 Realtime 协议（`event_id`、`input_audio_format: "pcm"`、`turn_detection: null`、`session.finish` 与 `transcription.text` + `stash` 解析）和 Inference 双工协议（`streaming: "duplex"`、`task_group`/`task`/`function` 字段、热词权重映射、`output.sentence.text` 解析）；补齐错误事件解析与密钥脱敏、`task-started` 等待与超时/失败传播、音频缓冲与收尾流程。
  - **测试覆盖**：补充/更新单测与协议测试（169 项 / 21 个套件通过），并经本机实测确认正常。
- 产物：通用 DMG `DotSay-0.2.3-macOS-Universal.dmg`（`arm64` + `x86_64`，`minos 13.0` / `sdk 27.3`，ad-hoc + Hardened Runtime）。

## 2026-12-30 · 发布 v0.2.2（构建号 12）

- 版本号统一升级至 `0.2.2`（构建号 `12`）：`Resources/Info.plist`、`AppMetadata.swift`、`scripts/build_dmg.sh`。
- 包含自 `v0.2.1` 以来的修复与增强（`763abc8`）：
  - **润色提示词与热词透传修复**：`LLMCorrector` 改为完整透传组装后的 `systemPrompt` 与热词表（不再被 `.clean` / `nil` 覆盖），修复 `SettingsView` 中 `customPrompt` 绑定，并从设置页与引导页正确传递生效提示词。
  - **上下文防泄漏与防误删护栏**：清理失效的 `replaceAliases` / `sanitizeContextLeak` / `sanitizeOverDeletion` 辅助逻辑；在 `PolishPipeline` 接入光标与近期听写上下文防泄漏及防过度删减约束，并在 `ActiveContextReader` 中转义闭合 XML 标签；移除 `<context>` 中冗余的空提示词包裹，热词别名透传给 LLM、纯净正向词拆分给 ASR。
  - **ASR 上下文与非流式兜底接入**：豆包 `bigmodel_async` 启用 `enable_nonstream` 并透传热词与对话上下文；百炼流式、原生及 HTTP ASR 客户端统一注入 system 上下文消息；新增遵循隐私规则的内存级同应用 `RecentDictationMemory` 并通过 `ASRFailoverExecutor` 透传上下文。
  - **测试覆盖**：补充/更新单测与协议级测试。
- 产物：通用 DMG `DotSay-0.2.2-macOS-Universal.dmg`（`arm64` + `x86_64`，`minos 13.0` / `sdk 27.3`，ad-hoc + Hardened Runtime）。

## 2026-12-29 · 发布 v0.2.1（构建号 11）

- 版本号统一升级至 `0.2.1`（构建号 `11`）：`Resources/Info.plist`、`AppMetadata.swift`、`scripts/build_dmg.sh`。
- 包含自 `v0.2.0` 以来的改动：
  - 设置窗口按 Apple macOS HIG 复核并改回原生 `.preference` `NSToolbar` 与分组表单（`cef637f`）；
  - 精简 `SmartPaster` 粘贴轮询与阻塞等待、移除冗余应用名/Bundle ID 硬编码清单、清理 `LegacyCompatibility.swift` 与失效桩代码，补充 `AGENTS.md` / `CLAUDE.md`（`21a5829`）。
- 产物：通用 DMG `DotSay-0.2.1-macOS-Universal.dmg`（`arm64` + `x86_64`，`minos 13.0` / `sdk 27.3`，ad-hoc + Hardened Runtime）。

## 2026-12-29 · 精简粘贴轮询、冗余应用名单与失效桩代码并推送 main

- `main` 已快进合并 `Jackupupup/perf-investigate-slow-recognition` 的提交 `21a5829` 并推送至远端 `main`：
  - `SmartPaster.swift`：移除 `⌘V` 后的 `PasteObservation` 读回轮询与阻塞等待，发出粘贴按键后立即返回 `sent` 并在后台延迟恢复原剪贴板；仅在无输入框、焦点切走或按键发送失败等明确失败时复制兜底。
  - `AXTextReader.swift` / `ActiveContextReader.swift`：移除冗余的编辑器/远程桌面/Chromium Bundle ID 与敏感应用名硬编码清单，改为依赖系统控件属性、`app_mode_loader` 可执行文件特征与已有通用判定。
  - 清理 `LegacyCompatibility.swift`、`speculativePrePolish`、`prePolisher` 与 `hasFocusedEditableInput()` 等失效桩代码；新增工程原则 `AGENTS.md` 与 `CLAUDE.md`，同步更新 `README.md`、`README.en.md` 与 `DiagnosticLogStore.swift` 日志说明。
- 验证：`swift test` 159 项测试（20 个套件）全部通过（较之前 162 项减少 3 项已删除的 `PasteObservation` 单测）；`./scripts/build_app.sh --native` 构建签名并通过 SHA-256 校验，已覆盖安装至 `/Applications/DotSay.app`（`0.2.0` / 构建号 `10`），经本机实测确认正常。

## 2026-12-27 · UI 新版安装并推送 main

- 已将 `build/DotSay.app` 覆盖安装到 `/Applications/DotSay.app`，旧版备份在 `/tmp/DotSay.app-backup.4fw4j1/`。
- 已核对安装版与构建产物二进制 SHA-256 一致，签名验证通过，版本为 `0.2.0` / 构建号 `10`，运行进程路径为 `/Applications/DotSay.app/Contents/MacOS/DotSay`。
- UI 提交 `cef637f` 已推送到远端 `main`。

## 2026-12-27 · 设置窗口按 Apple macOS HIG 复核并改回原生 preference toolbar

- 以 `cua-driver` 重新核验工作区 `build/DotSay.app`（此后桌面检查统一使用 `cua-driver`）。
- 结合 Apple HIG「Settings」对 macOS 自定义设置窗口的要求，将 12-26 尝试的 `NavigationSplitView` 侧边栏导航改回不可自定义、固定可见、始终标示当前 pane 的原生 `NSToolbar`；保留分组表单、左对齐说明、模型列表选择与删除确认等改动。
- `SettingsWindowController.swift` 恢复 toolbar pane 选择和标题同步，窗口改为 `.titled + .closable`，禁用最小化 / 缩放，默认内容尺寸 `760×600`。
- 验证：`swift test` 162 项测试（20 个套件）全部通过；`./scripts/build_app.sh --native` 构建、签名校验通过。

## 2026-12-26 · 设置窗口侧边栏尝试与 Liquid Glass 链接修复（导航结构已于 12-27 改回原生 toolbar）

- 结合 `sosumi` MCP 核查 Apple 官方 HIG，重构 `SettingsView.swift` / `ModelEditorSheets.swift` / `OnboardingView.swift` / `PermissionRecoveryWindowController.swift` / `UpdateWindowController.swift` / `ShortcutRecorderView.swift` / `DiagnosticLogView.swift`：
  - 保留落地项：模型页拆分 `听写模型` / `AI 处理` / `AI 处理模型` 纯标题分组、所有 `Section(footer:)` 强制左对齐、`历史` 页原生 `NSSearchField`、模型列表底栏原生紧凑 `NSSegmentedControl`（`+ | −`）与删除二次 `.alert` 确认；
  - 关键构建修复：在 `scripts/build_app.sh` 中读取 `xcrun --sdk macosx --show-sdk-version` 并传入 `-Xlinker -platform_version -Xlinker macos -Xlinker 13.0 -Xlinker "$SDK_VERSION"`，保持 `minos 13.0` 同时写入 `sdk 27.3` 以启用 macOS 27 原生 Liquid Glass；
  - 仅在当时尝试的 `NavigationSplitView` 侧边栏已于 2026-12-27 改回原生 `NSToolbar`。
- 严格保持 `HUDPanelController.swift` 与 `LegacyCompatibility.swift` 零改动。验证：`swift test` 162 项（20 套件）全部通过。

## 2026-12-26 · v0.2.0 替换发布（含精简重构与 Apple HIG 界面）

- 核对 `albatross`（`a959c26`）与 `cichlid`（`e4728cc`）两个 worktree 均无未提交改动，提交已全部在本地 `main`。
- 清理 `scripts/build_dmg.sh`、`README.md`、`README.en.md` 中残留的本地离线模型（SenseVoice Small）说明；`swift test` 162 项测试（20 个套件）全部通过。
- 重新构建并挂载校验通用 DMG（`arm64` + `x86_64`，`minos 13.0`，ad-hoc + Hardened Runtime，版本号 `0.2.0` / 构建号 `10`，3.3 MB），推送 `main`、更新 `v0.2.0` 标签并替换 GitHub Release 资产与说明。

## 2026-12-26 · Apple HIG 原生界面减法重构

- 快进合入 `main`（`fbc5ca1`），严格保持 `HUDPanelController.swift` 与 `LegacyCompatibility.swift` 零改动，全程未使用 `@State` 与 `XCTest`。
- 4 批重构共修改 11 个文件（`+1175 / -2204` 行，净删 1029 行冗余装饰代码）：
  - **菜单栏与图标**：主菜单补齐 `设置… (⌘,)`，下拉菜单收敛为固定结构并去掉版本号后缀，状态栏非待机态图标改为在绘制回调内通过 `NSAppearance.currentDrawing()` 动态使用系统语义色。
  - **设置窗口与 6 个 Tab**：移除手绘顶部标签栏，改用原生 `NSToolbar`（`.preference` 样式，顺序 `模型 | 触发 | 通用 | 历史 | 日志 | 关于`）；`模型 / 触发 / 通用 / 关于` 迁入 `Form(.grouped)` + `LabeledContent`；`历史 / 日志` 改用 `List(.inset)` 与原生空态。
  - **模型弹窗与辅助窗口**：`ASRProfileEditorSheet` / `LLMProfileEditorSheet` 统一为原生 `List(.sidebar)` + `Form(.grouped)` + `DisclosureGroup("高级设置")`；清理已下线的 `LocalASR` UI 残影，引导页支持同厂商凭据复用。

## 2026-12-26 · v4 架构瘦身重构落地与缺陷返工

- 完成 Phase A 删除（移除本地 SenseVoice ABI、下载/推理模块、罗技私有 `LogitechHIDMonitor` 与停顿预润色模块）与 Phase B 输入层重构（新增 `InputTriggerRecognizer.swift`、独立线程 `GlobalInputMonitor` 精确吞键与自身注入事件标记）。
- 完成 Phase C/D 核心类型落地：`ModelCapabilities` 声明式能力表、百炼双 WebSocket 协议、v3 迁移备份、`PolishPreset` 四档整理、纯文本热词表、`LLMOutputGuard` 五重守卫与保护 URL/路径/邮箱/代码块的微排版；删除 Anthropic `/v1/messages` 分支与旧内核。
- 返工修复 clean/structured 守卫误杀、完整三档 Prompt、旧词典幂等补迁、百炼终稿等待与分片累加、普通键 repeat 误判 chorded。
- 验证：`swift test` 162 项、20 个 Suite 全部通过；native 签名版安装重启，当前 RSS 约 69 MB，配置 `0600`。

## 2026-12-26 · v0.2.0 首次发布

- `Resources/Info.plist`、`AppMetadata.swift` 和 `scripts/build_dmg.sh` 统一至 `v0.2.0`（构建号 `10`），180 项测试通过并发布通用 DMG；发布页仅保留首发 `v0.1.0` 与 `v0.2.0`，Git 标签与提交历史保留。

## 2026-12-26 · 上屏诊断日志、焦点判断与粘贴读回核对

- **上屏诊断日志**：新增「设置 → 日志」与 `DiagnosticLogStore.swift`（最近 500 条事件、`0600` 持久化至 `diagnostics.json`，不记录音频/正文/窗口标题/URL/密钥），支持查看、复制、导出、清空与「标记刚才未上屏」。
- **通用焦点判断与粘贴核对**：`AXTextReader.swift` 区分可编辑、明确不可编辑与焦点不明三态（焦点不明也尝试粘贴）；`SmartPaster.swift` 在 `⌘V` 后尝试读回核对（兼容富文本编辑器选区缺失/过期与空白等价），确认上屏后恢复原剪贴板，无法确认时静默保留剪贴板兜底并在日志标记 `sent_unverified` / `sent_unverified_clipboard_retained`，统一听写完成胶囊提示。
- 注：同期曾短暂试验的停顿预润色（`SpeculativeLLMPrePolisher.swift`）已于同日 v4 架构瘦身中移除。
