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
- **全云端，自带 API Key**：无需下载庞大语音包，不吃电脑性能、不转风扇，直接连接你自己信任的云端服务。
- **隐私优先**：不说话时不占用麦克风；无需登录、无数据追踪，配置与历史记录仅保存在本机。

---

## 核心功能

- **键盘 & 鼠标双触发**
  支持任意自定义快捷键或鼠标按键，提供长按说话与单击切换两种模式。
- **多服务商自由排序与自动切换**
  按优先级拖动排序，主服务出错或超时时自动切换到备用服务。
  - **语音识别**：内置火山豆包、阿里云百炼、DeepSeek、硅基流动、OpenAI、Groq 预设，也支持自定义 OpenAI 兼容接口。
  - **AI 文本润色**：内置阿里云百炼、火山方舟、DeepSeek、智谱 GLM、Kimi、硅基流动、OpenAI、Google Gemini、Anthropic Claude、xAI Grok、Groq、OpenRouter 预设，也支持自定义兼容接口。
- **极简悬浮胶囊**
  说话时实时显示识别文字与状态；支持从菜单栏一键重试或重新转写上次语音；当前未选中输入框时自动复制到剪贴板（可关闭）。
- **个人词典自动学习**
  上屏后直接修改错词会自动记住（自动跳过密码框、密码管理器、终端及 `.env` 等敏感窗口），新词收录支持一键撤回；词替换默认仅在本地生效，可选在「设置 → 词典」开启豆包云端热词上传。
- **顺手的日常细节**
  - 本地可搜索历史记录，支持对比原文与一键复制。
  - 多款内置提示音，开始/结束音独立可选，音量自由调节。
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
5. 打开设置「**模型**」页，填入你自己的云端 API Key 即可使用。

---

## 数据与隐私

所有配置、API Key 与转写历史仅保存在你的 Mac 本地（`~/Library/Application Support/DotSay/`，`0600` 权限）。音频与文本**仅**通过加密通道（`https://` / `wss://`）发送给你自己配置并启用的云端接口。可选的「智能上下文」（活动应用名与光标前后文本）与「豆包云端热词上传」均**默认关闭**；智能上下文与改词自动收录会自动跳过密码框、密码管理器、终端以及 `.env`、`.pem`、`.key` 等敏感窗口。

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
