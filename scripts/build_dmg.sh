#!/usr/bin/env bash
set -euo pipefail

# Optional environment variables:
#   APP_VERSION            DMG filename version (default: 0.1.5)
#   BUNDLE_ID              Override bundle identifier (default: com.dotsay.app)
#   DEVELOPER_ID_IDENTITY  Developer ID Application signing identity (alias: SIGN_IDENTITY)
#   NOTARY_PROFILE         xcrun notarytool keychain profile name for DMG notarization & stapling
#                          (requires DEVELOPER_ID_IDENTITY / SIGN_IDENTITY)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

APP_NAME="DotSay"
APP_VERSION="${APP_VERSION:-0.1.5}"
BUNDLE_ID="${BUNDLE_ID:-com.dotsay.app}"
BUILD_DIR="$PROJECT_DIR/build"
APP_DIR="$BUILD_DIR/$APP_NAME.app"
STAGE_DIR="$BUILD_DIR/dmg_stage"
DMG_NAME="${APP_NAME}-${APP_VERSION}-macOS-Universal.dmg"
DMG_PATH="$BUILD_DIR/$DMG_NAME"

if [[ ! -d "$APP_DIR" ]]; then
    echo "build/$APP_NAME.app not found; running build_app.sh first..."
    "$SCRIPT_DIR/build_app.sh"
fi

echo "[1/4] Preparing staging folder..."
rm -rf "$STAGE_DIR" "$DMG_PATH"
mkdir -p "$STAGE_DIR"

cp -R "$APP_DIR" "$STAGE_DIR/$APP_NAME.app"
strip -S -x "$STAGE_DIR/$APP_NAME.app/Contents/MacOS/$APP_NAME"
ln -s /Applications "$STAGE_DIR/Applications"

RELEASE_SIGN_IDENTITY="${DEVELOPER_ID_IDENTITY:-${SIGN_IDENTITY:-}}"
ENTITLEMENTS_PATH="$PROJECT_DIR/Resources/DotSay.entitlements"

if [[ -n "$RELEASE_SIGN_IDENTITY" && "$RELEASE_SIGN_IDENTITY" != "-" ]]; then
    echo "[2/4] Re-signing staged app with Developer ID identity ($RELEASE_SIGN_IDENTITY) & Hardened Runtime..."
    codesign --force --options runtime --timestamp --entitlements "$ENTITLEMENTS_PATH" --sign "$RELEASE_SIGN_IDENTITY" --identifier "$BUNDLE_ID" "$STAGE_DIR/$APP_NAME.app"
    codesign --verify --deep --strict --verbose=2 "$STAGE_DIR/$APP_NAME.app"

    cat > "$STAGE_DIR/首次打开说明.txt" <<'EOF'
DotSay 安装与首次打开说明 / First Launch Guide
(macOS 13+ · Apple Silicon & Intel Universal)

[中文]
1. 将 DotSay.app 拖入右侧「Applications（应用程序）」文件夹。
2. 首次启动后，按 3 步引导授予以下权限：
   - 麦克风 (Microphone)
   - 输入监控 (Input Monitoring)
   - 辅助功能 (Accessibility)
3. 在设置「模型」页下载免费本地离线模型（SenseVoice Small），或填入你自己的云端 API Key 即可使用。

[English]
1. Drag DotSay.app into the Applications folder.
2. Follow the 3-step onboarding to grant Microphone, Input Monitoring, and Accessibility.
3. Download the free local offline model (SenseVoice Small) or add your own cloud API key(s) in Settings → Models to start dictating.
EOF
else
    echo "[2/4] Re-signing staged app with ad-hoc signature & Hardened Runtime (strips personal developer cert)..."
    codesign --force --options runtime --entitlements "$ENTITLEMENTS_PATH" --sign - --identifier "$BUNDLE_ID" "$STAGE_DIR/$APP_NAME.app"
    codesign --verify --verbose=2 "$STAGE_DIR/$APP_NAME.app"

    cat > "$STAGE_DIR/首次打开说明.txt" <<'EOF'
DotSay 安装与首次打开说明 / First Launch Guide
(macOS 13+ · Apple Silicon & Intel Universal)

[中文]
1. 将 DotSay.app 拖入右侧「Applications（应用程序）」文件夹。
2. 由于本开源版本使用 ad-hoc 签名，首次打开若 macOS 提示「无法验证开发者」或「已损坏」，
   请在「终端」运行以下命令后重新双击打开：
       xattr -cr /Applications/DotSay.app
   （或在「系统设置 → 隐私与安全性」底部点击「仍要打开」。）
3. 首次启动后，按 3 步引导授予以下权限：
   - 麦克风 (Microphone)
   - 输入监控 (Input Monitoring)
   - 辅助功能 (Accessibility)
4. 在设置「模型」页下载免费本地离线模型（SenseVoice Small），或填入你自己的云端 API Key 即可使用。

[English]
1. Drag DotSay.app into the Applications folder.
2. Because this open-source build is ad-hoc signed, if macOS says it cannot verify
   the developer or that the app is damaged, run:
       xattr -cr /Applications/DotSay.app
   (Or click "Open Anyway" in System Settings → Privacy & Security.)
3. Follow the 3-step onboarding to grant Microphone, Input Monitoring, and Accessibility.
4. Download the free local offline model (SenseVoice Small) or add your own cloud API key(s) in Settings → Models to start dictating.
EOF
fi

echo "[3/4] Creating compressed DMG ($DMG_NAME)..."
hdiutil create \
    -volname "$APP_NAME" \
    -srcfolder "$STAGE_DIR" \
    -ov \
    -format UDZO \
    "$DMG_PATH"

if [[ -n "$RELEASE_SIGN_IDENTITY" && "$RELEASE_SIGN_IDENTITY" != "-" ]]; then
    echo "  -> Signing DMG with Developer ID identity..."
    codesign --force --timestamp --sign "$RELEASE_SIGN_IDENTITY" "$DMG_PATH"

    if [[ -n "${NOTARY_PROFILE:-}" ]]; then
        echo "  -> Submitting DMG for Apple notarization (profile: $NOTARY_PROFILE)..."
        xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
        echo "  -> Stapling notarization ticket..."
        xcrun stapler staple "$DMG_PATH"
        xcrun stapler validate "$DMG_PATH"
    fi
fi

echo "[4/4] Cleaning up staging folder..."
rm -rf "$STAGE_DIR"

echo "Done: $DMG_PATH"
ls -lh "$DMG_PATH"
shasum -a 256 "$DMG_PATH"
