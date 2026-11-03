#!/bin/bash
# 构建验证脚本:验证整个 App 可编译(真机 SDK + 模拟器 SDK),不需要连手机、不需要签名。
# 用法: DevChecks/verify.sh
# 通过 = 代码可以编译;失败会打印具体错误位置,可直接发给 AI 修复。
set -e -o pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
PROJ="$DIR/../LifeManager.xcodeproj"

# xcode-select 指向 CommandLineTools 时,自动改用 DEVELOPER_DIR 免 sudo
if ! xcodebuild -version > /dev/null 2>&1; then
  if [ -d "/Applications/Xcode.app" ]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
    echo "(提示:xcode-select 仍指向命令行工具,已临时改用 /Applications/Xcode.app;"
    echo " 想永久切换请运行: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer)"
  else
    echo "✗ 未检测到 Xcode。请先从 App Store 安装 Xcode,然后运行一次:"
    echo "    sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
    exit 1
  fi
fi

xcodebuild -version
echo "== 1/2 构建模拟器目标 =="
set +e
xcodebuild -project "$PROJ" -target LifeManager -sdk iphonesimulator -configuration Debug build CODE_SIGNING_ALLOWED=NO 2>&1 | tail -30
STATUS1=${PIPESTATUS[0]}
set -e

echo "== 2/2 构建真机目标(不签名)=="
set +e
xcodebuild -project "$PROJ" -target LifeManager -sdk iphoneos -configuration Debug build CODE_SIGNING_ALLOWED=NO 2>&1 | tail -30
STATUS2=${PIPESTATUS[0]}
set -e

if [ "$STATUS1" = "0" ] && [ "$STATUS2" = "0" ]; then
  echo "== 构建通过 ✓ (模拟器 + 真机 SDK)=="
else
  echo "== 构建失败(模拟器:$STATUS1 真机:$STATUS2),把上面的报错发给 AI 修复 =="
  exit 1
fi
