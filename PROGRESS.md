# DotSay 项目进度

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
