#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
APP_BUNDLE="${1:-/Applications/GoodBar.app}"
[[ -x "$APP_BUNDLE/Contents/MacOS/GoodBar" ]] || { print -u2 "FAIL: GoodBar app bundle is missing its main executable"; exit 64; }
TASK_BUILD_DIR="${TASK_BUILD_DIR:-$(/usr/bin/mktemp -d /private/tmp/GoodBar-ai-quota-live.XXXXXX)}"
TASK_MODULE_CACHE="$TASK_BUILD_DIR/module-cache"
mkdir -p "$TASK_MODULE_CACHE"
. "$ROOT/scripts/test-architecture.zsh"

cd "$ROOT"
swiftc -parse-as-library -module-cache-path "$TASK_MODULE_CACHE" -target "$TARGET_TRIPLE" \
    Sources/TouchBarLearning/AIToolsModels.swift \
    Sources/TouchBarLearning/AIToolsMenu.swift \
    Sources/TouchBarLearning/AIToolsPanelModel.swift \
    Sources/TouchBarLearning/CodexToolsClient.swift \
    Sources/TouchBarLearning/GoodBarCodexQuotaSource.swift \
    Sources/TouchBarLearning/OpenCodeToolsClient.swift \
    Sources/TouchBarLearning/StatusDetailsPopover.swift \
    Sources/TouchBarLearning/WorkBuddyQuotaAccounts.swift \
    Sources/TouchBarLearning/WorkBuddyQuotaAPI.swift \
    Sources/TouchBarLearning/WorkBuddyQuotaKeychain.swift \
    Tests/CodexQuotaLivePrivacyCheck.swift \
    -o "$TASK_BUILD_DIR/CodexQuotaLivePrivacyCheck"
"$TASK_BUILD_DIR/CodexQuotaLivePrivacyCheck" "$APP_BUNDLE"
