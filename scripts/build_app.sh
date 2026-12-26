#!/usr/bin/env bash
set -euo pipefail

# Optional environment variables:
#   BUNDLE_ID     Override bundle identifier (default: com.dotsay.app)
#   BUILD_ARCH    "universal" (default) or "native" (or pass --native)
#   SIGN_IDENTITY Explicit codesign identity (e.g. "Developer ID Application: ...", or "-" for ad-hoc)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

APP_NAME="DotSay"
BUNDLE_ID="${BUNDLE_ID:-com.dotsay.app}"
BUILD_DIR="$PROJECT_DIR/build"
APP_DIR="$BUILD_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

BUILD_ARCH="${BUILD_ARCH:-universal}"
if [[ "${1:-}" == "--native" ]]; then
    BUILD_ARCH="native"
fi

if [[ "$BUILD_ARCH" == "native" ]]; then
    ARCH_FLAGS=()
    ARCH_LABEL="native"
else
    ARCH_FLAGS=(--arch arm64 --arch x86_64)
    ARCH_LABEL="universal: arm64 + x86_64"
fi

echo "[1/4] Building $APP_NAME (release, $ARCH_LABEL)..."
cd "$PROJECT_DIR"
# Stamp the active macOS SDK version in LC_BUILD_VERSION so macOS 26/27 enables native Liquid Glass
# while keeping minos 13.0 compatibility for older macOS releases.
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
LINKER_PLATFORM_FLAGS=(-Xlinker -platform_version -Xlinker macos -Xlinker 13.0 -Xlinker "$SDK_VERSION")
swift build -c release ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} "${LINKER_PLATFORM_FLAGS[@]}" 2> >(grep -v "search path '/Library/Developer/CommandLineTools/Developer/Library/Frameworks' not found" >&2)

BIN_DIR="$(swift build -c release ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} "${LINKER_PLATFORM_FLAGS[@]}" --show-bin-path)"
BIN_PATH="$BIN_DIR/$APP_NAME"
if [[ ! -f "$BIN_PATH" ]]; then
    echo "Error: compiled binary not found at $BIN_PATH" >&2
    exit 1
fi

echo "[2/4] Assembling $APP_NAME.app bundle..."
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_PATH" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"
strip -S -x "$MACOS_DIR/$APP_NAME"

if [[ -f "$PROJECT_DIR/Resources/AppIcon.icns" ]]; then
    cp "$PROJECT_DIR/Resources/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
fi

sed "s|\$(BUNDLE_ID)|$BUNDLE_ID|g" "$PROJECT_DIR/Resources/Info.plist" > "$CONTENTS_DIR/Info.plist"
printf "APPL????" > "$CONTENTS_DIR/PkgInfo"

plutil -lint "$CONTENTS_DIR/Info.plist" >/dev/null

echo "[3/4] Code signing bundle (Bundle ID: $BUNDLE_ID)..."
ENTITLEMENTS_PATH="$PROJECT_DIR/Resources/DotSay.entitlements"
SIGN_ARGS=(--force --options runtime --entitlements "$ENTITLEMENTS_PATH" --identifier "$BUNDLE_ID")

if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    if [[ "$SIGN_IDENTITY" == "-" ]]; then
        echo "  -> Using explicit ad-hoc signature (-) with Hardened Runtime."
        codesign "${SIGN_ARGS[@]}" --sign - "$APP_DIR"
    else
        echo "  -> Using explicit signing identity ($SIGN_IDENTITY) with Hardened Runtime and secure timestamp."
        codesign "${SIGN_ARGS[@]}" --timestamp --sign "$SIGN_IDENTITY" "$APP_DIR"
    fi
else
    CERT_HASH=""
    if command -v security >/dev/null 2>&1; then
        CERT_HASH="$(security find-identity -v -p codesigning 2>/dev/null \
            | awk '/Apple Development:/ {print $2; exit}' || true)"
    fi

    if [[ -n "$CERT_HASH" && "$CERT_HASH" =~ ^[0-9A-Fa-f]{40}$ ]]; then
        echo "  -> Using local Apple Development certificate with Hardened Runtime (TCC permissions persist across rebuilds)."
        codesign "${SIGN_ARGS[@]}" --sign "$CERT_HASH" "$APP_DIR"
    else
        echo "  -> No Apple Development certificate found; falling back to ad-hoc signature (-) with Hardened Runtime."
        codesign "${SIGN_ARGS[@]}" --sign - "$APP_DIR"
    fi
fi

echo "[4/4] Verifying bundle signature & architectures..."
lipo -info "$MACOS_DIR/$APP_NAME"
codesign --verify --verbose=2 "$APP_DIR"

echo "Done: $APP_DIR"
