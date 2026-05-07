# AGENTS.md

## 项目定位

- 这是 macOS 本地语音输入 App，当前主路径是 Swift App + sherpa-onnx C API 直调 SenseVoice。
- 只需要适配 macOS，不做 iOS、Windows、Linux 或跨平台抽象。
- 不要改回 InputMethodKit、Squirrel 插件、Raycast 扩展或剪贴板优先方案，除非用户明确要求。
- 当前目标是按住右 Ctrl 录音、松开提交、底部非激活胶囊显示实时识别、最终文本直接输入前台应用。

## 关键约束

- 文本注入必须默认走 `CGEvent.keyboardSetUnicodeString`，不要使用系统剪贴板，避免污染剪贴板历史。
- 不要用 AppleScript `keystroke "中文"` 直接输入中文；它会经过当前中文输入法，可能被重新解释成乱码。
- 胶囊浮窗必须是非激活浮窗，不应抢焦点或切换当前前台应用。
- 胶囊实时预览应优先显示尾部文本，长文本不要只显示开头。
- 输出格式设置在菜单栏设置页里，目前支持中英文自动空格和句末标点。
- 权限问题优先看 `~/Library/Logs/AwslVoiceInput/injection.log`，启动时应记录 `ax=true listen=true post=true`。
- 打包脚本应继续写入 `Contents/Resources/project-root.txt`，保留开发环境回退路径。
- 打包签名优先使用本机 `AwslAudioInput Local Codesign`，保持 TCC 权限稳定。

## 语音识别门限

- Swift 侧在 `VoiceCoordinator.swift` 做开头语音门限。
- 当前常量：`voiceRMSFloor = 0.010`，`minimumVoicedDuration = 0.12`。
- 胶囊音量显示不受门限影响，但低于门限的开头音频不应发送到后端。
- 如果用户反馈识别太迟钝，优先微调这两个常量，不要删除门限。

## 识别后端

- 主 App 通过 `SenseVoiceBridge.swift` 直接调用 sherpa-onnx C API，不再启动 Python 子进程。
- Swift 发送 16 kHz Float32 音频到进程内识别器，模型在 App 启动或后端重启时加载一次。
- 已有 `SenseVoiceSwiftSmokeTest` 用于验证 Swift 直调 sherpa-onnx C API：`swift run SenseVoiceSwiftSmokeTest --model-dir models/sense-voice`。
- smoke test 和 App 构建目前链接 `.backend-venv` 里的 `libsherpa-onnx-c-api.dylib`；不要提交 `.backend-venv`，由 `Scripts/setup-backend.sh` 自动下载 sherpa-onnx wheel。
- 打包时会把 `libsherpa-onnx-c-api.dylib` 和 onnxruntime dylib 复制到 `.app/Contents/Frameworks`。

## 模型

- 运行时模型格式是 sherpa-onnx SenseVoice ONNX，不是 Hugging Face 原始权重。
- 用户默认模型目录是 `~/Library/Application Support/AwslVoiceInput/models/sense-voice`，至少需要 `model.onnx` 或 `model.int8.onnx` 之一，以及 `tokens.txt`。
- 设置页可下载小模型 int8 或完整模型；模型选择会保存到 `UserDefaults`，识别器按保存选择加载。
- `Scripts/download-model.sh` 下载的是 k2-fsa/sherpa-onnx 已转换模型包，主要用于开发环境。
- `models/sense-voice/export-onnx.py` 只作为高级转换参考；它依赖 SenseVoice 的 `model.py`，不要假设能在仓库根目录直接运行。
- 文档里要明确普通用户推荐下载预转换包，只有更新模型或重新量化时才走转换流程。

## 编码习惯

- Swift 代码优先 early return，减少嵌套。
- 修改文件必须用 `apply_patch`。
- 做完 Swift 修改至少运行 `swift build`。
- 如果改了打包、权限、注入相关逻辑，还要运行 `./Scripts/build-app.sh` 并重启 `/Applications/AwslVoiceInput.app` 验证。
- 不要重置用户权限数据库，除非用户明确要求或已经确认 TCC 记录不匹配。
