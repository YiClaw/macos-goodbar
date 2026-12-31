#!/bin/zsh
set -euo pipefail

SOURCE_ROOT="${0:A:h:h}"
cd "$SOURCE_ROOT"

if [[ -z "${TASK_BUILD_DIR:-}" ]]; then
    TASK_BUILD_DIR="$(/usr/bin/mktemp -d "/private/tmp/GoodBar-smart-summary-${TEST_ARCH:-$(/usr/bin/uname -m)}.XXXXXX")"
fi
TASK_MODULE_CACHE="${TASK_MODULE_CACHE:-$TASK_BUILD_DIR/module-cache}"
mkdir -p "$TASK_BUILD_DIR" "$TASK_MODULE_CACHE"
export TASK_BUILD_DIR TASK_MODULE_CACHE
. "$SOURCE_ROOT/scripts/test-architecture.zsh"

swift build --build-system native --disable-sandbox --triple "$TARGET_TRIPLE" \
    --scratch-path "$TASK_BUILD_DIR" \
    -Xswiftc -module-cache-path -Xswiftc "$TASK_MODULE_CACHE"

TASK_PRODUCTS="$TEST_PRODUCTS"
TASK_SWIFTC=(swiftc -parse-as-library -module-cache-path "$TASK_MODULE_CACHE" -target "$TARGET_TRIPLE" -I "$TASK_PRODUCTS/Modules")
"${TASK_SWIFTC[@]}" \
    "$TASK_PRODUCTS"/SystemMonitoring.build/*.swift.o \
    Sources/TouchBarLearning/PluginConfiguration.swift \
    Sources/TouchBarLearning/TouchBarPresets.swift \
    Sources/TouchBarLearning/StatusBarSummaryPresentation.swift \
    Tests/SmartSummaryCheck.swift \
    -o "$TASK_BUILD_DIR/SmartSummaryCheck"
"$TASK_BUILD_DIR/SmartSummaryCheck"
