#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
cd "$ROOT"
TASK_BUILD_DIR="${TASK_BUILD_DIR:-$(mktemp -d /private/tmp/GoodBar-codex-tools-client.XXXXXX)}"
TASK_MODULE_CACHE="$TASK_BUILD_DIR/module-cache"
TASK_TMP_DIR="$TASK_BUILD_DIR/tmp"
mkdir -p "$TASK_BUILD_DIR" "$TASK_MODULE_CACHE" "$TASK_TMP_DIR"
export TMPDIR="$TASK_TMP_DIR"
TARGET_TRIPLE="arm64-apple-macosx13.0"
export TARGET_TRIPLE
. "$ROOT/scripts/test-architecture.zsh"

swiftc -parse-as-library -module-cache-path "$TASK_MODULE_CACHE" -target "$TARGET_TRIPLE" \
    Sources/TouchBarLearning/AIToolsModels.swift \
    Sources/TouchBarLearning/CodexToolsClient.swift \
    Tests/CodexToolsClientCheck.swift \
    -o "$TASK_BUILD_DIR/CodexToolsClientCheck"
"$TASK_BUILD_DIR/CodexToolsClientCheck"
