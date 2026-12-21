<div align="center">

<img src="docs/icon.png" width="96" height="96" alt="DotSay icon" />

# DotSay

**An ultra-minimal, featherweight, native macOS voice dictation app that lives quietly in your menu bar.**

[English](README.md) | [简体中文](README.zh-CN.md)

![macOS 13+](https://img.shields.io/badge/macOS-13.0%2B-000000?logo=apple)
![Universal Binary](https://img.shields.io/badge/Arch-Apple%20Silicon%20%26%20Intel-4A4A4A)
![Pure Swift](https://img.shields.io/badge/Swift-Pure%20Native-F05138?logo=swift&logoColor=white)
![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)

</div>

---

## Why DotSay?

Most voice dictation apps today feel heavy — bundled with Electron shells, gigabytes of local models, accounts, subscriptions, or bloated sidebars. **DotSay takes the opposite path:**

- **Ultra-minimal & quiet**: No Dock icon, no dashboard clutter, no gimmicks. It simply sits in your menu bar until you speak.
- **Featherweight native Swift**: Built 100% with Swift, AppKit, and SwiftUI. Zero Electron, zero WebView, zero bundled AI agents — just a tiny Universal Binary (`arm64 + x86_64`).
- **100% Cloud, Bring Your Own Key (BYOK)**: No multi-GB local model downloads, no RAM hogging, no spinning fans. Connect your own API keys directly to the providers you trust.
- **Privacy-first & zero idle footprint**: Microphone streams are completely torn down when idle (`0` active audio capture). No screenshots, no accounts, no telemetry, no macOS Keychain prompts — local config and history are stored with POSIX `0600` permissions.

---

## Features

- **Flexible Triggers (Keyboard & Mouse)**
  - Hold-to-talk or tap-to-toggle with any custom keyboard shortcut.
  - **Zero-config Logitech mouse side buttons**: Built-in native HID++ `0x1b04` button diversion lets you hold the back/forward side button to dictate without installing or reconfiguring Logi Options+.
  - Also supports standard mouse button triggers (back, forward, middle, or custom button capture).
- **Multi-Provider Cloud Failover Queue**
  - Drag to reorder your priority queue; DotSay automatically falls back when a provider fails, times out, or returns an empty result for audible speech.
  - **7 ASR presets**: Volcengine Doubao Streaming (`2.0` / `1.0`), Alibaba Bailian (`qwen3-asr-flash`), DeepSeek ASR, SiliconFlow (`SenseVoiceSmall` / `TeleSpeechASR`), OpenAI (`gpt-4o-mini-transcribe` / `gpt-4o-transcribe` / `whisper-1`), Groq (`whisper-large-v3-turbo` / `whisper-large-v3`), and Custom OpenAI-compatible API.
  - **13 LLM polish presets**: Alibaba Bailian, Volcengine Ark, DeepSeek, Zhipu GLM, Kimi (Moonshot), SiliconFlow, OpenAI, Google Gemini, Anthropic Claude (native Messages API), xAI Grok, Groq, OpenRouter, and Custom OpenAI-compatible endpoint.
- **Minimal Floating Capsule**
  - Shows real-time streaming text while you speak (red listening glow, blue AI polishing glow, red error cross on failure or unrecognized speech).
  - `150ms` release tail buffer prevents cutting off your last syllable.
  - One-click **Retry Last Transcription** and **Re-transcribe Last Recording** from the menu bar (latest recording stays in RAM only).
  - Automatically copies the result to the clipboard when no editable text input is focused (configurable).
- **Auto-Learn Personal Dictionary**
  - Detects corrections you type right after dictation — including in Electron apps like VS Code and Cursor — and automatically records replacements locally.
  - Shows a `4.5s` toast with a one-click **Undo** button when a new rule is learned.
  - Keeps your dictionary strictly local instead of stuffing bloated word lists into your LLM system prompt.
- **Thoughtful Everyday Polish**
  - Searchable local history (up to **500** entries) with one-click copy and raw-vs-polished diff view, plus the latest 10 items directly in the menu bar.
  - **9 loudness-normalized sound presets** with independent start/stop chimes and volume control.
  - Smooth cosine system audio ducking/muting during dictation with automatic restoration.
  - Clean **3-step onboarding** for first-time setup and permissions.
  - Optional Launch at Login (`SMAppService`).

---

## Installation

1. Download **`DotSay-0.1.0-macOS-Universal.dmg`** from [Releases](https://github.com/Jackupupup/DotSay/releases/latest).
2. Open the DMG and drag **`DotSay.app`** into **`/Applications`**.
3. **First-launch Gatekeeper note**: This open-source build is **ad-hoc signed** (not notarized with a paid Apple Developer ID yet). If macOS says it cannot verify the developer or that the app is damaged, run:
   ```bash
   xattr -cr /Applications/DotSay.app
   ```
   *(Or go to **System Settings → Privacy & Security** and click **Open Anyway**.)*
4. Launch DotSay and follow the 3-step onboarding to grant:
   - **Microphone** — on-demand voice capture only
   - **Input Monitoring** — global keyboard & mouse triggers
   - **Accessibility** — pasting text and optional post-paste dictionary learning
5. Open **Settings → Models** and add your own cloud API key(s).

---

## Local Data & Privacy

DotSay stores all settings and history strictly on your Mac:

| File | Path | Permissions |
| :--- | :--- | :--- |
| Config & API keys | `~/Library/Application Support/DotSay/config.json` | `0600` |
| Dictation history | `~/Library/Application Support/DotSay/history.json` | `0600` |

Audio and text are sent **only** over TLS (`https://` / `wss://`) to the cloud API endpoints you explicitly configure. Optional Smart Context (active app name and surrounding cursor text) is **disabled by default**; when enabled in **Settings → General**, DotSay automatically skips password fields, password managers, terminals, and sensitive filenames (such as `.env`, `.pem`, `.key`).

---

## Build from Source

DotSay builds cleanly with **Apple Command Line Tools alone** (no full `Xcode.app` required) on macOS 13+:

```bash
# Run unit tests (Swift Testing)
swift test

# Build Universal Binary (arm64 + x86_64) app bundle
./scripts/build_app.sh

# Build native-only bundle for faster local iteration
./scripts/build_app.sh --native

# Package ad-hoc signed Universal DMG with SHA-256 checksum
./scripts/build_dmg.sh
```

> `./scripts/build_app.sh` automatically uses your local `Apple Development` certificate if present (so macOS TCC permissions persist across local rebuilds), otherwise falls back to ad-hoc signing (`-`). `./scripts/build_dmg.sh` always re-signs the staged app as ad-hoc (`-`) before creating the distributable DMG.

---

## Tech Stack

- **Swift 5.10 / SwiftPM** — `DotSayCore` library + `DotSay` menu-bar executable + `DotSayTests`
- **AppKit & SwiftUI** — native Preferences window, non-activating floating HUD capsule, menu-bar status item
- **AVFoundation & CoreAudio** — zero-idle-capture recording, loudness-normalized chimes, smooth audio ducking
- **IOKit HID & CoreGraphics** — low-overhead global triggers and native Logitech HID++ `0x1b04` support
- **Accessibility API** — smart pasting and post-paste edit learning
- **zlib** — lightweight gzip framing for streaming ASR

---

## License

Released under the [MIT License](LICENSE).
