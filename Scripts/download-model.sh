#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
MODEL_DIR="$ROOT_DIR/models"
ARCHIVE_NAME="sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17.tar.bz2"
ARCHIVE_URL="https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/$ARCHIVE_NAME"

mkdir -p "$MODEL_DIR"
cd "$MODEL_DIR"

if [ -d "sense-voice" ]; then
  echo "模型目录已存在: $MODEL_DIR/sense-voice"
  exit 0
fi

curl -L "$ARCHIVE_URL" -o "$ARCHIVE_NAME"
tar -xjf "$ARCHIVE_NAME"
rm -f "$ARCHIVE_NAME"

mv sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17 sense-voice

echo "模型已下载到 $MODEL_DIR/sense-voice"
