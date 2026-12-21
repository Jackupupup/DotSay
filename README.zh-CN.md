<div align="center">

<img src="docs/icon.png" width="96" height="96" alt="DotSay 图标" />

# DotSay

**极致精简、非常轻量的纯原生 macOS 语音输入工具，只安静常驻在菜单栏。**

[English](README.md) | [简体中文](README.zh-CN.md)

![macOS 13+](https://img.shields.io/badge/macOS-13.0%2B-000000?logo=apple)
![Universal Binary](https://img.shields.io/badge/Arch-Apple%20Silicon%20%26%20Intel-4A4A4A)
![Pure Swift](https://img.shields.io/badge/Swift-Pure%20Native-F05138?logo=swift&logoColor=white)
![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)

</div>

---

## 为什么做 DotSay？

现在的语音输入软件往往越做越重——动辄 Electron 壳、几个 GB 的本地模型、还要登录账号或订阅收费。**DotSay 选择反其道而行之：**

- **极致精简，没有花里胡哨**：没有 Dock 图标，没有臃肿的主界面，也不捆绑多余功能。平时它只安静地待在菜单栏里，需要说话时才出现。
- **非常轻量，纯原生 Swift**：完全基于 Swift、AppKit 和 SwiftUI 开发。零 Electron、零 WebView、零内置 AI Agent，通用版（`arm64 + x86_64`）只有几 MB 大小，几乎不占内存。
- **100% 全云端，自带 API Key**：不用下载动辄数 GB 的本地语音模型，不吃内存、不转风扇，直接连接你自己信任的云端接口。
- **注重隐私，空闲零采集**：空闲时完全释放音频输入流（`0` 活跃麦克风采集）；不截屏、无需登录、无遥测、不弹 macOS 钥匙串授权窗；本地配置与历史记录均以 `0600` 权限存放。

---

## 核心功能

- **键盘 & 鼠标双触发**
  - 支持任意自定义快捷键（长按说话 / 单击切换）。
  - **罗技鼠标侧键免配置直连**：内置原生 HID++ `0x1b04` 临时分流与自愈机制，无需安装或修改 Logi Options+，默认「后退 / 前进」侧键即可直接按住说话。
  - 也支持通用鼠标按键触发（后退侧键、前进侧键、中键或自定义录制）。
- **多云端模型队列与自动容灾切换**
  - 在首页直接拖动排序，主模型超时、报错或有声却返回空结果时自动切换备用模型。
  - **内置 7 种语音识别（ASR）预设**：火山引擎豆包流式（`2.0` / `1.0`）、阿里云百炼（`qwen3-asr-flash`）、DeepSeek 官方语音、硅基流动（`SenseVoiceSmall` / `TeleSpeechASR`）、OpenAI、Groq 以及自定义 OpenAI 兼容接口。
  - **内置 13 种 AI 文本润色（LLM）预设**：阿里云百炼、火山方舟、DeepSeek、智谱 GLM、Kimi（月之暗面）、硅基流动、OpenAI、Google Gemini、Anthropic Claude（原生 Messages API）、xAI Grok、Groq、OpenRouter 以及自定义兼容接口。
- **极简悬浮流式胶囊**
  - 说话时实时展示识别文字（录音红光、AI 润色蓝光、失败或未识别到语音显示红色叉号）。
  - `150ms` 松手尾音缓冲，避免吞掉最后一个字。
  - 仅在内存中保留最近 1 次录音，菜单栏支持**重试上次转写**和**重新转写上一次录音**。
  - 当前没有聚焦可编辑输入框时，自动将结果复制到剪贴板（可在设置中关闭）。
- **自动收录个人词典**
  - 上屏后直接用键盘改错词，DotSay 会自动识别并收录到词替换表（支持 VS Code、Cursor 等 Electron 应用）。
  - 新词收录时悬浮胶囊停留 `4.5s`，并带有一键**撤回**图标按钮。
  - 词替换全程在本地执行，不会把越来越长的静态词表硬塞进大模型 System Prompt。
- **克制但顺手的日常细节**
  - 本地可搜索历史记录（最多保留 **500** 条），支持一键复制与展开「对比原文」；菜单栏快捷展示最近 10 条。
  - **9 种响度归一化的内置提示音**，开始/结束音独立可选，音量可自由调节。
  - 录音期间系统音量余弦曲线平滑压低/静音，结束自动恢复。
  - 内置 **3 步首次启动引导页**，轻松完成权限授权与试说体验。
  - 支持开机自启动（`SMAppService`）。

---

## 安装与首次打开

1. 前往 [Releases](https://github.com/Jackupupup/DotSay/releases/latest) 下载 **`DotSay-0.1.0-macOS-Universal.dmg`**（兼容 Apple Silicon 与 Intel Mac，macOS 13+）。
2. 双击打开 DMG，将 **`DotSay.app`** 拖入 **`Applications（应用程序）`**。
3. **首次打开提示说明**：本开源版本采用 **ad-hoc 签名**（暂未购买 Apple 开发者证书公证）。若 macOS 提示「无法验证开发者」或「已损坏」，在「终端」执行以下命令后重新双击打开即可：
   ```bash
   xattr -cr /Applications/DotSay.app
   ```
   （也可以在「系统设置 → 隐私与安全性」底部点击「仍要打开」。）
4. 启动后按 3 步引导授予三项系统权限：
   - **麦克风**：仅在触发语音输入时按需采集
   - **输入监控**：监听全局快捷键与鼠标侧键
   - **辅助功能**：自动上屏文本及可选的改词自动收录
5. 打开设置「**模型**」页，填入你自己的云端 API Key 即可开始使用。

---

## 本地数据与隐私

所有配置与历史记录仅保存在你的 Mac 本地：

| 文件 | 路径 | 权限 |
| :--- | :--- | :--- |
| 配置与 API Key | `~/Library/Application Support/DotSay/config.json` | `0600` |
| 历史转写记录 | `~/Library/Application Support/DotSay/history.json` | `0600` |

音频与文本**仅**通过加密通道（`https://` / `wss://`）发送给你自己配置并启用的云端 API 接口。可选的「智能上下文」（活动应用名与光标前后文本）**默认关闭**；即使在「设置 → 通用」手动开启，也会自动跳过密码框、密码管理器、终端以及 `.env`、`.pem`、`.key` 等敏感窗口。

---

## 从源码构建

仅需安装 **Apple Command Line Tools**（无需安装完整的 `Xcode.app`），系统要求 macOS 13+：

```bash
# 运行单元测试（Swift Testing）
swift test

# 构建通用版（arm64 + x86_64）.app
./scripts/build_app.sh

# 仅构建本机架构（开发调试更快）
./scripts/build_app.sh --native

# 打包 ad-hoc 签名的通用版 .dmg 并输出 SHA-256 校验值
./scripts/build_dmg.sh
```

> `./scripts/build_app.sh` 会在本机存在 `Apple Development` 证书时自动用于签名（重编后系统权限不丢失），否则自动回退为 ad-hoc 签名（`-`）。`./scripts/build_dmg.sh` 会在打包前强制将暂存的 App 重新签名为 ad-hoc（`-`），确保分发包不包含个人签名身份。

---

## 开源协议

基于 [MIT License](LICENSE) 开源。
