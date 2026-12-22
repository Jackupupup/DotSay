<div align="center">

<img src="docs/icon.png" width="96" height="96" alt="DotSay 图标" />

# DotSay

**极致精简、非常轻量的纯原生 macOS 语音输入工具，只安静常驻在菜单栏。**

[简体中文](README.md) | [English](README.en.md)

![macOS 13+](https://img.shields.io/badge/macOS-13.0%2B-000000?logo=apple)
![Apple Silicon & Intel](https://img.shields.io/badge/Arch-Apple%20Silicon%20%26%20Intel-4A4A4A)
![Pure Swift](https://img.shields.io/badge/Swift-Pure%20Native-F05138?logo=swift&logoColor=white)
![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)

</div>

---

## 为什么做 DotSay？

现在的语音输入工具往往越做越重——占用大量内存和硬盘空间，还要注册账号、按月订阅。**DotSay 选择反其道而行之：**

- **极致精简，安静无打扰**：没有 Dock 图标，没有臃肿主界面，只在菜单栏安静待命，说话时才出现。
- **纯原生轻量**：专为 macOS 原生打造，体积只有几 MB，平时几乎不占内存。
- **本地离线 + 自带 API Key 双模式**：支持按需下载轻量本地模型（SenseVoice Small，免费免 Key、完全离线识别），也可直接连接你自己信任的云端服务，不吃性能、精度更高。
- **隐私优先**：不说话时不占用麦克风；无需登录、无数据追踪，配置与历史记录仅保存在本机。

---

## 核心功能

- **键盘 & 鼠标双触发**
  支持任意自定义快捷键或鼠标按键，提供长按说话与单击切换两种模式。
- **多服务商自由排序与自动切换**
  按优先级拖动排序，主服务出错或超时时自动切换到备用服务。
  - **语音识别**：支持按需下载**本地离线模型（SenseVoice Small）**，同时内置火山豆包、阿里云百炼、DeepSeek、硅基流动、OpenAI、Groq 预设，也支持自定义 OpenAI 兼容接口。
  - **AI 文本润色**：内置阿里云百炼、火山方舟、DeepSeek、智谱 GLM、Kimi、硅基流动、OpenAI、Google Gemini、Anthropic Claude、xAI Grok、Groq、OpenRouter 预设，也支持自定义兼容接口。
- **极简悬浮胶囊**
  说话时实时显示识别文字与状态；支持从菜单栏一键重试或重新转写上次语音；当前未选中输入框时自动复制到剪贴板（可关闭）。
- **个人词典自动学习**
  上屏后直接修改错词会自动记住（自动跳过密码框、密码管理器、终端及 `.env` 等敏感窗口），新词收录支持一键撤回；个人词典规则在本地直接替换，启用 AI 润色时仅按句检索并附带最多 5 条命中的候选词，且改词审核也会借助已配置的 LLM 过滤日常错字（绝不整库上传，也不向云端语音识别接口上传热词）。
- **顺手的日常细节**
  - 本地可搜索历史记录，支持对比原文与一键复制。
  - 内置清爽提示音，支持开关与音量调节。
  - 说话时自动压低或静音系统声音，结束自动恢复。
  - 支持开机自启动。

---

## 安装与使用

1. 前往 [Releases](https://github.com/Jackupupup/DotSay/releases/latest) 下载最新的 `.dmg` 安装包（兼容 Apple Silicon 与 Intel Mac，macOS 13+）。
2. 打开 DMG，将 **`DotSay.app`** 拖入 **`应用程序`**。
3. **首次打开说明**：由于本开源版本暂未经过 Apple 公证，若 macOS 提示「无法验证开发者」或「已损坏」，在终端执行以下命令后重新打开即可：
   ```bash
   xattr -cr /Applications/DotSay.app
   ```
   （也可以在「系统设置 → 隐私与安全性」底部点击「仍要打开」。）
4. 启动后按引导授予三项系统权限：
   - **麦克风**：仅在触发语音输入时按需采集
   - **输入监控**：监听全局快捷键与鼠标按键
   - **辅助功能**：自动上屏文本及可选的改词学习
5. 打开设置「**模型**」页，下载免费的本地离线模型（SenseVoice Small），或填入你自己的云端 API Key 即可使用。

---

## 数据与隐私

所有配置、API Key 与转写历史仅保存在你的 Mac 本地（`~/Library/Application Support/DotSay/`，`0600` 权限）。

- **本地离线听写**：选择本地 SenseVoice Small 模型时，会按需从官方 `github.com/k2-fsa/sherpa-onnx` Release 下载约 168 MB 推理组件与模型（下载及每次加载均做固定 SHA-256 校验），语音识别全程在本机离线完成；但若同时启用了云端备用听写或云端 AI 润色，失败降级或润色时仍会向你配置的对应云端接口发送数据（如需 100% 离线，请关闭云端模型与 AI 处理）。
- **云端接口与个人词典**：音频与文本**仅**通过加密通道（`https://` / `wss://`）发送给你自己配置并启用的云端接口。云端语音识别不上传个人词典热词；启用 AI 润色时，校对请求仅附带与当前句子匹配的最多 5 条词典候选词，且改词自动学习会将修改前后的该句文本（不含敏感应用与敏感窗口）发送给已配置的 LLM 判断是否值得收录（关闭云端 AI 后全程纯本地离线）。
- **敏感内容保护**：可选的「智能上下文」（活动应用名与光标前后文本）**默认关闭**；智能上下文与改词自动收录会自动跳过密码框、密码管理器、终端以及 `.env`、`.pem`、`.key` 等敏感窗口。
- **自动检查更新**：默认开启「自动检查更新」（可在「设置 → 关于」关闭），启动后每 24 小时最多向 `https://api.github.com/repos/Jackupupup/DotSay/releases/latest` 发起一次无 Cookie 的 GET 请求；应用内更新仅在校验远端 SHA-256 摘要与代码签名通过后才允许安装。

---

## 从源码构建

仅需安装 **Apple Command Line Tools**（无需完整 `Xcode.app`），系统要求 macOS 13+：

```bash
# 运行单元测试
swift test

# 构建通用版（arm64 + x86_64）.app
./scripts/build_app.sh

# 仅构建本机架构（开发调试更快）
./scripts/build_app.sh --native

# 打包通用版 .dmg
./scripts/build_dmg.sh
```

---

## 开源协议

基于 [MIT License](LICENSE) 开源。
