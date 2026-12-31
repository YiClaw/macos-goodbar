#!/bin/zsh
set -euo pipefail

SOURCE_ROOT="${0:A:h:h}"
cd "$SOURCE_ROOT"

TASK_BUILD_DIR="${TASK_BUILD_DIR:-$(mktemp -d /private/tmp/GoodBar-quota-forecast-tests.XXXXXX)}"
TASK_MODULE_CACHE="${TASK_MODULE_CACHE:-$TASK_BUILD_DIR/module-cache}"
mkdir -p "$TASK_BUILD_DIR" "$TASK_MODULE_CACHE"
. "$SOURCE_ROOT/scripts/test-architecture.zsh"

swiftc -parse-as-library \
    -module-cache-path "$TASK_MODULE_CACHE" \
    -target "$TARGET_TRIPLE" \
    Sources/TouchBarLearning/QuotaForecastModel.swift \
    Tests/QuotaForecastCheck.swift \
    -o "$TASK_BUILD_DIR/QuotaForecastCheck"
"$TASK_BUILD_DIR/QuotaForecastCheck"
