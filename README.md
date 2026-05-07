# AwslVoiceInput

macOS 菜单栏语音输入 App。按住右 Ctrl 录音，松开后用本地 SenseVoice-Small 识别，并把结果直接输入到当前前台应用。当前主实现是原生 Swift + sherpa-onnx C API，不启动 Python 后端。

## 当前实现

- 全局热键：默认右 Ctrl，按住录音，松开提交。
- 识别引擎：Swift 直接调用 sherpa-onnx C API 加载 SenseVoice ONNX 模型。
- 音频采集：`AVAudioEngine` 采集麦克风，转成 16 kHz 单声道 Float32 后在 Swift 内累计和解码。
- 语音门限：RMS 低于 `0.010` 的开头音频不送识别，必须连续约 `0.12s` 超过阈值才打开识别门。
- 输出格式：设置页可开启中英文之间自动空格，也可选择自动补句末标点。
- 实时反馈：屏幕底部非激活胶囊浮窗展示音量和实时识别文本。
- 文本注入：使用 `CGEvent.keyboardSetUnicodeString` 发送 Unicode 文本，不使用系统剪贴板，不走 AppleScript `keystroke`。
- 可选 LLM 润色：OpenAI 兼容 `/chat/completions` 接口，只做保守纠错。

## 为什么不用剪贴板或 AppleScript 文本输入

剪贴板 + Cmd+V 兼容性较强，但会污染剪贴板历史。AppleScript `keystroke "中文"` 会经过当前输入法，中文输入法可能把内容当按键序列重新解释，导致乱码或重复组合。

当前方案用 CoreGraphics Unicode keyboard event 直接发送文本，目标是避免剪贴板污染，也尽量绕开中文输入法的组合态。少数目标应用可能仍会屏蔽合成事件，这是 macOS 权限和目标应用策略限制。

## 目录结构

```text
Sources/AwslVoiceInput/        Swift 主程序
  App.swift                    App 入口，菜单栏 accessory 应用
  VoiceCoordinator.swift       热键、录音、语音门限、识别、注入主流程协调
  RightControlMonitor.swift    右 Ctrl 全局监听
  AudioCapture.swift           麦克风采集和 16 kHz 转换
  SenseVoiceBridge.swift       Swift 调 sherpa-onnx C API 的识别桥接
  TextInjector.swift           Unicode CGEvent 文本注入
  CapsuleOverlay.swift         底部胶囊浮窗
  LLMRefiner.swift             OpenAI 兼容 LLM 润色请求
  LLMSettingsWindow.swift      LLM 设置窗口
  StatusItemController.swift   菜单栏图标和菜单

Scripts/
  setup-backend.sh             自动下载 sherpa-onnx wheel，构建时使用其中的 header/dylib
  download-model.sh            下载 sherpa-onnx SenseVoice 模型
  install-model.sh             把 int8 模型安装到 Application Support
  build-app.sh                 Swift release 构建并打包 dist/AwslVoiceInput.app

models/sense-voice/            开发用 SenseVoice 模型目录
Makefile                       build / run / install / clean
Package.swift                  SwiftPM 配置，macOS 14+
```

## 准备环境

需要 macOS 14+、SwiftPM、`uv`、可用麦克风。

仓库不提交 `.backend-venv`、`.deps` 或 sherpa-onnx dylib。`Scripts/setup-backend.sh` 会自动下载 `sherpa-onnx` wheel，并从 wheel 里使用 C header 和 dylib；CI 也走同一套流程。

```bash
./Scripts/setup-backend.sh
./Scripts/download-model.sh
```

## 模型下载和格式

当前 App 不直接读取 Hugging Face 上的原始 `FunAudioLLM/SenseVoiceSmall` 权重。运行时使用 sherpa-onnx 兼容的 SenseVoice ONNX 格式。默认不把模型打包进 `.app`，模型下载到：

```text
~/Library/Application Support/AwslVoiceInput/models/sense-voice
```

开发目录是：

