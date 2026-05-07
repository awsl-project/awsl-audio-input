#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

if ! command -v uv >/dev/null 2>&1; then
  echo "缺少 uv，请先安装 uv"
  exit 1
fi

if [ ! -d .backend-venv ]; then
  uv venv --python 3.12 .backend-venv
fi

source .backend-venv/bin/activate
uv pip install sherpa-onnx

echo "sherpa-onnx 构建依赖已安装到 $ROOT_DIR/.backend-venv"
