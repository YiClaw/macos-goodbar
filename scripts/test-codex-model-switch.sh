#!/bin/zsh
set -euo pipefail
ROOT="${0:A:h:h}"
cd "$ROOT"
TASK_BUILD_DIR="${TASK_BUILD_DIR:-$(mktemp -d /private/tmp/GoodBar-codex-model-switch.XXXXXX)}"
TASK_MODULE_CACHE="$TASK_BUILD_DIR/module-cache"
case "$TASK_BUILD_DIR" in /private/tmp/*|/private/var/folders/*/T/*) ;; *) print -u2 "测试目录必须位于临时目录：$TASK_BUILD_DIR"; exit 2 ;; esac
mkdir -p "$TASK_BUILD_DIR" "$TASK_MODULE_CACHE"
. "$ROOT/scripts/test-architecture.zsh"
swiftc -parse-as-library -module-cache-path "$TASK_MODULE_CACHE" -target "$TARGET_TRIPLE" \
    Sources/TouchBarLearning/CodexModelSwitchModels.swift \
    Sources/TouchBarLearning/CodexModelSwitchDetector.swift \
    Sources/TouchBarLearning/CodexActiveModelProbe.swift \
    Tests/CodexModelSwitchCheck.swift -o "$TASK_BUILD_DIR/CodexModelSwitchCheck"
"$TASK_BUILD_DIR/CodexModelSwitchCheck"
