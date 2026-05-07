#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE_DIR="${SOURCE_DIR:-$ROOT_DIR/models/sense-voice}"
TARGET_DIR="${TARGET_DIR:-$HOME/Library/Application Support/AwslVoiceInput/models/sense-voice}"

if [ ! -f "$SOURCE_DIR/tokens.txt" ]; then
  echo "缺少模型文件: $SOURCE_DIR/tokens.txt"
  echo "请先运行 ./Scripts/download-model.sh"
  exit 1
fi

if [ ! -f "$SOURCE_DIR/model.int8.onnx" ] && [ ! -f "$SOURCE_DIR/model.onnx" ]; then
  echo "缺少模型文件: $SOURCE_DIR/model.int8.onnx 或 model.onnx"
  echo "请先运行 ./Scripts/download-model.sh"
  exit 1
fi

mkdir -p "$TARGET_DIR"
cp "$SOURCE_DIR/tokens.txt" "$TARGET_DIR/tokens.txt"
if [ -f "$SOURCE_DIR/model.int8.onnx" ]; then
  cp "$SOURCE_DIR/model.int8.onnx" "$TARGET_DIR/model.int8.onnx"
else
  cp "$SOURCE_DIR/model.onnx" "$TARGET_DIR/model.onnx"
fi
cp "$SOURCE_DIR/LICENSE" "$TARGET_DIR/LICENSE" 2>/dev/null || true
cp "$SOURCE_DIR/README.md" "$TARGET_DIR/README.md" 2>/dev/null || true

echo "模型已安装到: $TARGET_DIR"
