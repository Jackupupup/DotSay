# DotSay 项目进度

## 2026-12-26

- 豆包流式听写支持停顿预润色，可在「设置 → 模型 → AI 处理模型」切换，默认开启。识别结束时，应用会检查最终文本是否仍与预润色内容匹配，再决定是否复用结果。
- 调整了 `DictationCoordinator.swift`、`AppConfig.swift`、`LLMCorrector.swift` 和 `SettingsView.swift`，新增 `SpeculativeLLMPrePolisher.swift` 和 `SpeculativePrePolishTests.swift`。
- 已构建并安装本地 arm64 Release 版。下一步通过实际听写对比开关前后的端到端耗时，并观察日志中的 `prePolish` 命中情况。
