#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="AwslVoiceInput"
BUILD_DIR="$ROOT_DIR/.build/release"
DIST_DIR="$ROOT_DIR/dist/$APP_NAME.app"
MACOS_DIR="$DIST_DIR/Contents/MacOS"
RESOURCES_DIR="$DIST_DIR/Contents/Resources"
FRAMEWORKS_DIR="$DIST_DIR/Contents/Frameworks"
SHERPA_LIB_DIR="$ROOT_DIR/.backend-venv/lib/python3.12/site-packages/sherpa_onnx/lib"
SHERPA_HEADER="$ROOT_DIR/.backend-venv/lib/python3.12/site-packages/sherpa_onnx/include/sherpa-onnx/c-api/c-api.h"

if [ -n "${CODESIGN_IDENTITY:-}" ]; then
  SIGNING_IDENTITY="$CODESIGN_IDENTITY"
elif security find-identity -v -p codesigning 2>/dev/null | grep -q "AwslAudioInput Local Codesign"; then
  SIGNING_IDENTITY="AwslAudioInput Local Codesign"
else
  SIGNING_IDENTITY="-"
fi

cd "$ROOT_DIR"
if [ ! -f "$SHERPA_HEADER" ] || [ ! -f "$SHERPA_LIB_DIR/libsherpa-onnx-c-api.dylib" ] || [ ! -f "$SHERPA_LIB_DIR/libonnxruntime.1.24.4.dylib" ]; then
  echo "缺少 sherpa-onnx 构建依赖，开始自动安装"
  ./Scripts/setup-backend.sh
fi

swift build -c release

rm -rf "$DIST_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR" "$FRAMEWORKS_DIR"

cp "$BUILD_DIR/$APP_NAME" "$MACOS_DIR/$APP_NAME"
printf "%s\n" "$ROOT_DIR" > "$RESOURCES_DIR/project-root.txt"

for lib in libsherpa-onnx-c-api.dylib libonnxruntime.1.24.4.dylib; do
  if [ ! -f "$SHERPA_LIB_DIR/$lib" ]; then
    echo "缺少 sherpa-onnx 运行库: $SHERPA_LIB_DIR/$lib"
    echo "请先运行 ./Scripts/setup-backend.sh"
    exit 1
  fi
  cp "$SHERPA_LIB_DIR/$lib" "$FRAMEWORKS_DIR/$lib"
done


cat > "$DIST_DIR/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>$APP_NAME</string>
  <key>CFBundleIdentifier</key>
  <string>local.awsl.$APP_NAME</string>
  <key>CFBundleDisplayName</key>
  <string>AWSL语音输入</string>
  <key>CFBundleName</key>
  <string>AWSL语音输入</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.1.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSMicrophoneUsageDescription</key>
  <string>语音输入需要访问麦克风以转写语音。</string>
  <key>NSAppleEventsUsageDescription</key>
  <string>语音输入需要发送按键以粘贴识别结果。</string>
  <key>NSPrincipalClass</key>
  <string>NSApplication</string>
</dict>
</plist>
PLIST

for lib in "$FRAMEWORKS_DIR"/*.dylib; do
  /usr/bin/codesign --force --sign "$SIGNING_IDENTITY" "$lib"
done
/usr/bin/codesign --force --deep --sign "$SIGNING_IDENTITY" "$DIST_DIR"

echo "App 已生成: $DIST_DIR"
echo "签名身份: $SIGNING_IDENTITY"
