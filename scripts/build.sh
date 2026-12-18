#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export SDKROOT="$DEVELOPER_DIR/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
swift build -c release
mkdir -p .build/icon-catalog
xcrun actool "$PWD/Resources/Findx.icon" --compile "$PWD/.build/icon-catalog" --platform macosx --minimum-deployment-target 26.0 --app-icon Findx --output-partial-info-plist "$PWD/.build/icon-info.plist"