```text
models/sense-voice/
  model.int8.onnx
  model.onnx
  tokens.txt
  export-onnx.py
```

实际识别会按设置页保存的模型类型加载：完整模型使用 `model.onnx`，小模型使用 `model.int8.onnx`。如果保存的模型不存在，会回退到另一个已下载模型。`tokens.txt` 是必需文件。

推荐安装方式是在菜单栏里打开 `设置...`，在 `模型` 区域选择模型类型后点击下载。下载在后台执行，设置页会显示 `未下载`、`下载中`、`已下载` 和进度条：

- `下载小模型（int8，约 228M）`：安装 `model.int8.onnx`，更快更省内存。
- `下载完整模型（约 894M）`：安装 `model.onnx`，准确率优先，常驻内存约 1GB。

开发环境也可以用命令下载和安装：

```bash
./Scripts/download-model.sh
./Scripts/install-model.sh
```

这个脚本会下载 k2-fsa/sherpa-onnx 已转换好的 SenseVoice 模型包：

```text
https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17.tar.bz2
```

下载后脚本会解压并重命名成：

```text
models/sense-voice
```

模型体积和包体大小大致如下：

```text
model.int8.onnx  约 228 MB
model.onnx       约 894 MB
tokens.txt       约 308 KB
AwslVoiceInput.app 默认约 38 MB（不含模型）
```

### 从原始 SenseVoiceSmall 转换

只有在需要自己更新模型或重新量化时，才需要从原始模型转换。当前仓库的 `models/sense-voice/export-onnx.py` 是转换参考脚本，来源说明见脚本头部。它会做三件事：

- 从 `iic/SenseVoiceSmall` 加载 SenseVoiceSmall。
- 导出 `model.onnx`。
- 用 ONNX Runtime dynamic quantization 生成 `model.int8.onnx`，同时生成 `tokens.txt`。

高级转换流程大致是：

```bash
# 1. 准备一个独立转换环境，避免污染运行环境
uv venv .convert-venv
source .convert-venv/bin/activate

# 2. 安装转换依赖
uv pip install torch onnx onnxruntime funasr modelscope

# 3. 在包含 SenseVoice model.py 的环境中运行导出脚本
#    export-onnx.py 里有 `from model import SenseVoiceSmall`，
#    所以运行目录需要能 import 到 SenseVoice 的 model.py。
python models/sense-voice/export-onnx.py
```

转换产物必须放回 `models/sense-voice/`，并至少包含：

```text
model.int8.onnx
tokens.txt
```

如果只是正常使用，不建议走转换流程，直接用 `Scripts/download-model.sh` 更稳定。

## 构建和运行

```bash
make build
open dist/AwslVoiceInput.app
```

安装到 `/Applications`：

```bash
make install
open /Applications/AwslVoiceInput.app
```

当前 `Scripts/build-app.sh` 会把 sherpa-onnx 和 onnxruntime dylib 打进 `.app/Contents/Frameworks`，但不会内置模型。模型优先从 `~/Library/Application Support/AwslVoiceInput/models/sense-voice` 读取。

## 发布

GitHub Actions 只保留一个手动发布流程：`.github/workflows/release.yml`。

`Release` 会自动完成：

- 解析版本号；留空则自动递增 patch。
- 创建 Git tag。
- 自动下载 sherpa-onnx 构建依赖。
- 打包 `awsl-audio-input-macOS-arm64.dmg` 并上传 GitHub Release。
- 更新 `awsl-project/homebrew-awsl` 里的 `Casks/awsl-audio-input.rb`。

仓库需要配置 secret：

```text
HOMEBREW_TAP_TOKEN
```

这个 token 需要能写入 `awsl-project/homebrew-awsl`。

## Swift 直调 sherpa-onnx 测试

项目里保留一个 macOS-only smoke test，用于验证 Swift 能直接链接 sherpa-onnx C API 并加载 SenseVoice 模型。主 App 也使用同一路径。

