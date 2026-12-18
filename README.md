# Findx

原生 SwiftUI / AppKit 多窗格文件管理器，使用系统 Liquid Glass 与原创 Icon Composer 图标。

最低 macOS 26；当前交付 Apple Silicon。本机正式应用固定安装于 `/Applications/Findx.app`，Bundle ID 为 `com.levyqian.Findx`。

- [使用说明](docs/USER-GUIDE.md)
- [QSpace 调研和逐项功能对照](docs/QSPACE-RESEARCH.md)
- [第三方引擎与授权](docs/THIRD-PARTY-NOTICES.md)
- [原创分层图标](Resources/Findx.icon/icon.json)

构建：`scripts/build.sh`。测试：`SDKROOT=/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk swift test`。安装：`python3 scripts/install.py`。安装脚本核对目标 ID 和签名，拒绝覆盖运行中的应用，在临时目录组装并校验后原位更新；失败回退，不触碰用户数据。

这是具有真实文件操作的独立原生应用。与 QSpace 的高级特性仍有已记录差异，请以功能对照表为准。
