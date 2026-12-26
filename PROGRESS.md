# DotSay 项目进度

## 2026-12-26 · v0.2.0 替换发布（含精简重构与 Apple HIG 界面）

- 核对 `albatross`（`a959c26`）与 `cichlid`（`e4728cc`）两个 worktree 均无未提交改动，提交已全部在本地 `main`，无需额外合并。
- 清理 `scripts/build_dmg.sh`、`README.md`、`README.en.md` 中残留的本地离线模型（SenseVoice Small）说明；`swift test` 162 项测试（20 个套件）全部通过。
- 重新构建并挂载校验通用 DMG（`arm64` + `x86_64`，`minos 13.0`，ad-hoc + Hardened Runtime，版本号 `0.2.0` / 构建号 `10`，3.3 MB），已备份上一版 `v0.2.0` DMG 与元数据至 `build/release-archive-v0.2.0-prev/`，推送 `main`、更新 `v0.2.0` 标签并替换 GitHub Release 资产与说明。

## 2026-12-26 · v0.2.0 发布

- 用户完成本地版测试后确认发布。`Resources/Info.plist`、`AppMetadata.swift` 和 `scripts/build_dmg.sh` 已统一至 `v0.2.0`，构建号为 `10`。
- `swift test` 的 180 项测试全部通过。已打包通用 DMG，并挂载验证签名、版本号、`arm64` 与 `x86_64` 架构及 macOS 13.0 最低部署版本。
- 本次发布页保留首发 `v0.1.0` 与 `v0.2.0`。中间版本的 Release 元数据和安装包已备份，Git 标签及提交历史继续保留。

## 2026-12-26 · 合并并安装本地测试版

- 将 `origin/main` 的粘贴确认与完成提示修复 `1feef35` 合入本地 `main`，保留上屏焦点兼容逻辑和双方进度记录。
- `swift test` 的 180 项测试全部通过。已构建并签名 arm64 Release，备份旧版后覆盖 `/Applications/DotSay.app` 并重新启动，校验了签名、运行路径和二进制一致性。
- 下一步由用户验证实际听写、上屏和完成提示，确认后再发布到 GitHub。

## 2026-12-26 · 统一听写完成提示

- 用户确认 Orca 正常，Gemini 编辑旧消息已自动输入，但系统未提供可读控件。发出粘贴后静默保留兜底副本，按耗时设置显示绿色勾，读回状态继续记录在日志。仅复制时显示复制提示。
- 调整 DictationCoordinator.swift、AppDelegate.swift、HUDPanelController.swift、两份 README 和 HUDTextScrollTests.swift。177 项测试通过。已备份、安装并重启本机签名版，核对安装二进制一致。
- 待验证 Gemini 编辑旧消息时新版胶囊的实际显示。

## 2026-12-26 · 富文本编辑器上屏确认

- Orca 的实际听写同时出现已确认和无法确认的记录。改善 `SmartPaster.swift` 的读回核对，兼容富文本编辑器缺失或过期的选区，以及等价的换行和空格。需在同一编辑器检测到与完整听写结果匹配的文字变化才认定上屏。无法确认时保留兜底，并记录不含正文的原因。
- `SmartPasterInjectionTests.swift` 覆盖选区缺失、选区过期、富文本空白字符，以及旧文本已含听写内容时避免误判。
- 176 项测试通过。已安装并重启签名版 `/Applications/DotSay.app`，校验签名和安装二进制。下一步验证 Orca 对话框真实听写后的绿色勾。

## 2026-12-26 · 修正上屏胶囊警告

- 用户确认文字正常输入。Orca 对话框的日志显示 `sent_unverified_clipboard_retained`，原胶囊误用警告样式。听写和历史粘贴现在统一显示中性的「文字已保留在剪贴板」，实际粘贴或润色失败时继续显示警告。
- 更新 `HUDPanelController.swift`、`DictationCoordinator.swift`、`AppDelegate.swift` 和两份 README。
- 175 项测试通过。已安装并重启签名版 `/Applications/DotSay.app`，校验签名和安装二进制。下一步是在 Orca 真实听写时确认胶囊样式。

## 2026-12-26 · 粘贴确认与剪贴板兜底

