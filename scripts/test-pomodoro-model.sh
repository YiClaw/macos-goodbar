#!/bin/zsh
set -euo pipefail
SOURCE_ROOT="${0:A:h:h}"
cd "$SOURCE_ROOT"
TASK_BUILD_DIR="${TASK_BUILD_DIR:-$(mktemp -d /private/tmp/GoodBar-pomodoro-tests.XXXXXX)}"
TASK_MODULE_CACHE="${TASK_MODULE_CACHE:-$TASK_BUILD_DIR/test-module-cache}"
mkdir -p "$TASK_MODULE_CACHE"
. "$SOURCE_ROOT/scripts/test-architecture.zsh"
TASK_SWIFTC=(swiftc -parse-as-library -module-cache-path "$TASK_MODULE_CACHE" -target "$TARGET_TRIPLE")
"${TASK_SWIFTC[@]}" Sources/TouchBarLearning/PomodoroModel.swift Tests/PomodoroModelCheck.swift \
    -o "$TASK_BUILD_DIR/PomodoroModelCheck"
"$TASK_BUILD_DIR/PomodoroModelCheck"
