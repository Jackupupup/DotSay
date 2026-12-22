<div align="center">

<img src="docs/icon.png" width="96" height="96" alt="DotSay icon" />

# DotSay

**An ultra-minimal, featherweight, native macOS voice dictation app that lives quietly in your menu bar.**

[简体中文](README.md) | [English](README.en.md)

![macOS 13+](https://img.shields.io/badge/macOS-13.0%2B-000000?logo=apple)
![Apple Silicon & Intel](https://img.shields.io/badge/Arch-Apple%20Silicon%20%26%20Intel-4A4A4A)
![Pure Swift](https://img.shields.io/badge/Swift-Pure%20Native-F05138?logo=swift&logoColor=white)
![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)

</div>

---

## Why DotSay?

Most voice dictation apps today feel heavy — eating up RAM and disk space while requiring accounts or monthly subscriptions. **DotSay takes the opposite path:**

- **Ultra-minimal & quiet**: No Dock icon, no cluttered dashboard. It sits quietly in your menu bar until you speak.
- **Featherweight & native**: Built natively for macOS — just a few megabytes in size with minimal memory footprint.
- **Local Offline + Bring Your Own Key**: Download the optional lightweight local model (SenseVoice Small, free & offline, no API key required) on demand, or connect directly to your own trusted cloud APIs for higher accuracy with minimal local load.
- **Privacy-first**: Zero microphone usage when idle. No accounts, no tracking — your settings and history stay strictly on your Mac.

---

## Features

- **Keyboard & Mouse Triggers**
  Supports any custom keyboard shortcut or mouse button, with both hold-to-talk and tap-to-toggle modes.
- **Multi-Provider Priority & Auto-Fallback**
  Drag to reorder providers; DotSay automatically switches to a backup provider if the primary one fails or times out.
  - **Speech Recognition**: Optional on-demand **local offline model (SenseVoice Small)**, plus built-in presets for Volcengine Doubao, Alibaba Bailian, DeepSeek, SiliconFlow, OpenAI, Groq, and Custom OpenAI-compatible endpoints.
  - **AI Text Polish**: Built-in presets for Alibaba Bailian, Volcengine Ark, DeepSeek, Zhipu GLM, Kimi, SiliconFlow, OpenAI, Google Gemini, Anthropic Claude, xAI Grok, Groq, OpenRouter, plus Custom OpenAI-compatible endpoints.
- **Minimal Floating Capsule**
  Displays live text and status while you speak; one-click retry or re-transcribe for your last recording from the menu bar; automatically copies to the clipboard when no text field is active (configurable).
- **Auto-Learn Personal Dictionary**
  Automatically learns from corrections you type right after dictation (automatically skipping password fields, password managers, terminals, and sensitive windows like `.env`), with one-click undo; literal replacements run strictly locally, and when AI polish is enabled, up to 5 sentence-matched candidate hints are attached on demand and post-paste edits are briefly reviewed by your configured LLM to filter out everyday typos (never dumping your full dictionary or uploading cloud ASR hotwords).
- **Thoughtful Everyday Polish**
  - Searchable local history with original-vs-polished diff view and one-click copy.
  - Subtle built-in start/stop sound cues with toggle and volume control.
  - Automatic system audio ducking or muting during dictation, with automatic restoration.
  - Optional Launch at Login.

---

## Installation

1. Download the latest `.dmg` from [Releases](https://github.com/Jackupupup/DotSay/releases/latest) (Apple Silicon & Intel, macOS 13+).
2. Open the DMG and drag **`DotSay.app`** into **`/Applications`**.
3. **First-launch note**: This open-source release is not notarized with Apple yet. If macOS says it cannot verify the developer or that the app is damaged, run:
   ```bash
   xattr -cr /Applications/DotSay.app
   ```
   *(Or go to **System Settings → Privacy & Security** and click **Open Anyway**.)*
4. Launch DotSay and follow the onboarding to grant:
   - **Microphone** — on-demand voice capture only
   - **Input Monitoring** — global keyboard & mouse triggers
   - **Accessibility** — pasting text and optional post-paste dictionary learning
5. Open **Settings → Models** to download the free local offline model (SenseVoice Small) or add your own cloud API key(s).

---

## Data & Privacy

All settings, API keys, and dictation history are stored strictly locally on your Mac (`~/Library/Application Support/DotSay/`, `0600` permissions).

- **Local Offline Dictation**: Enabling the local SenseVoice Small model downloads ~168 MB of runtime and model files on demand from official `github.com/k2-fsa/sherpa-onnx` releases (verified against pinned SHA-256 checksums on download and every load) and transcribes offline on your Mac. If you also keep a cloud backup ASR or cloud AI polish enabled, failover audio or transcripts will still be sent to those configured cloud endpoints (disable cloud ASR backups and AI polish for 100% offline use).
- **Cloud APIs & Personal Dictionary**: Audio and text are sent **only** over TLS (`https://` / `wss://`) to cloud endpoints you explicitly configure and enable. Cloud ASR hotword upload is never used; when AI polish is enabled, proofreading attaches at most 5 sentence-matched dictionary hints, and post-paste dictionary auto-learning also sends the edited utterance (never sensitive apps or windows) to your configured LLM for term classification (100% local offline when cloud AI is disabled).
- **Sensitive Context Protection**: Optional Smart Context (active app name and cursor context) is **disabled by default**; Smart Context and post-paste auto-learning automatically skip password fields, password managers, terminals, and sensitive filenames (such as `.env`, `.pem`, `.key`).
- **Automatic Update Checks**: Enabled by default (can be turned off in **Settings → About**), sending at most one cookieless GET request every 24 hours to `https://api.github.com/repos/Jackupupup/DotSay/releases/latest`. In-app updates require a valid remote SHA-256 digest and strict code-signature verification before installation.

---

## Build from Source

Builds cleanly with **Apple Command Line Tools alone** (no full `Xcode.app` required) on macOS 13+:

```bash
# Run unit tests
swift test

# Build Universal Binary (arm64 + x86_64) app bundle
./scripts/build_app.sh

# Build native-only bundle for faster local iteration
./scripts/build_app.sh --native

# Package Universal DMG
./scripts/build_dmg.sh
```

---

## License

Released under the [MIT License](LICENSE).