- 模拟 ⌘V 后尽可能通过辅助功能核对原输入框的文字与选区。确认后恢复原剪贴板。开启兜底时，无法确认就保留听写结果并提示可手动粘贴。上屏期间用户新复制的内容优先保留。
- 更新 `SmartPaster.swift`、`DictationCoordinator.swift`、`AppDelegate.swift`、`DiagnosticLogStore.swift`、`SettingsView.swift`、两份 README 和 `SmartPasterInjectionTests.swift`。
- 175 项测试通过。已构建并签名 arm64 Release，安装到 `/Applications/DotSay.app` 后重新启动，校验签名与构建产物一致。旧版保留在系统临时目录。
- 下一步是在 Gemini 旧消息编辑框和 Orca 输入框中验证真实听写及日志里的 `verified` 或 `sent_unverified_clipboard_retained`。

## 2026-12-26 · 合并上屏焦点修复

- 合并本地 `main` 与 `origin/main`。在 `AXTextReader.swift` 保留 Spotlight、Siri 浮层和 Chromium 网页应用识别，其余应用采用可编辑、明确不可编辑和焦点不明三态判断。
- `DiagnosticLogStore.swift` 使用同一套应用识别规则记录诊断状态。`swift test` 的 175 项测试全部通过。
- 下一步在 Gemini 旧消息编辑框、Spotlight 和 Chromium 网页应用中验证实际粘贴。

## 2026-12-26 · 通用上屏焦点判断

- 本地诊断显示，Gemini 编辑旧消息时系统未返回焦点控件，旧逻辑因此跳过粘贴。改用通用判断，区分可编辑控件、明确的非文本控件和焦点不明。
- 焦点不明时也尝试粘贴。开启剪贴板兜底时，听写结果会留在剪贴板。诊断日志记录焦点判断和粘贴尝试，便于继续追踪不同应用中的反馈。
- 更新 `AXTextReader.swift`、`DictationCoordinator.swift`、`SmartPaster.swift`、`DiagnosticLogStore.swift`、`SettingsView.swift`、两份 README 和 `SmartPasterInjectionTests.swift`。
- 172 项测试通过。已构建并签名 arm64 Release，覆盖本地 `/Applications/DotSay.app` 后重新启动，校验安装的二进制与构建产物一致。旧版保留在系统临时目录。
- 下一步是在 Gemini 的旧消息编辑框及其他自定义编辑器中验证实际粘贴。

## 2026-12-26

- 豆包流式听写支持停顿预润色，可在「设置 → 模型 → AI 处理模型」切换，默认开启。识别结束时，应用会检查最终文本是否仍与预润色内容匹配，再决定是否复用结果。
- 调整了 `DictationCoordinator.swift`、`AppConfig.swift`、`LLMCorrector.swift` 和 `SettingsView.swift`，新增 `SpeculativeLLMPrePolisher.swift` 和 `SpeculativePrePolishTests.swift`。
- 已构建并安装本地 arm64 Release 版。下一步通过实际听写对比开关前后的端到端耗时，并观察日志中的 `prePolish` 命中情况。


## 2026-12-26 · 上屏诊断日志

- 新增「设置 → 日志」，支持本地查看、复制、导出、清空，以及「标记刚才未上屏」，供用户将失败操作与同一会话的诊断信息交给 AI 分析。
- `DiagnosticLogStore.swift` 自动保留最近 500 条事件并以 0600 权限持久化为 `diagnostics.json`；仅采集流程元数据，不记录音频、正文、输入框内容、窗口标题、URL 或密钥。
- `DictationCoordinator.swift` 记录录音请求/权限阻断/采集状态、识别结果字数、上屏前焦点判断及失败事件；`SmartPaster.swift` 记录 AX、Unicode、Cmd+V 和复制回退的具体路径。无法确认上屏的操作明确记为 `sent_unverified`。
- 新增 `DiagnosticLogView.swift`、`DiagnosticLogTests.swift`，调整 `SettingsView.swift`、`SettingsWindowController.swift`、`README.md`。
- 验证：`swift test` 全部 171 项通过（20 个测试套件），覆盖日志持久化、容量上限、重启清空、0600 权限、敏感格式过滤和存储失败可见性。
- 已运行 `./scripts/build_app.sh --native`，成功生成并验证签名的本机 arm64 Release 应用 `build/DotSay.app`。
- 下一步：在实际出现问题的应用中复现一次未上屏，标记后复制日志，结合 `recording_requested` 与 `delivery_decision` 的应用/控件信息定位焦点切换或输入框误判；Cmd+V 发送结果本身无法证明目标应用已接收。

