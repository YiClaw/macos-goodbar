#!/bin/zsh
set -euo pipefail
SOURCE_ROOT="${0:A:h:h}"
cd "$SOURCE_ROOT"
TASK_BUILD_DIR="${TASK_BUILD_DIR:-$(mktemp -d "/private/tmp/GoodBar-031-status-quota-forecast-${TEST_ARCH:-$(/usr/bin/uname -m)}.XXXXXX")}" 
TASK_MODULE_CACHE="${TASK_MODULE_CACHE:-$TASK_BUILD_DIR/module-cache}"
. "$SOURCE_ROOT/scripts/test-architecture.zsh"
mkdir -p "$TASK_MODULE_CACHE"
TASK_SWIFTC=(swiftc -parse-as-library -module-cache-path "$TASK_MODULE_CACHE" -target "$TARGET_TRIPLE")
"${TASK_SWIFTC[@]}" \
    Sources/TouchBarLearning/StatusDetailsPopover.swift \
    Tests/StatusDetailsQuotaForecastCheck.swift \
    -o "$TASK_BUILD_DIR/StatusDetailsQuotaForecastCheck"
"$TASK_BUILD_DIR/StatusDetailsQuotaForecastCheck"
