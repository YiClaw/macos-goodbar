#!/bin/zsh
set -euo pipefail
ROOT="${0:A:h:h}"
cd "$ROOT"
TASK_BUILD_DIR="${TASK_BUILD_DIR:-$(mktemp -d /private/tmp/GoodBar-opencode-tools.XXXXXX)}"
TASK_MODULE_CACHE="${TASK_MODULE_CACHE:-$TASK_BUILD_DIR/module-cache}"
mkdir -p "$TASK_BUILD_DIR" "$TASK_MODULE_CACHE"
. "$ROOT/scripts/test-architecture.zsh"

swiftc -parse-as-library -module-cache-path "$TASK_MODULE_CACHE" -target "$TARGET_TRIPLE" \
    Sources/TouchBarLearning/AIToolsModels.swift \
    Sources/TouchBarLearning/OpenCodeToolsClient.swift \
    Tests/OpenCodeToolsClientCheck.swift \
    -o "$TASK_BUILD_DIR/OpenCodeToolsClientCheck"

"$TASK_BUILD_DIR/OpenCodeToolsClientCheck"