- 按用户要求已将日志版替换至 `/Applications/DotSay.app` 并重新启动；已验证安装后签名、运行路径与构建产物 SHA-256 一致，原应用备份在系统临时目录。配置与历史记录未改动。
- 本次日志功能将提交并推送至远端 `main`，未发布 GitHub Release。

## 2026-12-26 · v4 重构施工落地

- 完成 Phase A 删除与 Phase B 输入层重构，加入 `InputTriggerRecognizer.swift`、独立线程事件 Tap 和自身注入事件标记。
- 完成 Phase C/D 核心类型落地，包括 `ModelCapabilities`、百炼双 WS 会话、v3 迁移备份、`PolishPreset`、纯文本热词表、`LLMOutputGuard` 与 URL/路径/邮箱/代码块保护的微排版。
- `swift test` 162 项通过，native 打包、签名校验和本机重启已完成，等待真机听写验收。

## 2026-12-26 · v4 重构施工落地

- 完成 Phase A 删除与 Phase B 输入层重构，加入 `InputTriggerRecognizer.swift`、独立线程事件 Tap 和自身注入事件标记。
- 完成 Phase C/D 核心类型落地，包括 `ModelCapabilities`、百炼双 WS 会话、v3 迁移备份、`PolishPreset`、纯文本热词表、`LLMOutputGuard` 与 URL/路径/邮箱/代码块保护的微排版。
- `swift test` 162 项通过，native 打包、签名校验和本机重启已完成，等待真机听写验收。

## 2026-12-26 · v4 缺陷返工与真机安装完成

- 返工接通三档 Prompt、LLM 五重守卫、微排版、百炼双 WebSocket 协议、热词迁移、同厂商凭据复用和输入层鲁棒性。
- 删除 Anthropic `/v1/messages` 分支与旧内核，设置页加入四档整理选择器、纯文本热词表和鼠标驱动说明。
- `swift test` 162 项、20 个 Suite 全部通过。native 签名版已覆盖安装并重启，当前 RSS 约 69 MB。

## 2026-12-26 · 最后 5 项缺陷返工完成

- 修复 clean/structured 守卫误杀、完整三档 Prompt、旧词典幂等补迁、百炼终稿等待与分片累加、普通键 repeat 误判 chorded。
- 新增去口水词/自我纠正、WS 时序、输入 repeat、备份词典补迁单测。`swift test` 162 项、20 个 Suite 全部通过。
- native 签名版已重新安装并重启，配置 `polishPreset=clean`、`llmPipeline.hotwords` 已迁入 1 条旧词条，配置权限 `0600`。

## 2026-12-26 · Apple HIG 原生界面减法重构

- 快进合入 `main`（`fbc5ca1`），严格保持 `HUDPanelController.swift`（录音胶囊）和 `LegacyCompatibility.swift`（旧配置解码兼容）零改动，全程未使用 `@State` 与 `XCTest`。
- 4 批重构共修改 11 个文件（`+1175 / -2204` 行，净删 1029 行冗余装饰代码）：
  - **菜单栏与图标**：主菜单补齐 `设置… (⌘,)`，下拉菜单收敛为固定结构并去掉版本号后缀，状态栏非待机态图标改为在绘制回调内通过 `NSAppearance.currentDrawing()` 动态使用系统语义色。
  - **设置窗口与 6 个 Tab**：移除手绘顶部标签栏，改用原生 `NSToolbar`（`.preference` 样式、`window.styleMask = [.titled, .closable]`、记忆上次 Tab、切页同步窗口标题，顺序 `模型 | 触发 | 通用 | 历史 | 日志 | 关于`）；`模型 / 触发 / 通用 / 关于` 全面迁入 `Form(.grouped)` + `LabeledContent`；`历史 / 日志` 改用 `List(.inset)` 与原生空态；键鼠录制器统一为语义色与标准字阶。
  - **模型弹窗与辅助窗口**：`ASRProfileEditorSheet` / `LLMProfileEditorSheet` 统一为 `660×480` 原生 `List(.sidebar)` + `Form(.grouped)` + `DisclosureGroup("高级设置")`；引导页、模型弹窗与设置页清理已下线的 `LocalASR` UI 残影（引导页传入 `existingProfiles` 启用同厂商凭据复用）；权限恢复窗与软件更新窗去除多余描边卡片、胶囊徽章与角标。
- 每批均通过 `./scripts/build_app.sh --native` 编译与 `codesign --verify` 签名校验（最新产物 `build/DotSay.app`，arm64 Release，27.64s）；下一步待用户安装验收浅/深色模式、各 Tab 与窗口交互。
