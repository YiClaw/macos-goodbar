#!/bin/zsh
set -euo pipefail
ROOT="${0:A:h:h}"
cd "$ROOT"
TASK_BUILD_DIR="${TASK_BUILD_DIR:-$(mktemp -d /private/tmp/GoodBar-workbuddy-quota-tests.XXXXXX)}"
TASK_MODULE_CACHE="${TASK_MODULE_CACHE:-$TASK_BUILD_DIR/test-module-cache}"
mkdir -p "$TASK_MODULE_CACHE"
. "$ROOT/scripts/test-architecture.zsh"

swiftc -parse-as-library -module-cache-path "$TASK_MODULE_CACHE" -target "$TARGET_TRIPLE" \
    Sources/TouchBarLearning/WorkBuddyQuotaAccounts.swift \
    Sources/TouchBarLearning/WorkBuddyQuotaAPI.swift \
    Sources/TouchBarLearning/WorkBuddyQuotaKeychain.swift \
    Sources/TouchBarLearning/WorkBuddyQuotaWindow.swift \
    Tests/WorkBuddyQuotaCheck.swift -o "$TASK_BUILD_DIR/WorkBuddyQuotaCheck"
"$TASK_BUILD_DIR/WorkBuddyQuotaCheck"
