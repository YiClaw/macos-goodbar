#!/bin/zsh
set -euo pipefail
ROOT="${0:A:h:h}"
cd "$ROOT"
TASK_BUILD_DIR="${TASK_BUILD_DIR:-$(mktemp -d /private/tmp/GoodBar-ai-tools-tests.XXXXXX)}"
TASK_MODULE_CACHE="${TASK_MODULE_CACHE:-$TASK_BUILD_DIR/module-cache}"
mkdir -p "$TASK_MODULE_CACHE"
. "$ROOT/scripts/test-architecture.zsh"

swiftc -emit-library -emit-module -module-name SystemMonitoring \
    -emit-module-path "$TASK_BUILD_DIR/SystemMonitoring.swiftmodule" \
    -module-cache-path "$TASK_MODULE_CACHE" -target "$TARGET_TRIPLE" \
    Sources/SystemMonitoring/BoundedProcess.swift -o "$TASK_BUILD_DIR/libSystemMonitoring.dylib"

swiftc -parse-as-library -module-cache-path "$TASK_MODULE_CACHE" -target "$TARGET_TRIPLE" \
    -I "$TASK_BUILD_DIR" -L "$TASK_BUILD_DIR" -lSystemMonitoring \
    Sources/TouchBarLearning/AIToolsModels.swift \
    Sources/TouchBarLearning/AIToolsMenu.swift \
    Sources/TouchBarLearning/AIToolsPanelModel.swift \
    Sources/TouchBarLearning/CodexModelSwitchModels.swift \
    Sources/TouchBarLearning/CodexModelSwitchDetector.swift \
    Sources/TouchBarLearning/CodexActiveModelProbe.swift \
    Sources/TouchBarLearning/CodexToolsClient.swift \
    Sources/TouchBarLearning/MagpieCodexQuotaClient.swift \
    Sources/TouchBarLearning/OpenCodeToolsClient.swift \
    Sources/TouchBarLearning/WorkBuddyQuotaAccounts.swift \
    Tests/AIToolsPanelCheck.swift -o "$TASK_BUILD_DIR/AIToolsPanelCheck"
DYLD_LIBRARY_PATH="$TASK_BUILD_DIR${DYLD_LIBRARY_PATH:+:$DYLD_LIBRARY_PATH}" "$TASK_BUILD_DIR/AIToolsPanelCheck"
