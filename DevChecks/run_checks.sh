#!/bin/bash
# 核心逻辑冒烟测试(AI 解析/日程/营养/IMAP/通知规格/日期工具)。
# 说明:裸 swiftc 无法加载 SwiftData 宏插件,故剥离 @Model 宏后编译;
#      SwiftData 持久化在模拟器自检探针(-selftest)中用真实 @Model 覆盖。
# 用法: DevChecks/run_checks.sh  (装或不装 Xcode 均可跑)
set -e
DIR="$(cd "$(dirname "$0")" && pwd)"
SRC="$DIR/../LifeManager"
TMP=$(mktemp -d /tmp/lmcheck.XXXXXX)
trap 'rm -rf "$TMP"' EXIT

if [ -d "/Applications/Xcode.app" ]; then
  export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

for f in \
  Models/Models.swift \
  Support/Extensions.swift \
  Support/Theme.swift \
  Support/Keychain.swift \
  Support/MedicationSpecs.swift \
  Support/PlannerEngine.swift \
  Support/AssistantActionPolicy.swift \
  Support/EnergyHistoryEngine.swift \
  Support/MailInboxState.swift \
  Support/MealAnalysisPrompt.swift \
  Support/StorageCleanup.swift \
  Support/Concurrency.swift \
  Services/AIService.swift \
  Services/NutritionEngine.swift \
  Services/IMAPService.swift \
  Services/AssistantService.swift \
  Services/CalendarService.swift; do
  cp "$SRC/$f" "$TMP/$(basename "$f")"
done

# CLT/裸编译环境缺 SwiftData 宏插件、无 UIColor API → 测试副本做等价替换(不影响 App 源码)
sed -i '' -e '/^@Model$/d' -e 's/@Attribute(.externalStorage) //g' -e 's/Color(\.secondarySystemGroupedBackground)/Color(white: 0.95)/g' "$TMP"/*.swift

cp "$DIR/LogicSmokeMain.swift" "$TMP/main.swift"

if ! xcrun --sdk macosx swiftc -module-cache-path "$TMP/cache" -sdk "$(xcrun --sdk macosx --show-sdk-path)" -target arm64-apple-macos15.0 -o "$TMP/checks" "$TMP"/*.swift > "$TMP/compiler.log" 2>&1; then
  cat "$TMP/compiler.log"
  exit 1
fi
"$TMP/checks"