```bash
swift run SenseVoiceSwiftSmokeTest --model-dir models/sense-voice
```

如果要识别 wav 文件：

```bash
swift run SenseVoiceSwiftSmokeTest --model-dir models/sense-voice --wav path/to/audio.wav
```

当前 smoke test 直接链接 `.backend-venv` 里 Python wheel 附带的 dylib：

```text
.backend-venv/lib/python3.12/site-packages/sherpa_onnx/lib/libsherpa-onnx-c-api.dylib
```

主 App 现在已经把 dylib 打进 `.app/Contents/Frameworks`。后续可进一步改成静态 `sherpa-onnx.xcframework`，减少对 wheel 目录的构建期依赖。

## 权限

首次运行需要授权：

- 麦克风：录音。
- 辅助功能：全局监听右 Ctrl、向前台应用发送合成输入事件。
- 输入监控：监听右 Ctrl。

如果界面显示已授权但 App 日志仍是 `ax=false listen=false post=false`，通常是签名或 TCC 记录不匹配。可重置后重新授权：

```bash
tccutil reset Accessibility local.awsl.AwslVoiceInput
tccutil reset ListenEvent local.awsl.AwslVoiceInput
tccutil reset PostEvent local.awsl.AwslVoiceInput
open /Applications/AwslVoiceInput.app
```

注入和权限日志：

```bash
tail -f ~/Library/Logs/AwslVoiceInput/injection.log
```

正常启动应看到类似：

```text
startup permissions ax=true listen=true post=true
voice gate rmsFloor=0.01 minDuration=0.12
```

正常注入应看到：

```text
voice gate opened rms=...
type posted strategy=unicode-cgevent
```

## 使用

1. 把光标放到目标应用的输入位置。
2. 按住右 Ctrl 开始录音，底部胶囊出现。
3. 开头音量必须超过语音门限，否则不会送识别。
4. 松开右 Ctrl，App 等待最终识别结果。
5. 识别文本通过 Unicode CGEvent 注入到当前前台应用。

## LLM 润色

菜单栏图标 -> `设置...`。

设置页包含：

- 快捷键：默认右 Ctrl，也可以从预设里选择或自定义录入。
- 模型：选择小模型 int8 或完整模型，后台下载并显示进度。
- 输出格式：中英文之间自动空格、句末标点。
- LLM 润色：OpenAI 兼容 API 配置和测试。

| 字段 | 示例 |
| --- | --- |
| API Base URL | `https://api.openai.com/v1` |
| API Key | `sk-...` |
| Model | `gpt-4o-mini` |

润色 prompt 只修明显识别错误和技术词误识别，不应主动改写语义或风格。

## 模型路径解析

App 启动时按以下顺序查找模型：

| 顺序 | 路径 | 用途 |
| --- | --- | --- |
| 1 | `AWSL_MODEL_DIR` | 手动覆盖 |
| 2 | `~/Library/Application Support/AwslVoiceInput/models/sense-voice` | 设置页下载的默认位置 |
| 3 | `.app/Contents/Resources/Models/sense-voice` | 可选内置模型位置，默认不用 |
| 4 | `<repo>/models/sense-voice` | 开发环境回退 |

## 已知限制

- 快捷键是按键级录入，不支持录入组合键长按。
- 语音门限目前是代码常量，不是 UI 配置项。位置在 `VoiceCoordinator.swift`。
- `CGEvent.keyboardSetUnicodeString` 对大多数文本输入有效，但个别应用、密码框、受保护输入区域可能拒绝合成输入。
- 运行时不再依赖 Python；构建期仍从 `.backend-venv` 里的 sherpa-onnx wheel 拷贝 dylib。
- LLM API Key 当前存储在 `UserDefaults`，不是 Keychain。

## 卸载

```bash
pkill -f "/AwslVoiceInput.app/Contents/MacOS/AwslVoiceInput" || true
rm -rf /Applications/AwslVoiceInput.app
rm -rf dist .build
```
